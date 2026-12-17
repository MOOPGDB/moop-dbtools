#!/bin/bash
# Runs InterProScan on your proteins with GO terms, in the TSV form build_organism.sh reads.
#
#   bash analysis/run_interproscan.sh <proteins.fa> <out prefix> [cpus]
#
# Writes <out prefix>.tsv. Stop codons ('*') are removed first: InterProScan rejects them.
# Needs interproscan.sh on PATH (https://interproscan-docs.readthedocs.io).
set -euo pipefail
[ $# -ge 2 ] || { echo "usage: run_interproscan.sh <proteins.fa> <out prefix> [cpus]" >&2; exit 1; }
clean=$2.input.fa
sed '/^>/!s/\*//g' "$1" > "$clean"
interproscan.sh --input "$clean" --output-file-base "$2" --formats TSV \
  --goterms --iprlookup --cpu "${3:-4}"
rm -f "$clean"
echo "$2.tsv done. In organism.conf:"
echo "  INTERPROSCAN_RESULTS=$2.tsv"
echo "  INTERPROSCAN_VERSION=<the InterProScan version, e.g. 5.73-104.0>"
