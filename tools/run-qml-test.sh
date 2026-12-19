#!/usr/bin/env bash
# Run headless QML tests.
#
#   tools/run-qml-test.sh [-v] tests/qml/tst_x.qml [...]
#
# Each test file is a TestCase (tests/qml/TestCase.qml). For every file this
# builds a temporary Quickshell config that links the Omarchy shell's modules
# (so `import qs.Commons` / `import qs.Ui` work), writes a shell.qml that loads
# the test by absolute file URL into an offscreen window and calls its run(),
# and runs Quickshell offscreen under a timeout. Because the test is loaded
# from its own file URL, relative imports such as `import "../.."` or
# `import "../../ui"` resolve against the repository.
#
# The log is parsed for the protocol lines printed by TestCase.qml:
#   QMLTEST START <name>
#   QMLTEST PASS <name>
#   QMLTEST FAIL <name>: <message>
#   QMLTEST DONE
# A file passes only if Quickshell exits 0, at least one test ran, no test
# failed, QMLTEST DONE was printed exactly once and is the last protocol line,
# there was no load error, and the log has no uncaught JS error (a line such
# as "TypeError: ..." or "Error: ...") from a repository file, Assert.js or
# TestCase.qml. Exit status: 0 if every file passed, 1 if any failed, 2 on
# usage errors or a missing quickshell / Omarchy shell.
#
# Each file runs in a clean environment: a temp HOME with its own
# XDG_CONFIG_HOME, XDG_CACHE_HOME, XDG_DATA_HOME, XDG_STATE_HOME and
# XDG_RUNTIME_DIR, no Wayland/Hyprland/X11 or D-Bus session, LANG=C.UTF-8,
# TZ=UTC and the shell language pinned to English. With no theme under the
# temp HOME, qs.Commons' Color uses its built-in default palette, the same on
# every machine. Tests can read Quickshell.env("QMLTEST_REPO") (the repository
# root), Quickshell.env("QMLTEST_TMP") (a scratch dir),
# Quickshell.env("QMLTEST_HOME") (the temp HOME) and
# Quickshell.env("QMLTEST_LOG") (the file Quickshell's output goes to, so a
# test can check the warnings it caused). Everything is removed afterwards,
# and every process the run started is killed (also when the runner itself
# gets INT or TERM). PATH is the caller's minus every directory that holds a
# tresorit-cli or has a component named "tresorit", so a test can never reach
# the real, signed-in CLI.
#
#   -v                       print the full Quickshell log of every file
#   QMLTEST_FILE_TIMEOUT=N   seconds before a file is killed (default 30)
set -uo pipefail

usage="Usage: tools/run-qml-test.sh [-v] <tests/qml/tst_x.qml> [...]"
verbose=0
files=()
for arg in "$@"; do
  case "$arg" in
    -v|--verbose) verbose=1 ;;
    -h|--help) sed -n '2,/^set -uo/{/^set -uo/d;s/^# \{0,1\}//;p}' "$0"; exit 0 ;;
    -*) echo "unknown option: $arg" >&2; echo "$usage" >&2; exit 2 ;;
    *) files+=("$arg") ;;
  esac
done
((${#files[@]})) || { echo "$usage" >&2; exit 2; }

file_timeout="${QMLTEST_FILE_TIMEOUT:-30}"
if ! [[ "$file_timeout" =~ ^[1-9][0-9]*$ ]]; then
  echo "QMLTEST_FILE_TIMEOUT must be a positive number of seconds, got '$file_timeout'" >&2
  exit 2
fi

# Physical path (no symlinks), so it matches realpath'd test files and the
# paths Quickshell logs.
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"

# The caller's PATH without any directory that could give tests the real,
# signed-in Tresorit CLI: entries holding a tresorit-cli executable or with a
# path component named "tresorit". Tests must use tests/fake_cli instead.
safe_path=""
IFS=: read -r -a path_entries <<<"$PATH"
for entry in "${path_entries[@]}"; do
  [[ -n "$entry" && "$entry" == /* ]] || continue
  [[ -e "$entry/tresorit-cli" ]] && continue
  [[ "/${entry,,}/" == *"/tresorit/"* ]] && continue
  case ":$safe_path:" in *":$entry:"*) continue ;; esac
  safe_path="${safe_path:+$safe_path:}$entry"
done

if ! command -v quickshell >/dev/null 2>&1; then
  echo "quickshell not found" >&2
  exit 2
fi
command -v setsid >/dev/null 2>&1 || { echo "setsid not found" >&2; exit 2; }

omarchy_path=""
for candidate in "${OMARCHY_PATH:-}" "$HOME/.local/share/omarchy" /usr/share/omarchy; do
  if [[ -n "$candidate" && -d "$candidate/shell" ]]; then
    omarchy_path="$candidate"
    break
  fi
done
if [[ -z "$omarchy_path" ]]; then
  echo "Omarchy shell not found (set OMARCHY_PATH)" >&2
  exit 2
fi
shell_dir="$omarchy_path/shell"

if [[ -t 1 ]]; then
  red=$'\e[31m' green=$'\e[32m' dim=$'\e[2m' reset=$'\e[0m'
else
  red="" green="" dim="" reset=""
fi

scratch="$(mktemp -d "${TMPDIR:-/tmp}/qmltest-XXXXXX")"
current_pid=""
current_marker=""
trap 'rm -rf "$scratch"' EXIT

file_url() {
  # Percent-encode each path segment.
  python3 -I -c 'import sys, pathlib; print(pathlib.Path(sys.argv[1]).as_uri())' "$1"
}

# Kills every process that still carries this run's marker in its
# environment, wherever it ended up (its own session, reparented to init).
kill_marked() {
  local marker="$1" signal="$2" pid environ found=1
  for environ in /proc/[0-9]*/environ; do
    pid="${environ#/proc/}"
    pid="${pid%/environ}"
    [[ "$pid" == "$$" || "$pid" == "$BASHPID" ]] && continue
    [[ -O "/proc/$pid" && -r "$environ" ]] || continue
    if grep -qzxF -- "$marker" "$environ" 2>/dev/null; then
      kill "-$signal" "$pid" 2>/dev/null && found=0
    fi
  done
  return $found
}

# Stops the running quickshell and everything it started.
stop_current() {
  [[ -n "$current_pid" ]] && kill -TERM -- "-$current_pid" 2>/dev/null
  if [[ -n "$current_marker" ]] && kill_marked "$current_marker" TERM; then
    sleep 0.2
    kill_marked "$current_marker" KILL
  fi
  [[ -n "$current_pid" ]] && kill -KILL -- "-$current_pid" 2>/dev/null
  current_pid=""
  current_marker=""
}

on_signal() {
  echo "interrupted: stopping the running test" >&2
  stop_current
  exit "$1"
}
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

total_pass=0
total_fail=0
failed_files=()
n=0

for file in "${files[@]}"; do
  n=$((n + 1))
  if [[ ! -f "$file" ]]; then
    echo "${red}FAIL${reset} $file: no such file"
    failed_files+=("$file")
    continue
  fi
  abs="$(realpath "$file")"
  rel="${abs#"$repo_root"/}"
  work="$scratch/$n"
  home="$work/home"
  mkdir -p "$work/config" "$work/tmp" "$home/.config/omarchy" "$home/.cache" \
    "$home/.local/share" "$home/.local/state" "$work/run"
  chmod 700 "$work/run"
  echo "en" > "$home/.config/omarchy/language"
  for item in "$shell_dir"/*; do
    [[ "$(basename "$item")" == "shell.qml" ]] || ln -s "$item" "$work/config/$(basename "$item")"
  done
  url="$(file_url "$abs")"
  url_json="$(python3 -I -c 'import json, sys; print(json.dumps(sys.argv[1]))' "$url")"

  cat > "$work/config/shell.qml" <<EOF
import QtQuick
import Quickshell

ShellRoot {
  id: root
  property var test: null

  // An offscreen window hosts the test, so components under test live in a
  // real scene (sizes, text layout, grabToImage) like they do in the shell.
  FloatingWindow {
    id: win
    visible: true
    implicitWidth: 800
    implicitHeight: 600
    color: "transparent"
    Item { id: host; anchors.fill: parent }
  }

  function start() {
    var component = Qt.createComponent($url_json, Component.PreferSynchronous)
    if (component.status !== Component.Ready) {
      console.log("QMLTEST LOADERROR " + component.errorString().replace(/\n+\$/, "").replace(/\n/g, "\nQMLTEST LOADERROR "))
      Qt.quit()
      return
    }
    root.test = component.createObject(host, { width: 800, height: 600 })
    if (!root.test) {
      console.log("QMLTEST LOADERROR could not create the test: " + component.errorString())
      Qt.quit()
      return
    }
    if (typeof root.test.run !== "function") {
      console.log("QMLTEST LOADERROR the test's root object has no run(); base it on TestCase")
      Qt.quit()
      return
    }
    root.test.run()
  }

  Timer {
    interval: 0
    running: true
    onTriggered: {
      try {
        root.start()
      } catch (e) {
        console.log("QMLTEST LOADERROR " + e)
        Qt.quit()
      }
    }
  }
}
EOF

  log="$work/log"
  marker="QMLTEST_TMP=$work/tmp"
  # A clean environment: nothing from the caller's session leaks in. The
  # logging rules make sure console.log (category qml/js) is never filtered.
  (
    cd "$work" || exit 1
    exec setsid env -i \
      PATH="$safe_path" TMPDIR="${TMPDIR:-/tmp}" \
      HOME="$home" XDG_CONFIG_HOME="$home/.config" XDG_CACHE_HOME="$home/.cache" \
      XDG_DATA_HOME="$home/.local/share" XDG_STATE_HOME="$home/.local/state" \
      XDG_RUNTIME_DIR="$work/run" DBUS_SESSION_BUS_ADDRESS="disabled:" \
      LANG=C.UTF-8 LC_ALL=C.UTF-8 LANGUAGE=en TZ=UTC \
      OMARCHY_PATH="$omarchy_path" OMARCHY_LANGUAGE_FILE="$home/.config/omarchy/language" \
      QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software \
      QT_LOGGING_RULES="qml.debug=true;js.debug=true;default.debug=true" \
      QMLTEST_REPO="$repo_root" QMLTEST_TMP="$work/tmp" QMLTEST_HOME="$home" QMLTEST_LOG="$log" \
      timeout -k 5 "$file_timeout" quickshell -p "$work/config" --no-color </dev/null >"$log" 2>&1
  ) &
  current_pid=$!
  current_marker="$marker"
  wait "$current_pid" 2>/dev/null
  status=$?
  # Whatever the run left behind: its process group, then anything carrying
  # the marker (a Process child that started its own session).
  stop_current

  echo "$rel"
  if ((verbose)); then
    sed "s/^/  ${dim}|${reset} /" "$log"
  fi

  protocol="$(grep -o 'QMLTEST .*' "$log" || true)"
  pass=0
  fail=0
  current=""
  started=0
  while IFS= read -r line; do
    case "$line" in
      "QMLTEST START "*) current="${line#QMLTEST START }"; started=1 ;;
      "QMLTEST PASS "*)
        pass=$((pass + 1))
        [[ "${line#QMLTEST PASS }" == "$current" ]] && current=""
        echo "  ${green}PASS${reset} ${line#QMLTEST PASS }" ;;
      "QMLTEST FAIL "*)
        fail=$((fail + 1))
        name="${line#QMLTEST FAIL }"
        [[ "${name%%: *}" == "$current" ]] && current=""
        echo "  ${red}FAIL${reset} $name" ;;
    esac
  done <<<"$protocol"

  problems=()
  if grep -q '^QMLTEST LOADERROR' <<<"$protocol"; then
    problems+=("QML load error:")
    while IFS= read -r line; do
      [[ -n "$line" ]] && problems+=("  $line")
    done < <(grep '^QMLTEST LOADERROR' <<<"$protocol" | sed 's/^QMLTEST LOADERROR *//')
  else
    if [[ -n "$current" ]]; then
      where="while running '$current'"
    elif ((started)); then
      where="after the last test"
    else
      where="before any test started"
    fi
    if ((status == 124)); then
      problems+=("timed out after ${file_timeout} s $where (QMLTEST_FILE_TIMEOUT)")
    elif ((status > 128)); then
      problems+=("killed by signal $((status - 128)) $where")
    elif ((status != 0)); then
      problems+=("quickshell exited with status $status $where")
    fi
    done_count=$(grep -cx 'QMLTEST DONE' <<<"$protocol" || true)
    if ((done_count == 0)); then
      problems+=("did not finish: no QMLTEST DONE")
    elif ((done_count > 1)); then
      problems+=("QMLTEST DONE printed $done_count times")
    elif [[ "$(tail -n 1 <<<"$protocol")" != "QMLTEST DONE" ]]; then
      problems+=("protocol output after QMLTEST DONE:")
      while IFS= read -r line; do
        problems+=("  $line")
      done < <(sed '1,/^QMLTEST DONE$/d' <<<"$protocol")
    fi
    if ((pass + fail == 0 && status == 0)); then
      problems+=("no tests ran (define test_* functions on a TestCase)")
    fi
  fi

  # Log lines about repository files: the raw path and the percent-encoded
  # one from file URLs, plus the harness files wherever they live.
  patterns=("$repo_root" "$(file_url "$repo_root")" "$abs" "$url" "Assert.js" "TestCase.qml")
  grep_args=()
  for p in "${patterns[@]}"; do grep_args+=(-e "$p"); done
  related="$(grep -E '^ *(WARN|ERROR|CRIT)' "$log" | grep -F "${grep_args[@]}" | grep -v 'QMLTEST' | sed -E 's/^ *//' || true)"
  # Uncaught exceptions: an Error ("TypeError: ...", "Error: ...") anywhere in
  # the line, or a thrown non-Error value, which Quickshell logs as
  # "scene: <file url>[line:col]: <value>".
  uncaught="$(grep -E -e '(^|[^A-Za-z])[A-Za-z]*Error: ' -e 'scene: file://.*\[-?[0-9]+:-?[0-9]+\]: ' <<<"$related" | sort -u | head -20 || true)"
  if [[ -n "$uncaught" ]]; then
    problems+=("uncaught JS error (route callbacks through guard(), delay() or waitFor()):")
    while IFS= read -r line; do
      problems+=("  $line")
    done <<<"$uncaught"
  fi
  if ! ((verbose)); then
    others="$(grep -vxF -f <(printf '%s\n' "$uncaught") <<<"$related" | sort -u | head -20 || true)"
    if [[ -n "$others" ]]; then
      echo "  ${dim}log:${reset}"
      sed 's/^/    /' <<<"$others"
    fi
  fi

  if ((fail > 0)) || ((${#problems[@]})); then
    for p in "${problems[@]}"; do
      echo "  ${red}${p}${reset}"
    done
    ((verbose)) || echo "  ${dim}(run with -v for the full log)${reset}"
    failed_files+=("$rel")
  fi
  echo "  $pass passed, $fail failed"
  total_pass=$((total_pass + pass))
  total_fail=$((total_fail + fail))
done

if ((${#files[@]} > 1)); then
  echo
  echo "QML tests: ${#files[@]} files, $total_pass passed, $total_fail failed, ${#failed_files[@]} file(s) failed"
fi
((${#failed_files[@]} == 0))
