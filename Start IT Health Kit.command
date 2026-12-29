#!/bin/bash
# Double-click to open IT Health Kit on a Mac. Also works on Linux from a terminal.
# Options are passed to the server, for example: --data /Volumes/IT/health-data
cd "$(dirname "$0")" || exit 1
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"

if ! python3 -c 'import sys; sys.exit(sys.version_info < (3, 8))' 2>/dev/null; then
  echo "IT Health Kit needs Python 3.8 or newer."
  echo "Install it from https://www.python.org/downloads/ and open this again."
  read -r -p "Press Return to close."
  exit 1
fi

DATA="$HOME/IT Health Kit Data"
# Results include serial numbers and account names, so keep a new folder private
[ $# -gt 0 ] || [ -d "$DATA" ] || mkdir -m 700 "$DATA" || exit 1
exec python3 server/server.py --data "$DATA" --open "$@"
