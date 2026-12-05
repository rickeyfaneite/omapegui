#!/bin/bash
# OmaPegui helper: prepare the plugin's private state folder, then print this
# install's random salt (made on first use). Safe to run again at any time; it is
# also how file modes are tightened after each write. Any failed step makes it
# exit non-zero, and the caller treats that as "state folder not safe".
#
# Everything below $HOME/.local/state is done relative to descriptors that stay open: each folder is
# opened from its parent with O_NOFOLLOW, checked on that descriptor (a directory, ours), and only then
# changed (fchmod) or used. No path is looked up twice, so a folder or file swapped in meanwhile cannot
# redirect a mode change, a removal or the salt.
#
# Exit codes: 3 a state path is a symlink, 4 not a directory we own or cannot be
# made, 5 a state file is a symlink, not a regular file, or shared with another name,
# 6 a mode could not be set, 7 the salt could not be made or read.
[[ -n ${HOME:-} ]] || exit 4
command -v python3 >/dev/null 2>&1 || exit 4
exec python3 - <<'PY'
import errno, os, stat, sys, time

O_DIR = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
uid = os.geteuid()
os.umask(0o077)


def die(code):
    sys.exit(code)


def child_dir(parent, name, create=True):
    # Open (making it 0700 when absent) a folder below an open one, never following a symlink.
    if create:
        try:
            os.mkdir(name, 0o700, dir_fd=parent)
        except FileExistsError:
            pass
        except OSError:
            die(4)
    try:
        fd = os.open(name, O_DIR, dir_fd=parent)
    except OSError as e:
        # Linux says ENOTDIR (not ELOOP) for a symlink opened with O_DIRECTORY|O_NOFOLLOW: ask what it is.
        try:
            link = stat.S_ISLNK(os.stat(name, dir_fd=parent, follow_symlinks=False).st_mode)
        except OSError:
            link = False
        die(3 if link or e.errno == errno.ELOOP else 4)
    st = os.fstat(fd)
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != uid:
        die(4)
    return fd


# $HOME/.local/state may legitimately be a link (dotfile managers do that), so it is opened by path.
try:
    sfd = os.open(os.path.join(os.environ["HOME"], ".local", "state"), os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
except OSError:
    try:
        os.makedirs(os.path.join(os.environ["HOME"], ".local", "state"), 0o700, exist_ok=True)
        sfd = os.open(os.path.join(os.environ["HOME"], ".local", "state"), os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    except OSError:
        die(4)

base = child_dir(sfd, "omarchy")          # Omarchy's own folder: checked, never re-moded
state = child_dir(base, "omapegui")
images = child_dir(state, "images")
for fd in (state, images):
    try:
        os.fchmod(fd, 0o700)
    except OSError:
        die(6)


def tighten(dfd, name, strict):
    # fchmod 0600 on the opened file: regular, ours, one link, not a symlink.
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=dfd)
    except FileNotFoundError:
        return
    except OSError:
        if strict:
            die(5)
        return
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != uid or st.st_nlink != 1:
            if strict:
                die(5)
            return
        try:
            os.fchmod(fd, 0o600)
        except OSError:
            die(6)
    finally:
        os.close(fd)


def exists_strict(name):
    # A state file that is a symlink or not a regular file is refused outright.
    try:
        st = os.stat(name, dir_fd=state, follow_symlinks=False)
    except FileNotFoundError:
        return
    if not stat.S_ISREG(st.st_mode):
        die(5)


# Leftovers of an interrupted grab or save: regular files with those temp names, more than a minute old.
now = time.time()
for dfd in (state, images):
    for n in os.listdir(dfd):
        if n.startswith(".grab.") or n.startswith(".save."):
            try:
                st = os.stat(n, dir_fd=dfd, follow_symlinks=False)
                if stat.S_ISREG(st.st_mode) and now - st.st_mtime > 60:
                    os.unlink(n, dir_fd=dfd)
            except OSError:
                pass

for n in ("categories.json", "times.json", "salt"):
    exists_strict(n)
for n in ("categories.json", "times.json", "salt"):
    tighten(state, n, True)
for n in os.listdir(images):
    tighten(images, n, False)

# The salt: made once, 24 random bytes as 48 hex characters, never rewritten while it is non-empty.
def read_salt():
    try:
        fd = os.open("salt", os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=state)
    except OSError:
        return b""
    try:
        return os.read(fd, 4096)
    finally:
        os.close(fd)


s = read_salt()
if len(s.strip()) == 0:
    tmp = ".salt.%d" % os.getpid()
    try:
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=state)
    except OSError:
        die(7)
    try:
        os.write(fd, os.urandom(24).hex().encode())
        os.fsync(fd)
    except OSError:
        os.close(fd)
        try:
            os.unlink(tmp, dir_fd=state)
        except OSError:
            pass
        die(7)
    os.close(fd)
    try:
        os.rename(tmp, "salt", src_dir_fd=state, dst_dir_fd=state)
    except OSError:
        try:
            os.unlink(tmp, dir_fd=state)
        except OSError:
            pass
        die(7)
    tighten(state, "salt", True)
    s = read_salt()
if len(s.strip()) < 48:
    die(7)
sys.stdout.write(s.decode().strip() + "\n")
PY
