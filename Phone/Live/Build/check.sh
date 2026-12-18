#!/bin/sh
# Validate the built pair without installing, signing, uploading or opening it.
# Public assessment uses the system's Apple trust and ticket checks.
set -eu
here=$(CDPATH='' cd "$(dirname "$0")" && pwd)
case "${1:-development}" in
  development|candidate|public) test "$#" -le 3 || exit 64 ;;
  package) test "$#" -eq 4 || { echo 'Usage: check.sh package MAC.app PHONE.app NEW.zip' >&2; exit 64; } ;;
  *) echo 'Usage: check.sh [development|candidate|public [MAC.app [PHONE.app]]]' >&2; exit 64 ;;
esac
exec python3 -B "$here/release.py" "$@"
