#!/bin/bash
# OmaPegui helper: copy an image into the plugin's own images folder.
#   img-save.sh <source file> <file name>
# Everything is done by imgio.py: the source is opened once, checked on that descriptor and read with a hard
# byte limit (see the comments there). Exit status 1 for any refusal.
set -u
umask 077
[[ -n ${HOME:-} ]] || exit 1
command -v python3 >/dev/null 2>&1 || exit 1
dir=$(cd "$(dirname "$0")" && pwd) || exit 1
exec python3 -B "$dir/imgio.py" save "$@"
