#!/bin/bash
# Tests for the helper scripts, run in a throwaway HOME with stub wl-copy, wtype and
# Omarchy paste script. No Wayland needed.   Usage: bash tests/helpers.sh [plugin dir]
set -u
SRC="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
T=$(mktemp -d); export HOME="$T/home"; mkdir -p "$HOME/.local/state/omarchy/clipboard-images" "$T/bin" "$T/omarchy/bin" "$T/run"
export XDG_RUNTIME_DIR="$T/run" OMARCHY_PATH="$T/omarchy"
# stubs
cat > "$T/bin/wl-copy" <<'S'
#!/bin/bash
echo "wl-copy args: $*" >> "$STUBLOG"; cat > "$STUBDIR/clip.out"
S
cat > "$T/bin/wtype" <<'S'
#!/bin/bash
echo "wtype args: $*" >> "$STUBLOG"
S
cat > "$T/omarchy/bin/omarchy-clipboard-paste-file" <<'S'
#!/bin/bash
echo "paste-file args: $*" >> "$STUBLOG"
S
# BSD mv (macOS) has no -T; give those machines a stand-in so the tests can run.
if ! touch "$T/mvprobe" 2>/dev/null || ! mv -fT -- "$T/mvprobe" "$T/mvprobe2" 2>/dev/null; then
  cat > "$T/bin/mv" <<'S'
#!/bin/bash
args=(); for a in "$@"; do [[ $a == -fT ]] && a=-f; args+=("$a"); done
exec /bin/mv "${args[@]}"
S
fi
chmod +x "$T/bin/"* "$T/omarchy/bin/"*
# setup.sh uses GNU `stat -c %h`; on macOS stand in for it so the test runs the real script
if ! stat -c %h / >/dev/null 2>&1; then
  printf '#!/bin/bash\nif [[ $1 == -c && $2 == %%h ]]; then shift 2; [[ $1 == -- ]] && shift; exec /usr/bin/stat -f %%l "$1"; fi\nexec /usr/bin/stat "$@"\n' > "$T/bin/stat"
fi
chmod +x "$T/bin/"* 2>/dev/null
export STUBLOG="$T/stub.log" STUBDIR="$T" PATH="$T/bin:$PATH"
ok(){ echo "PASS $1"; }; bad(){ echo "FAIL $1"; FAILED=1; }
FAILED=0
chk(){ # label expected_rc cmd...
  local label=$1 exp=$2; shift 2; "$@" >/dev/null 2>&1; local rc=$?
  [[ $rc == $exp ]] && ok "$label (rc $rc)" || bad "$label (rc $rc, expected $exp)"
}
P="$SRC"
printf '\x89PNG\r\n\x1a\nDATA' > "$T/png.bin"   # a PNG signature and a little data
echo "---- put.sh"
printf 'line1\nline2 --copy-only -kReturn' | "$P/put.sh" copy; [[ $? == 0 && $(cat $T/clip.out) == $'line1\nline2 --copy-only -kReturn' ]] && ok "copy keeps text, options inert" || bad copy
grep -q "wl-copy args: $" $STUBLOG && ok "copy: wl-copy called without a type" || bad "copy args"
: > $STUBLOG; printf 'hello' | "$P/put.sh" plain; grep -q "wl-copy args: --type text/plain" $STUBLOG && grep -q "wtype args: -M shift -k Insert -m shift" $STUBLOG && ok "plain: wl-copy --type text/plain then Shift+Insert, no typing" || { bad plain; cat $STUBLOG; }
: > $STUBLOG; printf 'hello' | "$P/put.sh" paste; grep -q "wtype args: -M shift -k Insert -m shift" $STUBLOG && ok "paste: Shift+Insert" || bad paste
grep -c "wtype args: -$" $STUBLOG | grep -q '^0$' && ok "no wtype - (typing) call anywhere" || bad "typing call seen"
chk "mode type is gone" 2 bash -c "printf x | $P/put.sh type"
chk "bogus mode" 2 bash -c "printf x | $P/put.sh nope"
chk "empty input" 1 bash -c "$P/put.sh copy </dev/null"
head -c 9000000 /dev/zero | tr '\0' 'a' > $T/big; chk "over 8 MiB refused" 1 bash -c "$P/put.sh copy <$T/big"
head -c 8388608 /dev/zero | tr '\0' 'a' > $T/ok8; chk "exactly 8 MiB accepted" 0 bash -c "$P/put.sh copy <$T/ok8"
left=$(ls $T/run | wc -l | tr -d ' '); [[ $left == 0 ]] && ok "no temp file left in runtime dir after all put.sh runs" || { bad "temp files left: $left"; ls $T/run; }
echo "---- setup.sh"
salt=$("$P/setup.sh"); rc=$?; S="$HOME/.local/state/omarchy/omapegui"
[[ $rc == 0 && ${#salt} == 48 ]] && ok "setup: rc 0, 48-char salt" || bad "setup rc=$rc salt=[$salt]"
mode(){ perl -e 'printf "%o", (stat($ARGV[0]))[2] & 07777' "$1"; }
[[ $(mode $S) == 700 && $(mode $S/images) == 700 && $(mode $S/salt) == 600 ]] && ok "modes: state 700, images 700, salt 600" || bad "modes $(mode $S) $(mode $S/images) $(mode $S/salt)"
salt2=$("$P/setup.sh"); [[ $salt == $salt2 ]] && ok "salt is stable across runs" || bad salt
echo '{}' > $S/categories.json; chmod 644 $S/categories.json; echo '{}' > $S/times.json; chmod 664 $S/times.json; touch $S/images/x.png; chmod 644 $S/images/x.png
"$P/setup.sh" >/dev/null; [[ $(mode $S/categories.json) == 600 && $(mode $S/times.json) == 600 && $(mode $S/images/x.png) == 600 ]] && ok "existing files re-set to 600" || bad "file modes"
# A hard link from outside the folder shares the inode: its mode must stay as it is
echo x > "$T/outside.txt"; chmod 644 "$T/outside.txt"; ln "$T/outside.txt" $S/images/linked.png
"$P/setup.sh" >/dev/null; [[ $(mode "$T/outside.txt") == 644 ]] && ok "hard-linked image: mode left alone" || bad "hardlinked image chmod-ed"
rm -f $S/images/linked.png
echo '{}' > $S/times.json; ln $S/times.json "$T/times.link"; chk "hard-linked state file -> refused" 5 "$P/setup.sh"; rm -f "$T/times.link"
# A symlink among the saved images (or a FIFO) is never followed or opened for a mode change
ln -s "$T/outside.txt" $S/images/sym.png; mkfifo $S/images/pipe.png
"$P/setup.sh" >/dev/null; rc=$?; [[ $rc == 0 && $(mode "$T/outside.txt") == 644 ]] && ok "symlink and FIFO among the images: skipped, target mode untouched" || bad "symlink/fifo images rc=$rc"
rm -f $S/images/sym.png $S/images/pipe.png
chmod 755 $S; "$P/setup.sh" >/dev/null; [[ $(mode $S) == 700 ]] && ok "state folder re-set to 700" || bad "dir re-set"
rm $S/images/x.png
mv $S $S.real; ln -s $S.real $S; chk "state folder is a symlink -> refused" 3 "$P/setup.sh"; rm $S; mv $S.real $S
mv $S/images $S/images.real; ln -s $S/images.real $S/images; chk "images folder is a symlink -> refused" 3 "$P/setup.sh"; rm $S/images; mv $S/images.real $S/images
mv $S/times.json $S/t.real; ln -s $S/t.real $S/times.json; chk "times.json symlink -> refused" 5 "$P/setup.sh"; rm $S/times.json; mv $S/t.real $S/times.json
echo "---- img-save.sh"
H=$(printf 'a%.0s' $(seq 1 64)); STOCK="$HOME/.local/state/omarchy/clipboard-images"
cp "$T/png.bin" "$STOCK/$H.png"
chk "save from stock folder" 0 "$P/img-save.sh" "$STOCK/$H.png" "$H.png"
cmp -s "$S/images/$H.png" "$T/png.bin" && [[ $(mode $S/images/$H.png) == 600 ]] && ok "saved copy has the content, mode 600" || bad "saved copy"
[[ -z $(ls -A $S/images | grep '^\.save') ]] && ok "no temp left" || bad "temp left"
chk "bad name (path)" 1 "$P/img-save.sh" "$STOCK/$H.png" "../$H.png"
chk "bad name (extension)" 1 "$P/img-save.sh" "$STOCK/$H.png" "$H.txt"
chk "bad name (dotfile)" 1 "$P/img-save.sh" "$STOCK/$H.png" ".$H.png"
echo secret > "$T/outside.png"; chk "source outside stock folder" 1 "$P/img-save.sh" "$T/outside.png" "$H.png"
ln -s "$T/outside.png" "$STOCK/$(printf 'b%.0s' $(seq 1 64)).png"; chk "source is a symlink" 1 "$P/img-save.sh" "$STOCK/$(printf 'b%.0s' $(seq 1 64)).png" "$(printf 'b%.0s' $(seq 1 64)).png"
mkdir "$STOCK/sub"; ln -s "$T" "$STOCK/sub/up"; printf x > "$T/viaup.png"; chk "source reached through a symlinked dir" 1 "$P/img-save.sh" "$STOCK/sub/up/viaup.png" "$H.png"
chk "source is a directory" 1 "$P/img-save.sh" "$STOCK/sub" "$H.png"
chk "source missing" 1 "$P/img-save.sh" "$STOCK/nope.png" "$H.png"
chk "source from own images folder (category to category)" 0 "$P/img-save.sh" "$S/images/$H.png" "$H.png"
mv $S/images $S/images.real; ln -s $S/images.real $S/images; chk "destination folder is a symlink" 1 "$P/img-save.sh" "$STOCK/$H.png" "$H.png"; rm $S/images; mv $S/images.real $S/images
echo "---- img-rm.sh"
printf x > $S/images/$(printf 'c%.0s' $(seq 1 64)).png; printf keep > "$T/home/keepme"
chk "remove a valid name" 0 "$P/img-rm.sh" "$(printf 'c%.0s' $(seq 1 64)).png"
[[ ! -e $S/images/$(printf 'c%.0s' $(seq 1 64)).png ]] && ok "file gone" || bad "file still there"
chk "path traversal name" 1 "$P/img-rm.sh" "../../../keepme"
chk "absolute path" 1 "$P/img-rm.sh" "$T/home/keepme"
chk "dotfile name" 1 "$P/img-rm.sh" ".bashrc"
[[ -e "$T/home/keepme" ]] && ok "outside file untouched" || bad "outside file deleted"
mv $S/images $S/images.real; ln -s "$T/home" $S/images; printf z > "$T/home/$H.png"; chk "images folder is a symlink to elsewhere" 1 "$P/img-rm.sh" "$H.png"; [[ -e "$T/home/$H.png" ]] && ok "target of the symlink untouched" || bad "deleted through symlink"; rm $S/images; mv $S/images.real $S/images
echo "---- img-put.sh"
cp "$T/png.bin" "$STOCK/$H.png"
: > $STUBLOG; rm -f $T/clip.out
chk "paste image from stock folder" 0 "$P/img-put.sh" image/png "$STOCK/$H.png"
grep -q "wl-copy args: --type image/png" $STUBLOG && cmp -s "$T/clip.out" "$T/png.bin" && ok "wl-copy got the type and the image bytes" || { bad "wl-copy call"; cat $STUBLOG; }
grep -q "wtype args: -M shift -k Insert -m shift" $STUBLOG && ok "paste gesture sent after the copy" || bad "no paste gesture"
grep -q "paste-file" $STUBLOG && bad "Omarchy's paste-file script was used" || ok "Omarchy's paste-file script is not used"
: > $STUBLOG; chk "copy-only succeeds" 0 "$P/img-put.sh" --copy-only image/png "$STOCK/$H.png"
grep -q "wtype" $STUBLOG && bad "copy-only sent a paste gesture" || ok "copy-only sends no gesture"
# failures propagate and no gesture follows a failed copy
cp "$T/bin/wl-copy" "$T/wl-copy.ok"; printf '#!/bin/bash\nexit 1\n' > "$T/bin/wl-copy"
: > $STUBLOG; chk "failed wl-copy -> failure" 1 "$P/img-put.sh" image/png "$STOCK/$H.png"
grep -q "wtype" $STUBLOG && bad "gesture sent after a failed copy" || ok "no gesture after a failed copy"
chk "failed wl-copy (copy-only) -> failure" 1 "$P/img-put.sh" --copy-only image/png "$STOCK/$H.png"
cp "$T/wl-copy.ok" "$T/bin/wl-copy"
cp "$T/bin/wtype" "$T/wtype.ok"; printf '#!/bin/bash\nexit 3\n' > "$T/bin/wtype"
chk "failed wtype -> failure" 3 "$P/img-put.sh" image/png "$STOCK/$H.png"
cp "$T/wtype.ok" "$T/bin/wtype"
chk "mime text/plain refused" 1 "$P/img-put.sh" text/plain "$STOCK/$H.png"
chk "mime image/svg+xml refused" 1 "$P/img-put.sh" image/svg+xml "$STOCK/$H.png"
chk "file outside both folders refused" 1 "$P/img-put.sh" image/png "$T/outside.png"
chk "symlink refused" 1 "$P/img-put.sh" image/png "$STOCK/$(printf 'b%.0s' $(seq 1 64)).png"
chk "own images folder allowed" 0 "$P/img-put.sh" image/png "$S/images/$H.png"
mv "$STOCK" "$STOCK.gone"; mv $S/images $S/images.gone; chk "no folders at all -> nothing allowed" 1 "$P/img-put.sh" image/png "$T/outside.png"; mv "$STOCK.gone" "$STOCK"; mv $S/images.gone $S/images
mv "$STOCK" "$STOCK.real"; mkdir -p "$T/elsewhere"; printf 'x' > "$T/elsewhere/$H.png"; ln -s "$T/elsewhere" "$STOCK"
chk "stock folder is a symlink -> put refused" 1 "$P/img-put.sh" image/png "$STOCK/$H.png"
chk "stock folder is a symlink -> save refused" 1 "$P/img-save.sh" "$STOCK/$H.png" "$H.png"
rm "$STOCK"; mv "$STOCK.real" "$STOCK"
mv $S $S.real; mkdir -p "$T/elsewhere2"; ln -s "$S.real" "$S"
chk "state folder (parent of images) is a symlink -> put refused" 1 "$P/img-put.sh" image/png "$S/images/$H.png"
rm "$S"; mv $S.real $S
echo "---- more setup.sh and img-save.sh"
rm -rf "$HOME/.local/state/omarchy"; salt=$("$P/setup.sh"); rc=$?
[[ $rc == 0 && ${#salt} == 48 && -d $HOME/.local/state/omarchy/omapegui/images ]] && ok "setup creates a missing Omarchy base folder" || bad "setup without base (rc $rc)"
mkdir -p "$HOME/.local/state/omarchy/clipboard-images"; cp "$T/png.bin" "$STOCK/$H.png"
mv "$HOME/.local/state/omarchy" "$HOME/.local/state/omarchy.real"; ln -s "$HOME/.local/state/omarchy.real" "$HOME/.local/state/omarchy"
chk "base folder is a symlink -> setup refused" 3 "$P/setup.sh"
rm "$HOME/.local/state/omarchy"; mv "$HOME/.local/state/omarchy.real" "$HOME/.local/state/omarchy"
# a failing step makes setup fail: a state file that is a directory
mkdir $S/categories.json; chk "categories.json is a directory -> setup fails" 5 "$P/setup.sh"; rmdir $S/categories.json
# image destination that is a symlink to a directory is refused; mv -T never moves into it
mkdir -p "$T/dest-target"; ln -s "$T/dest-target" "$S/images/$H.png"
chk "destination is a symlink to a directory -> refused" 1 "$P/img-save.sh" "$STOCK/$H.png" "$H.png"
[[ -z $(ls -A "$T/dest-target") ]] && ok "nothing was moved into the symlink's target" || bad "file landed in the target"
rm "$S/images/$H.png"
mkdir "$S/images/$H.png"; chk "destination is a directory -> refused" 1 "$P/img-save.sh" "$STOCK/$H.png" "$H.png"; rmdir "$S/images/$H.png"
printf 'OLD' > "$S/images/$H.png"; chk "destination is an existing regular file -> replaced" 0 "$P/img-save.sh" "$STOCK/$H.png" "$H.png"
cmp -s "$S/images/$H.png" "$T/png.bin" && ok "replaced with the new copy" || bad "not replaced"
echo "---- setup.sh removes old temp files only"
"$P/setup.sh" >/dev/null
OLD=$(date -v-5M +%Y%m%d%H%M 2>/dev/null || date -d '5 minutes ago' +%Y%m%d%H%M)
mkdir -p "$T/outside"; echo precious > "$T/outside/target"
for d in "$S" "$S/images"; do
  echo a > "$d/.grab.old1"; echo a > "$d/.save.old2"; touch -t "$OLD" "$d/.grab.old1" "$d/.save.old2"
  echo a > "$d/.grab.new1"                       # too young
  echo a > "$d/.other.old3"; touch -t "$OLD" "$d/.other.old3"   # other name
  ln -s "$T/outside/target" "$d/.grab.link"      # a symlink with a temp name
done
echo a > "$S/images/keep.png"; touch -t "$OLD" "$S/images/keep.png"
"$P/setup.sh" >/dev/null; rc=$?
[[ $rc == 0 ]] && ok "setup still succeeds" || bad "setup rc $rc"
gone=1; for d in "$S" "$S/images"; do [[ -e $d/.grab.old1 || -e $d/.save.old2 ]] && gone=0; done
(( gone )) && ok "old .grab.* and .save.* files are removed from both folders" || bad "old temp files remain"
kept=1; for d in "$S" "$S/images"; do [[ -e $d/.grab.new1 && -e $d/.other.old3 && -L $d/.grab.link ]] || kept=0; done
(( kept )) && ok "young temp files, other names and symlinks are left alone" || bad "something else was removed"
[[ $(cat "$T/outside/target") == precious && -e $S/images/keep.png ]] && ok "nothing outside or unrelated was touched" || bad "collateral damage"
rm -f "$S"/.grab.* "$S"/.other.* "$S/images"/.grab.* "$S/images"/.other.* "$S/images/keep.png"
echo "---- grab.sh (stub wl-paste, hyprctl, timeout)"
"$P/setup.sh" >/dev/null
W="$T/wl"; mkdir -p "$W"
# GNU timeout is not on every machine; the stub only runs the command.
command -v timeout >/dev/null 2>&1 || { printf '#!/bin/bash\nsecs=$1; shift\nexec perl -e '"'"'alarm shift; exec @ARGV or exit 127'"'"' "${secs%%.*}" "$@"\n' > "$T/bin/timeout"; chmod +x "$T/bin/timeout"; }
cat > "$T/bin/wl-paste" <<'S'
#!/bin/bash
# State in $W: types, clip.text, clip.image_png, primary, events (one line per selection event).
W="$STUBDIR/wl"; primary=0; type=; watch=
while [[ $# -gt 0 ]]; do case $1 in -p) primary=1 ;; -l) list=1 ;; --version) ver=1 ;; -t | --type) type=$2; shift ;; --watch) shift; watch=1; break ;; esac; shift; done
if [[ ${ver:-0} == 1 ]]; then cat "$W/version" 2>/dev/null || echo "wl-paste (wl-clipboard) 2.3.0"; exit 0; fi
if [[ $watch == 1 && $primary == 1 ]]; then
  # PRIMARY watch: one event at start for the current selection (state nil when empty), more from pevents.
  echo $$ >> "$W/pids"
  cmd=("$@")
  launch() { local k=$1 f=$2 st; st=$(cat "$W/pstate.$k" 2>/dev/null || cat "$W/pstate" 2>/dev/null || echo data); [[ $f == /dev/null ]] && st=nil
    ( { [[ -f $W/pdelay.$k ]] && sleep "$(cat "$W/pdelay.$k")"; if [[ -f $W/pstall.$k ]]; then head -c $(( $(wc -c < "$f") / 2 )) "$f"; sleep 10; else cat "$f"; fi; } | CLIPBOARD_STATE=$st "${cmd[@]}" ) & echo $! >> "$W/pids"; }
  if [[ ! -f $W/nopevent ]]; then if [[ -s $W/primary ]]; then launch 1 "$W/primary"; else launch 1 /dev/null; fi; fi
  last=1
  while true; do
    n=$(wc -l < "$W/pevents" 2>/dev/null || echo 0); n=${n// /}
    while (( n + 1 > last )); do last=$((last+1)); f=$W/primary; [[ -f $W/pfeed.$last ]] && f=$W/pfeed.$last; launch $last "$f"; done
    sleep 0.03
  done
fi
if [[ $watch == 1 ]]; then
  echo $$ >> "$W/pids"
  # a watcher that takes its time to stop once asked to (cleanup must wait for it)
  [[ -f $W/stubborn ]] && trap 'sleep 1.5; exit 0' TERM
  last=0
  while true; do
    n=$(wc -l < "$W/events" 2>/dev/null || echo 0); n=${n// /}
    if (( n > last )); then
      for ((k=last+1; k<=n; k++)); do
        # the event's own data on the handler's stdin: the default type is text/plain, else text/html, else the first offered
        if [[ ! -f $W/feed.$k ]]; then
          if grep -qi '^text/plain' "$W/types" 2>/dev/null; then cat "$W/clip.text" > "$W/feed.$k" 2>/dev/null
          elif grep -qi '^text/html' "$W/types" 2>/dev/null; then cat "$W/clip.text_html" > "$W/feed.$k" 2>/dev/null
          else f=$(head -n1 "$W/types" 2>/dev/null); cat "$W/clip.${f//\//_}" > "$W/feed.$k" 2>/dev/null; fi
        fi
        st=$(cat "$W/state" 2>/dev/null || echo data)
        if [[ -f $W/concurrent ]]; then
          # handlers overlap; a delay holds back the launch (launchdelay.K) or the data on stdin (delay.K)
          ( [[ -f $W/launchdelay.$k ]] && sleep "$(cat "$W/launchdelay.$k")"
            { [[ -f $W/delay.$k ]] && sleep "$(cat "$W/delay.$k")"; if [[ -f $W/stall.$k ]]; then head -c $(( $(wc -c < "$W/feed.$k") / 2 )) "$W/feed.$k"; sleep 10; else cat "$W/feed.$k"; fi; } | CLIPBOARD_STATE=$st "$@" ) &
          echo $! >> "$W/pids"; sleep 0.05
        else
          echo 0 > "$W/hl.n"; echo on > "$W/hl.on"
          CLIPBOARD_STATE=$st "$@" < "$W/feed.$k"
          rm -f "$W/hl.on"
        fi
      done
      last=$n
    fi
    sleep 0.03
  done
fi
# a slow transfer: record this process and block (reads only, not the type list)
if [[ ${list:-0} != 1 && -f $W/slow ]]; then echo $$ >> "$W/pids"; exec sleep 30; fi
if [[ ${list:-0} == 1 ]]; then
  echo "list primary=$primary" >> "$W/list.log"
  # the offer can change while a handler (copy) or a read (primary) is under way: Nth call overrides
  if [[ $primary == 1 ]]; then k=$(cat "$W/pl.n" 2>/dev/null || echo 0); echo $((k+1)) > "$W/pl.n"; [[ -f $W/primary.types.$((k+1)) ]] && { cat "$W/primary.types.$((k+1))"; exit 0; }
  elif [[ -f $W/hl.on ]]; then k=$(cat "$W/hl.n"); echo $((k+1)) > "$W/hl.n"; [[ -f $W/types.h$((k+1)) ]] && { cat "$W/types.h$((k+1))"; exit 0; }; fi
fi
if [[ ${list:-0} == 1 ]]; then [[ $primary == 1 ]] && [[ -f $W/primary.types ]] && { cat "$W/primary.types"; exit 0; }; [[ $primary == 1 ]] && { [[ -s $W/primary ]] && echo text/plain; exit 0; }; [[ -s $W/types ]] && cat "$W/types" || exit 1; exit 0; fi
echo "read primary=$primary" >> "$W/read.log"
if [[ $primary == 1 ]]; then [[ -s $W/primary ]] && cat "$W/primary" || exit 1; exit 0; fi
case $type in text | text/plain) cat "$W/clip.text" 2>/dev/null || exit 1 ;; *) cat "$W/clip.${type//\//_}" 2>/dev/null || exit 1 ;; esac
S
cat > "$T/bin/hyprctl" <<'S'
#!/bin/bash
echo "hyprctl args: $*" >> "$STUBLOG"
W="$STUBDIR/wl"
# a blocked compositor call: record this process and block
if [[ -f $W/block ]]; then echo $$ >> "$W/pids"; exec sleep 30; fi
case $* in
  *activewindow*)
    n=$(cat "$W/active.n" 2>/dev/null || echo 0); echo $((n+1)) > "$W/active.n"
    # the focused window: the first answer is the inspected one, later ones can differ
    if [[ -f $W/active.switch && $n -ge $(cat "$W/active.switch") ]]; then addr=0xBBBB; else addr=0xAAAA; fi
    printf '{\n    "address": "%s",\n    "class": "x",\n    "xwayland": false\n}\n' "$addr" ;;
  *'state = "down"'*)
    # a failed key-down still lets some unrelated clipboard event through (ClipSync, another app)
    if [[ -f $W/fail.down ]]; then echo x >> "$W/events"; echo "error: no such window"; else echo ok; fi ;;
  *'state = "up"'*)
    # the target window receives Ctrl+C: its selection event, with new content if the test set some
    if [[ $* == *"address:0xAAAA"* ]]; then
      [[ -f $W/after ]] && cp "$W/after" "$W/clip.text"
      [[ -f $W/after.types ]] && cp "$W/after.types" "$W/types"
      [[ -f $W/after.image ]] && cp "$W/after.image" "$W/clip.image_png"
      [[ -f $W/after.state ]] && cp "$W/after.state" "$W/state"
      [[ ! -f $W/no-event ]] && echo x >> "$W/events"
      [[ -f $W/burst ]] && echo x >> "$W/events"
    fi
    if [[ -f $W/fail.up.once ]]; then rm -f "$W/fail.up.once"; echo "error: dispatch failed"
    elif [[ -f $W/fail.up ]]; then echo "error: dispatch failed"; else echo ok; fi ;;
esac
exit 0
S
chmod +x "$T/bin/wl-paste" "$T/bin/hyprctl"
reset_wl() { rm -f "$W"/*; : > $STUBLOG; }
leftover() { ls "$XDG_RUNTIME_DIR" | grep -c omapegui-grab; }

reset_wl; printf 'text/plain\n' > "$W/types"; printf 'old clip' > "$W/clip.text"; printf 'highlighted' > "$W/primary"
out=$("$P/grab.sh" primary); [[ $out == $'OMAPEGUI-GRAB kind=text src=primary\nhighlighted' ]] && ok "primary: header then the highlighted text" || { bad "primary"; echo "$out"; }
grep -q "hyprctl" $STUBLOG && bad "primary must not send Ctrl+C" || ok "primary: no key sent, window not even asked"
[[ $(leftover) == 0 ]] && ok "primary: no temp file left" || bad "temp left"

reset_wl; printf '  \n' > "$W/primary"; out=$("$P/grab.sh" primary); [[ $out == "OMAPEGUI-GRAB kind=none reason=empty" ]] && ok "blank or empty PRIMARY -> none (empty)" || { bad "blank"; echo "$out"; }

# byte cap: a 2 MiB selection is rejected, and no big temp file is left
reset_wl; head -c 2097152 /dev/zero | tr '\0' 'a' > "$W/primary"
out=$("$P/grab.sh" primary); [[ $out == "OMAPEGUI-GRAB kind=none reason=toolarge" ]] && ok "2 MiB selection -> Too large" || { bad "toolarge"; echo "${out:0:80}"; }
[[ $(leftover) == 0 ]] && ok "no temp file left after an oversized transfer" || bad "temp left after oversize"
# the transfer itself is cut at the limit plus one byte before it reaches a file
reset_wl; head -c 2097152 /dev/zero | tr '\0' 'a' > "$W/primary"
CAP=$(cat > "$T/capcheck.sh" <<'S'
#!/bin/bash
# a tmp wrapper that records the largest file the helper ever created in the runtime dir
max=0; while true; do for f in "$XDG_RUNTIME_DIR"/omapegui-grab.* "$XDG_RUNTIME_DIR"/omapegui-grab-ev.*/e.*/dat; do [[ -f $f ]] && { z=$(wc -c < "$f"); (( z > max )) && { max=$z; echo $max > "$STUBDIR/maxsize"; }; }; done; sleep 0.005; done
S
echo ok)
bash "$T/capcheck.sh" & CAPPID=$!
"$P/grab.sh" primary >/dev/null; sleep 0.1; kill $CAPPID 2>/dev/null; wait $CAPPID 2>/dev/null
mx=$(cat "$T/maxsize" 2>/dev/null || echo 0)
(( mx <= 1048577 )) && ok "the temp file never held more than limit+1 bytes (saw $mx)" || bad "temp file grew to $mx"

# copy mode: Ctrl+C to the inspected window; the clipboard counts only if it was replaced
reset_wl; printf 'text/plain\n' > "$W/types"; printf 'old clip' > "$W/clip.text"; echo x > "$W/events"; printf 'new selection' > "$W/after"; printf 'text/plain\n' > "$W/after.types"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == $'OMAPEGUI-GRAB kind=text src=copied\nnew selection' ]] && ok "copy: the clipboard was replaced, so it is used" || { bad "copy changed"; echo "$out"; }
grep -q 'mods = "CTRL", key = "C", state = "down", window = "address:0xAAAA"' $STUBLOG && grep -q 'state = "up", window = "address:0xAAAA"' $STUBLOG && ok "copy: both halves of Ctrl+C go to the inspected window by address" || { bad "ctrl-c keys"; cat $STUBLOG; }

reset_wl; printf 'text/plain\n' > "$W/types"; printf 'same' > "$W/clip.text"; echo x > "$W/events"; touch "$W/no-event"; printf 'from primary' > "$W/primary"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=unchanged" ]] && ok "copy: clipboard not replaced -> Nothing new copied, PRIMARY is not used" || { bad "unchanged"; echo "$out"; }

reset_wl; printf 'text/plain\n' > "$W/types"; printf 'same' > "$W/clip.text"; echo x > "$W/events"; printf 'same' > "$W/after"; printf 'text/plain\n' > "$W/after.types"; printf 'stale primary' > "$W/primary"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == $'OMAPEGUI-GRAB kind=text src=copied\nsame' ]] && ok "copy: an identical re-copy still counts as new (the offer was replaced)" || { bad "identical recopy"; echo "$out"; }

# focus changed between inspection and dispatch: abort, no key sent
reset_wl; printf 'text/plain\n' > "$W/types"; printf 'x' > "$W/clip.text"; echo x > "$W/events"; echo 1 > "$W/active.switch"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=changed" ]] && ok "focus moved to another window before the key: aborted" || { bad "focus change"; echo "$out"; }
grep -q 'send_key_state' $STUBLOG && bad "a key was sent after focus changed" || ok "no key was sent after focus changed"
# focus already elsewhere at the start
reset_wl; echo 0 > "$W/active.switch"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=changed" ]] && grep -qv send_key_state $STUBLOG && ok "target not focused at all: nothing sent" || bad "unfocused target"
chk "copy needs a window address" 2 "$P/grab.sh" copy
chk "copy refuses a bad address" 2 "$P/grab.sh" copy notanaddress

# images: staged under their hash, private, over the cap rejected
png() { printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\0\x40\0\0\0\x40\x08\x02\0\0\0%s' "${1:-}"; }
reset_wl; printf 'image/png\n' > "$W/types"; png PNGBYTES > "$W/clip.image_png"; echo x > "$W/events"; png PNGBYTES2 > "$W/after.image"
out=$("$P/grab.sh" copy 0xAAAA); name=$(png PNGBYTES2 | sha256sum | cut -d' ' -f1).png
[[ $out == "OMAPEGUI-GRAB kind=image src=copied mime=image/png name=$name width=64 height=64 preview=ok" ]] && cmp -s <(png PNGBYTES2) "$S/images/$name" && ok "an image on the clipboard is saved under its hash" || { bad "image grab"; echo "$out"; }
[[ $(stat -c %a "$S/images/$name" 2>/dev/null || stat -f %Lp "$S/images/$name") == 600 ]] && ok "image file is private (0600)" || bad "image mode"
reset_wl; printf 'image/png\n' > "$W/types"; { png; head -c 9437184 /dev/zero; } > "$W/clip.image_png"; echo x > "$W/events"; touch "$W/after.types"; printf 'image/png\n' > "$W/after.types"; cp "$W/clip.image_png" "$W/after.image"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=toolarge" ]] && ok "a 9 MiB image -> Too large" || { bad "image toolarge"; echo "$out"; }
[[ $(leftover) == 0 ]] && ok "no temp files left after copy mode" || bad "temp left after copy"
chk "bad mode refused" 2 "$P/grab.sh" nonsense

echo "---- grab.sh: sensitive selections are never read, previewed or saved"
HINT=x-kde-passwordManagerHint
nimg() { ls -A "$S/images" | wc -l | tr -d ' '; }
reads() { [[ -f $W/read.log ]] && wc -l < "$W/read.log" | tr -d ' ' || echo 0; }
# (a) an ordinary selection still comes through, and is listed before it is read
reset_wl; printf 'highlighted' > "$W/primary"
out=$("$P/grab.sh" primary); [[ $out == $'OMAPEGUI-GRAB kind=text src=primary\nhighlighted' ]] && ok "ordinary PRIMARY text still works" || { bad "ordinary primary"; echo "$out"; }
# (b) the hint in the clipboard (copy mode)
reset_wl; n0=$(nimg); printf 'text/plain\n' > "$W/types"; printf 'old' > "$W/clip.text"; printf 'hunter2' > "$W/after"; printf 'text/plain\n%s\n' "$HINT" > "$W/after.types"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=sensitive" ]] && ok "hint in the clipboard -> reason=sensitive" || { bad "clipboard hint"; echo "$out"; }
[[ $(reads) == 0 && $(leftover) == 0 ]] && ok "clipboard with the hint: nothing read through wl-paste, no temp file left" || bad "clipboard hint leftovers"
# (e) a sensitive image: nothing in the images folder
reset_wl; printf 'image/png\n' > "$W/types"; printf 'PNGBYTES' > "$W/clip.image_png"; png SECRETPNG > "$W/after.image"; printf 'image/png\n%s\n' "$HINT" > "$W/after.types"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=sensitive" && $(nimg) == $n0 ]] && ok "a sensitive image is refused and nothing is written to the images folder" || { bad "sensitive image"; echo "$out"; }
[[ $(leftover) == 0 ]] && ok "sensitive image: no temp file left" || bad "temp left (image)"
# (c) PRIMARY is bound to its own event: no listing, no separate read
reset_wl; printf 'highlighted' > "$W/primary"
out=$("$P/grab.sh" primary); [[ $out == $'OMAPEGUI-GRAB kind=text src=primary\nhighlighted' ]] && ok "PRIMARY: the event's own data is returned" || { bad "primary event"; echo "$out"; }
[[ ! -f $W/list.log && $(reads) == 0 ]] && ok "PRIMARY: no separate type listing and no separate read" || bad "PRIMARY did a separate listing or read"
reset_wl; printf 'hunter2' > "$W/primary"; printf 'sensitive' > "$W/pstate"
out=$("$P/grab.sh" primary); [[ $out == "OMAPEGUI-GRAB kind=none reason=sensitive" ]] && ok "PRIMARY event with CLIPBOARD_STATE=sensitive -> reason=sensitive" || { bad "primary sensitive"; echo "$out"; }
[[ $(leftover) == 0 ]] && ok "PRIMARY sensitive: no temp file left" || bad "temp left (primary sensitive)"
for st in nil clear; do
  reset_wl; printf 'x' > "$W/primary"; printf '%s' "$st" > "$W/pstate"
  out=$("$P/grab.sh" primary); [[ $out == "OMAPEGUI-GRAB kind=none reason=empty" ]] && ok "PRIMARY event with state $st -> empty" || { bad "primary $st"; echo "$out"; }
done
reset_wl; : > "$W/primary"
out=$("$P/grab.sh" primary); [[ $out == "OMAPEGUI-GRAB kind=none reason=empty" ]] && ok "nothing selected in PRIMARY -> empty" || { bad "primary nothing"; echo "$out"; }
reset_wl; printf 'x' > "$W/primary"; touch "$W/nopevent"
out=$("$P/grab.sh" primary); [[ $out == "OMAPEGUI-GRAB kind=none reason=empty" ]] && ok "no PRIMARY event at all -> empty" || { bad "primary no event"; echo "$out"; }
reset_wl; printf 'first' > "$W/primary"; echo 0.8 > "$W/pdelay.1"; printf 'second' > "$W/pfeed.2"
( sleep 0.4; echo x >> "$W/pevents" ) & out=$("$P/grab.sh" primary); wait
[[ $out == "OMAPEGUI-GRAB kind=none reason=changed" ]] && ok "a second PRIMARY event before the verdict was read -> changed" || { bad "primary second event"; echo "$out"; }
[[ $(leftover) == 0 ]] && ok "no temp file or folder left after two PRIMARY events" || bad "temp left (primary two)"
reset_wl; printf 'bin\000ary' > "$W/primary"
out=$("$P/grab.sh" primary); [[ $out == "OMAPEGUI-GRAB kind=none reason=empty" ]] && ok "binary data in PRIMARY is not text -> empty" || { bad "primary binary"; echo "$out"; }
reset_wl; printf 'text/plain\n' > "$W/types"; printf 'old' > "$W/clip.text"; printf 'pw' > "$W/after"; printf 'text/plain\n' > "$W/after.types"
printf 'text/plain\n' > "$W/types.h1"; printf 'text/plain\n%s\n' "$HINT" > "$W/types.h2"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=sensitive" ]] && ok "copy: offer turned sensitive during the handler's read -> refused" || { bad "copy flip"; echo "$out"; }
reset_wl; printf 'text/plain\n' > "$W/types"; printf 'old' > "$W/clip.text"; printf 'pw' > "$W/after"; printf 'text/plain\n' > "$W/after.types"
printf 'text/plain\n' > "$W/types.h1"; printf 'text/plain\ntext/html\n' > "$W/types.h2"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=changed" ]] && ok "copy: offer replaced during the handler's read -> changed" || { bad "copy changed"; echo "$out"; }
[[ $(leftover) == 0 ]] && ok "no temp file left after a discarded copy event" || bad "temp left (copy flip)"
# (d) the event's own CLIPBOARD_STATE decides whether any data is taken
reset_wl; printf 'text/plain\n' > "$W/types"; printf 'old' > "$W/clip.text"; printf 'pw' > "$W/after"; printf 'text/plain\n' > "$W/after.types"; printf 'sensitive' > "$W/after.state"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=sensitive" ]] && ok "CLIPBOARD_STATE=sensitive -> reason=sensitive" || { bad "state sensitive"; echo "$out"; }
[[ $(wc -l < "$W/list.log" | tr -d ' ') == 1 && $(reads) == 0 ]] && ok "state sensitive: the handler took no data and did not even list types" || bad "handler touched the selection: $(cat "$W/list.log")"
for st in clear nil; do
  reset_wl; printf 'text/plain\n' > "$W/types"; printf 'old' > "$W/clip.text"; printf 'x' > "$W/after"; printf 'text/plain\n' > "$W/after.types"; printf '%s' "$st" > "$W/after.state"
  out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=empty" ]] && ok "CLIPBOARD_STATE=$st -> no data taken" || { bad "state $st"; echo "$out"; }
done
reset_wl; printf 'text/plain\n' > "$W/types"; printf 'old' > "$W/clip.text"; printf 'new' > "$W/after"; printf 'text/plain\n' > "$W/after.types"; printf 'data' > "$W/after.state"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == $'OMAPEGUI-GRAB kind=text src=copied\nnew' ]] && ok "CLIPBOARD_STATE=data -> the event's own data is used" || { bad "state data"; echo "$out"; }
# the data is the event's, not a later read: the clipboard changing after the event cannot change what is returned
reset_wl; printf 'text/plain\n' > "$W/types"; printf 'old' > "$W/clip.text"; printf 'event data' > "$W/after"; printf 'text/plain\n' > "$W/after.types"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == $'OMAPEGUI-GRAB kind=text src=copied\nevent data' ]] && ok "copy: the text is what the event delivered" || { bad "event data"; echo "$out"; }
[[ $(leftover) == 0 ]] && ok "copy: no temp file or event folder left" || bad "temp left (copy)"
# an identical re-copy with an initial event present still counts as new
reset_wl; printf 'text/plain\n' > "$W/types"; printf 'same' > "$W/clip.text"; echo x > "$W/events"; printf 'same' > "$W/after"; printf 'text/plain\n' > "$W/after.types"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == $'OMAPEGUI-GRAB kind=text src=copied\nsame' ]] && ok "copy: identical re-copy still counted with the new handler" || { bad "recopy"; echo "$out"; }

echo "---- grab.sh: deadlines and termination leave nothing behind"
alive() { local p; for p in $(cat "$W/pids" 2>/dev/null); do kill -0 "$p" 2>/dev/null && return 0; done; return 1; }
settle_check() { sleep 0.6; if alive; then bad "$1: a child survived"; else ok "$1: no watcher or child survives"; fi; [[ $(ls "$XDG_RUNTIME_DIR" | grep -c omapegui-grab) == 0 ]] && ok "$1: no temp file remains" || bad "$1: temp file left"; }
# 1. TERM in the middle of a slow primary transfer
reset_wl; : > "$W/pids"; echo 30 > "$W/pdelay.1"; printf 'x' > "$W/primary"
"$P/grab.sh" primary >/dev/null 2>&1 & gp=$!; sleep 0.8; kill -TERM $gp; wait $gp 2>/dev/null
settle_check "TERM during a slow transfer"
# 2. TERM while hyprctl is blocked (copy mode)
reset_wl; : > "$W/pids"; touch "$W/block"
"$P/grab.sh" copy 0xAAAA >/dev/null 2>&1 & gp=$!; sleep 0.8; kill -TERM $gp; wait $gp 2>/dev/null
settle_check "TERM while hyprctl is blocked"
# 3. TERM during a slow image transfer with the watcher running
reset_wl; : > "$W/pids"; printf 'image/png\n' > "$W/types"; printf 'PNG' > "$W/clip.image_png"; echo x > "$W/events"; touch "$W/slow"; printf 'image/png\n' > "$W/after.types"; printf 'PNG2' > "$W/after.image"
"$P/grab.sh" copy 0xAAAA >/dev/null 2>&1 & gp=$!; sleep 1.6; kill -TERM $gp; wait $gp 2>/dev/null
grep -qc . "$W/pids" && ok "the watcher was running when the signal came ($(wc -l < "$W/pids" | tr -d ' ') recorded)" || bad "watcher never started"
settle_check "TERM with the watcher running"
# 4. no signal at all: the inner deadline ends the helper by itself
reset_wl; : > "$W/pids"; echo 30 > "$W/pdelay.1"; printf 'x' > "$W/primary"
start=$(date +%s); OMAPEGUI_GRAB_DEADLINE=1 "$P/grab.sh" primary >/dev/null 2>&1 & gp=$!
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do kill -0 $gp 2>/dev/null || break; sleep 0.25; done
kill -0 $gp 2>/dev/null && { bad "the helper did not end by itself"; kill -9 $gp; } || ok "the inner deadline ended the helper by itself ($(( $(date +%s) - start )) s)"
settle_check "inner deadline"
# 5. the deadline timer's TERM arrives while cleanup is waiting for a slow-to-stop watcher
reset_wl; : > "$W/pids"; printf 'text/plain\n' > "$W/types"; printf 'same' > "$W/clip.text"; echo x > "$W/events"; touch "$W/no-event" "$W/stubborn"
OMAPEGUI_GRAB_DEADLINE=1 "$P/grab.sh" copy 0xAAAA >/dev/null 2>&1 & gp=$!
sleep 0.5; kill -TERM $gp          # cleanup starts, then waits ~1.5 s for the stubborn watcher
sleep 0.2; kill -TERM $gp          # a second TERM from outside, during cleanup
for i in $(seq 1 24); do kill -0 $gp 2>/dev/null || break; sleep 0.25; done   # the timer fires at 1 s, also during cleanup
kill -0 $gp 2>/dev/null && { bad "the helper is still running"; kill -9 $gp; } || ok "cleanup finished despite TERMs (outside, and the deadline timer's) arriving while it ran"
settle_check "TERM during cleanup"
rm -f "$W/stubborn"

echo "---- grab.sh: offers, pairing, version gate, slow transfers"
setcopy() { reset_wl; printf '%s\n' "$1" > "$W/types"; printf '%s\n' "$1" > "$W/after.types"; printf 'old' > "$W/clip.text"; }
# browser-style offer: text/html next to image/png has no plain text and mixes text with an image -> empty
setcopy $'text/html\nimage/png'; printf '<img src=x>' > "$W/clip.text_html"; png BROWSERPNG > "$W/clip.image_png"; png BROWSERPNG > "$W/after.image"
n0=$(nimg); out=$("$P/grab.sh" copy 0xAAAA)
[[ $out == "OMAPEGUI-GRAB kind=none reason=empty" && $(nimg) == $n0 ]] && ok "browser offer (text/html + image/png): refused, nothing staged" || { bad "browser offer"; echo "$out"; }
# screenshot-style offer: image/png only
setcopy 'image/png'; png SHOTPNG > "$W/after.image"
out=$("$P/grab.sh" copy 0xAAAA); name=$(png SHOTPNG | sha256sum | cut -d' ' -f1).png
[[ $out == "OMAPEGUI-GRAB kind=image src=copied mime=image/png name=$name width=64 height=64 preview=ok" ]] && ok "screenshot offer (image/png only): saved" || { bad "screenshot offer"; echo "$out"; }
# a payload that is not what the offer claims is refused
setcopy 'image/png'; printf 'GIF89a-not-a-png' > "$W/clip.image_png"; printf 'GIF89a-not-a-png' > "$W/after.image"
n0=$(nimg); out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=changed" && $(nimg) == $n0 ]] && ok "image/png offer with GIF bytes: refused (changed), nothing staged" || { bad "magic mismatch"; echo "$out"; }
setcopy 'image/jpeg'; png NOTJPEG > "$W/clip.image_jpeg"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=changed" ]] && ok "image/jpeg offer with PNG bytes: refused" || { bad "magic mismatch 2"; echo "$out"; }
setcopy 'image/webp'; printf 'RIFF1234WAVEfmt ' > "$W/clip.image_webp"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=changed" ]] && ok "image/webp offer with RIFF/WAVE bytes: refused" || { bad "magic mismatch 3"; echo "$out"; }
# an offer whose first type is not an allowed image type is not read as an image
setcopy $'application/x-foo\nimage/png'; png X > "$W/clip.image_png"; printf 'foo' > "$W/clip.application_x-foo"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=empty" ]] && ok "first offered type not an image: refused" || { bad "first type"; echo "$out"; }
# file manager: uri-list and plain text: text wins
setcopy $'text/uri-list\ntext/plain\nx-special/gnome-copied-files'; printf 'file:///home/a/b.txt' > "$W/after"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == $'OMAPEGUI-GRAB kind=text src=copied\nfile:///home/a/b.txt' ]] && ok "file-manager offer: the text is used" || { bad "file manager offer"; echo "$out"; }
# text and an image together: text wins
setcopy $'text/plain\nimage/png'; printf 'caption' > "$W/after"; printf 'PNGX' > "$W/after.image"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == $'OMAPEGUI-GRAB kind=text src=copied\ncaption' ]] && ok "text next to an image: text wins as before" || { bad "text+image"; echo "$out"; }
# text/html alone is not an image and not plain text
setcopy 'text/html'; printf '<b>x</b>' > "$W/clip.text_html"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=empty" ]] && ok "text/html alone: nothing to save" || { bad "html only"; echo "$out"; }
# text-only offer
setcopy 'text/plain'; printf 'just text' > "$W/after"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == $'OMAPEGUI-GRAB kind=text src=copied\njust text' ]] && ok "text-only offer" || { bad "text only"; echo "$out"; }
# the event delivered text, but the selection listed afterwards is another one
setcopy 'text/plain'; printf 'text of the event' > "$W/after"; printf 'application/x-foo\n' > "$W/types.h1"; printf 'application/x-foo\n' > "$W/types.h2"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=empty" ]] && ok "types changed to another selection between event and listing: the event's text is not used" || { bad "other selection"; echo "$out"; }
setcopy 'text/plain'; printf 'text of the event' > "$W/after"; printf 'text/plain\n%s\n' "$HINT" > "$W/types.h1"; printf 'text/plain\n%s\n' "$HINT" > "$W/types.h2"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=sensitive" ]] && ok "the selection became sensitive before the listing: refused" || { bad "sensitive before listing"; echo "$out"; }

# two handlers overlapping and finishing out of order: the verdict goes with its own data
setcopy 'text/plain'; touch "$W/concurrent" "$W/burst"; printf 'first' > "$W/feed.1"; printf 'second' > "$W/feed.2"; echo 1 > "$W/delay.2"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == $'OMAPEGUI-GRAB kind=text src=copied\nsecond' ]] && ok "the newest event's verdict is paired with its own (slower) data" || { bad "out of order A"; echo "$out"; }
setcopy 'text/plain'; touch "$W/concurrent" "$W/burst"; printf 'first' > "$W/feed.1"; printf 'second' > "$W/feed.2"; echo 1 > "$W/delay.1"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == $'OMAPEGUI-GRAB kind=text src=copied\nsecond' ]] && ok "an older, slower handler never supplies the newest event's data" || { bad "out of order B"; echo "$out"; }
# a newer event begins while the verdict is being read: not about the current selection
setcopy 'text/plain'; touch "$W/concurrent" "$W/burst"; printf 'first' > "$W/feed.1"; printf 'second' > "$W/feed.2"; echo 0.8 > "$W/delay.1"; echo 0.4 > "$W/launchdelay.2"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=changed" ]] && ok "more events started after the verdict's event -> changed" || { bad "newer event"; echo "$out"; }
[[ $(leftover) == 0 ]] && ok "no temp file or folder left after overlapping handlers" || bad "temp left (overlap)"

# the version gate
for v in "wl-paste (wl-clipboard) 2.2.1" "wl-paste 2.0" "no version here" ""; do
  setcopy 'text/plain'; printf '%s\n' "$v" > "$W/version"; printf 'new' > "$W/after"
  out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=unsupported" ]] && ok "version [$v] -> unsupported" || { bad "version [$v]"; echo "$out"; }
  [[ $(reads) == 0 && ! -f $W/list.log ]] && ! grep -q send_key_state "$STUBLOG" && ok "version [$v]: nothing read, listed or sent" || bad "version [$v]: the helper went on"
done
for v in "wl-paste (wl-clipboard) 2.3.0" "wl-paste 2.10.1" "wl-paste 3.0.0"; do
  setcopy 'text/plain'; printf '%s\n' "$v" > "$W/version"; printf 'new' > "$W/after"
  out=$("$P/grab.sh" copy 0xAAAA); [[ $out == $'OMAPEGUI-GRAB kind=text src=copied\nnew' ]] && ok "version [$v] -> copy mode works" || { bad "version [$v]"; echo "$out"; }
done
setcopy 'text/plain'; printf '%s\n' "wl-paste 2.2.1" > "$W/version"; printf 'highlighted' > "$W/primary"
out=$("$P/grab.sh" primary); [[ $out == "OMAPEGUI-GRAB kind=none reason=unsupported" && $(reads) == 0 ]] && ok "PRIMARY on wl-clipboard 2.2.1 -> unsupported, nothing read" || { bad "primary on old version"; echo "$out"; }

# a slow transfer (about 2 s) is waited for, not reported as nothing new
setcopy 'text/plain'; touch "$W/concurrent"; printf 'a slow selection' > "$W/feed.1"; echo 2 > "$W/delay.1"
start=$(date +%s); out=$("$P/grab.sh" copy 0xAAAA); el=$(( $(date +%s) - start ))
[[ $out == $'OMAPEGUI-GRAB kind=text src=copied\na slow selection' ]] && ok "a transfer of about 2 s still delivers (took $el s)" || { bad "slow transfer"; echo "$out"; }

# TERM while a handler is running: no child, no folder
setcopy 'text/plain'; : > "$W/pids"; touch "$W/concurrent"; printf 'x' > "$W/feed.1"; echo 10 > "$W/delay.1"
"$P/grab.sh" copy 0xAAAA >/dev/null 2>&1 & gp=$!; sleep 1.2
pgrep -f omapegui-grab-ev >/dev/null && ok "a handler was running when the signal came" || bad "no handler was running"
kill -TERM $gp; wait $gp 2>/dev/null
settle_check "TERM during a handler run"
pgrep -f omapegui-grab-ev >/dev/null && bad "a handler process survives" || ok "no handler process survives"

echo "---- grab.sh: a stalled or failed read is never a complete one"
export OMAPEGUI_GRAB_READ_TIMEOUT=1
setcopy 'text/plain'; touch "$W/concurrent"; printf 'a long selection whose owner stalls half way through the transfer' > "$W/feed.1"; touch "$W/stall.1"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=changed" ]] && ok "copy: a text transfer that stalls -> changed, no truncated clip" || { bad "stalled text"; echo "$out"; }
[[ $(leftover) == 0 ]] && ok "stalled text: no partial file kept" || bad "partial file left (text)"
setcopy 'image/png'; touch "$W/concurrent"; { png; head -c 4000 /dev/zero | tr '\0' 'z'; } > "$W/feed.1"; touch "$W/stall.1"; n0=$(nimg)
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=changed" && $(nimg) == $n0 ]] && ok "copy: an image transfer that stalls (signature already valid) -> changed, nothing staged" || { bad "stalled image"; echo "$out"; }
[[ $(leftover) == 0 ]] && ok "stalled image: no partial file kept" || bad "partial file left (image)"
reset_wl; printf 'a long highlighted text that stalls in the middle of the transfer' > "$W/primary"; touch "$W/pstall.1"
out=$("$P/grab.sh" primary); [[ $out == "OMAPEGUI-GRAB kind=none reason=changed" ]] && ok "PRIMARY: a stalled transfer -> changed" || { bad "stalled primary"; echo "$out"; }
[[ $(leftover) == 0 ]] && ok "stalled PRIMARY: no partial file kept" || bad "partial file left (primary)"
unset OMAPEGUI_GRAB_READ_TIMEOUT
# binary payload labelled as text (an image event replaced by a text offer before the listing)
setcopy 'text/plain'; printf 'bin\000ary' > "$W/after"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=changed" ]] && ok "copy: a NUL byte in a text payload -> changed" || { bad "binary as text"; echo "$out"; }

echo "---- grab.sh clipboard: what is on the clipboard now, no keystroke"
setclip() { reset_wl; printf '%s\n' "$1" > "$W/types"; echo x > "$W/events"; }   # the watcher's initial event is the current content
setclip 'text/plain'; printf 'on the clipboard' > "$W/clip.text"
out=$("$P/grab.sh" clipboard); [[ $out == $'OMAPEGUI-GRAB kind=text src=clipboard\non the clipboard' ]] && ok "clipboard: ordinary text, labelled src=clipboard" || { bad "clipboard text"; echo "$out"; }
grep -q hyprctl "$STUBLOG" && bad "clipboard mode touched the compositor" || ok "clipboard: no keystroke, no focus check, window not even asked"
[[ $(leftover) == 0 ]] && ok "clipboard: no temp file or folder left" || bad "temp left (clipboard)"
setclip $'text/plain\nx-kde-passwordManagerHint'; printf 'hunter2' > "$W/clip.text"; printf 'sensitive' > "$W/state"
out=$("$P/grab.sh" clipboard); [[ $out == "OMAPEGUI-GRAB kind=none reason=sensitive" ]] && ok "clipboard: CLIPBOARD_STATE=sensitive -> sensitive" || { bad "clipboard sensitive"; echo "$out"; }
setclip $'text/plain\nx-kde-passwordManagerHint'; printf 'hunter2' > "$W/clip.text"
out=$("$P/grab.sh" clipboard); [[ $out == "OMAPEGUI-GRAB kind=none reason=sensitive" ]] && ok "clipboard: the hint in the listing -> sensitive" || { bad "clipboard hint"; echo "$out"; }
n0=$(nimg)
setclip 'image/png'; png CLIPPNG > "$W/clip.image_png"; name=$(png CLIPPNG | sha256sum | cut -d' ' -f1).png
out=$("$P/grab.sh" clipboard); [[ $out == "OMAPEGUI-GRAB kind=image src=clipboard mime=image/png name=$name width=64 height=64 preview=ok" ]] && ok "clipboard: an image-only offer with matching bytes is accepted" || { bad "clipboard image"; echo "$out"; }
setclip $'text/html\nimage/png'; printf '<img>' > "$W/clip.text_html"; png CLIPPNG2 > "$W/clip.image_png"
out=$("$P/grab.sh" clipboard); [[ $out == "OMAPEGUI-GRAB kind=none reason=empty" ]] && ok "clipboard: text/html plus image refused" || { bad "clipboard html+image"; echo "$out"; }
setclip 'image/png'; printf 'GIF89a-not-a-png' > "$W/clip.image_png"
out=$("$P/grab.sh" clipboard); [[ $out == "OMAPEGUI-GRAB kind=none reason=changed" ]] && ok "clipboard: image offer with the wrong bytes refused" || { bad "clipboard magic"; echo "$out"; }
setclip 'text/plain'; printf 'x' > "$W/clip.text"; printf 'nil' > "$W/state"
out=$("$P/grab.sh" clipboard); [[ $out == "OMAPEGUI-GRAB kind=none reason=empty" ]] && ok "clipboard: empty clipboard (state nil) -> empty" || { bad "clipboard empty"; echo "$out"; }
reset_wl; out=$("$P/grab.sh" clipboard); [[ $out == "OMAPEGUI-GRAB kind=none reason=empty" ]] && ok "clipboard: no event at all -> empty" || { bad "clipboard no event"; echo "$out"; }
export OMAPEGUI_GRAB_READ_TIMEOUT=1
setclip 'text/plain'; touch "$W/concurrent"; printf 'a long clipboard text whose owner stalls half way through' > "$W/feed.1"; touch "$W/stall.1"
out=$("$P/grab.sh" clipboard); [[ $out == "OMAPEGUI-GRAB kind=none reason=changed" ]] && ok "clipboard: a stalled read -> changed, nothing truncated" || { bad "clipboard stall"; echo "$out"; }
unset OMAPEGUI_GRAB_READ_TIMEOUT
setclip 'text/plain'; printf 'bin\000ary' > "$W/clip.text"
out=$("$P/grab.sh" clipboard); [[ $out == "OMAPEGUI-GRAB kind=none reason=changed" ]] && ok "clipboard: NUL bytes in text -> changed" || { bad "clipboard NUL"; echo "$out"; }
setclip 'text/plain'; printf 'x' > "$W/clip.text"; printf 'wl-paste 2.2.1\n' > "$W/version"
out=$("$P/grab.sh" clipboard); [[ $out == "OMAPEGUI-GRAB kind=none reason=unsupported" ]] && ok "clipboard: old wl-clipboard -> unsupported" || { bad "clipboard version"; echo "$out"; }
setclip 'text/plain'; printf 'first' > "$W/clip.text"; printf 'second' > "$W/feed.2"; echo x >> "$W/events"; echo 0.5 > "$W/delay.1"; touch "$W/concurrent"
out=$("$P/grab.sh" clipboard); [[ $out == "OMAPEGUI-GRAB kind=none reason=changed" ]] && ok "clipboard: a second event before the verdict -> changed" || { bad "clipboard second event"; echo "$out"; }
[[ $(leftover) == 0 ]] && ok "clipboard: nothing left behind after all of the above" || bad "temp left (clipboard cases)"

echo "---- grab.sh copy: a failed key dispatch never uses an event"
setcopy 'text/plain'; printf 'unrelated clipboard item' > "$W/after"; touch "$W/fail.down"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=failed" ]] && ok "key down fails -> failed, the unrelated event is not used" || { bad "down fails"; echo "$out"; }
grep -q 'state = "up"' "$STUBLOG" && bad "key up was sent after a failed key down" || ok "key down failed: nothing is held, so no key up is needed or sent"
setcopy 'text/plain'; printf 'unrelated clipboard item' > "$W/after"; touch "$W/fail.up"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=failed" ]] && ok "key up fails -> failed, the event is not used" || { bad "up fails"; echo "$out"; }
[[ $(grep -c 'state = "up"' "$STUBLOG") == 2 ]] && ok "an accepted down and a failing up: the up is retried once, then failed" || bad "up attempts: $(grep -c 'state = "up"' "$STUBLOG")"
setcopy 'text/plain'; printf 'real copy' > "$W/after"; touch "$W/fail.up.once"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == $'OMAPEGUI-GRAB kind=text src=copied\nreal copy' && $(grep -c 'state = "up"' "$STUBLOG") == 2 ]] && ok "the first key up fails, the retry is accepted: the copy goes on" || { bad "up retry"; echo "$out"; }
setcopy 'text/plain'; printf 'real copy' > "$W/after"
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == $'OMAPEGUI-GRAB kind=text src=copied\nreal copy' ]] && ok "both keys ok -> the copy is used, labelled src=copied" || { bad "both ok"; echo "$out"; }
[[ $(leftover) == 0 ]] && ok "failed dispatches: nothing left behind" || bad "temp left (dispatch)"

echo "---- grab.sh: the pixel budget is checked from the header before anything is staged"
be32() { printf "$(printf '\\x%02x\\x%02x\\x%02x\\x%02x' $(( $1 >> 24 & 255 )) $(( $1 >> 16 & 255 )) $(( $1 >> 8 & 255 )) $(( $1 & 255 )))"; }
le16() { printf "$(printf '\\x%02x\\x%02x' $(( $1 & 255 )) $(( $1 >> 8 & 255 )))"; }
le24() { printf "$(printf '\\x%02x\\x%02x\\x%02x' $(( $1 & 255 )) $(( $1 >> 8 & 255 )) $(( $1 >> 16 & 255 )))"; }
le32() { printf "$(printf '\\x%02x\\x%02x\\x%02x\\x%02x' $(( $1 & 255 )) $(( $1 >> 8 & 255 )) $(( $1 >> 16 & 255 )) $(( $1 >> 24 & 255 )))"; }
mk_png()  { printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR'; be32 "$1"; be32 "$2"; printf '\x08\x02\0\0\0tinybody'; }
mk_gif()  { printf 'GIF89a'; le16 "$1"; le16 "$2"; printf '\x80\0\0tinybody'; }
mk_webp_lossy() { printf 'RIFF\x20\0\0\0WEBPVP8 \x14\0\0\0\x90\x01\0\x9d\x01\x2a'; le16 "$1"; le16 "$2"; printf 'tinybody'; }
mk_webp_lossless() { printf 'RIFF\x20\0\0\0WEBPVP8L\x10\0\0\0\x2f'; le32 $(( ($1 - 1) | (($2 - 1) << 14) )); printf 'tinybody'; }
mk_webp_vp8x() { printf 'RIFF\x30\0\0\0WEBPVP8X\x0a\0\0\0\x10\0\0\0'; le24 $(( $1 - 1 )); le24 $(( $2 - 1 )); printf 'tinybody'; }
mk_jpeg() { printf '\xff\xd8\xff\xe0\0\x10JFIF\0\x01\x01\0\0\x01\0\x01\0\0'; printf '\xff\xc0\0\x11\x08'; printf "$(printf '\\x%02x\\x%02x\\x%02x\\x%02x' $(( $2 >> 8 & 255 )) $(( $2 & 255 )) $(( $1 >> 8 & 255 )) $(( $1 & 255 )))"; printf '\x03\x01\x22\0\x02\x11\x01\x03\x11\x01tinybody'; }
mk_jpeg_exif() { printf '\xff\xd8\xff\xe1\0\x10Exif\0\0MM\0*\0\0\0\x08\xff\xdb\0\x04\0\0'; printf '\xff\xc2\0\x11\x08'; printf "$(printf '\\x%02x\\x%02x\\x%02x\\x%02x' $(( $2 >> 8 & 255 )) $(( $2 & 255 )) $(( $1 >> 8 & 255 )) $(( $1 & 255 )))"; printf '\x03\x01\x22\0\x02\x11\x01\x03\x11\x01tinybody'; }
# imgcase LABEL MIME FILE EXPECTED-TAIL: clipboard mode on that image; the tail is what must follow "kind="
imgcase() {
  local label=$1 mime=$2 f=$3 want=$4 out name ext before
  case $mime in image/png) ext=png ;; image/gif) ext=gif ;; image/webp) ext=webp ;; image/jpeg) ext=jpg ;; esac
  setclip "$mime"; cp "$f" "$W/clip.${mime//\//_}"; before=$(nimg)
  out=$("$P/grab.sh" clipboard); name=$(sha256sum < "$f" | cut -d' ' -f1).$ext
  case $want in
    ok:*) local pv=" preview=ok"; [[ $mime == image/gif || $want == *"preview=none" ]] && pv=; [[ $mime == image/gif ]] && pv=" preview=none"
          [[ $out == "OMAPEGUI-GRAB kind=image src=clipboard mime=$mime name=$name width=${want#ok:}$pv" ]] && ok "$label: accepted" || { bad "$label"; echo "$out"; } ;;
    pixels) [[ $out == "OMAPEGUI-GRAB kind=none reason=toolarge limit=pixels" && $(nimg) == $before ]] && ok "$label: over budget -> toolarge (pixel limit), nothing staged" || { bad "$label"; echo "$out"; } ;;
    closed) [[ $out == "OMAPEGUI-GRAB kind=none reason=unreadable" && $(nimg) == $before ]] && ok "$label: size unreadable -> refused, nothing staged" || { bad "$label"; echo "$out"; } ;;
  esac
}
FX="$T/fixtures"; mkdir -p "$FX"
for fmt in png:image/png:mk_png gif:image/gif:mk_gif webp-lossy:image/webp:mk_webp_lossy webp-lossless:image/webp:mk_webp_lossless webp-vp8x:image/webp:mk_webp_vp8x jpeg:image/jpeg:mk_jpeg; do
  name=${fmt%%:*}; rest=${fmt#*:}; mime=${rest%%:*}; mk=${rest#*:}
  $mk 5000 5000 > "$FX/a"; imgcase "$name 5000x5000 (exactly 25 MP)" "$mime" "$FX/a" "ok:5000 height=5000"
  $mk 5001 5000 > "$FX/b"; imgcase "$name 5001x5000 (one column over)" "$mime" "$FX/b" pixels
done
for fmt in png:image/png:mk_png gif:image/gif:mk_gif webp-vp8x:image/webp:mk_webp_vp8x jpeg:image/jpeg:mk_jpeg; do
  name=${fmt%%:*}; rest=${fmt#*:}; mime=${rest%%:*}; mk=${rest#*:}
  $mk 12000 100 > "$FX/a"; imgcase "$name 12000x100 (side at the limit)" "$mime" "$FX/a" "ok:12000 height=100"
  $mk 12001 100 > "$FX/b"; imgcase "$name 12001x100 (side over the limit)" "$mime" "$FX/b" pixels
done
mk_png 6000 4000 > "$FX/a"; imgcase "png 6000x4000 photo" image/png "$FX/a" "ok:6000 height=4000"
mk_png 7680 2160 > "$FX/a"; imgcase "png 7680x2160 dual-4K screenshot" image/png "$FX/a" "ok:7680 height=2160"
mk_png 30000 30000 > "$FX/a"; imgcase "png decompression bomb (declares 30000x30000, tiny body)" image/png "$FX/a" pixels
mk_jpeg_exif 4000 3000 > "$FX/a"; imgcase "jpeg with an EXIF segment before the frame header (progressive SOF2)" image/jpeg "$FX/a" "ok:4000 height=3000"
mk_jpeg_exif 8000 8000 > "$FX/a"; imgcase "jpeg with EXIF, 8000x8000" image/jpeg "$FX/a" pixels
mk_png 100 100 | head -c 20 > "$FX/a"; imgcase "png cut off inside the header" image/png "$FX/a" closed
{ printf '\x89PNG\r\n\x1a\n'; printf 'garbage garbage garbage garbage'; } > "$FX/a"; imgcase "png magic followed by garbage" image/png "$FX/a" closed
{ printf 'GIF89a'; printf 'xx'; } > "$FX/a"; imgcase "gif cut off after the magic" image/gif "$FX/a" closed
{ printf 'RIFF\x20\0\0\0WEBPVP8X'; printf '\x0a\0'; } > "$FX/a"; imgcase "webp cut off inside the VP8X chunk" image/webp "$FX/a" closed
{ printf 'RIFF\x20\0\0\0WEBPJUNK\x10\0\0\0'; head -c 20 /dev/zero; } > "$FX/a"; imgcase "webp with an unknown first chunk" image/webp "$FX/a" closed
{ printf '\xff\xd8\xff\xe0\0\x10JFIF\0\x01\x01\0\0\x01\0\x01\0\0'; printf '\xff\xda\0\x08'; } > "$FX/a"; imgcase "jpeg whose scan starts before any frame header" image/jpeg "$FX/a" closed
{ printf '\xff\xd8\xff\xe0\0\x10JFIF\0\x01\x01\0\0\x01\0\x01\0\0'; } > "$FX/a"; imgcase "jpeg with no frame header at all" image/jpeg "$FX/a" closed
mk_png 0 100 > "$FX/a"; imgcase "png whose width field is zero" image/png "$FX/a" closed
mk_png 100 0 > "$FX/a"; imgcase "png whose height field is zero" image/png "$FX/a" closed
mk_gif 0 0 > "$FX/a"; imgcase "gif of size zero" image/gif "$FX/a" closed

# ---- hand-built bytes for the harder header cases
sof_seg() { # MARKER-BYTE HEIGHT WIDTH: ff, the marker, a 17-byte frame header
  printf "\\xff\\x$1"; printf '\0\x11\x08'; printf "$(printf '\\x%02x\\x%02x\\x%02x\\x%02x' $(( $2 >> 8 & 255 )) $(( $2 & 255 )) $(( $3 >> 8 & 255 )) $(( $3 & 255 )))"; printf '\x03\x01\x22\0\x02\x11\x01\x03\x11\x01'; }
APP0='\xff\xe0\0\x10JFIF\0\x01\x01\0\0\x01\0\x01\0\0'
# an EXIF segment that carries its own 16x16 thumbnail (with its own SOF) before the real frame header
{ printf '\xff\xd8'; printf '\xff\xe1\0\x1dExif\0\0'; printf '\xff\xd8\xff\xc0\0\x11\x08\0\x10\0\x10\x03\x01\x22\0\x02\x11\x01\x03\x11\x01'; sof_seg c0 3000 4000; printf 'tinybody'; } > "$FX/a"
imgcase "jpeg: the EXIF thumbnail's SOF is skipped, the main frame (4000x3000) is reported" image/jpeg "$FX/a" "ok:4000 height=3000"
{ printf '\xff\xd8'; printf "$APP0"; printf '\xff\xff\xff\xff'; sof_seg c0 600 800; printf 'tinybody'; } > "$FX/a"
imgcase "jpeg: fill bytes before the marker" image/jpeg "$FX/a" "ok:800 height=600"
{ printf '\xff\xd8\xff\x01\xff\xd0\xff\xd3'; printf "$APP0"; printf '\xff\x01'; sof_seg c1 600 800; printf 'tinybody'; } > "$FX/a"
imgcase "jpeg: standalone markers (ff 01, ff d0) before the frame header, SOF1" image/jpeg "$FX/a" "ok:800 height=600"
{ printf '\xff\xd8\xff\xe0\xff\xff'; head -c 65533 /dev/zero; sof_seg c0 600 800; } > "$FX/a"
imgcase "jpeg: more than 64 KiB of segments before any frame header" image/jpeg "$FX/a" closed
{ printf '\xff\xd8'; printf "$APP0"; sof_seg c0 0 800; printf 'tinybody'; } > "$FX/a"
imgcase "jpeg: DNL-style frame height 0" image/jpeg "$FX/a" closed
{ printf 'RIFF\x20\0\0\0WEBPVP8 \x14\0\0\0\x90\x01\0\x9d\x01\x2b'; le16 600; le16 400; printf 'tinybody'; } > "$FX/a"
imgcase "webp lossy with a wrong start code" image/webp "$FX/a" closed
{ printf 'RIFF\x30\0\0\0WEBPVP8X\x0a\0\0\0\x12\0\0\0'; le24 99; le24 99; printf 'ANIM tinybody'; } > "$FX/a"
imgcase "webp VP8X with the animation flag set: the canvas (100x100) is used, no preview" image/webp "$FX/a" "ok:100 height=100 preview=none"
# VP8X without the animation flag (alpha bit only) previews; the flag byte is at offset 20
{ printf 'RIFF\x30\0\0\0WEBPVP8X\x0a\0\0\0\x10\0\0\0'; le24 99; le24 99; printf 'tinybody'; } > "$FX/a"
imgcase "webp VP8X without the animation flag" image/webp "$FX/a" "ok:100 height=100"
{ printf 'RIFF\x30\0\0\0WEBPVP8X\x0a\0\0\0\x02\0\0\0'; le24 99; le24 99; printf 'tinybody'; } > "$FX/a"
imgcase "webp VP8X with only the animation bit set" image/webp "$FX/a" "ok:100 height=100 preview=none"
{ printf 'RIFF\x30\0\0\0WEBPVP8X\x0a\0\0\0'; } > "$FX/a"
imgcase "webp VP8X cut off before the flags byte (20 bytes): never staged" image/webp "$FX/a" closed
{ printf 'RIFF\x30\0\0\0WEBPVP8X\x0a\0\0\0\x02'; } > "$FX/a"
imgcase "webp VP8X cut off right after the flags byte (21 bytes, animation set): never staged" image/webp "$FX/a" closed
# a hostile JPEG must be refused quickly (the old walk forked one od per step)
now() { perl -MTime::HiRes=time -e 'printf "%.3f", time'; }
mk_png 0 100 > "$FX/base"; setclip image/png; cp "$FX/base" "$W/clip.image_png"; t0=$(now); "$P/grab.sh" clipboard >/dev/null; t1=$(now)
base_t=$(perl -e "printf '%.3f', $t1 - $t0")
{ printf '\xff\xd8'; head -c 70000 /dev/zero | LC_ALL=C tr '\0' '\377'; } > "$FX/a"
setclip image/jpeg; cp "$FX/a" "$W/clip.image_jpeg"; t0=$(now); out=$("$P/grab.sh" clipboard); t1=$(now)
el=$(perl -e "printf '%.3f', $t1 - $t0")
[[ $out == "OMAPEGUI-GRAB kind=none reason=unreadable" ]] && ok "jpeg of only fill bytes: unreadable" || { bad "fill bytes"; echo "$out"; }
perl -e "exit(($el - $base_t) < 1.0 ? 0 : 1)" && ok "fill-byte jpeg refused within a second of a trivial refusal ($el s vs $base_t s)" || bad "fill-byte jpeg too slow: $el s vs $base_t s"
{ printf '\xff\xd8'; for i in $(seq 1 3000); do printf '\xff\x01'; done; sof_seg c0 600 800; } > "$FX/a"
setclip image/jpeg; cp "$FX/a" "$W/clip.image_jpeg"; t0=$(now); out=$("$P/grab.sh" clipboard); t1=$(now); el=$(perl -e "printf '%.3f', $t1 - $t0")
[[ $out == "OMAPEGUI-GRAB kind=none reason=unreadable" ]] && perl -e "exit(($el - $base_t) < 1.0 ? 0 : 1)" && ok "jpeg of repeated ff 01 beyond the step cap: unreadable, fast ($el s)" || { bad "ff01 run ($el s)"; echo "$out"; }
# the copy path stages through the same check
setcopy 'image/png'; mk_png 30000 30000 > "$W/after.image"; n0=$(nimg)
out=$("$P/grab.sh" copy 0xAAAA); [[ $out == "OMAPEGUI-GRAB kind=none reason=toolarge limit=pixels" && $(nimg) == $n0 ]] && ok "copy mode: a bomb PNG is refused the same way" || { bad "copy bomb"; echo "$out"; }
[[ $(leftover) == 0 ]] && ok "pixel budget cases: nothing left behind" || bad "temp left (pixel budget)"

echo "---- the real card probe, run on fixture files and parsed by the real Grab.js"
PB="$T/probe-bin"; mkdir -p "$PB"
# GNU stat -c is not on every machine; a stand-in gives the same "size<TAB>mtime<TAB>" (only when needed)
if ! stat -c %s "$T/stub.log" >/dev/null 2>&1; then
  printf '#!/bin/bash\nf=${@: -1}\nexec /usr/bin/stat -f "%%z\t%%m\t" -- "$f"\n' > "$PB/stat"
fi
# libmagic wording differs between versions, so `file -b` is a stand-in that reads the same bytes
cat > "$PB/file" <<'S'
#!/bin/bash
f=${@: -1}; h=$(od -An -tx1 -N12 -- "$f" | tr -d ' \n')
[[ -f $f.lm ]] && { cat "$f.lm"; exit; }      # a per-file libmagic wording for the cases that need one
case $h in
  89504e47*) echo "PNG image data, 64 x 64, 8-bit/color RGBA, non-interlaced" ;;
  ffd8ff*) echo "JPEG image data, JFIF standard 1.01, resolution (DPI), density 1x1, segment length 16, baseline, precision 8, 64x64, components 3" ;;
  47494638*) echo "GIF image data, version 89a, 64 x 64" ;;
  52494646????????57454250*)
    # real libmagic wording for WebP: lossless prints NO dimensions
    c=$(od -An -tx1 -j12 -N4 -- "$f" | tr -d ' \n'); fl=$(od -An -tu1 -j20 -N1 -- "$f" | tr -d ' \n')
    case $c in
      5650384c) echo "RIFF (little-endian) data, WebP image, lossless" ;;
      56503820) echo "RIFF (little-endian) data, WebP image, VP8 encoding, 64x64, Scaling: [none]x[none], YUV color, decoders should clamp" ;;
      56503858) if (( fl & 2 )); then echo "RIFF (little-endian) data, WebP image, animated, 64x64"
                elif [[ $f == *nodims* ]]; then echo "RIFF (little-endian) data, WebP image, with alpha"
                else echo "RIFF (little-endian) data, WebP image, with alpha, 64x64"; fi ;;
      *) echo "RIFF (little-endian) data, WebP image" ;;
    esac ;;
  *) echo "data" ;;
esac
S
# an awk that only counts its runs: the probe must start it for JPEGs alone
AWKREAL=$(command -v awk); printf '#!/bin/bash\necho x >> "${AWKLOG:-/dev/null}"\nexec %s "$@"\n' "$AWKREAL" > "$PB/awk"
chmod +x "$PB"/*
PF="$T/probefx"; mkdir -p "$PF"
mk_png 64 64 > "$PF/png.png"; mk_jpeg 64 64 > "$PF/jpeg.jpg"; mk_gif 64 64 > "$PF/gif.gif"; mk_gif 64 64 > "$PF/gif-named.png"
mk_webp_lossy 64 64 > "$PF/lossy.webp"; mk_webp_lossless 64 64 > "$PF/lossless.webp"
{ printf 'RIFF\x30\0\0\0WEBPVP8X\x0a\0\0\0\x12\0\0\0'; le24 63; le24 63; printf 'tinybody'; } > "$PF/vp8x-anim.webp"
{ printf 'RIFF\x30\0\0\0WEBPVP8X\x0a\0\0\0\x10\0\0\0'; le24 63; le24 63; printf 'tinybody'; } > "$PF/vp8x-static.webp"
printf 'RIFF\x07\0\0\0WEBPVP8' > "$PF/webp15.webp"
mk_webp_lossless 16384 1 > "$PF/lossless-edge.webp"
printf 'RIFF\x20\0\0\0WEBPVP8L\x10\0\0\0\x2f\xff\x3f' > "$PF/lossless-short.webp"
{ printf 'RIFF\x30\0\0\0WEBPVP8X\x0a\0\0\0\x10\0\0\0'; le24 63; le24 63; printf 'tinybody'; } > "$PF/vp8x-nodims.webp"
( cd "$SRC" && node -e 'process.stdout.write(require("./Grab.js").probeScript)' ) > "$T/probe.sh"
# JPEGs with their own libmagic wording (real strings: density 1x1 comes first, the frame right before components)
JF() { printf 'JPEG image data, JFIF standard 1.01, resolution (DPI), density %s, segment length 16, baseline, precision 8, %s, components 3\n' "$1" "$2"; }
mk_jpeg 40000 30000 > "$PF/jpeg-big.jpg";  JF 1x1 40000x30000 > "$PF/jpeg-big.jpg.lm"
mk_jpeg 40000 30000 > "$PF/jpeg-liar.jpg"; JF 1x1 1x1 > "$PF/jpeg-liar.jpg.lm"
{ printf '\xff\xd8'; printf '\xff\xe1\0\x1dExif\0\0'; printf '\xff\xd8\xff\xc0\0\x11\x08\0\x10\0\x10\x03\x01\x22\0\x02\x11\x01\x03\x11\x01'; sof_seg c0 4000 6000; printf 'tinybody'; } > "$PF/jpeg-thumb.jpg"
printf 'JPEG image data, Exif standard: [TIFF image data, little-endian, direntries=2, thumbnail 16x16], baseline, precision 8, 6000x4000, components 3\n' > "$PF/jpeg-thumb.jpg.lm"
cp "$PF/jpeg-thumb.jpg" "$PF/jpeg-thumbconf.jpg"
printf 'JPEG image data, Exif standard: [TIFF image data, little-endian, direntries=2], baseline, precision 8, 16x16, components 3\n' > "$PF/jpeg-thumbconf.jpg.lm"
{ printf '\xff\xd8'; printf "$APP0"; printf 'tinybody'; } > "$PF/jpeg-nosof.jpg"; JF 72x72 800x600 > "$PF/jpeg-nosof.jpg.lm"
ln -s "$PF/png.png" "$PF/link.png"
: > "$T/awk.log"
out=$(cd "$PF" && AWKLOG="$T/awk.log" PATH="$PB:$PATH" sh -c "$(cat "$T/probe.sh")" probe "$PF/png.png" "$PF/jpeg.jpg" "$PF/jpeg-big.jpg" "$PF/jpeg-liar.jpg" "$PF/jpeg-thumb.jpg" "$PF/jpeg-thumbconf.jpg" "$PF/jpeg-nosof.jpg" "$PF/gif.gif" "$PF/gif-named.png" "$PF/lossy.webp" "$PF/lossless.webp" "$PF/vp8x-anim.webp" "$PF/vp8x-static.webp" "$PF/webp15.webp" "$PF/lossless-edge.webp" "$PF/lossless-short.webp" "$PF/vp8x-nodims.webp" "$PF/link.png" "$PF/missing.png")
printf '%s' "$out" > "$T/probe.out"
verdicts=$(cd "$SRC" && PF="$PF" node -e '
const G = require("./Grab.js"), fs = require("fs")
const m = G.parseProbe(fs.readFileSync(process.argv[1], "utf8"))
const names = ["png.png","jpeg.jpg","jpeg-big.jpg","jpeg-liar.jpg","jpeg-thumb.jpg","jpeg-thumbconf.jpg","jpeg-nosof.jpg","gif.gif","gif-named.png","lossy.webp","lossless.webp","vp8x-anim.webp","vp8x-static.webp","webp15.webp","lossless-edge.webp","lossless-short.webp","vp8x-nodims.webp","link.png","missing.png"]
for (const n of names) { const e = m[process.env.PF + "/" + n]; console.log(n + "=" + (!e ? "failed" : G.cardPreviewable(e.desc, e.head) ? "ok" : "none")) }
' "$T/probe.out" | tr '\n' ' ')
want="png.png=ok jpeg.jpg=ok jpeg-big.jpg=ok jpeg-liar.jpg=failed jpeg-thumb.jpg=ok jpeg-thumbconf.jpg=failed jpeg-nosof.jpg=failed gif.gif=none gif-named.png=none lossy.webp=ok lossless.webp=ok vp8x-anim.webp=none vp8x-static.webp=ok webp15.webp=failed lossless-edge.webp=ok lossless-short.webp=failed vp8x-nodims.webp=ok link.png=failed missing.png=failed "
[[ $verdicts == "$want" ]] && ok "the real probe + parser on real libmagic wording: PNG, JPEG, lossy, lossless (dimensions from the VP8L header) and static VP8X preview; GIF (also named .png) and animated VP8X do not; a 15-byte WebP, a truncated lossless, a symlink and a missing file fail closed" || { bad "probe verdicts"; echo "got:  $verdicts"; echo "want: $want"; cat -A "$T/probe.out" | head -12; }
[[ $(wc -l < "$T/awk.log" | tr -d ' ') == 6 ]] && ok "the JPEG walk runs for the six JPEG fixtures only: PNG, WebP and GIF files never start awk" || { bad "awk ran $(wc -l < "$T/awk.log" | tr -d ' ') times, expected 6"; }
dims=$(cd "$SRC" && PF="$PF" node -e '
const G = require("./Grab.js"), fs = require("fs")
const m = G.parseProbe(fs.readFileSync(process.argv[1], "utf8"))
for (const n of ["lossless.webp","lossless-edge.webp","vp8x-nodims.webp","lossy.webp","jpeg-big.jpg","jpeg-thumb.jpg","png.png"]) { const e = m[process.env.PF + "/" + n]; console.log(n + "=" + (e ? e.width + "x" + e.height : "none")) }
' "$T/probe.out" | tr '\n' ' ')
[[ $dims == "lossless.webp=64x64 lossless-edge.webp=16384x1 vp8x-nodims.webp=64x64 lossy.webp=64x64 jpeg-big.jpg=40000x30000 jpeg-thumb.jpg=6000x4000 png.png=64x64 " ]] && ok "dimensions: lossless from the VP8L header, VP8X from the canvas bytes, lossy and PNG confirmed by their headers, a JPEG is its frame (40000x30000, never density 1x1; 6000x4000 past an Exif thumbnail), checked against the file's own SOF" || { bad "probe dims"; echo "$dims"; }
# every line has the five fields in the order the parser reads: path, size, mtime, head bytes, description
awk -F'\t' 'NF >= 6 && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ && $4 ~ /^[0-9 ]*$/ && $5 ~ /^([0-9]+x[0-9]+)?$/ { n++ } END { exit (n == 17 ? 0 : 1) }' "$T/probe.out" && ok "seventeen probe lines carry path, size, mtime, head bytes, JPEG frame and description in order" || { bad "probe field order"; cat -A "$T/probe.out" | head; }
# without od the head field is empty: the line keeps its shape and a WebP then has no preview
out2=$(cd "$PF" && PATH="$PB:$PATH" sh -c "$(cat "$T/probe.sh" | sed 's/od -An/odmissing -An/')" probe "$PF/lossless.webp" "$PF/png.png")
verdicts2=$(cd "$SRC" && PF="$PF" node -e '
const G = require("./Grab.js"); const m = G.parseProbe(process.argv[1])
for (const n of ["lossless.webp","png.png"]) { const e = m[process.env.PF + "/" + n]; console.log(n + "=" + (!e ? "failed" : G.cardPreviewable(e.desc, e.head) ? "ok" : "none")) }
' "$out2" | tr '\n' ' ')
[[ $verdicts2 == "lossless.webp=failed png.png=failed " ]] && ok "no od: without the head bytes no size can be validated, so WebP and PNG get no preview (fail closed)" || { bad "no-od probe"; echo "$verdicts2"; }

echo "---- readstate.sh: bounded reads of files that are not ours to trust"
RS="$P/readstate.sh"; OM="$HOME/.local/state/omarchy"; HF="$OM/clipboard-history.json"
within() { # SECONDS CMD...: run it under an alarm; rc 142 means it hung
  local secs=$1; shift; perl -e 'alarm shift; exec @ARGV' "$secs" "$@"; }
hdr() { head -n 1 | cut -d' ' -f2; }
rm -rf "$HF"; printf '[{"type":"text","text":"hello"}]' > "$HF"
out=$("$RS" history 1000); [[ $(printf '%s' "$out" | hdr) == ok && $(printf '%s' "$out" | tail -n +2) == '[{"type":"text","text":"hello"}]' ]] && ok "history: a normal file is returned (header ok, then the bytes)" || { bad "history normal"; echo "$out"; }
sig=$("$RS" history 1000 | head -n 1 | cut -d' ' -f3)
[[ $("$RS" history 1000 "$sig" | hdr) == unchanged && $("$RS" history 1000 "$sig" | wc -l | tr -d ' ') == 1 ]] && ok "history: an unchanged signature sends no content" || bad "unchanged"
[[ $("$RS" history 1000 "9:9:9" | hdr) == ok ]] && ok "history: a different signature reads again" || bad "other sig"
sz=$(wc -c < "$HF" | tr -d ' ')
[[ $("$RS" history $sz | hdr) == ok ]] && ok "history: exactly at the cap is accepted" || bad "at cap"
[[ $("$RS" history $((sz - 1)) | hdr) == toolarge ]] && ok "history: one byte over the cap is toolarge" || bad "cap+1"
[[ $("$RS" history $((sz - 1)) | wc -l | tr -d ' ') == 1 ]] && ok "history: a too large file sends no content" || bad "toolarge content"
rm -f "$HF"; [[ $("$RS" history 1000 | hdr) == missing ]] && ok "history: no file -> missing" || bad missing
mkfifo "$HF"; st=$(date +%s); r=$(within 5 "$RS" history 1000 | hdr); rc=$?; el=$(( $(date +%s) - st ))
[[ $r == unreadable && $el -le 1 ]] && ok "history: a FIFO is unreadable and returns at once ($el s)" || bad "FIFO history ($r, $el s)"
# a FIFO with a writer that never writes must not hang either
( sleep 4 > "$HF" ) & wp=$!; sleep 0.2; st=$(date +%s); r=$(within 5 "$RS" history 1000 | hdr); el=$(( $(date +%s) - st ))
[[ $r == unreadable && $el -le 1 ]] && ok "history: a FIFO with an idle writer does not block either" || bad "FIFO with writer ($r, $el s)"
kill $wp 2>/dev/null; wait $wp 2>/dev/null; rm -f "$HF"
ln -s /etc/hosts "$HF"; [[ $("$RS" history 100000 | hdr) == unreadable ]] && ok "history: a symlink is unreadable" || bad "symlink"; rm -f "$HF"
mkdir "$HF"; [[ $("$RS" history 100000 | hdr) == unreadable ]] && ok "history: a directory is unreadable" || bad "dir"; rmdir "$HF"
printf '[]' > "$HF"; [[ $("$RS" nonsense 100 | hdr) == unreadable && $("$RS" history abc | hdr) == unreadable && $("$RS" history -5 | hdr) == unreadable && $("$RS" history 99999999999 | hdr) == unreadable ]] && ok "an unknown kind or a bad cap is refused" || bad "bad args"
mv "$OM" "$OM.real"; ln -s "$OM.real" "$OM"; [[ $("$RS" history 100 | hdr) == unreadable ]] && ok "history: the omarchy folder as a symlink is unreadable" || bad "folder symlink"; rm "$OM"; mv "$OM.real" "$OM"
mv "$OM/omapegui" "$OM/omapegui.real"; ln -s "$OM/omapegui.real" "$OM/omapegui"; [[ $("$RS" categories 100 | hdr) == unreadable ]] && ok "categories: the plugin folder as a symlink is unreadable" || bad "state symlink"; rm "$OM/omapegui"; mv "$OM/omapegui.real" "$OM/omapegui"
for k in categories times; do
  f="$OM/omapegui/$k.json"; rm -rf "$f"; mkfifo "$f"; st=$(date +%s); r=$(within 5 "$RS" $k 1000 | hdr); el=$(( $(date +%s) - st ))
  [[ $r == unreadable && $el -le 1 ]] && ok "$k: a FIFO is unreadable and returns at once" || bad "FIFO $k ($r)"; rm -f "$f"
  printf '{}' > "$f"; [[ $("$RS" $k 100 | hdr) == ok ]] && ok "$k: a normal file is read" || bad "$k normal"; rm -f "$f"
  [[ $("$RS" $k 100 | hdr) == missing ]] && ok "$k: no file -> missing" || bad "$k missing"
done
# the theme file lives behind a link to the chosen theme folder: followed, but still bounded and regular-only
mkdir -p "$OM/themes/t1" "$OM/current"; printf 'background = "#112233"\n' > "$OM/themes/t1/colors.toml"; ln -sfn "$OM/themes/t1" "$OM/current/theme"
[[ $("$RS" theme 1000 | hdr) == ok && $("$RS" theme 5 | hdr) == toolarge ]] && ok "theme: read through the theme link, and capped" || bad "theme"
rm "$OM/themes/t1/colors.toml"; mkfifo "$OM/themes/t1/colors.toml"; r=$(within 5 "$RS" theme 1000 | hdr); [[ $r == unreadable ]] && ok "theme: a FIFO is unreadable" || bad "theme FIFO ($r)"; rm -rf "$OM/themes" "$OM/current"
# shell.json (the shell's own configuration): read the same bounded way, a linked file followed
mkdir -p "$HOME/.config/omarchy"; SJ="$HOME/.config/omarchy/shell.json"; printf '{"plugins":{}}' > "$T/real-shell.json"; ln -sf "$T/real-shell.json" "$SJ"
[[ $("$RS" shell 1000 | hdr) == ok && $("$RS" shell 5 | hdr) == toolarge ]] && ok "shell: a linked shell.json is read, and capped" || bad "shell"
rm -f "$SJ"; mkfifo "$SJ"; st=$(date +%s); r=$(within 5 "$RS" shell 1000 | hdr); el=$(( $(date +%s) - st )); [[ $r == unreadable && $el -le 1 ]] && ok "shell: a FIFO is unreadable and returns at once" || bad "shell FIFO ($r)"; rm -f "$SJ"
[[ $("$RS" shell 1000 | hdr) == missing ]] && ok "shell: no file -> missing" || bad "shell missing"
# a file that grows while it is read: the bytes actually read are capped whatever the size said at open
printf '[' > "$HF"; ( for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do head -c 262144 /dev/zero | tr '\0' ' ' >> "$HF"; done ) & gp=$!
bigger=0; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do n=$("$RS" history 500000 | tail -n +2 | wc -c | tr -d ' '); (( n > 500000 )) && bigger=1; done; wait $gp 2>/dev/null
[[ $bigger == 0 ]] && ok "history: a growing file never yields more than the cap" || bad "growing file exceeded the cap"
rm -f "$HF"
# the bytes-read limit itself, with a source that never ends (a pipe: no size to trust)
python3 -B - "$SRC" <<'PY' && ok "imgio.read_chunks stops an endless source at the cap and never hands over more than the cap" || bad "read_chunks limit"
import os, sys, threading
sys.path.insert(0, sys.argv[1])
import imgio
r, w = os.pipe()
def feed():
    try:
        while True: os.write(w, b"x" * 65536)
    except OSError: pass
threading.Thread(target=feed, daemon=True).start()
seen = []
res = imgio.read_chunks(r, 100000, lambda b: seen.append(len(b)))
assert res is None and sum(seen) <= 100000, (res, sum(seen))
r2, w2 = os.pipe(); os.write(w2, b"y" * 1000); os.close(w2)
seen2 = []
assert imgio.read_chunks(r2, 1000, lambda b: seen2.append(len(b))) == 1000 and sum(seen2) == 1000
r3, w3 = os.pipe(); os.write(w3, b"y" * 1001); os.close(w3)
assert imgio.read_chunks(r3, 1000, lambda b: None) is None
PY

echo "---- img-save.sh and img-put.sh: one open, a hard byte limit"
IMG="$S/images"; STK="$HOME/.local/state/omarchy/clipboard-images"; mkdir -p "$STK"
mkpng() { { cat "$T/png.bin"; head -c "$1" /dev/zero; } > "$2"; }       # PNG signature + DATA + N zero bytes
N1=$(printf 'e%.0s' $(seq 1 64)); N2=$(printf 'f%.0s' $(seq 1 64))
# a FIFO as the source: refused at once, nothing written, wl-copy never called
mkfifo "$STK/$N1.png"; st=$(date +%s); within 5 "$P/img-save.sh" "$STK/$N1.png" "$N1.png"; rc=$?; el=$(( $(date +%s) - st ))
[[ $rc == 1 && $el -le 1 && ! -e $IMG/$N1.png ]] && ok "img-save: a FIFO source returns at once ($el s) and saves nothing" || bad "save FIFO rc=$rc el=$el"
: > $STUBLOG; st=$(date +%s); within 5 "$P/img-put.sh" image/png "$STK/$N1.png"; rc=$?; el=$(( $(date +%s) - st ))
[[ $rc == 1 && $el -le 1 ]] && ! grep -q "wl-copy" $STUBLOG && ok "img-put: a FIFO source returns at once and wl-copy is never called" || bad "put FIFO rc=$rc el=$el"
rm -f "$STK/$N1.png"
# a symlink, a directory, a swapped-in link
echo outside > "$T/o.png"; ln -s "$T/o.png" "$STK/$N1.png"; chk "img-save: a symlink source is refused" 1 "$P/img-save.sh" "$STK/$N1.png" "$N1.png"; chk "img-put: a symlink source is refused" 1 "$P/img-put.sh" image/png "$STK/$N1.png"; rm -f "$STK/$N1.png"
mkdir "$STK/$N1.png"; chk "img-save: a directory source is refused" 1 "$P/img-save.sh" "$STK/$N1.png" "$N1.png"; rmdir "$STK/$N1.png"
# the byte cap: 8 MiB exactly is fine, one byte more is not (by size), and nothing partial is left
CAPB=8388608; need=$(( CAPB - $(wc -c < "$T/png.bin") ))
mkpng "$need" "$STK/$N1.png"; [[ $(wc -c < "$STK/$N1.png" | tr -d ' ') == $CAPB ]] || bad "fixture size"
chk "img-save: a file of exactly 8 MiB is saved" 0 "$P/img-save.sh" "$STK/$N1.png" "$N1.png"; [[ $(wc -c < "$IMG/$N1.png" | tr -d ' ') == $CAPB ]] && ok "the saved copy has every byte" || bad "cap copy size"
: > $STUBLOG; rm -f "$T/clip.out"; chk "img-put: a file of exactly 8 MiB is copied" 0 "$P/img-put.sh" --copy-only image/png "$STK/$N1.png"; [[ $(wc -c < "$T/clip.out" | tr -d ' ') == $CAPB ]] && ok "wl-copy received every byte" || bad "put cap size"
rm -f "$IMG/$N1.png"
mkpng "$(( need + 1 ))" "$STK/$N2.png"
chk "img-save: one byte over 8 MiB is refused" 1 "$P/img-save.sh" "$STK/$N2.png" "$N2.png"
[[ ! -e $IMG/$N2.png && -z $(ls -A "$IMG" | grep '^\.save') ]] && ok "img-save over the cap: no destination and no partial temp file" || bad "partial left"
: > $STUBLOG; chk "img-put: one byte over 8 MiB is refused" 1 "$P/img-put.sh" image/png "$STK/$N2.png"; grep -q wl-copy $STUBLOG && bad "wl-copy ran for an oversized image" || ok "img-put over the cap: wl-copy never called"
rm -f "$STK/$N2.png"
# the signature is checked on the same descriptor: a file that is not what its name says is refused
printf 'GIF89a-not-a-png' > "$STK/$N2.png"; chk "img-save: GIF bytes under a .png name are refused" 1 "$P/img-save.sh" "$STK/$N2.png" "$N2.png"; chk "img-put: GIF bytes as image/png are refused" 1 "$P/img-put.sh" image/png "$STK/$N2.png"
printf 'GIF89a-ok' > "$STK/$N2.png"; chk "img-put: the same bytes as image/gif are accepted" 0 "$P/img-put.sh" --copy-only image/gif "$STK/$N2.png"
printf '\xff\xd8\xffjpegdata' > "$STK/$N2.png"; chk "img-save: JPEG bytes saved as .jpg" 0 "$P/img-save.sh" "$STK/$N2.png" "$N2.jpg"; chk "img-save: the same JPEG bytes as .png are refused" 1 "$P/img-save.sh" "$STK/$N2.png" "$N2.png"
printf 'RIFF\x04\0\0\0WEBPdata' > "$STK/$N2.png"; chk "img-save: WebP bytes saved as .webp" 0 "$P/img-save.sh" "$STK/$N2.png" "$N2.webp"
rm -f "$STK/$N2.png" "$IMG/$N2.jpg" "$IMG/$N2.webp"
[[ -z $(ls -A "$IMG" | grep '^\.save') ]] && ok "no temporary save file is left behind by any of the above" || bad "temp save file left"
echo "---- img-preview.sh: the card decodes a private, bounded copy"
PVC="$HOME/.local/state/omarchy/omapegui/preview-cache"
P1=$(printf '1%.0s' $(seq 1 64)); P2=$(printf '2%.0s' $(seq 1 64)); P3=$(printf '3%.0s' $(seq 1 64))
mkpng 100 "$STK/$P1.png"
out=$("$P/img-preview.sh" "$STK/$P1.png"); rc=$?
[[ $rc == 0 && $out == "$PVC/"* && -f $out ]] && cmp -s "$out" "$STK/$P1.png" && ok "a stock image is copied byte for byte into the private cache and the copy's path is printed" || bad "preview copy rc=$rc out=$out"
if stat -f %Lp "$PVC" >/dev/null 2>&1; then dm=$(stat -f %Lp "$PVC"); fm=$(stat -f %Lp "$out"); else dm=$(stat -c %a "$PVC"); fm=$(stat -c %a "$out"); fi
[[ $dm == 700 && $fm == 600 ]] && ok "the cache folder is 0700 and the copy 0600" || bad "modes $dm $fm"
out2=$("$P/img-preview.sh" "$STK/$P1.png"); [[ $out2 == "$out" && $(ls "$PVC" | wc -l | tr -d ' ') == 1 ]] && ok "the same bytes reuse the same copy (named by content)" || bad "no reuse"
# a FIFO swapped in for the source: refused at once, no copy
mkfifo "$STK/$P2.png"; st=$(date +%s); within 5 "$P/img-preview.sh" "$STK/$P2.png" >/dev/null; rc=$?; el=$(( $(date +%s) - st ))
[[ $rc == 1 && $el -le 1 && $(ls "$PVC" | wc -l | tr -d ' ') == 1 ]] && ok "preview: a FIFO source returns at once and copies nothing" || bad "preview FIFO rc=$rc el=$el"
rm -f "$STK/$P2.png"
ln -s "$T/o.png" "$STK/$P2.png"; chk "preview: a symlink source is refused" 1 "$P/img-preview.sh" "$STK/$P2.png"; rm -f "$STK/$P2.png"
mkdir "$STK/$P2.png"; chk "preview: a directory source is refused" 1 "$P/img-preview.sh" "$STK/$P2.png"; rmdir "$STK/$P2.png"
chk "preview: a missing source is refused" 1 "$P/img-preview.sh" "$STK/$P3.png"
chk "preview: a source outside the stock folder is refused" 1 "$P/img-preview.sh" "$T/o.png"
chk "preview: a saved clip (own folder) is not copied" 1 "$P/img-preview.sh" "$HOME/.local/state/omarchy/omapegui/images/$P1.png"
# at the cap and one over
mkpng "$need" "$STK/$P2.png"; out=$("$P/img-preview.sh" "$STK/$P2.png"); [[ $? == 0 && $(wc -c < "$out" | tr -d ' ') == $CAPB ]] && ok "preview: exactly 8 MiB is copied whole" || bad "preview cap"
mkpng "$(( need + 1 ))" "$STK/$P3.png"; chk "preview: one byte over 8 MiB is refused" 1 "$P/img-preview.sh" "$STK/$P3.png"
[[ -z $(ls -A "$PVC" | grep '^\.pv') ]] && ok "preview: no temporary file is left behind" || bad "pv temp left"
# a GIF is never copied, whatever its name says; bytes that are not the named type are refused
printf 'GIF89a-xxxx' > "$STK/$P3.gif"; chk "preview: a .gif is never copied" 1 "$P/img-preview.sh" "$STK/$P3.gif"
printf 'GIF89a-xxxx' > "$STK/$P3.png"; chk "preview: GIF bytes under a .png name are refused" 1 "$P/img-preview.sh" "$STK/$P3.png"
before=$(ls "$PVC" | wc -l | tr -d ' ')
rm -f "$STK/$P3.png" "$STK/$P3.gif" "$STK/$P2.png"
# the cache is pruned by age and by a generous ceiling, never by a small count: 70 copies all stay
for i in $(seq 1 70); do { cat "$T/png.bin"; printf '%s' "$i"; } > "$STK/pv$i.png"; "$P/img-preview.sh" "$STK/pv$i.png" >/dev/null; done
n=$(ls "$PVC" | wc -l | tr -d ' '); [[ $n -ge 70 ]] && ok "preview cache keeps every copy the strip may still show ($n of 70)" || bad "cache pruned too early ($n)"
# a copy that is used again is refreshed (touched), and one unused for over a day goes on the next copy
oldf=$(ls "$PVC" | head -1); oldp=$PVC/$oldf; touch -t 202001010000 "$oldp"
touch -t 202001010000 "$PVC/$(ls "$PVC" | sed -n 2p)"; gone=$PVC/$(ls "$PVC" | sed -n 2p)
for i in $(seq 1 70); do [[ $(cmp -s "$oldp" "$STK/pv$i.png"; echo $?) == 0 ]] && keepsrc="$STK/pv$i.png"; done
"$P/img-preview.sh" "$keepsrc" >/dev/null
[[ -e $oldp && $(find "$oldp" -mtime -1 | wc -l | tr -d ' ') == 1 ]] && ok "a reused copy is touched and survives the age rule" || bad "reused copy not refreshed"
[[ ! -e $gone ]] && ok "a copy unused for over a day is removed" || bad "old copy kept"
rm -f "$STK"/pv*.png
python3 -B - "$SRC" "$T" <<'PY' && ok "imgio.prune_previews: age rule, then oldest first over the file and byte ceilings, never the copy just made" || bad "prune_previews"
import os, sys, time
sys.path.insert(0, sys.argv[1]); import imgio
d = os.path.join(sys.argv[2], "pc"); os.mkdir(d)
fd = os.open(d, os.O_RDONLY | os.O_DIRECTORY)
now = time.time()
def mk(name, size, age):
    p = os.path.join(d, name); open(p, "wb").write(b"x" * size); os.utime(p, (now - age, now - age))
def names(): return sorted(os.listdir(d))
mk("old", 10, 90000); mk("a", 10, 30000); mk("b", 10, 20000); mk("c", 10, 10000); mk("new", 10, 0)
mk(".pv.stray", 1, 500); mk(".pv.fresh", 1, 5)
imgio.prune_previews(fd, "new", now=now)
assert names() == [".pv.fresh", "a", "b", "c", "new"], names()
imgio.prune_previews(fd, "new", now=now, max_files=3)
assert names()[-3:] == ["b", "c", "new"] and "a" not in names(), names()
imgio.prune_previews(fd, "new", now=now, max_bytes=15)   # b, c, new = 30 bytes -> oldest first until it fits
assert "b" not in names() and "new" in names(), names()
imgio.prune_previews(fd, "new", now=now, max_files=0, max_bytes=0)
assert names() == [".pv.fresh", "new"], names()          # the copy just made always stays
# a copy touched in the last hour is never removed by the ceilings, an older one is
mk("hour", 10, 1800); mk("two", 10, 7200); mk("three", 10, 5000)
imgio.prune_previews(fd, "new", now=now, max_files=0, max_bytes=0)
assert "hour" in names() and "two" not in names() and "three" not in names(), names()
assert imgio.PREVIEW_MAX_BYTES >= 1024**3 and imgio.PREVIEW_MAX_FILES >= 1000
PY
# the source is opened once: replacing the path afterwards cannot change what is read from the descriptor
python3 -B - "$SRC" "$STK" "$T" <<'PY' && ok "imgio: bytes come from the descriptor opened first, not from the path as it is later" || bad "swapped path"
import os, sys
sys.path.insert(0, sys.argv[1]); import imgio
stk, t = sys.argv[2], sys.argv[3]
p = os.path.join(stk, "sw" + "a" * 40 + ".png")
open(p, "wb").write(b"\x89PNG\r\n\x1a\nORIGINAL")
fd = imgio.open_source(p)
os.rename(p, p + ".old"); open(p, "wb").write(b"\x89PNG\r\n\x1a\nREPLACED-WITH-MORE-BYTES")
data = os.read(fd, 100)
assert data.endswith(b"ORIGINAL"), data
os.unlink(p); os.unlink(p + ".old")
PY
# a short write is carried on; a write that makes no progress raises and nothing truncated is renamed
python3 -B - "$SRC" "$STK" <<'PY' && ok "imgio.write_all writes every byte through short writes, raises on no progress, and a failed save leaves nothing" || bad "write_all"
import os, sys
sys.path.insert(0, sys.argv[1]); import imgio
real = os.write
r, w = os.pipe()
data = bytes(range(256)) * 40
os.write = lambda fd, b: real(fd, bytes(b)[:7])
got = []
def drain():
    import threading
    def run():
        while True:
            b = os.read(r, 65536)
            if not b: break
            got.append(b)
    th = threading.Thread(target=run); th.start(); return th
th = drain(); imgio.write_all(w, data); os.close(w); th.join()
assert b"".join(got) == data
os.write = lambda fd, b: 0
try:
    imgio.write_all(1, b"abc"); raise SystemExit("no error on a zero write")
except OSError: pass
# a save whose writes make no progress fails and leaves no destination and no temp file
stk = sys.argv[2]
src = os.path.join(stk, "w" + "b" * 40 + ".png")
open(src, "wb").write(b"\x89PNG\r\n\x1a\nbody")
name = "d" * 40 + ".png"
imgdir = os.path.join(os.environ["HOME"], ".local", "state", "omarchy", "omapegui", "images")
os.write = lambda fd, b: 0
try:
    imgio.do_save(src, name); raise SystemExit("save did not fail")
except SystemExit as e:
    assert e.code == 1, e.code
os.write = real
assert not os.path.exists(os.path.join(imgdir, name)), "a truncated image was renamed into place"
assert not [n for n in os.listdir(imgdir) if n.startswith(".save")], os.listdir(imgdir)
os.unlink(src)
PY
echo "---- the probe cannot be held by a file swapped for a FIFO"
mkdir -p "$T/fakebin"; printf '#!/bin/sh\nsleep 30\n' > "$T/fakebin/od"; chmod +x "$T/fakebin/od"
cp "$T/png.bin" "$T/probe-target.png"
st=$(date +%s); out=$(PATH="$T/fakebin:$PATH" within 20 sh -c "$(cat "$T/probe.sh")" probe "$T/probe-target.png"); rc=$?; el=$(( $(date +%s) - st ))
[[ $rc == 0 && $el -le 12 && $out == "$T/probe-target.png"* ]] && ok "an od that never returns (a swapped-in FIFO) is cut off by timeout ($el s), the probe still answers" || bad "probe held by blocked od rc=$rc el=$el"
mkfifo "$T/probe-fifo.png"; st=$(date +%s); out=$(within 10 sh -c "$(cat "$T/probe.sh")" probe "$T/probe-fifo.png"); rc=$?; el=$(( $(date +%s) - st ))
[[ $rc == 0 && $el -le 2 ]] && ok "a FIFO given to the probe is skipped at once" || bad "probe FIFO rc=$rc el=$el"
grep -q "timeout 3 od" "$T/probe.sh" && ! grep -Eq "(^|[^3] )od -An" "$T/probe.sh" && ok "every od in the probe runs under timeout" || bad "an od without timeout"
find "$SRC" -name __pycache__ -o -name '*.pyc' | grep -q . && bad "bytecode was written during the run" || ok "no __pycache__ or .pyc appeared during the run"
rm -f "$W/slow" "$W/block"
echo; [[ $FAILED == 0 ]] && echo "ALL PASSED" || echo "SOME FAILED"
rm -rf "$T"
