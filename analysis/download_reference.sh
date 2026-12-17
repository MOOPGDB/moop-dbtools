#!/bin/bash
# Downloads a reference protein set for DIAMOND searches and makes its DIAMOND database.
#
#   bash analysis/download_reference.sh sprot            UniProtKB/Swiss-Prot, current release
#   bash analysis/download_reference.sh human [RELEASE]  Ensembl human proteins (default release 115)
#
# Writes into ./references/: the FASTA (.fa.gz), the DIAMOND database (.dmnd) and <name>.VERSION.txt,
# the version to give as "source version" in organism.conf. Needs curl and diamond.
set -euo pipefail
which=${1:-}; release=${2:-115}
mkdir -p references; cd references
case $which in
  sprot)
    url=https://ftp.uniprot.org/pub/databases/uniprot/current_release/knowledgebase/complete
    curl -fL -o sprot.fa.gz "$url/uniprot_sprot.fasta.gz"
    # the release, e.g. 2025_01, from UniProt's release date file
    curl -fsL "$url/reldate.txt" | sed -n 's/.*Release \([0-9_]*\).*/\1/p' | head -1 > sprot.VERSION.txt
    diamond makedb --in sprot.fa.gz -d sprot ;;
  human)
    url=https://ftp.ensembl.org/pub/release-$release/fasta/homo_sapiens/pep
    curl -fL -o human.fa.gz "$url/Homo_sapiens.GRCh38.pep.all.fa.gz"
    echo "$release" > human.VERSION.txt
    diamond makedb --in human.fa.gz -d human ;;
  *) echo "usage: download_reference.sh sprot | human [ENSEMBL_RELEASE]" >&2; exit 1 ;;
esac
echo "references/$which.dmnd ready (version $(cat "$which.VERSION.txt"))"
