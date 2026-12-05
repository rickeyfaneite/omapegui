#!/bin/bash
# OmaPegui helper: prepare the plugin's private state folder, then print this
# install's random salt (made on first use). Safe to run again at any time; it is
# also how file modes are tightened after each write. Any failed step makes it
# exit non-zero, and the caller treats that as "state folder not safe".
#
# Exit codes: 3 a state path is a symlink, 4 not a directory we own or cannot be
# made, 5 a state file is a symlink or not a regular file, 6 a mode could not be
# set, 7 the salt could not be made or read.
set -u
set -o pipefail
umask 077

[[ -n ${HOME:-} ]] || exit 4
base="$HOME/.local/state/omarchy"
state="$base/omapegui"
images="$state/images"

# Omarchy's own folder; created if the stock plugin has not made it yet.
[[ -L $base ]] && exit 3
if [[ ! -e $base ]]; then
  mkdir -p -m 700 -- "$base" || exit 4
fi
[[ -d $base && ! -L $base && -O $base ]] || exit 4

for d in "$state" "$images"; do
  [[ -L $d ]] && exit 3
  [[ -e $d && ! -d $d ]] && exit 4
  mkdir -p -m 700 -- "$d" || exit 4
  [[ -d $d && ! -L $d && -O $d ]] || exit 4
  chmod -- 700 "$d" || exit 6
done

# Leftovers of an interrupted grab or save: regular files with those temp names, more than a
# minute old, in the two folders only. find does not follow symlinks and -type f skips them.
for d in "$state" "$images"; do
  find "$d" -maxdepth 1 -type f \( -name '.grab.*' -o -name '.save.*' \) -mmin +1 -exec rm -f -- {} + 2>/dev/null
done

# Tighten modes on the opened inode, never on a path that is looked up again: open the folder once, open each
# file relative to it without following symlinks, check on that descriptor that it is a regular file we own with
# a single link, and fchmod that same descriptor. A file swapped in after the check cannot redirect the change.
# private_mode <dir> <strict|skip> [name...]   strict: any anomaly exits 5; skip: anomalies are left alone.
# With no names, every entry in the folder is handled (the saved images).
private_mode() {
  python3 - "$@" <<'PY'
import os, stat, sys
d, mode, names = sys.argv[1], sys.argv[2], sys.argv[3:]
strict = mode == "strict"
try:
    dfd = os.open(d, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
except OSError:
    sys.exit(6)
try:
    if not names:
        names = os.listdir(dfd)
    for n in names:
        try:
            fd = os.open(n, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=dfd)
        except FileNotFoundError:
            continue
        except OSError:
            if strict: sys.exit(5)
            continue
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid() or st.st_nlink != 1:
                if strict: sys.exit(5)
                continue
            os.fchmod(fd, 0o600)
        except OSError:
            sys.exit(6)
        finally:
            os.close(fd)
finally:
    os.close(dfd)
PY
}

for f in categories.json times.json salt; do
  p="$state/$f"
  [[ -L $p ]] && exit 5
  [[ -e $p && ! -f $p ]] && exit 5
done
private_mode "$state" strict categories.json times.json salt || exit $?

# Saved images are the plugin's own regular files: ours, one link, not a symlink. Anything else is skipped.
private_mode "$images" skip || exit $?

if [[ ! -s $state/salt ]]; then
  tmp=$(mktemp "$state/.salt.XXXXXX") || exit 7
  if ! head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n' >"$tmp"; then rm -f -- "$tmp"; exit 7; fi
  [[ $(wc -c <"$tmp") -ge 48 ]] || { rm -f -- "$tmp"; exit 7; }
  mv -f -- "$tmp" "$state/salt" || { rm -f -- "$tmp"; exit 7; }
  private_mode "$state" strict salt || exit 6
fi
cat -- "$state/salt" || exit 7
