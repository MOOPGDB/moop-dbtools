#!/bin/bash
# Checks that every file in CORE_FILES.tsv is an exact copy of the same path in moop-pipeline.
# moop-pipeline (MOOPGDB/moop-pipeline) owns these files; this repo keeps copies so it can build an
# organism on its own. When a copy differs, copy moop-pipeline's file over ours: never edit it here.
#
#   tests/check_core_files.sh                 compare with moop-pipeline main on GitHub
#   tests/check_core_files.sh /path/to/clone  compare with a local moop-pipeline clone instead
#
# Exit 0: all identical. Exit 1: a copy differs, is missing, or cannot be fetched.
set -uo pipefail
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SOURCE=${1:-https://raw.githubusercontent.com/MOOPGDB/moop-pipeline/main}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fails=0 checked=0
while IFS= read -r path; do
  # skip comments and the header
  case "$path" in ''|'#'*|path) continue ;; esac
  checked=$((checked + 1))
  ours="$REPO/$path"
  if [ ! -f "$ours" ]; then echo "MISSING  $path"; fails=$((fails + 1)); continue; fi
  if [ -d "$SOURCE" ]; then
    theirs="$SOURCE/$path"
  else
    theirs="$T/theirs"
    curl -fsSL --max-time 30 --retry 2 "$SOURCE/$path" -o "$theirs" || {
      echo "NO FETCH $path ($SOURCE/$path)"; fails=$((fails + 1)); continue; }
  fi
  if cmp -s "$ours" "$theirs"; then
    echo "same     $path"
  else
    echo "DIFFERS  $path"
    diff "$ours" "$theirs" | head -10 | sed 's/^/           /'
    fails=$((fails + 1))
  fi
done < "$REPO/CORE_FILES.tsv"

if [ "$fails" -gt 0 ]; then
  echo "$fails of $checked core files are not moop-pipeline's exact copy."
  echo "Copy each from moop-pipeline (same path) and commit; never edit them in this repo."
  exit 1
fi
echo "all $checked core files are moop-pipeline's exact copy"
