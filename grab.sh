#!/bin/bash
# OmaPegui helper for "copy to category": get what the user has selected and
# answer on stdout with one header line, then (for text) the text itself.
#
#   grab.sh primary           the PRIMARY selection (highlighted text); no keystroke
#   grab.sh clipboard         what is on the clipboard right now; no keystroke
#   grab.sh copy <address>    opt-in only: send Ctrl+C to the window with this address,
#                             and use the clipboard only if it was replaced. A clipboard
#                             event cannot be tied to the keystroke, so the plugin offers
#                             this only for window classes the owner listed.
#
#   OMAPEGUI-GRAB kind=text src=primary|clipboard|copied
#   OMAPEGUI-GRAB kind=image src=clipboard|copied mime=<type> name=<hash>.<ext> width=<px> height=<px> preview=ok|none
#   OMAPEGUI-GRAB kind=none reason=empty|unchanged|toolarge|changed|sensitive|unsupported|failed|unreadable
#
# The plugin decides whether Ctrl+C may be sent at all (only classes the owner opted
# in); this script only refuses to send it unless that same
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
# Both modes need wl-clipboard 2.3 or newer (older releases report CLIPBOARD_STATE=data even
# for a hinted offer); on older or unparseable versions the answer is reason=unsupported and
# nothing is read.
#
# Every read is bound to the offer that produced it. A wl-paste --watch handler gets the
# data on its own stdin and CLIPBOARD_STATE describing that same offer (data, sensitive,
# clear, nil); only "data" takes anything. PRIMARY runs the watcher with -p (clipboard mode is
# the same without -p) and takes the
# FIRST event (the one wl-paste fires for the current selection when it starts); copy mode
# takes the first event after Ctrl+C. There is never a separate listing-then-read for
# PRIMARY. An image is accepted only when the event's own stdin is one: the offer has no
# text type at all, its first type is an allowed image type, and the payload's magic bytes
# match that type. Offers that mix text and an image without plain text (a browser's
# text/html plus image/png) answer reason=empty; the image is still in the History tab.
#
set -u
umask 077
mode=${1:-}
addr=${2:-}
case $mode in primary | clipboard | copy) ;; *) exit 2 ;; esac
[[ $mode != copy || $addr =~ ^0x[0-9a-fA-F]{1,16}$ ]] || exit 2
case $mode in primary) srcname=primary ;; clipboard) srcname=clipboard ;; *) srcname=copied ;; esac

text_limit=1048576    # 1 MiB: the largest text clip the plugin saves
image_limit=8388608   # 8 MiB
if [[ $mode == copy ]]; then deadline=${OMAPEGUI_GRAB_DEADLINE:-6}; else deadline=${OMAPEGUI_GRAB_DEADLINE:-5}; fi
runtime=${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}
tmp=""
aux=""
ev=""
staged=""
watcher=""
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
  # Freeze the watcher first so it cannot start another handler while the tree is counted.
  [[ -n $watcher ]] && kill -STOP "$watcher" 2>/dev/null
  all=$(descendants ${bg[@]+"${bg[@]}"})
  for p in $all; do kill -TERM "$p" 2>/dev/null; done
  for p in $all; do kill -CONT "$p" 2>/dev/null; done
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

# Pixel budget, checked from the image header BEFORE anything is staged, so a small file that
# declares enormous dimensions (a decompression bomb) never reaches the shell's decoder.
max_side=12000
max_pixels=25000000
none_pixels() { echo "OMAPEGUI-GRAB kind=none reason=toolarge limit=pixels"; exit 0; }
# rd FILE OFFSET COUNT: those bytes as decimal numbers into R; fails if the file is shorter.
R=()
rd() {
  R=($(od -An -v -tu1 -j "$2" -N "$3" "$1" 2>/dev/null))
  (( ${#R[@]} == $3 ))
}
# image_dims FILE MIME: the declared width and height into img_w and img_h, or fail (closed).
img_w=0
img_h=0
img_preview=none   # ok only for formats whose decode the header budget bounds: PNG, JPEG, static WebP
image_dims() {
  local f=$1 mime=$2 pos=2 m len v n steps=0
  local -a J
  img_w=0; img_h=0; img_preview=none
  case $mime in
    image/png)   # IHDR is the first chunk: type at 12-15, width 16-19, height 20-23 (big-endian)
      rd "$f" 12 12 || return 1
      (( R[0] == 73 && R[1] == 72 && R[2] == 68 && R[3] == 82 )) || return 1
      img_preview=ok
      img_w=$(( (R[4] << 24) | (R[5] << 16) | (R[6] << 8) | R[7] ))
      img_h=$(( (R[8] << 24) | (R[9] << 16) | (R[10] << 8) | R[11] )) ;;
    image/gif)   # logical screen width and height, 16-bit little-endian at 6-9
      rd "$f" 6 4 || return 1
      img_w=$(( R[0] | (R[1] << 8) )); img_h=$(( R[2] | (R[3] << 8) )) ;;
    image/webp)
      rd "$f" 12 4 || return 1
      if (( R[0] == 86 && R[1] == 80 && R[2] == 56 && R[3] == 88 )); then          # VP8X
        rd "$f" 20 1 || return 1
        (( R[0] & 2 )) || img_preview=ok                                       # animation flag set: no preview
        rd "$f" 24 6 || return 1
        img_w=$(( (R[0] | (R[1] << 8) | (R[2] << 16)) + 1 )); img_h=$(( (R[3] | (R[4] << 8) | (R[5] << 16)) + 1 ))
      elif (( R[0] == 86 && R[1] == 80 && R[2] == 56 && R[3] == 32 )); then        # VP8 (lossy)
        rd "$f" 23 7 || return 1
        (( R[0] == 157 && R[1] == 1 && R[2] == 42 )) || return 1
        img_preview=ok
        img_w=$(( (R[3] | (R[4] << 8)) & 16383 )); img_h=$(( (R[5] | (R[6] << 8)) & 16383 ))
      elif (( R[0] == 86 && R[1] == 80 && R[2] == 56 && R[3] == 76 )); then        # VP8L (lossless)
        rd "$f" 20 5 || return 1
        (( R[0] == 47 )) || return 1
        img_preview=ok
        v=$(( R[1] | (R[2] << 8) | (R[3] << 16) | (R[4] << 24) ))
        img_w=$(( (v & 16383) + 1 )); img_h=$(( ((v >> 14) & 16383) + 1 ))
      else return 1; fi ;;
    image/jpeg)  # the first 64 KiB read once, then walked in memory (at most 1000 marker steps)
      J=($(od -An -v -tu1 -N 65536 "$f" 2>/dev/null)); n=${#J[@]}
      (( n >= 4 && J[0] == 255 && J[1] == 216 )) || return 1
      img_preview=ok
      pos=2
      while :; do
        (( ++steps > 1000 )) && return 1                                # a hostile run of fill bytes or ff 01
        (( pos + 1 < n )) || return 1
        (( J[pos] == 255 )) || return 1
        m=${J[pos + 1]}
        if (( m == 255 )); then pos=$((pos + 1)); continue; fi         # fill byte
        if (( m == 1 || (m >= 208 && m <= 216) )); then pos=$((pos + 2)); continue; fi   # standalone markers
        (( m == 217 || m == 218 )) && return 1                          # end of image / scan before a frame header
        (( pos + 3 < n )) || return 1
        len=$(( (J[pos + 2] << 8) | J[pos + 3] ))
        (( len >= 2 )) || return 1
        if (( m >= 192 && m <= 207 && m != 196 && m != 200 && m != 204 )); then
          (( pos + 8 < n )) || return 1
          img_h=$(( (J[pos + 5] << 8) | J[pos + 6] )); img_w=$(( (J[pos + 7] << 8) | J[pos + 8] ))
          break
        fi
        pos=$((pos + 2 + len))                                          # skips whole segments: an EXIF thumbnail's own SOF is never seen
      done ;;
    *) return 1 ;;
  esac
  (( img_w >= 1 && img_h >= 1 ))
}

# stage_image FILE MIME: move a copy under its hash into the plugin's images folder.
stage_image() {
  local src=$1 mime=$2 ext hash dir="$HOME/.local/state/omarchy/omapegui/images" base="$HOME/.local/state/omarchy"
  case $mime in image/png) ext=png ;; image/jpeg) ext=jpg ;; image/webp) ext=webp ;; image/gif) ext=gif ;; *) return 1 ;; esac
  [[ -d $base && ! -L $base && -d $dir && ! -L $dir && -O $dir && ! -L "$base/omapegui" ]] || return 1
  hash=$(sha256sum <"$src") || return 1
  hash=${hash%% *}
  image_dims "$src" "$mime" || none unreadable
  (( img_w > max_side || img_h > max_side || img_w * img_h > max_pixels )) && none_pixels
  local dest="$dir/$hash.$ext"
  if [[ -e $dest || -L $dest ]]; then [[ -f $dest && ! -L $dest ]] || return 1; fi
  staged=$(mktemp "$dir/.grab.XXXXXX") || { staged=""; return 1; }
  cp -- "$src" "$staged" && mv -fT -- "$staged" "$dest" || return 1
  staged=""
  echo "OMAPEGUI-GRAB kind=image src=$srcname mime=$mime name=$hash.$ext width=$img_w height=$img_h preview=$img_preview"
  exit 0
}

# wl-clipboard 2.3 or newer, or nothing is read at all.
wl_version_ok() {
  local v major minor
  capture_to "$aux" timeout 3 wl-paste --version || return 1
  v=$(grep -Eo '[0-9]+\.[0-9]+' "$aux" | head -n 1)
  [[ $v =~ ^([0-9]+)\.([0-9]+)$ ]] || return 1
  major=${BASH_REMATCH[1]}; minor=${BASH_REMATCH[2]}
  (( major > 2 || (major == 2 && minor >= 3) ))
}
wl_version_ok || none unsupported

# ---- the keystroke path asks first that the target still has focus
focus_is_target() {
  local cur
  capture_to "$aux" hyprctl -j activewindow
  cur=$(sed -n 's/.*"address": *"\(0x[0-9a-fA-F]*\)".*/\1/p' "$aux" | head -n 1)
  [[ -n $cur ]] || return 1
  [[ $(printf %s "$cur" | tr 'A-F' 'a-f') == "$(printf %s "$addr" | tr 'A-F' 'a-f')" ]]
}
[[ $mode == copy ]] && { focus_is_target || none changed; }

# Each selection event runs this handler, in its own private folder $d/<id> (the id is
# unique per handler), so a verdict is never paired with another event's data. "started"
# gets the id first, "log" gets "<verdict> <id>" last. Only CLIPBOARD_STATE=data takes
# data, and the data is the handler's own stdin: nothing is read separately.
#   primary: text only (a NUL byte in it means it was not text).
#   clipboard: text when plain text is offered (wl-paste then delivers plain text); an
#   image only when no text type is offered at all, the first offered type is an allowed
#   image type, and the payload's magic bytes match it (a mismatch is "changed"). The
#   offered types are listed before and after, and a hint in either is "sensitive".
# A read that times out or fails (an owner that sends part of the data and stalls) is
# "changed", never a truncated clip; a NUL byte in a clipboard text payload is "changed" too.
handler='
d=$1 tl=$2 il=$3 src=$4 rt=${5:-3}
isbin() { [ "$(tr -d "\\000" <"$1" | wc -c)" -ne "$(wc -c <"$1")" ]; }
e=$(mktemp -d "$d/e.XXXXXX") || exit 1
id=${e##*/}
echo "$id" >>"$d/started"
st=${CLIPBOARD_STATE:-nil}
hint() { printf %s "$1" | grep -qix x-kde-passwordManagerHint; }
if [ "$st" = data ] && [ "$src" = primary ]; then
  if ! timeout "$rt" head -c $((tl + 1)) >"$e/dat"; then st=changed
  elif isbin "$e/dat"; then st=empty
  else echo text >"$e/kind"; fi
elif [ "$st" = data ]; then
  t1=$(timeout 3 wl-paste -l 2>/dev/null)
  mime=
  if hint "$t1"; then st=sensitive
  elif printf %s "$t1" | grep -qi "^text/plain\|^UTF8_STRING\$\|^STRING\$"; then
    if ! timeout "$rt" head -c $((tl + 1)) >"$e/dat"; then st=changed
    elif isbin "$e/dat"; then st=changed
    else echo text >"$e/kind"; fi
  elif printf %s "$t1" | grep -qi "^text/\|^UTF8_STRING\$\|^STRING\$"; then st=empty
  else
    first=$(printf %s "$t1" | head -n 1)
    case $first in image/png | image/jpeg | image/webp | image/gif) mime=$first ;; *) st=empty ;; esac
    if [ -n "$mime" ] && ! timeout "$rt" head -c $((il + 1)) >"$e/dat"; then st=changed
    elif [ -n "$mime" ]; then
      h=$(head -c 12 "$e/dat" | od -An -tx1 | tr -d " \n")
      ok=
      case $mime in
        image/png) case $h in 89504e470d0a1a0a*) ok=1 ;; esac ;;
        image/jpeg) case $h in ffd8ff*) ok=1 ;; esac ;;
        image/gif) case $h in 474946383761* | 474946383961*) ok=1 ;; esac ;;
        image/webp) [ "$(printf %s "$h" | cut -c1-8)" = 52494646 ] && [ "$(printf %s "$h" | cut -c17-24)" = 57454250 ] && ok=1 ;;
      esac
      if [ -n "$ok" ]; then echo "$mime" >"$e/kind"; else st=changed; fi
    fi
  fi
  if [ "$st" = data ]; then
    t2=$(timeout 3 wl-paste -l 2>/dev/null)
    if hint "$t2"; then st=sensitive
    elif [ "$t1" != "$t2" ]; then st=changed; fi
  fi
fi
[ "$st" = data ] || rm -f "$e/dat" "$e/kind"
echo "$st $id" >>"$d/log"
'
ev=$(mktemp -d "${runtime%/}/omapegui-grab-ev.XXXXXX") || exit 1
: >"$ev/started"; : >"$ev/log"
pflag=()
[[ $mode == primary ]] && pflag=(-p)
( exec wl-paste ${pflag[@]+"${pflag[@]}"} --watch sh -c "$handler" sh "$ev" $text_limit $image_limit "$mode" "${OMAPEGUI_GRAB_READ_TIMEOUT:-3}" ) >/dev/null 2>&1 &
watcher=$!
bg+=($watcher)

n_started=0
if [[ $mode != copy ]]; then
  # The watcher fires once at start for the current selection: that first event is the answer.
  for _ in $(seq 1 20); do
    n_started=$(wc -l <"$ev/started" | tr -d ' ')
    (( n_started > 0 )) && break
    nap 0.05
  done
  (( n_started > 0 )) || none empty
  id=$(head -n 1 "$ev/started")
else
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
  # Both halves must report ok; on any failure no event is used (none failed).
  send_key() {
    capture_to "$aux" hyprctl dispatch "hl.dsp.send_key_state({ mods = \"CTRL\", key = \"C\", state = \"$1\", window = \"address:$addr\" })" || return 1
    [[ $(tr -d '[:space:]' <"$aux") == ok ]]
  }
  send_key down || none failed
  nap 0.05
  # An accepted key-down must not be left held: one retry of the key-up before giving up.
  send_key up || send_key up || none failed

  # A new event is one whose handler started after the old ones.
  for _ in $(seq 1 20); do
    nap 0.05
    n_started=$(wc -l <"$ev/started" | tr -d ' ')
    (( n_started > base )) && break
  done
  (( n_started > base )) || none unchanged
  nap 0.15   # a burst of events: let the later handlers register, then take the newest
  id=$(tail -n 1 "$ev/started")
fi
[[ $id =~ ^e\.[A-Za-z0-9]{6}$ ]] || none changed

# Its verdict (a big image can take a while), inside the helper's own deadline.
st=""
for _ in $(seq 1 60); do
  st=$(awk -v id="$id" '$2 == id { print $1; exit }' "$ev/log")
  [[ -n $st ]] && break
  nap 0.05
done
[[ -n $st ]] || none changed
# PRIMARY and clipboard: a second event began, so this is no longer the offer that was asked about.
# Copy: another event began since this verdict's event.
if [[ $mode != copy ]]; then
  (( $(wc -l <"$ev/started") == 1 )) || none changed
else
  [[ $(tail -n 1 "$ev/started") == "$id" ]] || none changed
fi
case $st in
  data) ;;
  sensitive) none sensitive ;;
  changed) none changed ;;
  *) none empty ;;
esac
dat="$ev/$id/dat"
[[ -f $dat && ! -L $dat && -f "$ev/$id/kind" && ! -L "$ev/$id/kind" ]] || none changed
kind=$(<"$ev/$id/kind")
size=$(wc -c <"$dat")
if [[ $kind == text ]]; then
  (( size > text_limit )) && none toolarge
  (( size > 0 )) || none empty
  grep -q '[^[:space:]]' "$dat" || none empty
  echo "OMAPEGUI-GRAB kind=text src=$srcname"
  cat "$dat"
  exit 0
fi
(( size > image_limit )) && none toolarge
(( size > 0 )) || none empty
stage_image "$dat" "$kind" || none empty
none empty
