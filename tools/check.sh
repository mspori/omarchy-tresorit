#!/usr/bin/env bash
# Run every automated check for the plugin.
#
#   tools/check.sh             all steps
#   tools/check.sh --fast      skip QML tests and qmllint
#   tools/check.sh --verbose   also print qmllint warnings for passing files
#
# Steps whose inputs don't exist yet are skipped. A failing step doesn't stop
# the run; the script exits non-zero if any step failed and ends with a
# summary table.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

fast=0
verbose=0
for arg in "$@"; do
  case "$arg" in
    --fast) fast=1 ;;
    --verbose | -v) verbose=1 ;;
    -h | --help)
      sed -n '2,10p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "check.sh: unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

shopt -s nullglob globstar

# Keep the tree clean of __pycache__ from test runs.
export PYTHONDONTWRITEBYTECODE=1

if [[ -t 1 ]]; then
  bold=$'\e[1m' red=$'\e[31m' green=$'\e[32m' yellow=$'\e[33m' reset=$'\e[0m'
else
  bold='' red='' green='' yellow='' reset=''
fi

# Messages repeated under the summary table so they aren't lost in the log.
notices=()
notice() {
  echo "${yellow}NOTICE${reset}: $1"
  notices+=("$1")
}

step_names=()
step_results=()
step_notes=()
failed=0

heading() {
  printf '\n%s==> %s%s\n' "$bold" "$1" "$reset"
}

# record NAME RESULT NOTE
record() {
  step_names+=("$1")
  step_results+=("$2")
  step_notes+=("$3")
  if [[ "$2" == FAIL ]]; then
    failed=1
  fi
}

# run_step NAME FUNCTION: runs FUNCTION, which prints its own output and
# returns 0 (pass) or non-zero (fail). A step is a SKIP only when it called
# skip(), which sets $skipped and $skip_reason: a tool that happens to exit 3
# still counts as a failure.
skipped=0
skip_reason=''
step_note=''
import_root=''
run_step() {
  local name="$1" fn="$2" rc=0 start end
  heading "$name"
  skipped=0
  skip_reason=''
  step_note=''
  start=$(date +%s.%N)
  "$fn" || rc=$?
  end=$(date +%s.%N)
  local secs
  secs=$(awk -v a="$start" -v b="$end" 'BEGIN { printf "%.1fs", b - a }')
  if ((skipped)); then
    echo "${yellow}SKIP${reset}: $skip_reason"
    record "$name" SKIP "$skip_reason"
  elif ((rc == 0)); then
    echo "${green}PASS${reset} ($secs)"
    record "$name" PASS "$secs${step_note:+, $step_note}"
  else
    echo "${red}FAIL${reset} ($secs, exit $rc)"
    record "$name" FAIL "$secs, exit $rc${step_note:+, $step_note}"
  fi
}

skip() {
  skipped=1
  skip_reason="$1"
  return 3
}

# 1. Python tests -----------------------------------------------------------
# tests/__init__.py and tests/helper/__init__.py make discovery find
# tests/helper/test_*.py.
step_python() {
  local files=(tests/**/test_*.py)
  ((${#files[@]})) || { skip "no tests/**/test_*.py"; return; }
  # unittest discovery silently skips a directory that isn't a package.
  local f dir missing=()
  for f in tests/**/test_*.py; do
    dir=$(dirname "$f")
    while [[ "$dir" != tests && "$dir" != . ]]; do
      [[ -f "$dir/__init__.py" ]] || missing+=("$dir")
      dir=$(dirname "$dir")
    done
  done
  if ((${#missing[@]})); then
    for dir in $(printf '%s\n' "${missing[@]}" | sort -u); do
      notice "$dir/ has no __init__.py: unittest discovery skips the tests under it"
    done
  fi
  python3 -m unittest discover -s tests -t . -q
}

# 2. JS tests ---------------------------------------------------------------
step_js() {
  local files=(tests/js/test_*.js) rc=0 f
  ((${#files[@]})) || { skip "no tests/js/test_*.js"; return; }
  command -v node >/dev/null || { echo "node not found"; return 1; }
  for f in "${files[@]}"; do
    if node "$f"; then
      echo "ok   $f"
    else
      echo "${red}FAIL${reset} $f"
      rc=1
    fi
  done
  return "$rc"
}

# 2b. dev-install tests -------------------------------------------------------
# Runs tools/dev-install.sh in made-up homes with a clean environment.
step_dev_install() {
  [[ -f tests/tools/test_dev_install.sh ]] || { skip "tests/tools/test_dev_install.sh not present"; return; }
  bash tests/tools/test_dev_install.sh | grep -v '^ok '
  return "${PIPESTATUS[0]}"
}

# 3. QML tests --------------------------------------------------------------
step_qml_tests() {
  ((fast)) && { skip "--fast"; return; }
  local files=(tests/qml/tst_*.qml)
  ((${#files[@]})) || { skip "no tests/qml/tst_*.qml"; return; }
  [[ -f tools/run-qml-test.sh ]] || { skip "tools/run-qml-test.sh not present"; return; }
  bash tools/run-qml-test.sh "${files[@]}"
}

# 4. Lints ------------------------------------------------------------------
step_lint_text() {
  [[ -f tools/lint-text.py ]] || { skip "tools/lint-text.py not present"; return; }
  python3 tools/lint-text.py
}

step_lint_i18n() {
  [[ -f tools/lint-i18n.js ]] || { skip "tools/lint-i18n.js not present"; return; }
  node tools/lint-i18n.js
}

# 5. qmllint ----------------------------------------------------------------
# Qt 6 qmllint is required; /usr/bin/qmllint on Arch is the Qt 5 one, which
# doesn't understand the shell's imports, so look in the Qt 6 bin dir first.
find_qmllint() {
  local c
  for c in /usr/lib/qt6/bin/qmllint qmllint6 qmllint; do
    if command -v "$c" >/dev/null 2>&1 && "$c" --version 2>/dev/null | grep -q 'qmllint 6'; then
      command -v "$c"
      return 0
    fi
  done
  return 1
}

# Import resolution: the shell's modules are declared as `module qs.Commons`
# and `module qs.Ui` in $OMARCHY_PATH/shell/{Commons,Ui}/qmldir, so qmllint
# needs an import root that contains `qs/Commons` and `qs/Ui`. We make a temp
# dir with a `qs` symlink to $OMARCHY_PATH/shell and pass it with -I.
# Quickshell itself resolves from the system QML path (/usr/lib/qt6/qml).
#
# Pass/fail policy: qmllint's default exit status is non-zero only for errors
# (syntax errors, broken files); every type/property/unqualified-access
# warning, including unresolved Quickshell or shell types, exits 0. We keep
# that default: warnings are reported but non-fatal, errors fail the step.
step_qmllint() {
  ((fast)) && { skip "--fast"; return; }
  local files=(ui/**/*.qml ui/**/*.js) f
  [[ -f Service.qml ]] && files+=(Service.qml)
  [[ -f Model.js ]] && files+=(Model.js)
  [[ -f Panel.qml ]] && files+=(Panel.qml)
  ((${#files[@]})) || { skip "no QML/JS files to lint"; return; }

  local qmllint
  if ! qmllint=$(find_qmllint); then
    notice "Qt 6 qmllint not found (looked for /usr/lib/qt6/bin/qmllint, qmllint6, qmllint): QML was NOT linted"
    skip "Qt 6 qmllint not found"
    return
  fi

  local omarchy_path="${OMARCHY_PATH:-}"
  if [[ -z "$omarchy_path" || ! -d "$omarchy_path/shell" ]]; then
    for omarchy_path in "$HOME/.local/share/omarchy" /usr/share/omarchy; do
      [[ -d "$omarchy_path/shell" ]] && break
    done
  fi
  [[ -d "$omarchy_path/shell" ]] || { echo "Omarchy shell not found (set OMARCHY_PATH)"; return 1; }

  import_root=$(mktemp -d)
  trap 'rm -rf "$import_root"' EXIT
  ln -s "$omarchy_path/shell" "$import_root/qs"

  local rc=0 out frc warnings total_warnings=0
  for f in "${files[@]}"; do
    frc=0
    out=$("$qmllint" -I "$import_root" "$f" 2>&1) || frc=$?
    warnings=$(grep -c '^Warning:' <<<"$out" || true)
    total_warnings=$((total_warnings + warnings))
    if ((frc != 0)); then
      echo "${red}FAIL${reset} $f"
      printf '%s\n' "$out"
      rc=1
    else
      echo "ok   $f ($warnings warnings)"
      ((verbose)) && [[ -n "$out" ]] && printf '%s\n' "$out"
    fi
  done
  step_note="$total_warnings warnings"
  ((verbose)) || ((total_warnings == 0)) || echo "(warnings are non-fatal; --verbose shows them)"
  return "$rc"
}

# 6. Plugin manifest validation ---------------------------------------------
step_validate() {
  command -v omarchy >/dev/null || { skip "omarchy command not found"; return; }
  omarchy plugin validate "$repo_root"
}

run_step "Python tests" step_python
run_step "JS tests" step_js
run_step "dev-install" step_dev_install
run_step "QML tests" step_qml_tests
run_step "lint-text" step_lint_text
run_step "lint-i18n" step_lint_i18n
run_step "qmllint" step_qmllint
run_step "plugin validate" step_validate

heading "Summary"
for i in "${!step_names[@]}"; do
  case "${step_results[$i]}" in
    PASS) color=$green ;;
    FAIL) color=$red ;;
    *) color=$yellow ;;
  esac
  printf '  %-16s %s%-4s%s  %s\n' "${step_names[$i]}" "$color" "${step_results[$i]}" "$reset" "${step_notes[$i]}"
done

for n in "${notices[@]}"; do
  printf '  %sNOTICE%s %s\n' "$yellow" "$reset" "$n"
done

if ((failed)); then
  printf '\n%sFAILED%s\n' "$red$bold" "$reset"
  exit 1
fi
printf '\n%sOK%s\n' "$green$bold" "$reset"
