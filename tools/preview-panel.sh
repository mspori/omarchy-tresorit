#!/usr/bin/env bash
# Screenshot the panel body (ui/PanelContent.qml) in any state, without a
# bar, a live shell or a Tresorit account.
#
#   tools/preview-panel.sh <fixture.json> [--out file.png] [--width px]
#                          [--onscreen] [--strict]
#
# The fixture (tools/preview/fixtures/*.json) is one JSON object: its keys are
# tools/preview/FakeService.qml property names, set on a FakeService that
# PanelContent gets as `service`. Keys starting with "_" (such as "_comment")
# are notes and ignored. An optional "ui" object holds hints for the panel:
#   tab               -> PanelContent.initialTab ("tresors" | "activity")
#   cursor            -> PanelContent.previewCursor ({"section": "rows", "index": 1})
#   keyboard          -> PanelContent.previewKeyboard (true: the key hint line shows)
#   askWhere          -> PanelContent.previewAskWhere (a tresor id: "where should it sync")
#   mirrored          -> true: lay the content out right to left
#   localNotice       -> PanelContent.localNotice ({messageKey, message, urgent})
#   width             -> the content width in px (like --width, which wins)
# A key FakeService or PanelContent doesn't have prints a warning and is
# skipped, so fixtures keep working while the panel grows.
#
# Like `omarchy agent look plugin`, it builds a temporary Quickshell config
# that links the Omarchy shell's modules, renders it, grabs the card to a PNG
# and kills its own Quickshell. It renders offscreen by default, so nothing
# appears on screen and runs can go in parallel. --onscreen uses the look
# tool's way instead: a floating window that doesn't take the focus while the
# display is on (offscreen when it's off), retried offscreen when the window
# gives no answer. The card
# is styled like a KeyboardPanel: Color.popups background and border,
# Style.spacing.popupPadding, Style.cornerRadius, sized to the content. The
# user's theme applies; the running shell is untouched.
#
# Output: "PREVIEW_SAVED <path> <width>x<height>", then any warnings: fixture
# keys that don't exist, QML warnings and errors from this repository, and
# those from Omarchy's qs.Ui components (which the content triggers; marked
# "[qs.Ui]").
# Exit status: 0 rendered, 1 load error or nothing rendered (or warnings with
# --strict), 2 usage error. "--" ends the options, for a fixture path that
# starts with "-". Ctrl-C or SIGTERM stops the preview's Quickshell too.
#
# FAKE_CALL lines (methods the content called on the fake) are printed too.
set -uo pipefail

usage="Usage: tools/preview-panel.sh [--out file.png] [--width px] [--onscreen] [--strict] [--] <fixture.json>"
fixture=""
out=""
width=""
onscreen=0
strict=0
while (($#)); do
  case $1 in
    --out) out=${2:-}; [[ -n $out ]] || { echo "--out needs a file" >&2; exit 2; }; shift 2 ;;
    --width) width=${2:-}; shift 2
      [[ $width =~ ^[1-9][0-9]*$ ]] || { echo "--width takes a number of pixels" >&2; exit 2; } ;;
    --onscreen) onscreen=1; shift ;;
    --offscreen) onscreen=0; shift ;;  # the default; kept for scripts that pass it
    --strict) strict=1; shift ;;
    -h|--help) sed -n '2,/^set -uo/{/^set -uo/d;s/^# \{0,1\}//;p}' "$0"; exit 0 ;;
    --) shift
      (($# <= 1)) || { echo "$usage" >&2; exit 2; }
      if (($#)); then [[ -z $fixture ]] || { echo "$usage" >&2; exit 2; }; fixture=$1; shift; fi ;;
    -*) echo "unknown option: $1" >&2; echo "$usage" >&2; exit 2 ;;
    *) [[ -z $fixture ]] || { echo "$usage" >&2; exit 2; }; fixture=$1; shift ;;
  esac
done
[[ -n $fixture ]] || { echo "$usage" >&2; exit 2; }
[[ -f $fixture ]] || { echo "no such fixture: $fixture" >&2; exit 2; }
for tool in quickshell jq python3; do
  command -v "$tool" >/dev/null 2>&1 || { echo "$tool not found" >&2; exit 2; }
done

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
fixture_json=$(jq -c 'if type == "object" then . else error("the fixture must be a JSON object") end' "$fixture" 2>&1) || {
  echo "bad fixture $fixture: $fixture_json" >&2
  exit 2
}

omarchy_path=""
for candidate in "${OMARCHY_PATH:-}" "$HOME/.local/share/omarchy" /usr/share/omarchy; do
  if [[ -n $candidate && -d $candidate/shell ]]; then omarchy_path=$candidate; break; fi
done
[[ -n $omarchy_path ]] || { echo "Omarchy shell not found (set OMARCHY_PATH)" >&2; exit 2; }

# The caller's PATH minus anything that could reach the real, signed-in
# tresorit-cli. The fake service never runs a process; this is a second fence.
safe_path=""
IFS=: read -r -a path_entries <<<"$PATH"
for entry in "${path_entries[@]}"; do
  [[ -n $entry && $entry == /* ]] || continue
  [[ -e $entry/tresorit-cli ]] && continue
  [[ "/${entry,,}/" == *"/tresorit/"* ]] && continue
  safe_path="${safe_path:+$safe_path:}$entry"
done

file_url() { python3 -I -c 'import sys, pathlib; print(pathlib.Path(sys.argv[1]).as_uri())' "$1"; }
js_string() { jq -Rn --arg v "$1" '$v'; }

# The running preview Quickshell, by the PID of the `timeout` that wraps it.
# timeout makes itself a process group leader, so the group is its PID; a
# Ctrl-C on the terminal doesn't reach it, so stop it ourselves on any exit.
qs_pid=""
stop_quickshell() {
  local pid=$qs_pid children p alive _
  if [[ -z $pid && -n ${work:-} && -s $work/qs.pid ]]; then
    pid=$(<"$work/qs.pid")
  fi
  qs_pid=""
  [[ -n ${work:-} ]] && rm -f "$work/qs.pid"
  [[ $pid =~ ^[1-9][0-9]*$ ]] || return 0
  children=$(pgrep -P "$pid" 2>/dev/null)
  kill -TERM -- "-$pid" 2>/dev/null
  for p in $pid $children; do kill -TERM "$p" 2>/dev/null; done
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    alive=0
    for p in $pid $children; do kill -0 "$p" 2>/dev/null && alive=1; done
    ((alive)) || break
    sleep 0.1
  done
  if ((alive)); then
    kill -KILL -- "-$pid" 2>/dev/null
    for p in $pid $children; do kill -KILL "$p" 2>/dev/null; done
  fi
  wait "$pid" 2>/dev/null
  return 0
}

work=$(mktemp -d "${TMPDIR:-/tmp}/tresorit-preview-XXXXXX")
trap 'stop_quickshell; rm -rf "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p "$work/config"
for item in "$omarchy_path"/shell/*; do
  [[ $(basename "$item") == "shell.qml" ]] || ln -s "$item" "$work/config/$(basename "$item")"
done

service_url=$(js_string "$(file_url "$repo_root/tools/preview/FakeService.qml")")
content_url=$(js_string "$(file_url "$repo_root/ui/PanelContent.qml")")
shot_path=$(js_string "$work/shot.png")
width_js=${width:-0}

cat > "$work/config/shell.qml" <<EOF
import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui

ShellRoot {
  id: root
  property var service: null
  property var content: null
  property int step: 0
  property real contentWidth: Style.space(380)
  property bool mirrored: false

  FloatingWindow {
    id: win
    implicitWidth: Math.max(1, Math.ceil(card.width))
    implicitHeight: Math.max(1, Math.ceil(card.height))
    color: "transparent"

    // Like KeyboardPanel's card.
    BorderSurface {
      id: card
      color: Commons.Color.popups.background
      borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Math.max(1, Style.space(2)))
      padding: Style.spacing.popupPadding
      radius: Style.cornerRadius
      width: root.contentWidth + contentLeftInset + contentRightInset
      height: (root.content ? root.content.implicitHeight : 0) + contentTopInset + contentBottomInset

      Item {
        id: host
        LayoutMirroring.enabled: root.mirrored
        LayoutMirroring.childrenInherit: true
        x: card.contentLeftInset
        y: card.contentTopInset
        width: root.contentWidth
        height: root.content ? root.content.implicitHeight : 0
      }
    }
  }

  function warn(text) { console.log("PREVIEW_WARNING " + text) }
  function fail(text) { console.log("PREVIEW_ERROR " + text); Qt.quit() }

  // A settable property of obj: present, and not a method or signal.
  function hasProperty(obj, key) {
    return (key in obj) && typeof obj[key] !== "function"
  }

  function load() {
    var fixture = $fixture_json
    var serviceComponent = Qt.createComponent($service_url, Component.PreferSynchronous)
    if (serviceComponent.status !== Component.Ready)
      return fail("FakeService.qml: " + serviceComponent.errorString())
    root.service = serviceComponent.createObject(root)
    if (!root.service) return fail("could not create FakeService: " + serviceComponent.errorString())

    for (var key in fixture) {
      if (key === "ui" || key.charAt(0) === "_") continue
      if (!hasProperty(root.service, key)) {
        warn("fixture key \"" + key + "\": FakeService has no property " + key + " (ignored)")
        continue
      }
      try {
        root.service[key] = fixture[key]
      } catch (e) {
        warn("fixture key \"" + key + "\": " + e)
      }
    }

    var ui = fixture.ui || {}
    if (typeof ui !== "object") { warn("fixture \"ui\" is not an object (ignored)"); ui = {} }
    var requestedWidth = $width_js || ui.width
    if (requestedWidth) root.contentWidth = requestedWidth
    root.mirrored = ui.mirrored === true

    var contentComponent = Qt.createComponent($content_url, Component.PreferSynchronous)
    if (contentComponent.status !== Component.Ready)
      return fail("PanelContent.qml: " + contentComponent.errorString())
    root.content = contentComponent.createObject(host, { service: root.service, width: Qt.binding(function() { return root.contentWidth }) })
    if (!root.content) return fail("could not create PanelContent: " + contentComponent.errorString())

    var hints = { tab: "initialTab", cursor: "previewCursor", keyboard: "previewKeyboard", askWhere: "previewAskWhere",
                  localNotice: "localNotice" }
    for (var hint in ui) {
      if (hint === "width" || hint === "mirrored") continue
      var prop = hints[hint]
      if (!prop) { warn("ui hint \"" + hint + "\" is not known to the harness (ignored)"); continue }
      if (!hasProperty(root.content, prop)) {
        warn("ui hint \"" + hint + "\": PanelContent has no property " + prop + " (ignored)")
        continue
      }
      try {
        root.content[prop] = ui[hint]
      } catch (e) {
        warn("ui hint \"" + hint + "\": " + e)
      }
    }
  }

  Timer {
    interval: 400
    repeat: true
    running: true
    onTriggered: {
      if (root.step === 0) {
        try { root.load() } catch (e) { root.fail(String(e)) }
      } else if (root.step === 3) {
        if (card.height < 1 || card.width < 1) return root.fail("the content has no size")
        card.grabToImage(function(result) {
          result.saveToFile($shot_path)
          console.log("PREVIEW_DONE " + Math.round(card.width) + "x" + Math.round(card.height))
          Qt.quit()
        })
      }
      root.step++
    }
  }
}
EOF

log="$work/log"
# render 0|1: one Quickshell run, on screen (0) or offscreen (1), into $log.
render() {
  rm -f "$log" "$work/shot.png" "$work/qs.pid"
  if (($1)); then
    PATH="$safe_path" QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_QPA_PLATFORMTHEME= QT_STYLE_OVERRIDE= \
      QT_LOGGING_RULES="qml.debug=true;js.debug=true" OMARCHY_PATH="$omarchy_path" \
      timeout 20 quickshell -p "$work/config" --no-color >"$log" 2>&1 </dev/null &
    qs_pid=$!
  else
    # Hyprland starts the window with the session's environment, so pass on
    # the caller's home, Omarchy path and the fenced PATH.
    local command="export HOME=${HOME@Q} OMARCHY_PATH=${omarchy_path@Q} PATH=${safe_path@Q} QT_QPA_PLATFORMTHEME= QT_STYLE_OVERRIDE= QT_LOGGING_RULES='qml.debug=true;js.debug=true'; echo \$\$ >${work@Q}/qs.pid; exec timeout 20 quickshell -p ${work@Q}/config --no-color >${work@Q}/log 2>&1"
    hyprctl dispatch "hl.dsp.exec_cmd($(jq -Rn --arg c "bash -c ${command@Q}" '$c'), { float = true, no_initial_focus = true })" >/dev/null
  fi
  local _
  for _ in {1..30}; do
    grep -qE "PREVIEW_DONE|PREVIEW_ERROR" "$log" 2>/dev/null && break
    sleep 0.4
  done
  sleep 0.3
  stop_quickshell
}

offscreen=1
if ((onscreen)); then
  offscreen=0
  if ! command -v hyprctl >/dev/null 2>&1 || ! hyprctl monitors -j 2>/dev/null | jq -e 'any(.[]; .dpmsStatus)' >/dev/null 2>&1; then
    offscreen=1
  fi
fi
render "$offscreen"
# A floating window the compositor doesn't draw never finishes its grab.
# When the on-screen run gave no answer at all, render offscreen instead.
if ((!offscreen)) && ! grep -qE "PREVIEW_DONE|PREVIEW_ERROR" "$log" 2>/dev/null; then
  echo "note: the on-screen window didn't render in time; rendered offscreen instead" >&2
  render 1
fi

repo_url=$(file_url "$repo_root")
# qs.Ui as this run sees it: Quickshell names files under the config root
# "@Ui/…"; also its absolute and file-URL paths, through the config's
# symlink and at the source.
ui_patterns=(-e "@Ui/" -e "$work/config/Ui/" -e "$(file_url "$work/config/Ui")/" -e "$omarchy_path/shell/Ui/" -e "$(file_url "$omarchy_path/shell/Ui")/")
errors=$(grep -o 'PREVIEW_ERROR.*' "$log" 2>/dev/null | sed 's/^PREVIEW_ERROR //')
warnings=$( (grep -o 'PREVIEW_WARNING.*' "$log" | sed 's/^PREVIEW_WARNING //'
  grep -E '^ *(WARN|ERROR|CRIT)' "$log" | grep -F -e "$repo_root" -e "$repo_url" | sed -E 's/^ *//'
  grep -E '^ *(WARN|ERROR|CRIT)' "$log" | grep -F "${ui_patterns[@]}" | sed -E 's/^ */[qs.Ui] /') 2>/dev/null | awk '!seen[$0]++' | head -40)
calls=$(grep -o 'FAKE_CALL .*' "$log" 2>/dev/null)

if [[ -n $errors || ! -s $work/shot.png ]]; then
  echo "The panel didn't render." >&2
  [[ -n $errors ]] && sed 's/^/  /' <<<"$errors" >&2
  [[ -n $warnings ]] && sed 's/^/  /' <<<"$warnings" >&2
  if [[ -z $errors ]]; then
    echo "  (no PREVIEW_DONE; last log lines:)" >&2
    tail -n 15 "$log" | sed 's/^/  | /' >&2
  fi
  exit 1
fi

if [[ -z $out ]]; then
  out=$(mktemp --suffix=.png -p "${TMPDIR:-/tmp}" "preview-$(basename "$fixture" .json)-XXXXXX")
fi
if ! mkdir -p -- "$(dirname -- "$out")" || ! cp -- "$work/shot.png" "$out"; then
  echo "could not write the screenshot to $out" >&2
  exit 1
fi
size=$(grep -oE 'PREVIEW_DONE [0-9]+x[0-9]+' "$log" | cut -d' ' -f2)
echo "PREVIEW_SAVED $out $size"
[[ -n $calls ]] && echo "$calls"
if [[ -n $warnings ]]; then
  echo "warnings:"
  sed 's/^/  /' <<<"$warnings"
  ((strict)) && exit 1
fi
exit 0
