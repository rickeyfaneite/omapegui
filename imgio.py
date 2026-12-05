# OmaPegui helper (used by img-save.sh and img-put.sh): copy an image file out of Omarchy's
# clipboard-images folder or the plugin's own images folder, with the source opened exactly once.
#
#   imgio.py save <source path> <file name>      copy it into the plugin's images folder
#   imgio.py preview <stock source path>         copy it into the private preview cache, print the copy's path
#   imgio.py put [--copy-only] <mime> <source>   put it on the clipboard (and send Shift+Insert)
#
# Nothing is looked up twice. The folders are opened from $HOME/.local/state one level at a time with
# O_NOFOLLOW, and the source file is opened relative to its folder's descriptor with
# O_NOFOLLOW | O_NONBLOCK (so a FIFO can never block it). That descriptor is checked (fstat: a regular
# file within the byte cap), its signature is checked from the same descriptor, and every byte is read
# from it with a hard limit counted on the bytes actually read, whatever the size said. A save writes a
# temporary file (O_EXCL, 0600) next to the destination, relative to the opened images folder, and renames
# it over the destination only when complete; over the limit or on any error the partial file is removed.
# Exit status 1 for any refusal.
import hashlib, os, stat, subprocess, sys, time

CAP = 8 * 1024 * 1024
NAME_RE = None
EXT_OF_MIME = {"image/png": "png", "image/jpeg": "jpg", "image/webp": "webp", "image/gif": "gif"}
O_DIR = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC


def die(code=1):
    sys.exit(code)


def valid_name(name):
    import re
    return re.fullmatch(r"[0-9a-f]{32,64}\.(png|jpg|webp|gif)", name) is not None


def safe_component(name):
    # One path component, nothing that could climb or hide: used for source file names.
    return (0 < len(name) <= 255 and "/" not in name and "\0" not in name and name not in (".", "..")
            and not name.startswith("."))


def signature_ok(ext, head):
    if ext == "png":
        return head.startswith(b"\x89PNG\r\n\x1a\n")
    if ext in ("jpg", "jpeg"):
        return head.startswith(b"\xff\xd8\xff")
    if ext == "gif":
        return head[:6] in (b"GIF87a", b"GIF89a")
    if ext == "webp":
        return len(head) >= 12 and head[:4] == b"RIFF" and head[8:12] == b"WEBP"
    return False


def open_dirs(*names):
    """Open $HOME/.local/state, then each name below it without following a link. Returns the last fd."""
    home = os.environ.get("HOME", "")
    if not home:
        die()
    try:
        fd = os.open(os.path.join(home, ".local", "state"), os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
        for n in names:
            nfd = os.open(n, O_DIR, dir_fd=fd)
            os.close(fd)
            fd = nfd
            if not stat.S_ISDIR(os.fstat(fd).st_mode):
                die()
        return fd
    except OSError:
        die()


def open_source(src):
    """Open the source once. Only a file directly inside one of the two image folders is accepted."""
    home = os.environ.get("HOME", "")
    base = os.path.join(home, ".local", "state", "omarchy")
    for folder, names in ((os.path.join(base, "clipboard-images"), ("omarchy", "clipboard-images")),
                          (os.path.join(base, "omapegui", "images"), ("omarchy", "omapegui", "images"))):
        prefix = folder + "/"
        if src.startswith(prefix) and safe_component(src[len(prefix):]):
            name = src[len(prefix):]
            dfd = open_dirs(*names)
            try:
                fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=dfd)
            except OSError:
                die()
            finally:
                os.close(dfd)
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_size > CAP:
                os.close(fd)
                die()
            return fd
    die()


def read_chunks(fd, cap, handle):
    """Read the descriptor to its end, handing each chunk to handle(chunk). Returns the bytes read, or None
    as soon as more than `cap` bytes have been read (the limit is on bytes actually read)."""
    total = 0
    while True:
        want = min(65536, cap + 1 - total)
        if want <= 0:
            return None
        try:
            b = os.read(fd, want)
        except OSError:
            return None
        if not b:
            return total
        total += len(b)
        if total > cap:
            return None
        handle(b)


def write_all(fd, data):
    """Write every byte or raise: a short write is carried on, a write that makes no progress is an error,
    so a truncated file is never taken for a complete one."""
    view = memoryview(data)
    off = 0
    while off < len(view):
        n = os.write(fd, view[off:])
        if n is None or n <= 0:
            raise OSError("short write")
        off += n


def first_bytes(fd):
    """Up to 16 bytes from the start, read from the descriptor (more is read later by the same fd)."""
    head = b""
    while len(head) < 16:
        b = os.read(fd, 16 - len(head))
        if not b:
            break
        head += b
    return head


def do_save(src, name):
    if not valid_name(name):
        die()
    ext = name.rsplit(".", 1)[1]
    sfd = open_source(src)
    ofd = open_dirs("omarchy", "omapegui", "images")
    if os.fstat(ofd).st_uid != os.geteuid():
        die()
    try:
        head = first_bytes(sfd)
    except OSError:
        die()
    if not signature_ok(ext, head):
        die()
    try:
        cur = os.stat(name, dir_fd=ofd, follow_symlinks=False)
        if not stat.S_ISREG(cur.st_mode):
            die()
    except FileNotFoundError:
        pass
    except OSError:
        die()
    tmp = ".save." + os.urandom(8).hex()
    try:
        tfd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=ofd)
    except OSError:
        die()
    ok = False
    try:
        write_all(tfd, head)
        n = read_chunks(sfd, CAP - len(head), lambda b: write_all(tfd, b))
        if n is not None:
            os.fsync(tfd)
            os.close(tfd)
            tfd = -1
            os.rename(tmp, name, src_dir_fd=ofd, dst_dir_fd=ofd)
            ok = True
    except OSError:
        ok = False
    finally:
        if tfd >= 0:
            os.close(tfd)
        if not ok:
            try:
                os.unlink(tmp, dir_fd=ofd)
            except OSError:
                pass
    die(0 if ok else 1)


PREVIEW_MAX_AGE = 24 * 3600
PREVIEW_MAX_FILES = 1000
PREVIEW_MAX_BYTES = 1024 * 1024 * 1024
PREVIEW_RECENT = 3600   # a copy touched within the last hour is never removed by the ceilings
PREVIEW_EXT = {"png": "png", "jpg": "jpg", "jpeg": "jpg", "webp": "webp"}


def do_preview(src):
    """Copy a stock history image into the plugin's private preview cache and print the copy's path.
    Only PNG, JPEG and WebP are copied (a GIF never is). The bytes come from the one descriptor the source was
    opened with, signature-checked and limited by the bytes actually read; the copy is named by its content
    hash, written 0600 in a 0700 folder; copies unused for a day, and the oldest beyond 1000 files or 256 MiB, are removed."""
    home = os.environ.get("HOME", "")
    prefix = os.path.join(home, ".local", "state", "omarchy", "clipboard-images") + "/"
    if not src.startswith(prefix):
        die()
    ext = PREVIEW_EXT.get(src.rsplit(".", 1)[-1].lower()) if "." in src else None
    if ext is None:
        die()
    sfd = open_source(src)
    try:
        head = first_bytes(sfd)
    except OSError:
        die()
    if not signature_ok(ext, head):
        die()
    parts = [head]
    if read_chunks(sfd, CAP - len(head), parts.append) is None:
        die()
    data = b"".join(parts)
    base = open_dirs("omarchy", "omapegui")
    try:
        os.mkdir("preview-cache", 0o700, dir_fd=base)
    except FileExistsError:
        pass
    except OSError:
        die()
    try:
        cfd = os.open("preview-cache", O_DIR, dir_fd=base)
    except OSError:
        die()
    finally:
        os.close(base)
    st = os.fstat(cfd)
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.geteuid():
        die()
    try:
        os.fchmod(cfd, 0o700)
    except OSError:
        die()
    name = hashlib.sha256(data).hexdigest()[:40] + "." + ext
    have = False
    try:
        cur = os.stat(name, dir_fd=cfd, follow_symlinks=False)
        have = stat.S_ISREG(cur.st_mode) and cur.st_size == len(data)
    except FileNotFoundError:
        pass
    except OSError:
        die()
    if not have:
        tmp = ".pv." + os.urandom(8).hex()
        try:
            tfd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=cfd)
        except OSError:
            die()
        ok = False
        try:
            write_all(tfd, data)
            os.fsync(tfd)
            os.close(tfd)
            tfd = -1
            os.rename(tmp, name, src_dir_fd=cfd, dst_dir_fd=cfd)
            ok = True
        except OSError:
            ok = False
        finally:
            if tfd >= 0:
                os.close(tfd)
            if not ok:
                try:
                    os.unlink(tmp, dir_fd=cfd)
                except OSError:
                    pass
        if not ok:
            die()
    else:
        try:
            os.utime(name, None, dir_fd=cfd, follow_symlinks=False)
        except (OSError, NotImplementedError):
            pass
    prune_previews(cfd, name)
    sys.stdout.write(os.path.join(home, ".local", "state", "omarchy", "omapegui", "preview-cache", name))
    sys.stdout.flush()
    die(0)


def prune_previews(cfd, keep_name, now=None, max_age=PREVIEW_MAX_AGE, max_files=PREVIEW_MAX_FILES,
                   max_bytes=PREVIEW_MAX_BYTES, recent=PREVIEW_RECENT):
    """Remove copies not used for max_age seconds (a copy that is shown again is touched, so the panel keeps
    what it still shows), any stray temp file, and anything that is not a regular file. Then, if the folder is
    still over max_files or max_bytes, remove the oldest first. The copy just made, and any copy touched within `recent` seconds (this
    session's), are never removed by the ceilings."""
    now = time.time() if now is None else now
    try:
        items = []
        for e in os.scandir(cfd):
            try:
                st = e.stat(follow_symlinks=False)
            except OSError:
                continue
            if e.name == keep_name:
                items.append((st.st_mtime, e.name, st.st_size))
                continue
            if (not stat.S_ISREG(st.st_mode) or (e.name.startswith(".pv.") and now - st.st_mtime > 120)
                    or now - st.st_mtime > max_age):
                try:
                    os.unlink(e.name, dir_fd=cfd)
                except OSError:
                    pass
                continue
            if e.name.startswith(".pv."):
                continue
            items.append((st.st_mtime, e.name, st.st_size))
        items.sort()
        count = len(items)
        total = sum(i[2] for i in items)
        for mtime, nm, size in items:
            if count <= max_files and total <= max_bytes:
                break
            if nm == keep_name or now - mtime < recent:
                continue
            try:
                os.unlink(nm, dir_fd=cfd)
            except OSError:
                continue
            count -= 1
            total -= size
    except OSError:
        pass


def do_put(copy_only, mime, src):
    ext = EXT_OF_MIME.get(mime)
    if ext is None:
        die()
    sfd = open_source(src)
    try:
        head = first_bytes(sfd)
    except OSError:
        die()
    if not signature_ok(ext, head):
        die()
    parts = [head]
    n = read_chunks(sfd, CAP - len(head), parts.append)
    if n is None:
        die()
    data = b"".join(parts)
    try:
        r = subprocess.run(["wl-copy", "--type", mime], input=data, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=15)
    except (OSError, subprocess.SubprocessError):
        die()
    if r.returncode != 0:
        die()
    if copy_only:
        die(0)
    time.sleep(0.15)
    try:
        r = subprocess.run(["wtype", "-M", "shift", "-k", "Insert", "-m", "shift"], timeout=10)
    except (OSError, subprocess.SubprocessError):
        die()
    die(r.returncode)


def main(argv):
    os.umask(0o077)
    if len(argv) >= 4 and argv[1] == "save":
        do_save(argv[2], argv[3])
    elif len(argv) >= 3 and argv[1] == "preview":
        do_preview(argv[2])
    elif len(argv) >= 2 and argv[1] == "put":
        a = argv[2:]
        copy_only = bool(a) and a[0] == "--copy-only"
        if copy_only:
            a = a[1:]
        if len(a) < 2:
            die()
        do_put(copy_only, a[0], a[1])
    die()


if __name__ == "__main__":
    main(sys.argv)
