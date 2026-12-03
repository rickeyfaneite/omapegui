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
#   OMAPEGUI-GRAB kind=none reason=empty|unchanged|toolarge|changed|sensitive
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
#
# Sensitivity: a selection that offers the x-kde-passwordManagerHint type (what password
# managers set, and what stock Omarchy's capture.sh honours through CLIPBOARD_STATE) is
# never read at all: the offered types are listed first and the answer is reason=sensitive.
# Copy mode does not count events and read separately: a wl-paste --watch handler takes
# the data from the very selection that fired the event (only when CLIPBOARD_STATE is
# data), lists the offered types before and after the read, and discards the event if
# they differ or turn sensitive. PRIMARY has no event, so it lists, reads once, lists again.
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
  rm -f -- "$tmp" "$aux" "$staged"
  [[ -n $ev && -d $ev && ! -L $ev ]] && rm -rf -- "$ev"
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

sensitive_in() { grep -qix 'x-kde-passwordManagerHint' <<<"$1"; }
text_in() { grep -qi '^text/plain\|^UTF8_STRING$\|^STRING$' <<<"$1"; }

# list_types [-p]: the offered types into $types, never any content. 1 if there is no selection.
types=""
list_types() {
  capture_to "$aux" timeout 3 wl-paste "$@" -l || return 1
  types=$(<"$aux")
}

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

# PRIMARY text: list the types (sensitive -> refuse before any read), read once under
# the cap, list again; a different or sensitive offer afterwards discards the read.
emit_primary() {
  local before
  list_types -p || return 1
  sensitive_in "$types" && none sensitive
  before=$types
  read_capped $text_limit -p --no-newline --type text || return 1
  list_types -p || none changed
  sensitive_in "$types" && none sensitive
  [[ $types == "$before" ]] || none changed
  (( size > text_limit )) && none toolarge
  (( size > 0 )) || return 1
  grep -q '[^[:space:]]' "$tmp" || return 1
  echo "OMAPEGUI-GRAB kind=text src=primary"
  cat "$tmp"
  exit 0
}

# stage_image FILE MIME: move a copy under its hash into the plugin's images folder.
stage_image() {
  local src=$1 mime=$2 ext hash dir="$HOME/.local/state/omarchy/omapegui/images" base="$HOME/.local/state/omarchy"
  case $mime in image/png) ext=png ;; image/jpeg) ext=jpg ;; image/webp) ext=webp ;; image/gif) ext=gif ;; *) return 1 ;; esac
  [[ -d $base && ! -L $base && -d $dir && ! -L $dir && -O $dir && ! -L "$base/omapegui" ]] || return 1
  hash=$(sha256sum <"$src") || return 1
  hash=${hash%% *}
  local dest="$dir/$hash.$ext"
  if [[ -e $dest || -L $dest ]]; then [[ -f $dest && ! -L $dest ]] || return 1; fi
  staged=$(mktemp "$dir/.grab.XXXXXX") || { staged=""; return 1; }
  cp -- "$src" "$staged" && mv -fT -- "$staged" "$dest" || return 1
  staged=""
  echo "OMAPEGUI-GRAB kind=image src=clipboard mime=$mime name=$hash.$ext"
  exit 0
}

if [[ $mode == primary ]]; then
  emit_primary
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

# Each selection event runs this handler, whose stdin is the data of that very event.
# It appends to "started" first and to "log" last (the verdict), so the main script
# can tell a stale initial event from a new one and never reads a half-finished one.
# Only CLIPBOARD_STATE=data takes data; the offered types are listed before and after.
handler='
d=$1 tl=$2 il=$3
echo x >>"$d/started"
n=$(wc -l <"$d/started" | tr -d " ")
st=${CLIPBOARD_STATE:-nil}
if [ "$st" = data ]; then
  t1=$(timeout 3 wl-paste -l 2>/dev/null)
  if printf %s "$t1" | grep -qix x-kde-passwordManagerHint; then st=sensitive
  else
    lim=$il
    printf %s "$t1" | grep -qi "^text/plain\|^UTF8_STRING\$\|^STRING\$" && lim=$tl
    head -c $((lim + 1)) >"$d/dat.$n.part"
    t2=$(timeout 3 wl-paste -l 2>/dev/null)
    if printf %s "$t2" | grep -qix x-kde-passwordManagerHint; then st=sensitive
    elif [ "$t1" != "$t2" ]; then st=changed
    else mv -f "$d/dat.$n.part" "$d/dat.$n" && printf %s "$t1" >"$d/types.$n"; fi
    rm -f "$d/dat.$n.part"
  fi
fi
echo "$st" >>"$d/log"
'
ev=$(mktemp -d "${runtime%/}/omapegui-grab-ev.XXXXXX") || exit 1
: >"$ev/started"; : >"$ev/log"
( exec wl-paste --no-newline --watch sh -c "$handler" sh "$ev" $((text_limit)) $((image_limit)) ) >/dev/null 2>&1 &
bg+=($!)
# An initial event fires at once if the clipboard has a selection: wait until its handler
# has started, so it counts as the old content and only later events count as new.
capture_to "$aux" timeout 2 wl-paste -l
if [[ -s $aux ]]; then
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do [[ -s $ev/started ]] && break; nap 0.05; done
else
  nap 0.15
fi
base=$(wc -l <"$ev/started" | tr -d ' ')

# Immediately before sending: the same window must still have focus.
focus_is_target || none changed
run_bg hyprctl dispatch "hl.dsp.send_key_state({ mods = \"CTRL\", key = \"C\", state = \"down\", window = \"address:$addr\" })" >/dev/null 2>&1
nap 0.05
run_bg hyprctl dispatch "hl.dsp.send_key_state({ mods = \"CTRL\", key = \"C\", state = \"up\", window = \"address:$addr\" })" >/dev/null 2>&1

done_n=0
for _ in $(seq 1 24); do
  nap 0.05
  done_n=$(wc -l <"$ev/log" | tr -d ' ')
  (( done_n > base )) && break
done
(( done_n > base )) || none unchanged

# The verdict and the data of the last event, written by its own handler.
case $(sed -n "${done_n}p" "$ev/log") in
  data) ;;
  sensitive) none sensitive ;;
  changed) none changed ;;
  *) none empty ;;
esac
dat="$ev/dat.$done_n"
etypes=$(<"$ev/types.$done_n") 2>/dev/null || none changed
[[ -f $dat && ! -L $dat ]] || none changed
sensitive_in "$etypes" && none sensitive
size=$(wc -c <"$dat")
if text_in "$etypes"; then
  (( size > text_limit )) && none toolarge
  (( size > 0 )) || none empty
  grep -q '[^[:space:]]' "$dat" || none empty
  echo "OMAPEGUI-GRAB kind=text src=clipboard"
  cat "$dat"
  exit 0
fi
# An image: the first offered type is the one the event delivered, so only that one counts.
mime=$(head -n 1 <<<"$etypes")
(( size > image_limit )) && none toolarge
(( size > 0 )) || none empty
stage_image "$dat" "$mime" || none empty
none empty
