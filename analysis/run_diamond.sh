#!/bin/bash
# Searches your proteins against a DIAMOND database and writes the 4 columns build_organism.sh reads
# (qseqid sseqid stitle evalue), one best hit per protein.
#
#   bash analysis/run_diamond.sh <proteins.fa> <reference.dmnd> <out.tsv> [threads]
#
# Settings follow the Stowers MOOP pipeline: --ultra-sensitive, E-value 1e-5; the site shows the first
# (best) hit per protein. Needs diamond.
set -euo pipefail
[ $# -ge 3 ] || { echo "usage: run_diamond.sh <proteins.fa> <reference.dmnd> <out.tsv> [threads]" >&2; exit 1; }
diamond blastp --ultra-sensitive --evalue 1e-5 --max-target-seqs 1 \
  --threads "${4:-4}" --query "$1" --db "$2" --out "$3" \
  --outfmt 6 qseqid sseqid stitle evalue
echo "$3: $(cut -f1 "$3" | sort -u | wc -l) proteins with a hit"
echo "In organism.conf, add to DIAMOND_RESULTS:"
echo "  \"$3|<source name>|<version>|<source URL>|<accession URL>\""
