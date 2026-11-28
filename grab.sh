#!/bin/bash
# OmaPegui helper for "copy to category": get what the user has selected and
# answer on stdout with one header line, then (for text) the text itself.
#
#   grab.sh primary           the PRIMARY selection (highlighted text); no keystroke
#   grab.sh copy <address>    fallback: send Ctrl+C to the window with this address,
#                             and use the clipboard only if it was replaced
#
#   OMAPEGUI-GRAB kind=text src=primary|clipboard
#   OMAPEGUI-GRAB kind=image src=clipboard mime=<type> name=<hash>.<ext>
#   OMAPEGUI-GRAB kind=none reason=empty|unchanged|toolarge|changed
#
# The plugin decides whether Ctrl+C may be sent at all (an allowlist of native
# Wayland window classes); this script only refuses to send it unless that same
# window still has focus at the moment of sending, and then sends both halves of
# the key to that window by address. Every transfer is capped at its limit plus one
# byte, so an oversized selection never lands in full in a temp file.
#
# The script ends by itself: an inner deadline (shorter than the plugin's outer one)
# terminates it, every wait below is interruptible, and on exit, INT or TERM the
# whole tree of background processes is killed and reaped before the temp files are
# removed. An image is written to the plugin's images folder under its final name
# (the plugin removes it again if the user cancels). Nothing is ever put on the
# clipboard here.
set -u
umask 077
mode=${1:-}
addr=${2:-}
case $mode in primary | copy) ;; *) exit 2 ;; esac
[[ $mode == primary || $addr =~ ^0x[0-9a-fA-F]{1,16}$ ]] || exit 2

text_limit=1048576    # 1 MiB: the largest text clip the plugin saves
image_limit=8388608   # 8 MiB
if [[ $mode == primary ]]; then deadline=${OMAPEGUI_GRAB_DEADLINE:-4}; else deadline=${OMAPEGUI_GRAB_DEADLINE:-6}; fi
runtime=${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}
tmp=""
aux=""
ev=""
staged=""
bg=()

# Every pid under the given ones, each parent before its children.
descendants() {
  local p c
  for p in "$@"; do
    echo "$p"
    for c in $(pgrep -P "$p" 2>/dev/null); do descendants "$c"; done
  done
}
# Cleanup is not interruptible: it ignores TERM, INT and HUP (the deadline timer's TERM
# included) and cannot be entered twice. It asks the timer, the watcher and every other
# child to stop (parents first, so the timer is gone before its sleep is), gives them half
# a second, kills what is left, reaps them, and only then removes the temp files. The
# traps are set before any temp file exists, so nothing is ever left without them.
cleanup() {
  trap '' TERM INT HUP
  trap - EXIT
  local all p
  all=$(descendants ${bg[@]+"${bg[@]}"})
  for p in $all; do kill -TERM "$p" 2>/dev/null; done
  sleep 0.5
  for p in $all; do kill -0 "$p" 2>/dev/null && kill -KILL "$p" 2>/dev/null; done
  for p in ${bg[@]+"${bg[@]}"}; do wait "$p" 2>/dev/null; done
  rm -f -- "$tmp" "$aux" "$ev" "$staged"
}
trap cleanup EXIT
trap 'trap "" TERM INT HUP; exit 1' TERM INT HUP

tmp=$(mktemp "${runtime%/}/omapegui-grab.XXXXXX") || exit 1
aux=$(mktemp "${runtime%/}/omapegui-grab-aux.XXXXXX") || exit 1

# The inner deadline: this script terminates itself well before the plugin's own.
( sleep "$deadline"; kill -TERM $$ ) >/dev/null 2>&1 &
bg+=($!)

# nap SECONDS: a wait that a signal interrupts at once.
# forget PID: drop a finished child from the list, so cleanup never signals a recycled pid.
forget() {
  local keep=() q
  for q in ${bg[@]+"${bg[@]}"}; do [[ $q != "$1" ]] && keep+=("$q"); done
  bg=(${keep[@]+"${keep[@]}"})
}
nap() { sleep "$1" & local p=$!; bg+=($p); wait $p 2>/dev/null; forget $p; }
# run_bg CMD...: a background command waited for, so a signal is never held back by it.
run_bg() { "$@" & local p=$!; bg+=($p); wait $p; local st=$?; forget $p; return $st; }
# capture_to FILE CMD...: its output into FILE, same way.
capture_to() { local out=$1; shift; "$@" >"$out" 2>/dev/null & local p=$!; bg+=($p); wait $p; local st=$?; forget $p; return $st; }

none() { echo "OMAPEGUI-GRAB kind=none reason=$1"; exit 0; }

size=0
# read_capped LIMIT ARGS...: wl-paste into $tmp, at most LIMIT+1 bytes, under a deadline.
# Returns 0 with $size set; 1 if wl-paste failed or timed out.
read_capped() {
  local limit=$1 st
  shift
  ( timeout 3 wl-paste "$@" 2>/dev/null | head -c $((limit + 1)) >"$tmp"; exit "${PIPESTATUS[0]}" ) &
  local p=$!
  bg+=($p)
  wait $p
  st=$?
  forget $p
  size=$(wc -c <"$tmp") || return 1
  # Over the limit counts as an answer whatever wl-paste said about the closed pipe.
  (( size > limit )) && return 0
  (( st == 0 || st == 141 )) || return 1
  return 0
}

# Text from the given selection (clipboard or primary), if it has text.
emit_text() {
  local src=$1 flag=()
  [[ $src == primary ]] && flag=(-p)
  read_capped $text_limit ${flag[@]+"${flag[@]}"} --no-newline --type text || return 1
  (( size > text_limit )) && none toolarge
  (( size > 0 )) || return 1
  grep -q '[^[:space:]]' "$tmp" || return 1
  if [[ $src == primary ]]; then echo "OMAPEGUI-GRAB kind=text src=primary"; else echo "OMAPEGUI-GRAB kind=text src=clipboard"; fi
  cat "$tmp"
  exit 0
}

# An image from the clipboard, when it has one and no text.
emit_image() {
  local types mime ext
  capture_to "$aux" timeout 3 wl-paste -l || return 1
  types=$(<"$aux")
  grep -qi '^text/plain\|^UTF8_STRING$\|^STRING$' <<<"$types" && return 1
  for mime in image/png image/jpeg image/webp image/gif; do
    grep -qx "$mime" <<<"$types" && break
    mime=
  done
  [[ -n $mime ]] || return 1
  case $mime in image/png) ext=png ;; image/jpeg) ext=jpg ;; image/webp) ext=webp ;; image/gif) ext=gif ;; esac
  read_capped $image_limit -t "$mime" || return 1
  (( size > image_limit )) && none toolarge
  local hash dir="$HOME/.local/state/omarchy/omapegui/images" base="$HOME/.local/state/omarchy"
  (( size > 0 )) || return 1
  [[ -d $base && ! -L $base && -d $dir && ! -L $dir && -O $dir && ! -L "$base/omapegui" ]] || return 1
  hash=$(sha256sum <"$tmp") || return 1
  hash=${hash%% *}
  local dest="$dir/$hash.$ext"
  if [[ -e $dest || -L $dest ]]; then [[ -f $dest && ! -L $dest ]] || return 1; fi
  staged=$(mktemp "$dir/.grab.XXXXXX") || { staged=""; return 1; }
  cp -- "$tmp" "$staged" && mv -fT -- "$staged" "$dest" || return 1
  staged=""
  echo "OMAPEGUI-GRAB kind=image src=clipboard mime=$mime name=$hash.$ext"
  exit 0
}

if [[ $mode == primary ]]; then
  emit_text primary
  none empty
fi

# ---- copy mode: Ctrl+C to the inspected window only
focus_is_target() {
  local cur
  capture_to "$aux" hyprctl -j activewindow
  cur=$(sed -n 's/.*"address": *"\(0x[0-9a-fA-F]*\)".*/\1/p' "$aux" | head -n 1)
  [[ -n $cur ]] || return 1
  [[ $(printf %s "$cur" | tr 'A-F' 'a-f') == "$(printf %s "$addr" | tr 'A-F' 'a-f')" ]]
}

focus_is_target || none changed

# Count clipboard replacements by watching for new selection events, so a copy of
# identical content still counts and a stale clipboard can never pass as new.
ev=$(mktemp "${runtime%/}/omapegui-grab-ev.XXXXXX") || exit 1
( exec wl-paste --watch sh -c 'echo x >>"$1"' sh "$ev" ) >/dev/null 2>&1 &
bg+=($!)
capture_to "$aux" timeout 2 wl-paste -l
if [[ -s $aux ]]; then
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do [[ -s $ev ]] && break; nap 0.05; done
else
  nap 0.15
fi
base=$(wc -l <"$ev")

# Immediately before sending: the same window must still have focus.
focus_is_target || none changed
run_bg hyprctl dispatch "hl.dsp.send_key_state({ mods = \"CTRL\", key = \"C\", state = \"down\", window = \"address:$addr\" })" >/dev/null 2>&1
nap 0.05
run_bg hyprctl dispatch "hl.dsp.send_key_state({ mods = \"CTRL\", key = \"C\", state = \"up\", window = \"address:$addr\" })" >/dev/null 2>&1

changed=0
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do
  nap 0.05
  if (( $(wc -l <"$ev") > base )); then changed=1; break; fi
done
(( changed )) || none unchanged
nap 0.05
emit_image
emit_text clipboard
none empty
