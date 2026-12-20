#!/usr/bin/env bash
# Install a v2 worktree as the live Tresorit plugin for testing, and put the
# previous version back afterwards.
#
#   tools/dev-install.sh [--dry-run] <worktree>
#   tools/dev-install.sh [--dry-run] --restore <backup>
#   tools/dev-install.sh --list
#
# The plugin folder is always ~/.config/omarchy/plugins/mspori.tresorit.
#
# AFTER AN INSTALL OR --restore, RUN `omarchy restart shell` TO LOAD IT.
# The shell notices the change and reloads the plugin, but it keeps running
# the code it already loaded from the same files (it can't clear its QML
# cache), and `omarchy-shell shell reloadPlugins` doesn't help either. Until
# the restart the bar runs the previous version, whose own files are gone, so
# its panel may show errors. This script never restarts or reloads anything.
#
# Install:
#   1. copies the whole plugin folder (.git included) to a new timestamped
#      backup, checks the copy, and prints the backup and the restore command
#      before anything in the plugin changes;
#   2. builds the new plugin in a staging folder next to the plugins folder
#      (~/.config/omarchy/.mspori.tresorit-dev-install.*, which the shell
#      doesn't watch): the worktree's git-tracked files minus tests/, tools/,
#      docs/ and .plans/, plus the installed plugin's .git, and checks it;
#   3. swaps the staged folder in with one rename (Ctrl-C, hang-up, quit and
#      broken-pipe signals are ignored while it runs), so the shell never sees a half-copied plugin, and checks the
#      result. On any failure the old folder is swapped back. If that isn't
#      possible, the staging folder is kept and the script says where the old
#      plugin is; a staging folder holding the old plugin is never deleted
#      unless the installed one is in place and checked.
#
# --restore <backup> backs up what is installed now, then swaps the given
# backup's files back in exactly (.git included). The backup itself stays.
# Only folders directly inside the backup folder are accepted.
#
# --dry-run checks everything and prints what would happen; it changes nothing.
#
# Only one run at a time (a lock in the backup folder). A staging folder left
# by an earlier run stops the script until you have checked it.
#
# Backups go to ${XDG_DATA_HOME:-~/.local/share}/mspori.tresorit-dev-backups/
# (mode 0700) and are never deleted by this script. A backup is written as
# <name>.partial and renamed when complete; --list and --restore ignore
# .partial folders. Nothing is created before every refusal check has passed. The plugin's state folder
# (~/.local/state/omarchy/mspori.tresorit) and shell.json are never touched.
#
# Test only: DEV_INSTALL_TEST_TERM_AT=staged|swapped sends this script a
# signal at that point (SIGTERM, or DEV_INSTALL_TEST_SIG), and
# DEV_INSTALL_NO_EXCHANGE=1 swaps with two renames instead of one atomic
# exchange.
set -euo pipefail
shopt -s inherit_errexit

plugin_id="mspori.tresorit"
prog="dev-install"

say() { printf '%s\n' "$*"; }
warn() { printf '%s: %s\n' "$prog" "$*" >&2; }
die() {
  warn "$*"
  exit 1
}
usage() { sed -n '2,/^set -euo/{/^set -euo/d;s/^# \{0,1\}//;p}' "${BASH_SOURCE[0]}"; }
q() { printf '%q' "$1"; }
ino() { stat -c %i -- "$1" 2>/dev/null || true; }

# --- arguments ----------------------------------------------------------------

mode=""
source_arg=""
dry_run=0
while (($# > 0)); do
  case "$1" in
    -h | --help)
      usage
      exit 0
      ;;
    --dry-run)
      dry_run=1
      shift
      ;;
    --restore)
      (($# >= 2)) || die "--restore needs a backup folder"
      [[ -z $mode ]] || die "give either a worktree or --restore, not both"
      mode=restore
      source_arg="$2"
      shift 2
      ;;
    --list)
      [[ -z $mode ]] || die "--list takes no other arguments"
      mode=list
      shift
      ;;
    --target)
      die "--target was removed: the plugin folder is always ~/.config/omarchy/plugins/$plugin_id"
      ;;
    -*)
      die "unknown option: $1 (see --help)"
      ;;
    *)
      [[ -z $mode ]] || die "unexpected argument: $1"
      mode=install
      source_arg="$1"
      shift
      ;;
  esac
done
[[ -n $mode ]] || {
  usage >&2
  exit 2
}
[[ $mode != list || $dry_run == 0 ]] || die "--dry-run doesn't apply to --list"

# --- fixed paths ----------------------------------------------------------------

[[ -n ${HOME:-} && $HOME == /* && $HOME != / ]] || die "HOME must be an absolute folder other than /"
[[ -z ${XDG_DATA_HOME:-} || $XDG_DATA_HOME == /* ]] || die "XDG_DATA_HOME must be an absolute path"

omarchy_dir="$HOME/.config/omarchy"
plugins_dir="$omarchy_dir/plugins"
target="$plugins_dir/$plugin_id"
backup_root="${XDG_DATA_HOME:-$HOME/.local/share}/$plugin_id-dev-backups"
backup_glob="$plugin_id-*"
stage_glob=".$plugin_id-dev-install.*"

# The backup folder must be a real folder (or not exist yet) and must not be
# inside the plugins folder, even through a symlinked parent.
[[ ! -L $backup_root ]] || die "refusing: the backup folder $backup_root is a symlink"
[[ ! -e $backup_root || -d $backup_root ]] || die "refusing: $backup_root exists and is not a folder"
backup_root_real="$(realpath -m -- "$backup_root")" || die "can't resolve $backup_root"

if [[ $mode == list ]]; then
  [[ -d $backup_root ]] || exit 0
  find "$backup_root" -mindepth 1 -maxdepth 1 -type d -name "$backup_glob" ! -name '*.partial' -printf '%p\n' | sort
  exit 0
fi

[[ -d $omarchy_dir && ! -L $omarchy_dir ]] || die "Omarchy config folder not found: $omarchy_dir"
[[ -d $plugins_dir && ! -L $plugins_dir ]] || die "plugins folder not found (or a symlink): $plugins_dir"
omarchy_real="$(realpath -e -- "$omarchy_dir")" || die "can't resolve $omarchy_dir"
plugins_real="$(realpath -e -- "$plugins_dir")" || die "can't resolve $plugins_dir"
[[ $plugins_real == "$omarchy_real/plugins" ]] || die "refusing: $plugins_dir resolves somewhere unexpected"

case "$backup_root_real/" in
  "$plugins_real"/*) die "refusing: the backup folder $backup_root is inside the plugins folder" ;;
esac

manifest_id() {
  # Prints the manifest's id, or nothing.
  python3 -I - "$1/manifest.json" <<'PY' 2>/dev/null || true
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        value = json.load(f).get("id", "")
    print(value if isinstance(value, str) else "")
except Exception:
    pass
PY
}

# --- one run at a time, and no leftovers ------------------------------------------

check_leftovers() {
  local l
  shopt -s nullglob
  leftovers=("$omarchy_real"/$stage_glob)
  shopt -u nullglob
  ((${#leftovers[@]})) || return 0
  warn "an earlier run left a staging folder behind:"
  for l in "${leftovers[@]}"; do warn "    $l"; done
  warn "It may hold the previous plugin (look for manifest.json in its next/ or previous/ folder)."
  warn "Check that $target is complete and works; if it isn't, move that folder back into its place."
  warn "Then move the staging folder out of $omarchy_dir yourself; this script never deletes it."
  die "stopping; nothing was changed"
}

# take_lock: create the backup folder and hold its lock for the rest of the
# run. Called only once every refusal has been checked.
take_lock() {
  mkdir -p -- "$backup_root" 2>/dev/null || die "can't create the backup folder $backup_root; nothing was changed"
  [[ -d $backup_root && ! -L $backup_root ]] || die "refusing: $backup_root is not a real folder"
  [[ $(realpath -e -- "$backup_root") == "$backup_root_real" ]] || die "refusing: $backup_root moved while running"
  chmod 700 -- "$backup_root" || die "can't set permissions on $backup_root; nothing was changed"
  (umask 077 && : >>"$backup_root/.lock") || die "can't create the lock file in $backup_root; nothing was changed"
  exec 9>>"$backup_root/.lock"
  flock -n 9 || die "another dev-install run is in progress; nothing was changed"
  # Checked again under the lock: a run that started meanwhile may have left one.
  check_leftovers
}

check_leftovers

# The staging folder lives in ~/.config/omarchy and is renamed into plugins/,
# so both must be on one file system.
[[ $(stat -c %d -- "$omarchy_real") == "$(stat -c %d -- "$plugins_real")" ]] ||
  die "refusing: $omarchy_dir and $plugins_dir are on different file systems"

target_present=0
if [[ -L $target ]]; then
  die "refusing: $target is a symlink (a dev link?); remove the link first"
elif [[ -e $target ]]; then
  [[ -d $target ]] || die "refusing: $target is not a folder"
  [[ $(manifest_id "$target") == "$plugin_id" ]] ||
    die "refusing: $target has no manifest.json with id $plugin_id"
  target_present=1
fi
target_mode="755"
((target_present == 0)) || target_mode="$(stat -c %a -- "$target")" || die "can't read $target"

# --- state for cleanup ------------------------------------------------------------
#
# Cleanup decides from what is on disk. The previous plugin folder and the
# staged one are told apart by inode (rename keeps it; both are on one file
# system), wherever a rename left them.

stage=""          # staging folder in ~/.config/omarchy
next=""           # $stage/next: the folder to swap in
old_ino=""        # inode of the plugin folder found at start ("" if none)
new_ino=""        # inode of the staged folder
committed=0       # 1 once the swapped-in folder is in place and checked
backup_dir=""     # backup of the folder that was installed when we started
undo_hint=""      # restore command for that backup
int_trap='warn "interrupted"; exit 130'
list_tmp=""       # file list of an install (outside the plugin folders)

((target_present == 0)) || old_ino="$(ino "$target")"

restorer=""
set_restorer() {
  # Keep a copy of this script next to the backups, so the restore command
  # still works after the worktree is gone.
  local self dest="$backup_root/dev-install.sh"
  self="$(realpath -e -- "${BASH_SOURCE[0]}")" || die "can't resolve this script"
  if [[ -e $dest && $(realpath -e -- "$dest") == "$self" ]]; then
    restorer="$dest"
    return
  fi
  if cp -- "$self" "$dest.tmp.$$" && chmod 700 -- "$dest.tmp.$$" && mv -f -- "$dest.tmp.$$" "$dest"; then
    restorer="$dest"
  else
    rm -f -- "$dest.tmp.$$" 2>/dev/null || true
    restorer="$self"
  fi
}

# in_stage INO: the path in the staging folder with this inode, or nothing.
in_stage() {
  [[ -n $1 && -n $stage && -d $stage ]] || return 0
  find "$stage" -mindepth 1 -maxdepth 1 -inum "$1" -print -quit 2>/dev/null || true
}

# free_name BASE: BASE, or BASE-2, BASE-3, … whichever doesn't exist.
free_name() {
  local name="$1" n=1
  while [[ -e $name || -L $name ]]; do
    n=$((n + 1))
    name="$1-$n"
  done
  printf '%s\n' "$name"
}

# put_back PATH: move the previous plugin folder at PATH back into place.
put_back() {
  local old_at="$1" aside
  if [[ -e $target || -L $target ]]; then
    if [[ ${DEV_INSTALL_NO_EXCHANGE:-} != 1 ]] && mv --exchange -T -- "$old_at" "$target" 2>/dev/null; then
      :
    elif [[ $(ino "$target") != "$old_ino" ]]; then
      aside="$(free_name "$stage/failed")"
      mv -T -- "$target" "$aside" || true
      [[ -e $target ]] || mv -T -- "$old_at" "$target" || true
    fi
  else
    mv -T -- "$old_at" "$target" || true
  fi
  [[ $(ino "$target") == "$old_ino" ]]
}

remove_stage() {
  # Only ever our own staging folder, never anything else.
  [[ -n $stage && -d $stage ]] || return 0
  case "$stage" in
    "$omarchy_real"/."$plugin_id"-dev-install.*) ;;
    *) return 0 ;;
  esac
  chmod -R u+rwx -- "$stage" 2>/dev/null || true
  rm -rf -- "$stage"
}

on_exit() {
  local rc=$? tgt old_at put=0
  # Finish cleaning up without being interrupted.
  trap '' HUP INT TERM QUIT PIPE
  trap - EXIT
  [[ -z $list_tmp ]] || rm -f -- "$list_tmp"
  if [[ -z $stage || ! -d $stage ]]; then
    exit "$rc"
  fi

  tgt="$(ino "$target")"
  if ((rc != 0 || committed == 0)); then
    ((rc != 0)) || rc=1
    if [[ -n $old_ino ]]; then
      if [[ $tgt != "$old_ino" ]]; then
        old_at="$(in_stage "$old_ino")"
        if [[ -n $old_at ]] && put_back "$old_at"; then
          put=1
        fi
      fi
    elif [[ -n $tgt && $tgt == "$new_ino" ]]; then
      # Nothing was installed before this run: take the new folder out again.
      mv -T -- "$target" "$(free_name "$stage/failed")" || true
    fi
  fi

  # Decide from disk whether the staging folder may go.
  tgt="$(ino "$target")"
  old_at="$(in_stage "$old_ino")"
  if [[ -n $old_at ]]; then
    # The previous plugin folder is still in the staging folder. It may go only
    # if the new one is in place and checked.
    if ((rc == 0 && committed == 1)) && [[ -d $target && $tgt == "$new_ino" && $(manifest_id "$target") == "$plugin_id" ]]; then
      remove_stage || warn "could not remove the staging folder $stage"
    else
      warn "THE PREVIOUS PLUGIN FOLDER IS NOT IN PLACE. It is kept in:"
      warn "    $old_at"
      if [[ -e $target ]]; then
        warn "$target now holds something else; it was not checked."
      else
        warn "$target is missing."
      fi
      warn "The staging folder was kept: $stage"
      warn "Every run of this script stops while it exists. To recover:"
      warn "  1. Look at the folder above: it is the previous plugin (manifest.json, Panel.qml)."
      warn "  2. Move the staging folder out of $omarchy_dir, for example:"
      warn "       mv -T -- $(q "$stage") $(q "$backup_root/kept-staging-$(date -u +%Y%m%dT%H%M%SZ)")"
      if [[ -n $undo_hint ]]; then
        warn "  3. Then put the backup made before this run back:"
        warn "       $undo_hint"
      else
        warn "  3. Then move its previous plugin folder to $target yourself."
      fi
      exit "$rc"
    fi
  else
    remove_stage || warn "could not remove the staging folder $stage"
  fi

  if ((rc != 0)); then
    if [[ -n $old_ino && $tgt == "$old_ino" ]]; then
      if ((put)); then
        warn "the previous plugin folder was put back"
      else
        warn "the plugin folder was not changed"
      fi
    elif [[ -z $old_ino && ! -e $target ]]; then
      warn "nothing was installed"
    fi
    [[ -z $backup_dir ]] || warn "backup made before the attempt: $backup_dir"
  fi
  exit "$rc"
}
trap on_exit EXIT
trap "$int_trap" HUP INT TERM

test_term_at() {
  [[ ${DEV_INSTALL_TEST_TERM_AT:-} == "$1" ]] || return 0
  kill -s "${DEV_INSTALL_TEST_SIG:-TERM}" $$
  sleep 5 # the trap runs before this ends
}

# --- shared steps -----------------------------------------------------------------

# make_backup LABEL: copy the installed plugin folder into a new backup folder,
# check the copy, then print the backup and its restore command (still before
# anything in the plugin changes).
make_backup() {
  local label="$1" stamp base n=1
  set_restorer

  stamp="$(date -u +%Y%m%dT%H%M%SZ)" || die "date failed"
  base="$backup_root/$plugin_id-$stamp-$label"
  local name="$base" partial
  # The copy goes to NAME.partial and is renamed when complete, so an
  # interrupted backup never looks like a good one. mkdir without -p fails if
  # it exists, so two runs never share a folder.
  while [[ -e $name || -L $name ]] || ! mkdir -m 700 -- "$name.partial" 2>/dev/null; do
    n=$((n + 1))
    ((n < 1000)) || die "can't create a backup folder in $backup_root; nothing was changed"
    name="$base-$n"
  done
  partial="$name.partial"
  [[ -d $partial && ! -L $partial ]] || die "backup folder missing; nothing was changed"

  cp -a -- "$target/." "$partial/" || die "backup copy failed; nothing was changed (incomplete copy kept: $partial)"
  chmod 700 -- "$partial" || die "can't set permissions on $partial; nothing was changed"
  diff -r --no-dereference -- "$target" "$partial" >/dev/null ||
    die "backup check failed; nothing was changed (incomplete copy kept: $partial)"
  mv -T -- "$partial" "$name" || die "can't rename $partial; nothing was changed"
  backup_dir="$name"
  [[ -d $backup_dir && ! -L $backup_dir ]] || die "backup folder missing; nothing was changed"

  undo_hint="$(q "$restorer") --restore $(q "$backup_dir")"
  say "Backup:   $backup_dir"
  say "Go back:  $undo_hint"
}

make_stage() {
  stage="$(mktemp -d -- "$omarchy_real/.$plugin_id-dev-install.XXXXXX")" || die "can't create a staging folder in $omarchy_dir"
  [[ -n $stage && -d $stage ]] || die "staging folder missing"
  [[ $(stat -c %d -- "$stage") == "$(stat -c %d -- "$plugins_real")" ]] ||
    die "the staging folder is on another file system than $plugins_dir"
  next="$stage/next"
  mkdir -m 700 -- "$next" || die "can't create $next"
  new_ino="$(ino "$next")"
  [[ -n $new_ino ]] || die "can't read $next"
}

# swap_in: put $next in place of the plugin folder. HUP, INT, TERM, QUIT and
# PIPE are ignored while
# it runs, so a rename is never cut off before its result is checked. Failures
# are sorted out by on_exit from what is on disk.
swap_in() {
  trap '' HUP INT TERM QUIT PIPE
  if ((target_present == 0)); then
    mv -T -- "$next" "$target" || die "could not move the new plugin folder into place"
  elif [[ ${DEV_INSTALL_NO_EXCHANGE:-} != 1 ]] && mv --exchange -T -- "$next" "$target" 2>/dev/null; then
    : # one atomic step: $next now holds the previous folder
  else
    # No atomic exchange, or it reported a failure: check what is on disk
    # before trying two renames.
    [[ $(ino "$target") == "$old_ino" && $(ino "$next") == "$new_ino" ]] ||
      die "the swap reported a failure after changing something"
    mv -T -- "$target" "$stage/previous" || die "could not move the plugin folder aside"
    mv -T -- "$next" "$target" || die "could not move the new plugin folder into place"
  fi
  [[ $(ino "$target") == "$new_ino" ]] || die "the new plugin folder is not in place after the swap"
  trap "$int_trap" HUP INT TERM
  trap - QUIT PIPE
}

# --- install ----------------------------------------------------------------------

# list_files: the worktree's tracked plugin files, NUL-separated, into $1.
list_files() {
  local out="$1" line mode path count=0 missing=()
  : >"$out"
  while IFS= read -r -d '' line; do
    mode="${line%% *}"
    path="${line#*$'\t'}"
    case "$path" in
      tests/* | tools/* | docs/* | .plans/* | .plans) continue ;;
    esac
    if [[ $mode == 160000 ]]; then
      warn "skipping submodule $path"
      continue
    fi
    if [[ ! -e $src/$path && ! -L $src/$path ]]; then
      missing+=("$path")
      continue
    fi
    printf '%s\0' "$path" >>"$out"
    count=$((count + 1))
  done < <(git -C "$src" ls-files -z -s)
  if ((${#missing[@]})); then
    warn "tracked files are missing in the worktree:"
    printf '    %s\n' "${missing[@]}" >&2
    die "refusing to install an incomplete plugin; restore or commit the deletion first"
  fi
  ((count > 0)) || die "no plugin files found in $src"
  file_count=$count
}

# verify_install DIR: DIR holds exactly the listed files, same as the worktree,
# and the same .git as the backup.
verify_install() {
  local dir="$1" path
  diff <(tr '\0' '\n' <"$list" | LC_ALL=C sort) \
    <(cd -- "$dir" && find . -path ./.git -prune -o ! -type d -printf '%P\n' | LC_ALL=C sort) >/dev/null ||
    return 1
  while IFS= read -r -d '' path; do
    if [[ -L $src/$path ]]; then
      [[ -L $dir/$path && $(readlink -- "$src/$path") == "$(readlink -- "$dir/$path")" ]] || return 1
    else
      cmp -s -- "$src/$path" "$dir/$path" || return 1
    fi
  done <"$list"
  if [[ -e $backup_dir/.git ]]; then
    diff -r --no-dereference -- "$backup_dir/.git" "$dir/.git" >/dev/null || return 1
  fi
}

if [[ $mode == install ]]; then
  ((target_present == 1)) || die "plugin folder not found: $target
Install v1 first (omarchy plugin add …); this script only replaces an installed plugin."
  [[ -d $source_arg ]] || die "worktree not found: $source_arg"
  src="$(realpath -e -- "$source_arg")" || die "can't resolve $source_arg"
  top="$(git -C "$src" rev-parse --show-toplevel 2>/dev/null)" || die "$source_arg is not a git worktree"
  [[ $(realpath -e -- "$top") == "$src" ]] || die "$source_arg is not the top of a git worktree (that is $top)"
  [[ $(manifest_id "$src") == "$plugin_id" ]] || die "$source_arg has no manifest.json with id $plugin_id"
  [[ -f $src/Panel.qml && -f $src/helper.py && -d $src/tresorit_helper ]] ||
    die "$source_arg is missing Panel.qml, helper.py or tresorit_helper/; is it a v2 worktree?"
  case "$src/" in "$plugins_real"/*) die "refusing: the worktree is inside the plugins folder" ;; esac

  commit="$(git -C "$src" rev-parse --short=12 HEAD)" || die "can't read the worktree's commit"
  branch="$(git -C "$src" symbolic-ref --short -q HEAD || echo "detached HEAD")"
  dirty="$(git -C "$src" status --porcelain --untracked-files=no -- . ':(exclude)tests' ':(exclude)tools' ':(exclude)docs' ':(exclude).plans')" ||
    die "git status failed in $src"
  version="$commit"
  [[ -z $dirty ]] || version="$commit + uncommitted changes"

  say "Worktree: $src"
  say "Commit:   $version ($branch)"
  if [[ -n $dirty ]]; then
    warn "WARNING: the worktree has uncommitted changes in plugin files:"
    printf '%s\n' "$dirty" | sed 's/^/    /' >&2
    warn "they are installed as they are on disk"
  fi
  say "Target:   $target"

  # Every refusal comes before anything is created.
  list_tmp="$(mktemp)" || die "mktemp failed"
  [[ -n $list_tmp && -f $list_tmp ]] || die "mktemp failed"
  list="$list_tmp"
  list_files "$list"

  if ((dry_run)); then
    say
    say "Dry run: nothing was changed. This would:"
    say "  1. back up $target"
    say "     to $backup_root/$plugin_id-<UTC time>-before-dev-install"
    say "  2. install these $file_count files (plus the installed .git):"
    tr '\0' '\n' <"$list" | sed 's/^/       /'
    say "  3. swap them in; then run \`omarchy restart shell\` to load it"
    exit 0
  fi

  take_lock
  make_backup before-dev-install

  make_stage
  if [[ -e $target/.git ]]; then
    cp -a -- "$target/.git" "$next/.git" || die "copying .git into the staging folder failed"
  fi
  # tar keeps modes and symlinks and handles any file name.
  (tar -C "$src" --null --no-recursion -T "$list" -cf - | tar -C "$next" -xpf -) ||
    die "copying the worktree's files failed"
  chmod "$target_mode" -- "$next" || die "can't set permissions on the staging folder"
  verify_install "$next" || die "the staged plugin doesn't match the worktree"
  test_term_at staged

  swap_in
  test_term_at swapped
  verify_install "$target" || die "the installed plugin doesn't match the worktree"
  committed=1

  say
  say "Installed $file_count files from $version ($branch)."
  say "Next:     Run \`omarchy restart shell\` to load it. Until then the bar runs the old version."
  say "Backup:   $backup_dir"
  say "Go back:  $undo_hint"
  exit 0
fi

# --- restore ----------------------------------------------------------------------

[[ -d $source_arg && ! -L $source_arg ]] || die "backup not found: $source_arg"
backup_src="$(realpath -e -- "$source_arg")" || die "can't resolve $source_arg"
[[ $(dirname -- "$backup_src") == "$backup_root_real" ]] ||
  die "refusing: $source_arg is not a backup folder directly inside $backup_root"
case "$(basename -- "$backup_src")" in
  *.partial) die "refusing: $source_arg is an incomplete backup (.partial)" ;;
  $backup_glob) ;;
  *) die "refusing: $source_arg is not named like a $plugin_id backup" ;;
esac
[[ $(manifest_id "$backup_src") == "$plugin_id" ]] ||
  die "refusing: $source_arg has no manifest.json with id $plugin_id"

say "Restore:  $backup_src"
say "Target:   $target"

if ((dry_run)); then
  say
  say "Dry run: nothing was changed. This would:"
  if ((target_present)); then
    say "  1. back up $target"
    say "     to $backup_root/$plugin_id-<UTC time>-before-restore"
  else
    say "  1. (no plugin folder installed now, so no backup)"
  fi
  say "  2. put the files of $backup_src back; then run \`omarchy restart shell\` to load it"
  exit 0
fi

take_lock
((target_present == 0)) || make_backup before-restore

make_stage
cp -a -- "$backup_src/." "$next/" || die "copying the backup into the staging folder failed"
chmod "$target_mode" -- "$next" || die "can't set permissions on the staging folder"
diff -r --no-dereference -- "$backup_src" "$next" >/dev/null || die "the staged copy doesn't match $backup_src"
test_term_at staged

swap_in
test_term_at swapped
diff -r --no-dereference -- "$backup_src" "$target" >/dev/null || die "the restored files don't match $backup_src"
committed=1

say
say "Restored $backup_src."
say "Next:     Run \`omarchy restart shell\` to load it. Until then the bar runs the old version."
[[ -z $backup_dir ]] || say "The version that was installed is kept in: $backup_dir"
