#!/bin/bash
# End-to-end test of build_organism.sh on test_data/ (4 chameleon genes, Swiss-Prot and Ensembl hits,
# InterProScan). Offline: the site checks are skipped here (CI runs them on their own) and GO names
# come from test_data/go.tsv. Builds into a temp folder, then checks:
#   - the folder layout the site reads, and the database (genes, annotations, search index stamp);
#   - the same gene set again is refused; --fresh rebuilds it; a second gene set is added.
set -u
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cd "$T"
fails=0
ok()   { echo "ok   $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else fail "$1"; fi; }   # check <description> <shell test>

# a made-up genome long enough for the GFF's coordinates (CHR01, 400 kb)
perl -e 'print ">CHR01\n"; print "ACGT" x 25, "\n" for 1 .. 4000' > genome.fa

# a second gene set with its own IDs: the test data with CCA3 -> CCB3 in every ID
mkdir -p set2
for f in genomic.gff3 protein.aa.fa UNIPROT_sprot.tophit.tsv ENS_homo_sapiens.tophit.tsv iprscan_results.tsv; do
  sed 's/CCA3\([gt]\)/CCB3\1/g' "$REPO/test_data/$f" > "set2/$f"
done

write_conf() {  # write_conf <file> <gene set> [data folder]
  cat > "$1" <<EOF
GENUS=Chamaeleo
SPECIES=calyptratus
COMMON_NAME="Veiled chameleon"
TAXON_ID=179908
ASSEMBLY=CCA3
GENOME_NAME=
GENOME_SOURCE=in-house
GENOME_DETAILS="Test data."
GENOME_FASTA=$T/genome.fa
GENE_SET=$2
GENE_SET_SOURCE=Helixer
GFF=${3:-$REPO/test_data}/genomic.gff3
PROTEIN_FASTA=${3:-$REPO/test_data}/protein.aa.fa
DIAMOND_RESULTS=(
  "${3:-$REPO/test_data}/UNIPROT_sprot.tophit.tsv|UniProtKB/Swiss-Prot|2024_01|https://www.uniprot.org|https://www.uniprot.org/uniprotkb/"
  "${3:-$REPO/test_data}/ENS_homo_sapiens.tophit.tsv|Ensembl Homo sapiens|113|https://www.ensembl.org|https://www.ensembl.org/id/"
)
INTERPROSCAN_RESULTS=${3:-$REPO/test_data}/iprscan_results.tsv
INTERPROSCAN_VERSION=5.73-104.0
GO_TSV=$REPO/test_data/go.tsv
OUT_DIR=$T/organisms
WORK_DIR=$T/work
FTS_CHECK=0
SITE_COLUMNS_CHECK=0
EOF
}
write_conf one.conf HELIXER_TEST
write_conf two.conf SECOND_SET "$T/set2"
write_conf clash.conf CLASH_SET

ORG=$T/organisms/Chamaeleo_calyptratus
DB=$ORG/organism.sqlite
q() { sqlite3 "$DB" "$1"; }

bash "$REPO/build_organism.sh" -c one.conf > build1.log 2>&1
check "first build succeeds" "[ $? -eq 0 ]" || { tail -20 build1.log; }
for f in organism.sqlite organism.json annotation_sources_cache.json CCA3/genome.json CCA3/genome.fa \
         CCA3/HELIXER_TEST/geneset.json CCA3/HELIXER_TEST/protein.aa.fa CCA3/HELIXER_TEST/genes.gff; do
  check "writes $f" "[ -s '$ORG/$f' ]"
done
if command -v makeblastdb >/dev/null; then
  check "BLAST database for the proteins" "ls '$ORG'/CCA3/HELIXER_TEST/protein.aa.fa.p* >/dev/null 2>&1"
fi
check "4 genes" "[ \"\$(q \"SELECT count(*) FROM feature WHERE feature_type = 'gene'\")\" = 4 ]"
check "gene names from the GFF" "[ \"\$(q \"SELECT feature_name FROM feature WHERE feature_uniquename = 'CCA3g004839000.1'\")\" = SLC2A6 ]"
check "Swiss-Prot and Ensembl homologs" "[ \"\$(q \"SELECT count(*) FROM annotation_source WHERE annotation_type = 'Homologs'\")\" = 2 ]"
check "InterProScan domains" "[ \"\$(q \"SELECT count(*) FROM annotation_source WHERE annotation_source_name LIKE 'InterProScan%'\")\" -gt 5 ]"
check "GO terms with names" "[ \"\$(q \"SELECT count(*) FROM annotation a JOIN annotation_source s USING (annotation_source_id)
                                         WHERE s.annotation_type = 'Gene Ontology' AND a.annotation_description <> ''\")\" -gt 0 ]"
check "search index stamp 1" "[ \"\$(q 'PRAGMA user_version')\" = 1 ]"
check "search index has every annotation row" \
  "[ \"\$(q 'SELECT count(*) FROM feature_annotation_search')\" = \"\$(q 'SELECT count(*) FROM feature_annotation')\" ]"
check "search finds a gene by its domain" \
  "[ \"\$(q \"SELECT count(*) FROM feature_annotation_search WHERE feature_annotation_search MATCH 'transporter'\")\" -gt 0 ]"
check "organism.json names the species" "grep -q '\"species\": \"calyptratus\"' '$ORG/organism.json'"

check "genes.gff is the GFF the database was loaded from" "cmp -s '$REPO/test_data/genomic.gff3' '$ORG/CCA3/HELIXER_TEST/genes.gff'"

# a genome that lacks the GFF's sequence (CHR01) is refused before any work
perl -e 'print ">OTHER\n", "ACGT" x 25, "\n"' > wrong_genome.fa
sed "s#^GENOME_FASTA=.*#GENOME_FASTA=$T/wrong_genome.fa#; s#^GENE_SET=.*#GENE_SET=WRONG_GENOME#" one.conf > wrong.conf
bash "$REPO/build_organism.sh" -c wrong.conf > build6.log 2>&1
check "a GFF naming sequences the genome lacks is refused" "[ $? -ne 0 ] && grep -q 'not in' build6.log"

bash "$REPO/build_organism.sh" -c one.conf > build2.log 2>&1
check "the same gene set again is refused" "[ $? -ne 0 ] && grep -q 'already in' build2.log"

before=$(q 'SELECT count(*) FROM feature_annotation')
bash "$REPO/build_organism.sh" -c one.conf --fresh > build3.log 2>&1
check "--fresh rebuilds" "[ $? -eq 0 ] && [ \"\$(q 'SELECT count(*) FROM feature_annotation')\" = $before ]"

genes_before=$(q 'SELECT count(*) FROM feature')
bash "$REPO/build_organism.sh" -c clash.conf > build5.log 2>&1
check "a gene set reusing another set's IDs is refused, database unchanged" \
  "[ $? -ne 0 ] && grep -q 'already used by another gene set' build5.log && [ \"\$(q 'SELECT count(*) FROM feature')\" = $genes_before ]"

bash "$REPO/build_organism.sh" -c two.conf > build4.log 2>&1
check "a second gene set is added" "[ $? -eq 0 ] && [ \"\$(q 'SELECT count(*) FROM gene_set')\" = 2 ] && [ -s '$ORG/CCA3/SECOND_SET/protein.aa.fa' ]"
check "search index covers both gene sets" \
  "[ \"\$(q 'SELECT count(*) FROM feature_search')\" = \"\$(q 'SELECT count(*) FROM feature')\" ]"

if [ $fails -eq 0 ]; then echo "all ok"; exit 0; fi
echo "$fails failed"
for log in build*.log; do
  echo "--- $log (last 15 lines)"; tail -15 "$log"
  # GitHub Actions: an annotation shows on the run page without signing in
  [ -n "${GITHUB_ACTIONS:-}" ] && echo "::error title=$log::$(tail -15 "$log" | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')"
done
exit 1
