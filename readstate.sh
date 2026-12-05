#!/bin/bash
# OmaPegui helper: read one known file with a hard size limit, through one open descriptor.
#   readstate.sh <kind> <max bytes> [signature]
#
# kind: history | categories | times | theme | shell (the path is fixed here, never taken from the caller).
# The file is opened once (O_RDONLY | O_NONBLOCK | O_CLOEXEC, and O_NOFOLLOW except for the theme file,
# whose folder is a link by design); that descriptor is checked with fstat (a regular file, not larger than
# the limit) and read for at most limit+1 bytes. No path is looked up twice, so a replaced or special file
# (a FIFO, a device, a symlink, a directory) can never make this block or exceed the limit, and a file that
# grows while it is read is cut off by the bytes actually read. A hard alarm ends the process anyway.
#
# Output: one header line, then the bytes (only for "ok"):
#   OMAPEGUI-READ ok <signature>        the file's content follows
#   OMAPEGUI-READ unchanged <signature> the caller's signature still matches: nothing is read or sent
#   OMAPEGUI-READ missing               no such file
#   OMAPEGUI-READ toolarge              over the limit (by size or by bytes read)
#   OMAPEGUI-READ unreadable            not a regular file, a symlink, a read error, or a timeout
# The signature is "size:mtime_ns:inode". The exit status is 0 whenever a header was printed.
[[ -n ${HOME:-} ]] || exit 4
command -v python3 >/dev/null 2>&1 || exit 4
exec python3 - "$@" <<'PY'
import errno, os, signal, stat, sys

kind = sys.argv[1] if len(sys.argv) > 1 else ""
try:
    cap = int(sys.argv[2])
except (IndexError, ValueError):
    cap = -1
sig_in = sys.argv[3] if len(sys.argv) > 3 else ""
out = sys.stdout.buffer


def finish(state, sig="", data=b""):
    signal.alarm(0)
    out.write(("OMAPEGUI-READ %s%s\n" % (state, (" " + sig) if sig else "")).encode() + data)
    out.flush()
    os._exit(0)


def on_alarm(signum, frame):
    finish("unreadable")


signal.signal(signal.SIGALRM, on_alarm)
signal.alarm(4)

if cap < 0 or cap > 64 * 1024 * 1024:
    finish("unreadable")

home = os.environ["HOME"]
DIR = os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC
FILE = os.O_RDONLY | os.O_NONBLOCK | os.O_CLOEXEC

# (folder components below the first folder, file name, follow a link on the last component)
if kind == "history":
    root, parts, name, follow = os.path.join(home, ".local", "state"), ["omarchy"], "clipboard-history.json", False
elif kind == "categories":
    root, parts, name, follow = os.path.join(home, ".local", "state"), ["omarchy", "omapegui"], "categories.json", False
elif kind == "times":
    root, parts, name, follow = os.path.join(home, ".local", "state"), ["omarchy", "omapegui"], "times.json", False
elif kind == "theme":
    # Omarchy points "current/theme" at the chosen theme folder with a link: it is followed.
    root, parts, name, follow = os.path.join(home, ".local", "state", "omarchy", "current", "theme"), [], "colors.toml", True
elif kind == "shell":
    # Omarchy's shell.json (the shell's own configuration; a dotfile manager may link it, so it is followed).
    root, parts, name, follow = os.path.join(home, ".config", "omarchy"), [], "shell.json", True
else:
    finish("unreadable")

try:
    dfd = os.open(root, DIR)
    for p in parts:
        # Every folder below is opened from its parent without following a link.
        nfd = os.open(p, DIR | os.O_NOFOLLOW, dir_fd=dfd)
        os.close(dfd)
        dfd = nfd
    fd = os.open(name, FILE | (0 if follow else os.O_NOFOLLOW), dir_fd=dfd)
except FileNotFoundError:
    finish("missing")
except OSError:
    finish("unreadable")

try:
    st = os.fstat(fd)
    if not stat.S_ISREG(st.st_mode):
        finish("unreadable")
    sig = "%d:%d:%d" % (st.st_size, st.st_mtime_ns, st.st_ino)
    if st.st_size > cap:
        finish("toolarge", sig)
    if sig_in and sig_in == sig:
        finish("unchanged", sig)
    chunks, total = [], 0
    while True:
        want = min(65536, cap + 1 - total)
        if want <= 0:
            break
        try:
            b = os.read(fd, want)
        except BlockingIOError:
            finish("unreadable")
        if not b:
            break
        chunks.append(b)
        total += len(b)
    if total > cap:
        finish("toolarge", sig)
    finish("ok", sig, b"".join(chunks))
except OSError:
    finish("unreadable")
PY
