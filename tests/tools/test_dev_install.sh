#!/usr/bin/env bash
# Tests for tools/dev-install.sh. Everything happens inside a made-up home in a
# temp folder; every run of the script gets a clean environment (env -i) with
# HOME and the XDG folders pointing into it. The real home is never used.
#
#   tests/tools/test_dev_install.sh [dev-install.sh] [worktree]
#
# The worktree (default: this repo) is cloned, so only committed files are
# used as the "v2" source.
set -uo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$(realpath "${1:-$repo_root/tools/dev-install.sh}")"
WT="$(realpath "${2:-$repo_root}")"
SYS_PATH="/usr/local/bin:/usr/bin:/bin"

BASE="$(mktemp -d)"
cleanup_base() { chmod -R u+rwx "$BASE" 2>/dev/null; rm -rf "$BASE"; }
trap cleanup_base EXIT
# This test process itself also lives in the made-up world.
mkdir -p "$BASE/outer-home" "$BASE/tmp"
export HOME="$BASE/outer-home" XDG_DATA_HOME="$BASE/outer-home/.local/share" \
  XDG_CONFIG_HOME="$BASE/outer-home/.config" XDG_STATE_HOME="$BASE/outer-home/.local/state" \
  TMPDIR="$BASE/tmp" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null

pass=0; fail=0
ok()  { echo "ok   $1"; pass=$((pass+1)); }
bad() { echo "FAIL $1"; fail=$((fail+1)); [[ -n ${out:-} ]] && printf '      | %s\n' "${out//$'\n'/$'\n      | '}"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

gitq() { git -c user.name=t -c user.email=t@example.com "$@"; }
clone() { git clone -q "$WT" "$1"; }

# A clone of the worktree plus untracked junk.
REPO="$BASE/repo"; clone "$REPO"
mkdir -p "$REPO/node_modules/x" "$REPO/tresorit_helper/__pycache__"
echo junk > "$REPO/node_modules/x/a.js"; echo junk > "$REPO/junk.txt"; echo c > "$REPO/tresorit_helper/__pycache__/m.pyc"

# The made-up installed plugin, kept pristine for comparisons. It has today's
# id; the section "the old id" below installs over one with the old id.
V1="$BASE/v1"
mkdir -p "$V1/.git/objects"
printf '{"id":"io.github.mspori.tresorit","version":"1.0.0"}\n' > "$V1/manifest.json"
echo 'v1 panel' > "$V1/Panel.qml"; echo 'v1 status' > "$V1/status.py"; echo 'v1 icon' > "$V1/TresoritIcon.qml"
echo 'ref: refs/heads/main' > "$V1/.git/HEAD"; echo obj > "$V1/.git/objects/x"; chmod 444 "$V1/.git/objects/x"

# An mv shim: does the real rename, then (once, at the chosen call) signals the
# script or reports failure. SHIM_AT: exchange | first | second | other.
# SHIM_MODE: signal (sends each signal in SHIM_SIGS to the script) | fail |
# failall (fail, and every later mv does nothing).
mkdir -p "$BASE/shim"
cat > "$BASE/shim/mv" <<'SH'
#!/usr/bin/env bash
if [[ -e $SHIM_MARK && $SHIM_MODE == failall ]]; then exit 1; fi
/usr/bin/mv "$@"; rc=$?
args=("$@"); n=${#args[@]}; dst="${args[n-1]}"; src="${args[n-2]}"
hit=0
case "$SHIM_AT" in
  exchange) [[ " $* " == *" --exchange "* ]] && hit=1 ;;
  first) [[ $dst == */previous ]] && hit=1 ;;
  second) [[ $src == */next && $dst == */plugins/io.github.mspori.tresorit ]] && hit=1 ;;
  other) [[ $dst == */other-id ]] && hit=1 ;;
esac
if ((hit)) && [[ ! -e $SHIM_MARK ]]; then
  : > "$SHIM_MARK"
  case "$SHIM_MODE" in
    signal) for sig in $SHIM_SIGS; do kill -s "$sig" "$PPID"; done; exit "$rc" ;;
    fail | failall) exit 1 ;;
  esac
fi
exit "$rc"
SH
chmod +x "$BASE/shim/mv"

mkhome() {
  local h
  h="$(mktemp -d "$BASE/home.XXXX")$1"
  mkdir -p "$h/.config/omarchy/plugins" "$h/.local/state/omarchy/io.github.mspori.tresorit" "$h/.local/share"
  cp -a "$V1" "$h/.config/omarchy/plugins/io.github.mspori.tresorit"; chmod 755 "$h/.config/omarchy/plugins/io.github.mspori.tresorit"
  echo '{"version":3}' > "$h/.local/state/omarchy/io.github.mspori.tresorit/state.json"
  echo bak > "$h/.local/state/omarchy/io.github.mspori.tresorit/sync-paths.json.migrated-20261220T000000Z"
  echo '{}' > "$h/.config/omarchy/shell.json"
  printf '%s\n' "$h"
}
treehash() { (cd "$1" && find . -printf '%p %y %m %s %l\n' | LC_ALL=C sort; find . -type f -exec sha256sum {} + | LC_ALL=C sort) | sha256sum; }
statehash() { { treehash "$1/.local/state"; sha256sum < "$1/.config/omarchy/shell.json"; } | sha256sum; }
P_of() { printf '%s' "$1/.config/omarchy/plugins/io.github.mspori.tresorit"; }
BR_of() { printf '%s' "$1/.local/share/io.github.mspori.tresorit-dev-backups"; }
# runenv HOME [VAR=VALUE…] -- ARGS…: the script in a clean environment.
runenv() {
  local h="$1" extra=(); shift
  while [[ $1 != -- ]]; do extra+=("$1"); shift; done; shift
  env -i PATH="$SYS_PATH" HOME="$h" XDG_DATA_HOME="$h/.local/share" XDG_CONFIG_HOME="$h/.config" \
    TMPDIR="$BASE/tmp" "${extra[@]}" bash "$SCRIPT" "$@"
}
run() { local h="$1"; shift; runenv "$h" -- "$@"; }
runcmd() { env -i PATH="$SYS_PATH" HOME="$1" XDG_DATA_HOME="$1/.local/share" XDG_CONFIG_HOME="$1/.config" TMPDIR="$BASE/tmp" bash -c "$2"; }
stages() { find "$1/.config/omarchy" -maxdepth 1 -name '.io.github.mspori.tresorit-dev-install.*'; }
stages_left() { stages "$1" | wc -l; }
expected_list() { (cd "$1" && git ls-files | grep -v -E '^(tests|tools|docs|\.plans)/' | LC_ALL=C sort); }
installed_list() { (cd "$1" && find . -path ./.git -prune -o ! -type d -printf '%P\n' | LC_ALL=C sort); }
backup_line() { printf '%s\n' "$1" | sed -n 's/^Backup: *//p' | head -1; }
goback_line() { printf '%s\n' "$1" | sed -n 's/^Go back: *//p' | head -1; }
is_v2() { [[ -f $1/helper.py && ! -e $1/status.py ]] && diff <(expected_list "$REPO") <(installed_list "$1") >/dev/null; }
COMMIT="$(git -C "$REPO" rev-parse --short=12 HEAD)"

# --- dry runs change nothing --------------------------------------------------
H="$(mkhome "")"; h0="$(treehash "$H")"
out="$(run "$H" --dry-run "$REPO" 2>&1)"; rc=$?
check "dry-run install exits 0" "[[ $rc == 0 && \"\$out\" == *'Dry run: nothing was changed'* ]]"
check "dry-run install lists files and commit" "[[ \"\$out\" == *'Panel.qml'* && \"\$out\" == *\"\$COMMIT\"* ]]"
check "dry-run install says a restart loads it" "[[ \"\$out\" == *'then run \`omarchy restart shell\` to load it'* && \"\$out\" != *'at once'* ]]"
check "dry-run install changes nothing (whole home)" "[[ \$(treehash \"\$H\") == \"\$h0\" && ! -e \"\$(BR_of \"\$H\")\" ]]"

# --- install --------------------------------------------------------------
H="$(mkhome "")"; P="$(P_of "$H")"; S0="$(statehash "$H")"
out="$(run "$H" "$REPO" 2>&1)"; rc=$?
check "install exits 0" "[[ $rc == 0 ]]"
B1="$(backup_line "$out")"; G1="$(goback_line "$out")"
check "backup printed before the install happened" "[[ \$(printf '%s\n' \"\$out\" | grep -n '^Go back:' | head -1 | cut -d: -f1) -lt \$(printf '%s\n' \"\$out\" | grep -n '^Installed ' | cut -d: -f1) ]]"
check "backup and restore command printed again at the end" "[[ \$(printf '%s\n' \"\$out\" | grep -c '^Go back:') == 2 && \$(printf '%s\n' \"\$out\" | grep -c '^Backup:') == 2 ]]"
check "output says to restart the shell, never claims it is live" "printf '%s\n' \"\$out\" | grep -qx 'Next: *Run \`omarchy restart shell\` to load it\. Until then the bar runs the old version\.' && [[ \"\$out\" != *'live now'* && \"\$out\" != *'reloadPlugins'* ]]"
check "help says a restart is needed" "out2=\"\$(run \"\$H\" --help)\" && [[ \"\$out2\" == *'omarchy restart shell'* && \"\$out2\" == *'This script never restarts or reloads anything'* && \"\$out2\" == *'DEV_INSTALL_NO_EXCHANGE'* && \"\$out2\" != *'set -euo'* && \"\$out2\" != *'live now'* ]]"
check "clean worktree: final line names the commit only" "[[ \"\$out\" == *\"from \$COMMIT (\"* && \"\$out\" != *uncommitted* ]]"
check "backup under the made-up data folder" "[[ \"\$B1\" == \"\$(BR_of \"\$H\")/io.github.mspori.tresorit-\"*-before-dev-install ]]"
check "backup is exactly v1 incl .git" "diff -r \"\$V1\" \"\$B1\" >/dev/null"
check "backup folder mode 0700 after the copy" "[[ \$(stat -c %a \"\$B1\") == 700 && \$(stat -c %a \"\$(BR_of \"\$H\")\") == 700 ]]"
check "installed exactly the tracked plugin files" "is_v2 \"\$P\""
check "installed contents equal the worktree" "while IFS= read -r f; do cmp -s \"\$REPO/\$f\" \"\$P/\$f\" || exit 1; done < <(expected_list \"\$REPO\")"
check "untracked junk, node_modules, caches not installed" "[[ ! -e \"\$P/junk.txt\" && ! -e \"\$P/node_modules\" && -z \$(find \"\$P\" -name __pycache__ -o -name '*.pyc') ]]"
check ".git kept from v1" "diff -r \"\$V1/.git\" \"\$P/.git\" >/dev/null"
check "plugin folder mode kept (755)" "[[ \$(stat -c %a \"\$P\") == 755 ]]"
check "no staging folder left" "[[ \$(stages_left \"\$H\") == 0 ]]"
check "restorer saved next to backups" "[[ -x \"\$(BR_of \"\$H\")/dev-install.sh\" ]]"

h1="$(treehash "$H")"
out="$(run "$H" --dry-run --restore "$B1" 2>&1)"; rc=$?
check "dry-run restore exits 0 and changes nothing" "[[ $rc == 0 && \$(treehash \"\$H\") == \"\$h1\" ]]"
check "dry-run restore says a restart loads it" "[[ \"\$out\" == *'then run \`omarchy restart shell\` to load it'* && \"\$out\" != *'at once'* ]]"

out="$(runcmd "$H" "$G1" 2>&1)"; rc=$?
check "printed restore command works" "[[ $rc == 0 ]] && diff -r \"\$V1\" \"\$P\" >/dev/null"
check "restore says to restart the shell, never claims it is live" "printf '%s\n' \"\$out\" | grep -qx 'Next: *Run \`omarchy restart shell\` to load it\. Until then the bar runs the old version\.' && [[ \"\$out\" != *'live now'* && \"\$out\" != *'reloadPlugins'* ]]"
B2="$(backup_line "$out")"
check "restore backed up v2 first" "[[ -d \"\$B2\" && -f \"\$B2/helper.py\" && \"\$B2\" == *-before-restore ]]"
check "first backup still there and unchanged" "diff -r \"\$V1\" \"\$B1\" >/dev/null"
check "restore: no staging folder left" "[[ \$(stages_left \"\$H\") == 0 ]]"

out="$(run "$H" "$REPO" 2>&1)"; rc=$?; B3="$(backup_line "$out")"
check "second install: new backup, first untouched" "[[ $rc == 0 && -n \"\$B3\" && \"\$B3\" != \"\$B1\" && \"\$B3\" != \"\$B2\" ]] && diff -r \"\$V1\" \"\$B1\" >/dev/null"
B4="$(backup_line "$(run "$H" "$REPO" 2>&1)")"; B5="$(backup_line "$(run "$H" "$REPO" 2>&1)")"
check "quick repeat installs get distinct backups" "[[ -n \"\$B4\" && -n \"\$B5\" && \"\$B4\" != \"\$B5\" ]]"
mkdir -p "$(BR_of "$H")/state-before-live-qa"
check "no backup ever removed (5), --list shows only plugin backups" "[[ \$(run \"\$H\" --list | wc -l) == 5 && \$(run \"\$H\" --list | grep -c state-before) == 0 ]]"
check "state folder and shell.json untouched" "[[ \$(statehash \"\$H\") == \"\$S0\" ]]"

mv "$P" "$BASE/moved-away"
out="$(run "$H" --restore "$B1" 2>&1)"; rc=$?
check "restore into a missing plugin folder works" "[[ $rc == 0 ]] && diff -r \"\$V1\" \"\$P\" >/dev/null"

# --- worktree state -----------------------------------------------------------
REPO2="$BASE/repo2"; clone "$REPO2"; echo '// local edit' >> "$REPO2/Model.js"
H="$(mkhome "")"; P="$(P_of "$H")"
out="$(run "$H" "$REPO2" 2>&1)"; rc=$?
check "dirty worktree: warns and installs files as on disk" "[[ $rc == 0 && \"\$out\" == *'uncommitted changes'* && \"\$out\" == *Model.js* ]] && cmp -s \"\$REPO2/Model.js\" \"\$P/Model.js\""
check "dirty worktree: final line says + uncommitted changes" "printf '%s\n' \"\$out\" | grep -q '^Installed [0-9]* files from [0-9a-f]* + uncommitted changes'"
REPO5="$BASE/repo5"; clone "$REPO5"; rm "$REPO5/Model.js"
H="$(mkhome "")"; P="$(P_of "$H")"
out="$(run "$H" "$REPO5" 2>&1)"; rc=$?
check "tracked file missing in the worktree: refused, nothing left behind" "[[ $rc != 0 && \"\$out\" == *'tracked files are missing'* && \"\$out\" == *Model.js* ]] && diff -r \"\$V1\" \"\$P\" >/dev/null && [[ \$(stages_left \"\$H\") == 0 && ! -e \"\$(BR_of \"\$H\")\" ]]"
REPO6="$BASE/repo6"; clone "$REPO6"; sed -i 's/"id": *"io.github.mspori.tresorit"/"id": "someone.else"/' "$REPO6/manifest.json"
H="$(mkhome "")"; P="$(P_of "$H")"
out="$(run "$H" "$REPO6" 2>&1)"; rc=$?
check "worktree with another manifest id: refused, nothing left behind" "grep -q someone.else \"\$REPO6/manifest.json\" && [[ $rc != 0 && \"\$out\" == *'no manifest.json with id'* && ! -e \"\$(BR_of \"\$H\")\" ]] && diff -r \"\$V1\" \"\$P\" >/dev/null"

# --- missing folders ----------------------------------------------------------
H="$(mkhome "")"; rm -rf "$(P_of "$H")"; h0="$(treehash "$H")"
out="$(run "$H" --dry-run "$REPO" 2>&1)"; rc=$?
check "missing plugin folder (dry run): refused, nothing created" "[[ $rc != 0 && \"\$out\" == *'plugin folder not found'* && \$(treehash \"\$H\") == \"\$h0\" ]]"
out="$(run "$H" "$REPO" 2>&1)"; rc=$?
check "missing plugin folder: refused, no plugin or stage created" "[[ $rc != 0 && \"\$out\" == *'plugin folder not found'* && ! -e \"\$(P_of \"\$H\")\" && \$(stages_left \"\$H\") == 0 ]]"
H="$(mkhome "")"; rm -rf "$H/.config/omarchy/plugins"
out="$(run "$H" "$REPO" 2>&1)"; rc=$?
check "missing plugins folder: refused" "[[ $rc != 0 ]]"

# --- backup folder can't be created -------------------------------------------
H="$(mkhome "")"; P="$(P_of "$H")"; rm -rf "$H/.local/share"; echo file > "$H/.local/share"; S0="$(statehash "$H")"
out="$(run "$H" "$REPO" 2>&1)"; rc=$?
check "~/.local/share is a file: refused" "[[ $rc != 0 && \"\$out\" == *\"can't create the backup folder\"* ]]"
check "~/.local/share is a file: plugin unchanged, no stage, nothing copied to /" "diff -r \"\$V1\" \"\$P\" >/dev/null && [[ \$(stages_left \"\$H\") == 0 && \$(statehash \"\$H\") == \"\$S0\" && ! -e /manifest.json ]]"

# --- lock and leftovers ----------------------------------------------------------
H="$(mkhome "")"; P="$(P_of "$H")"; mkdir -p "$(BR_of "$H")"; chmod 700 "$(BR_of "$H")"
flock "$(BR_of "$H")/.lock" sleep 3 & lockpid=$!
sleep 0.3
out="$(run "$H" "$REPO" 2>&1)"; rc=$?
check "second run while one holds the lock: refused, plugin unchanged" "[[ $rc != 0 && \"\$out\" == *'another dev-install run'* ]] && diff -r \"\$V1\" \"\$P\" >/dev/null"
wait "$lockpid"
mkdir -p "$H/.config/omarchy/.io.github.mspori.tresorit-dev-install.left/next"; cp "$V1/manifest.json" "$H/.config/omarchy/.io.github.mspori.tresorit-dev-install.left/next/"
for args in "$REPO" "--dry-run $REPO"; do
  # shellcheck disable=SC2086
  out="$(run "$H" $args 2>&1)"; rc=$?
  check "leftover staging folder ($args): stops, explains, keeps it" "[[ $rc != 0 && \"\$out\" == *'left a staging folder'* && \"\$out\" == *'may hold the previous plugin'* && -f \"\$H/.config/omarchy/.io.github.mspori.tresorit-dev-install.left/next/manifest.json\" ]] && diff -r \"\$V1\" \"\$P\" >/dev/null"
done

# --- partial backups ---------------------------------------------------------------
H="$(mkhome "")"; P="$(P_of "$H")"; echo secret > "$P/unreadable"; chmod 000 "$P/unreadable"
out="$(run "$H" "$REPO" 2>&1)"; rc=$?
partials="$(find "$(BR_of "$H")" -maxdepth 1 -name '*.partial' | wc -l)"
check "backup copy fails: refused, copy kept as .partial, plugin unchanged" "[[ $rc != 0 && \"\$out\" == *'.partial'* && $partials == 1 && \$(stages_left \"\$H\") == 0 && -f \"\$P/status.py\" && \$(stat -c %a \"\$P/unreadable\") == 0 ]] && cmp -s \"\$V1/Panel.qml\" \"\$P/Panel.qml\" && [[ \$(ls -A \"\$P\" | wc -l) == 6 ]]"
check "--list ignores .partial backups" "[[ -z \$(run \"\$H\" --list) ]]"
PART="$(find "$(BR_of "$H")" -maxdepth 1 -name '*.partial' | head -1)"; chmod -R u+rwx "$PART"; cp "$V1/manifest.json" "$PART/"
out="$(run "$H" --restore "$PART" 2>&1)"; rc=$?
check "--restore refuses a .partial backup" "[[ $rc != 0 && \"\$out\" == *'incomplete backup'* && -f \"\$P/status.py\" ]]"
chmod 644 "$P/unreadable"

# --- paths with spaces ------------------------------------------------------
H="$(mkhome "/my home dir")"; P="$(P_of "$H")"
REPO3="$BASE/work tree copy"; clone "$REPO3"
echo hi > "$REPO3/ui/file with space.txt"; git -C "$REPO3" add "ui/file with space.txt"; gitq -C "$REPO3" commit -q -m t
out="$(run "$H" "$REPO3" 2>&1)"; rc=$?
check "spaces: install exits 0, file with space installed" "[[ $rc == 0 && -f \"\$P/ui/file with space.txt\" ]]"
out="$(runcmd "$H" "$(goback_line "$out")" 2>&1)"; rc=$?
check "spaces: printed restore command works" "[[ $rc == 0 ]] && diff -r \"\$V1\" \"\$P\" >/dev/null"

# --- read-only subfolder -----------------------------------------------------
H="$(mkhome "")"; P="$(P_of "$H")"; mkdir "$P/ro"; echo x > "$P/ro/f"; chmod 555 "$P/ro"
cp -a "$P" "$BASE/v1-ro"
out="$(run "$H" "$REPO" 2>&1)"; rc=$?; B="$(backup_line "$out")"
check "read-only subfolder: install works" "[[ $rc == 0 && ! -e \"\$P/ro\" ]] && is_v2 \"\$P\""
check "read-only subfolder: backed up, stage removed" "diff -r \"\$BASE/v1-ro\" \"\$B\" >/dev/null && [[ \$(stages_left \"\$H\") == 0 ]]"
out="$(run "$H" --restore "$B" 2>&1)"; rc=$?
check "read-only subfolder: restore works" "[[ $rc == 0 ]] && diff -r \"\$BASE/v1-ro\" \"\$P\" >/dev/null && [[ \$(stages_left \"\$H\") == 0 ]]"
out="$(run "$H" "$REPO" 2>&1)"; rc=$?
check "read-only subfolder: reinstall over it works" "[[ $rc == 0 && ! -e \"\$P/ro\" && \$(stages_left \"\$H\") == 0 ]]"

# --- failure while staging -----------------------------------------------------
REPO4="$BASE/repo4"; clone "$REPO4"; chmod 000 "$REPO4/Model.js"
H="$(mkhome "")"; P="$(P_of "$H")"
out="$(run "$H" "$REPO4" 2>&1)"; rc=$?; B="$(backup_line "$out")"
check "unreadable worktree file: fails, says the plugin was not changed" "[[ $rc != 0 && \"\$out\" == *'plugin folder was not changed'* ]]"
check "unreadable worktree file: plugin unchanged, stage gone, backup kept" "diff -r \"\$V1\" \"\$P\" >/dev/null && [[ \$(stages_left \"\$H\") == 0 && -d \"\$B\" ]]"
chmod 644 "$REPO4/Model.js"

# --- SIGTERM outside the swap (test hook) ------------------------------------------
for at in staged swapped; do
  for noex in "" 1; do
    H="$(mkhome "")"; P="$(P_of "$H")"
    out="$(runenv "$H" DEV_INSTALL_TEST_TERM_AT="$at" DEV_INSTALL_NO_EXCHANGE="$noex" -- "$REPO" 2>&1)"; rc=$?
    msg='plugin folder was not changed'; [[ $at == swapped ]] && msg='previous plugin folder was put back'
    check "install TERM at $at${noex:+ (two renames)}: v1 back, stage gone, says '$msg'" "[[ $rc != 0 && \"\$out\" == *'$msg'* ]] && diff -r \"\$V1\" \"\$P\" >/dev/null && [[ \$(stages_left \"\$H\") == 0 ]]"
    out="$(run "$H" "$REPO" 2>&1)"; B="$(backup_line "$out")"; rm -rf "$BASE/v2now"; cp -a "$P" "$BASE/v2now"
    out="$(runenv "$H" DEV_INSTALL_TEST_TERM_AT="$at" DEV_INSTALL_NO_EXCHANGE="$noex" -- --restore "$B" 2>&1)"; rc=$?
    check "restore TERM at $at${noex:+ (two renames)}: v2 kept, stage gone, says '$msg'" "[[ $rc != 0 && \"\$out\" == *'$msg'* ]] && diff -r \"\$BASE/v2now\" \"\$P\" >/dev/null && [[ \$(stages_left \"\$H\") == 0 ]]"
  done
done

# HUP and INT outside the swap are handled like TERM.
for sig in HUP INT; do
  for at in staged swapped; do
    H="$(mkhome "")"; P="$(P_of "$H")"
    out="$(runenv "$H" DEV_INSTALL_TEST_TERM_AT="$at" DEV_INSTALL_TEST_SIG="$sig" -- "$REPO" 2>&1)"; rc=$?
    check "install SIG$sig at $at: v1 back, stage gone, says so" "[[ $rc != 0 && \"\$out\" == *interrupted* && ( \"\$out\" == *'was not changed'* || \"\$out\" == *'put back'* ) ]] && diff -r \"\$V1\" \"\$P\" >/dev/null && [[ \$(stages_left \"\$H\") == 0 ]]"
  done
done

# --- the swap itself: mv shim (signal / failure right after the real rename) -------
shimrun() { # HOME AT MODE NOEX ARGS…
  local h="$1" at="$2" mode="$3" noex="$4"; shift 4
  env -i PATH="$BASE/shim:$SYS_PATH" HOME="$h" XDG_DATA_HOME="$h/.local/share" XDG_CONFIG_HOME="$h/.config" \
    TMPDIR="$BASE/tmp" SHIM_AT="$at" SHIM_MODE="$mode" SHIM_SIGS="${SHIM_SIGS:-}" SHIM_MARK="$h/.shim-mark" DEV_INSTALL_NO_EXCHANGE="$noex" \
    bash "$SCRIPT" "$@"
}
for spec in "exchange:" "first:1" "second:1"; do
  at="${spec%%:*}"; noex="${spec#*:}"
  # A signal during the rename is ignored: the run completes and says so.
  for sig in HUP INT TERM QUIT PIPE; do
    H="$(mkhome "")"; P="$(P_of "$H")"
    out="$(SHIM_SIGS=$sig shimrun "$H" "$at" signal "$noex" "$REPO" 2>&1)"; rc=$?
    check "SIG$sig during the $at rename: ignored, install completes" "[[ $rc == 0 && -e \"\$H/.shim-mark\" && \"\$out\" == *'omarchy restart shell'* ]] && is_v2 \"\$P\" && [[ \$(stages_left \"\$H\") == 0 ]]"
    B="$(backup_line "$out")"; rm -f "$H/.shim-mark"
    out="$(SHIM_SIGS=$sig shimrun "$H" "$at" signal "$noex" --restore "$B" 2>&1)"; rc=$?
    check "SIG$sig during the $at rename (restore): ignored, restore completes" "[[ $rc == 0 && -e \"\$H/.shim-mark\" ]] && diff -r \"\$V1\" \"\$P\" >/dev/null && [[ \$(stages_left \"\$H\") == 0 ]]"
  done
  # The rename happened but mv reports failure: cleanup reads the disk.
  H="$(mkhome "")"; P="$(P_of "$H")"
  out="$(shimrun "$H" "$at" fail "$noex" "$REPO" 2>&1)"; rc=$?
  check "$at rename done but reported failed: v1 put back, true message, stage gone" "[[ $rc != 0 && -e \"\$H/.shim-mark\" && \"\$out\" == *'previous plugin folder was put back'* && \"\$out\" != *'was not changed'* ]] && diff -r \"\$V1\" \"\$P\" >/dev/null && [[ \$(stages_left \"\$H\") == 0 ]]"
  # Renames stop working after the swap: the old plugin must be kept and named.
  H="$(mkhome "")"; P="$(P_of "$H")"
  out="$(shimrun "$H" "$at" failall "$noex" "$REPO" 2>&1)"; rc=$?
  kept="$(stages "$H")"; old_at="$(printf '%s\n' "$out" | grep -A1 'NOT IN PLACE' | tail -1 | sed 's/^dev-install: *//')"
  check "$at rename then no more renames: stage kept with v1 inside, path and restore printed" "[[ $rc != 0 && \$(stages_left \"\$H\") == 1 && \"\$out\" == *'--restore'* && \"\$out\" != *'was not changed'* && \"\$out\" != *'put back'* && -n \"\$old_at\" && \"\$old_at\" == \"\$kept\"/* ]] && diff -r \"\$V1\" \"\$old_at\" >/dev/null"
  check "$at: the message says what to do first (look, move the stage away, then restore)" "[[ \"\$out\" == *'Every run of this script stops while it exists'* && \"\$out\" == *'1. Look at the folder above'* && \"\$out\" == *'2. Move the staging folder'* && \"\$out\" == *'3. Then put the backup'* ]]"
  failout="$out"
  out="$(run "$H" "$REPO" 2>&1)"; rc=$?
  check "$at: the next run stops at the kept staging folder" "[[ $rc != 0 && \"\$out\" == *'left a staging folder'* && \$(stages_left \"\$H\") == 1 ]]"
  mvcmd="$(printf '%s\n' "$failout" | grep -A1 '2. Move the staging folder' | tail -1 | sed 's/^dev-install: *//')"
  rcmd="$(printf '%s\n' "$failout" | grep -A1 '3. Then put the backup' | tail -1 | sed 's/^dev-install: *//')"
  out="$(runcmd "$H" "$mvcmd && $rcmd" 2>&1)"; rc=$?
  check "$at: following the printed steps brings v1 back" "[[ $rc == 0 && \$(stages_left \"\$H\") == 0 ]] && diff -r \"\$V1\" \"\$P\" >/dev/null && [[ \$(run \"\$H\" --list | grep -c kept-staging) == 0 ]]"
done

# --- the old id (mspori.tresorit) ---------------------------------------------
OLD_ID="mspori.tresorit"; NEW_ID="io.github.mspori.tresorit"
VOLD="$BASE/vold"; cp -a "$V1" "$VOLD"; printf '{"id":"%s","version":"2.0.0"}\n' "$OLD_ID" > "$VOLD/manifest.json"
O_of() { printf '%s' "$1/.config/omarchy/plugins/$OLD_ID"; }
OBR_of() { printf '%s' "$1/.local/share/$OLD_ID-dev-backups"; }
# A home with the plugin under the old id, and its state; "both" keeps the new one too.
mkoldhome() {
  local h; h="$(mkhome "")"
  [[ ${1:-} == both ]] || rm -rf "$(P_of "$h")"
  cp -a "$VOLD" "$(O_of "$h")"
  mkdir -p "$h/.local/state/omarchy/$OLD_ID"; echo '{"version":3}' > "$h/.local/state/omarchy/$OLD_ID/state.json"
  printf '%s\n' "$h"
}
only_old() { diff -r "$VOLD" "$(O_of "$1")" >/dev/null && [[ ! -e $(P_of "$1") && $(stages_left "$1") == 0 ]]; }
only_new() { is_v2 "$(P_of "$1")" && [[ ! -e $(O_of "$1") && $(stages_left "$1") == 0 ]]; }

H="$(mkoldhome)"; h0="$(treehash "$H")"; S0="$(statehash "$H")"
out="$(run "$H" --dry-run "$REPO" 2>&1)"; rc=$?
check "old id, dry run: shows the backup, the removal and the bar commands" "[[ $rc == 0 && \"\$out\" == *\"back up \$(O_of \"\$H\")\"* && \"\$out\" == *\"take out \$(O_of \"\$H\")\"* && \"\$out\" == *\"omarchy bar put \$NEW_ID --section right\"* && \"\$out\" == *\"omarchy plugin disable \$OLD_ID\"* ]]"
check "old id, dry run: changes nothing (whole home)" "[[ \$(treehash \"\$H\") == \"\$h0\" ]]"
out="$(run "$H" "$REPO" 2>&1)"; rc=$?; B="$(backup_line "$out")"; G="$(goback_line "$out")"
check "old id: new one installed, old one gone, no stage left" "[[ $rc == 0 ]] && only_new \"\$H\""
check "old id: backed up under its own id, incl .git" "[[ \"\$B\" == \"\$(BR_of \"\$H\")/\$OLD_ID-\"*-before-dev-install ]] && diff -r \"\$VOLD\" \"\$B\" >/dev/null"
check "old id: .git carried over" "diff -r \"\$VOLD/.git\" \"\$(P_of \"\$H\")/.git\" >/dev/null"
check "old id: closing message has the exact bar commands" "printf '%s\n' \"\$out\" | grep -qx \" *omarchy bar put \$NEW_ID --section right\" && printf '%s\n' \"\$out\" | grep -qx \" *omarchy plugin disable \$OLD_ID\""
check "old id: state folders and shell.json untouched" "[[ \$(statehash \"\$H\") == \"\$S0\" ]]"
check "old id: --list shows the backup" "grep -Fxq \"\$B\" <<<\"\$(run \"\$H\" --list)\""
out="$(runcmd "$H" "$G" 2>&1)"; rc=$?; B2="$(backup_line "$out")"
check "old id: printed restore command brings it back and takes the new one out" "[[ $rc == 0 ]] && only_old \"\$H\""
check "old id: restore backed up the new one and prints the reverse commands" "[[ \"\$B2\" == */\$NEW_ID-*-before-restore && -f \"\$B2/helper.py\" ]] && printf '%s\n' \"\$out\" | grep -qx \" *omarchy bar put \$OLD_ID --section right\" && printf '%s\n' \"\$out\" | grep -qx \" *omarchy plugin disable \$NEW_ID\""
out="$(run "$H" --restore "$B2" 2>&1)"; rc=$?
check "old id: restoring the new one's backup switches again" "[[ $rc == 0 ]] && only_new \"\$H\""
out="$(run "$H" "$REPO" 2>&1)"; rc=$?
check "after the switch a normal install says nothing about ids" "[[ $rc == 0 && \"\$out\" != *'omarchy bar put'* && \"\$out\" != *Removes* ]] && only_new \"\$H\""

H="$(mkoldhome)"; mkdir -p "$(OBR_of "$H")"; EB="$(OBR_of "$H")/$OLD_ID-20261220T000000Z-before-dev-install"; cp -a "$VOLD" "$EB"
cp -a "$VOLD" "$(OBR_of "$H")/$OLD_ID-x.partial"
run "$H" "$REPO" >/dev/null 2>&1; eb0="$(treehash "$(OBR_of "$H")")"
check "backups from before the id change are listed, .partial ones not" "l=\"\$(run \"\$H\" --list)\" && grep -Fxq \"\$EB\" <<<\"\$l\" && ! grep -q partial <<<\"\$l\""
out="$(run "$H" --restore "$EB" 2>&1)"; rc=$?
check "backups from before the id change can be restored; that folder is only read" "[[ $rc == 0 && \$(treehash \"\$(OBR_of \"\$H\")\") == \"\$eb0\" ]] && only_old \"\$H\""
out="$(run "$H" --restore "$(OBR_of "$H")/$OLD_ID-x.partial" 2>&1)"; rc=$?
check "old backup folder: .partial refused" "[[ $rc != 0 && \"\$out\" == *'incomplete backup'* ]]"
mv "$(OBR_of "$H")" "$H/moved-backups"; ln -s "$H/moved-backups" "$(OBR_of "$H")"
out="$(run "$H" --restore "$EB" 2>&1)"; rc=$?
check "old backup folder is a symlink: refused and not listed" "[[ $rc != 0 && \"\$out\" == *'directly inside'* ]] && ! run \"\$H\" --list | grep -Fq \"\$(OBR_of \"\$H\")\" && only_old \"\$H\""

H="$(mkoldhome both)"
out="$(run "$H" "$REPO" 2>&1)"; rc=$?; B="$(backup_line "$out")"; A="$(printf '%s\n' "$out" | sed -n 's/^Also: *//p' | head -1)"
check "both ids installed: both backed up, only the new one left" "[[ $rc == 0 ]] && diff -r \"\$V1\" \"\$B\" >/dev/null && diff -r \"\$VOLD\" \"\$A\" >/dev/null && only_new \"\$H\""

# Failures and signals around the switch: always back to how it was.
for both in "" both; do
  same() { if [[ -n $both ]]; then diff -r "$VOLD" "$(O_of "$H")" >/dev/null && diff -r "$V1" "$(P_of "$H")" >/dev/null && [[ $(stages_left "$H") == 0 ]]; else only_old "$H"; fi; }
  for noex in "" 1; do
    for at in staged swapped; do
      H="$(mkoldhome $both)"
      msg='plugin folder was not changed'; [[ $at == swapped ]] && msg='previous plugin folder was put back'
      out="$(runenv "$H" DEV_INSTALL_TEST_TERM_AT="$at" DEV_INSTALL_NO_EXCHANGE="$noex" -- "$REPO" 2>&1)"; rc=$?
      check "old id${both:+ and new}: TERM at $at${noex:+ (two renames)}: as before, says '$msg'" "[[ $rc != 0 && \"\$out\" == *'$msg'* ]] && same"
    done
    H="$(mkoldhome $both)"
    out="$(shimrun "$H" other fail "$noex" "$REPO" 2>&1)"; rc=$?
    check "old id${both:+ and new}: taking it out reported failed${noex:+ (two renames)}: as before" "[[ $rc != 0 && -e \"\$H/.shim-mark\" && \"\$out\" == *'was put back'* ]] && same"
    H="$(mkoldhome $both)"
    out="$(SHIM_SIGS="HUP INT TERM" shimrun "$H" other signal "$noex" "$REPO" 2>&1)"; rc=$?
    check "old id${both:+ and new}: signals while taking it out${noex:+ (two renames)}: ignored, install completes" "[[ $rc == 0 && -e \"\$H/.shim-mark\" ]] && only_new \"\$H\""
  done
done
H="$(mkoldhome)"
out="$(shimrun "$H" other failall "" "$REPO" 2>&1)"; rc=$?
old_at="$(printf '%s\n' "$out" | grep -A1 'NOT IN PLACE' | tail -1 | sed 's/^dev-install: *//')"
check "old id: taken out, then no more renames: stage kept with it inside" "[[ $rc != 0 && \$(stages_left \"\$H\") == 1 && \"\$out\" == *\"It belongs at \$(O_of \"\$H\")\"* ]] && diff -r \"\$VOLD\" \"\$old_at\" >/dev/null"
mvcmd="$(printf '%s\n' "$out" | grep -A1 '2. Move the staging folder' | tail -1 | sed 's/^dev-install: *//')"
rcmd="$(printf '%s\n' "$out" | grep -A1 '3. Then put the backup' | tail -1 | sed 's/^dev-install: *//')"
out="$(runcmd "$H" "$mvcmd && $rcmd" 2>&1)"; rc=$?
check "old id: following the printed steps brings it back" "[[ $rc == 0 ]] && only_old \"\$H\""
H="$(mkoldhome)"
out="$(shimrun "$H" second failall "" "$REPO" 2>&1)"; rc=$?
check "old id: new one in, then no more renames: old one intact, says both are installed" "[[ $rc != 0 && \"\$out\" == *'could not be taken out again'* && \"\$out\" == *'is installed too'* ]] && diff -r \"\$VOLD\" \"\$(O_of \"\$H\")\" >/dev/null"

# Refusals.
H="$(mkoldhome)"; mv "$(O_of "$H")" "$H/linked"; ln -s "$H/linked" "$(O_of "$H")"; h0="$(treehash "$H")"
out="$(run "$H" "$REPO" 2>&1)"; rc=$?
check "old id is a symlink: refused, nothing changed" "[[ $rc != 0 && \"\$out\" == *symlink* && \$(treehash \"\$H\") == \"\$h0\" ]]"
H="$(mkoldhome both)"; printf '{"id":"someone.else"}\n' > "$(O_of "$H")/manifest.json"; h0="$(treehash "$H")"
out="$(run "$H" "$REPO" 2>&1)"; rc=$?
check "old id's folder holds another plugin: refused, nothing changed" "[[ $rc != 0 && \"\$out\" == *'no manifest.json with id'* && \$(treehash \"\$H\") == \"\$h0\" ]]"
H="$(mkoldhome)"; mkdir -p "$H/.config/omarchy/.$OLD_ID-dev-install.left/previous"; h0="$(treehash "$H")"
out="$(run "$H" "$REPO" 2>&1)"; rc=$?
check "staging folder left by the script before the id change: stops" "[[ $rc != 0 && \"\$out\" == *'left a staging folder'* && \$(treehash \"\$H\") == \"\$h0\" ]]"

# --- refusals ---------------------------------------------------------------
H="$(mkhome "")"; P="$(P_of "$H")"; S0="$(statehash "$H")"
out="$(run "$H" --target "$P" "$REPO" 2>&1)"; rc=$?
check "--target refused" "[[ $rc != 0 && \"\$out\" == *'--target was removed'* ]]"
printf '{"id":"someone.else"}\n' > "$P/manifest.json"
out="$(run "$H" "$REPO" 2>&1)"; rc=$?
check "target with another manifest id: refused" "[[ $rc != 0 && \"\$out\" == *'no manifest.json with id'* && \$(ls \"\$(BR_of \"\$H\")\" 2>/dev/null | grep -c mspori) == 0 ]]"
cp "$V1/manifest.json" "$P/manifest.json"
mv "$P" "$H/elsewhere"; ln -s "$H/elsewhere" "$P"
out="$(run "$H" "$REPO" 2>&1)"; rc=$?
check "symlinked plugin folder: refused" "[[ $rc != 0 && \"\$out\" == *symlink* && -f \"\$H/elsewhere/status.py\" ]]"
rm "$P"; mv "$H/elsewhere" "$P"
mkdir -p "$BASE/notgit"; cp -a "$REPO/." "$BASE/notgit/"; rm -rf "$BASE/notgit/.git"
out="$(run "$H" "$BASE/notgit" 2>&1)"; rc=$?
check "worktree that isn't a git checkout: refused" "[[ $rc != 0 && \"\$out\" == *'not a git worktree'* ]]"
out="$(run "$H" "$REPO/ui" 2>&1)"; rc=$?
check "subfolder of a worktree: refused" "[[ $rc != 0 ]]"
out="$(run "$H" "$H/.local/state" 2>&1)"; rc=$?
check "folder that isn't the plugin: refused" "[[ $rc != 0 ]]"
out="$(run "$H" "$REPO" 2>&1)"; B="$(backup_line "$out")"; cp -a "$P" "$BASE/v2-installed"
cp -a "$B" "$BASE/io.github.mspori.tresorit-copy-elsewhere"
out="$(run "$H" --restore "$BASE/io.github.mspori.tresorit-copy-elsewhere" 2>&1)"; rc=$?
check "restore from outside the backup folder: refused" "[[ $rc != 0 && \"\$out\" == *'directly inside'* ]]"
mkdir -p "$B/inner"; cp "$V1/manifest.json" "$B/inner/"
out="$(run "$H" --restore "$B/inner" 2>&1)"; rc=$?
check "restore from a folder nested in a backup: refused" "[[ $rc != 0 ]]"
rm -rf "$B/inner"
ln -s "$B" "$(BR_of "$H")/io.github.mspori.tresorit-link"
out="$(run "$H" --restore "$(BR_of "$H")/io.github.mspori.tresorit-link" 2>&1)"; rc=$?
check "restore from a symlink: refused" "[[ $rc != 0 ]]"
rm "$(BR_of "$H")/io.github.mspori.tresorit-link"
mkdir -p "$(BR_of "$H")/other-name"; cp "$V1/manifest.json" "$(BR_of "$H")/other-name/"
out="$(run "$H" --restore "$(BR_of "$H")/other-name" 2>&1)"; rc=$?
check "restore from a wrongly named folder: refused" "[[ $rc != 0 ]]"
cp -a "$B" "$(BR_of "$H")/io.github.mspori.tresorit-wrong-id"; printf '{"id":"someone.else"}\n' > "$(BR_of "$H")/io.github.mspori.tresorit-wrong-id/manifest.json"
out="$(run "$H" --restore "$(BR_of "$H")/io.github.mspori.tresorit-wrong-id" 2>&1)"; rc=$?
check "restore from a backup with another manifest id: refused" "[[ $rc != 0 && \"\$out\" == *'no manifest.json with id'* ]]"
out="$(run "$H" --restore "$(BR_of "$H")" 2>&1)"; rc=$?
check "restore from the backup root itself: refused" "[[ $rc != 0 ]]"
check "refused restores left v2 in place" "diff -r \"\$BASE/v2-installed\" \"\$P\" >/dev/null"
H2="$(mkhome "")"; mkdir -p "$H2/realbackups"; ln -s "$H2/realbackups" "$(BR_of "$H2")"
out="$(run "$H2" "$REPO" 2>&1)"; rc=$?
check "symlinked backup folder: refused" "[[ $rc != 0 && \"\$out\" == *symlink* ]] && diff -r \"\$V1\" \"\$(P_of \"\$H2\")\" >/dev/null"
H2="$(mkhome "")"; rm -rf "$H2/.local/share"; ln -s "$H2/.config/omarchy/plugins" "$H2/.local/share"
out="$(run "$H2" "$REPO" 2>&1)"; rc=$?
check "backup folder resolving into plugins: refused" "[[ $rc != 0 && \"\$out\" == *'inside the plugins folder'* && ! -e \"\$H2/.config/omarchy/plugins/io.github.mspori.tresorit-dev-backups\" ]]"
out="$(env -i PATH="$SYS_PATH" HOME="$H" XDG_DATA_HOME="$H/.config/omarchy/plugins" bash "$SCRIPT" "$REPO" 2>&1)"; rc=$?
check "XDG_DATA_HOME = plugins folder: refused" "[[ $rc != 0 ]]"
out="$(env -i PATH="$SYS_PATH" HOME="$H" XDG_DATA_HOME=rel bash "$SCRIPT" "$REPO" 2>&1)"; rc=$?
check "relative XDG_DATA_HOME: refused" "[[ $rc != 0 ]]"
out="$(env -i PATH="$SYS_PATH" HOME=/ XDG_DATA_HOME=/nonexistent-xdg bash "$SCRIPT" "$REPO" 2>&1)"; rc=$?
check "HOME=/ refused" "[[ $rc != 0 ]]"
check "refusals: state untouched" "[[ \$(statehash \"\$H\") == \"\$S0\" ]]"

echo; echo "dev-install: $pass passed, $fail failed"; [[ $fail == 0 ]]
