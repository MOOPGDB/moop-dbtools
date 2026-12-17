#!/bin/bash
# Runs InterProScan 5 on your proteins with GO terms, in the TSV form build_organism.sh reads.
#
#   bash analysis/run_interproscan.sh <proteins.fa> <out prefix> [cpus]
#
# Writes <out prefix>.tsv. Stop codons ('*') are removed first: InterProScan rejects them.
# Needs InterProScan 5 (interproscan.sh on PATH): install it from EBI as the README says.
# InterProScan 6 is not supported yet: on our cluster its PANTHER step gave no PANTHER GO terms
# (TreeGrafter failed silently, 2026-12-16). The parser reads v6 TSV, but v5 is what we test.
set -euo pipefail
[ $# -ge 2 ] || { echo "usage: run_interproscan.sh <proteins.fa> <out prefix> [cpus]" >&2; exit 1; }
command -v interproscan.sh >/dev/null || {
  echo "ERROR: interproscan.sh is not on PATH. Install InterProScan 5 (README: Install InterProScan 5)," >&2
  echo "       then: export PATH=/path/to/interproscan-5.78-109.0:\$PATH" >&2
  exit 1; }
# the version, e.g. 5.78-109.0, also what organism.conf's INTERPROSCAN_VERSION needs
version=$(interproscan.sh --version 2>/dev/null | sed -n 's/^InterProScan version \([0-9][0-9.-]*\).*/\1/p' | head -1)
case $version in
  5.*) echo "InterProScan $version" ;;
  *)   echo "ERROR: expected InterProScan 5, got '${version:-unknown}'" >&2; exit 1 ;;
esac
clean=$2.input.fa
sed '/^>/!s/\*//g' "$1" > "$clean"
interproscan.sh --input "$clean" --output-file-base "$2" --formats TSV \
  --goterms --iprlookup --cpu "${3:-4}"
rm -f "$clean"
echo "$2.tsv done. In organism.conf:"
echo "  INTERPROSCAN_RESULTS=$2.tsv"
echo "  INTERPROSCAN_VERSION=$version"
