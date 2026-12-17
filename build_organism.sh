#!/bin/bash
# Builds (or adds to) a MOOP organism folder from a GFF3, FASTA files and optional DIAMOND/BLAST and
# InterProScan results. One assembly + one gene set per run; run again to add more.
#
#   bash build_organism.sh [-c organism.conf] [--fresh]
#
#   --fresh   start the organism's database over (deletes OUT_DIR/<Organism>/organism.sqlite first)
#
# Writes, in OUT_DIR/<Genus>_<species>/ (copy this folder into the site's organisms/ folder):
#   organism.sqlite                genes, annotations and the search index
#   organism.json                  names and feature types for the site
#   annotation_sources_cache.json  annotation source counts for the site
#   <ASSEMBLY>/genome.json, genome.fa (+ BLAST database)                       when GENOME_FASTA is set
#   <ASSEMBLY>/<GENE_SET>/geneset.json, genes.gff, protein.aa.fa, cds.nt.fa, transcript.nt.fa (+ BLAST databases)
# Parsed tables go to WORK_DIR/<Organism>/<ASSEMBLY>/<GENE_SET>/.
#
# Needs: perl with DBI + DBD::SQLite and URI::Escape, sqlite3 (with FTS5), curl.
# Optional: makeblastdb (BLAST on the site), samtools (FASTA indexes).
# The steps are the same core scripts the Stowers MOOP pipeline uses (CORE_FILES.tsv).

set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/lib/conf.sh"; find_conf organism.conf "$@"; set -- "${ARGS[@]}"

FRESH=0
for arg in "$@"; do
  case $arg in
    --fresh) FRESH=1 ;;
    *) echo "ERROR: unknown argument $arg (usage: build_organism.sh [-c organism.conf] [--fresh])" >&2; exit 1 ;;
  esac
done

# defaults, then the settings file
DIAMOND_RESULTS=() EXTRA_ANNOTATIONS=() GENOME_FASTA= CDS_FASTA= TRANSCRIPT_FASTA= INTERPROSCAN_RESULTS= GO_TSV=
GENOME_NAME= GENOME_DETAILS= COMMON_NAME= OUT_DIR=./organisms WORK_DIR=./work
SITE_SQL=https://raw.githubusercontent.com/MOOPGDB/moop/main/scripts/sql
FTS_SQL_URL=$SITE_SQL/build_fts_index.sql SITE_COLUMNS_URL=$SITE_SQL/site_columns.tsv
# shellcheck disable=SC1090
source "$CONF"

step() { echo; echo "== $*"; }
die()  { echo "ERROR: $*" >&2; exit 1; }
need_file() { [ -s "$2" ] || die "$1 is not set or not a readable file: '${2:-}'"; }

# --- check the settings before any work ----------------------------------------------------------
for name in GENUS SPECIES TAXON_ID ASSEMBLY GENOME_SOURCE GENE_SET GENE_SET_SOURCE; do
  [ -n "${!name:-}" ] || die "$name is not set in $CONF"
done
for name in ASSEMBLY GENE_SET; do
  [[ ${!name} =~ ^[A-Za-z0-9._-]+$ ]] || die "$name may hold letters, digits, '.', '_' and '-' only: '${!name}'"
done
need_file GFF "$GFF"
need_file PROTEIN_FASTA "$PROTEIN_FASTA"
for name in GENOME_FASTA CDS_FASTA TRANSCRIPT_FASTA INTERPROSCAN_RESULTS GO_TSV; do
  [ -z "${!name}" ] || need_file "$name" "${!name}"
done
[ -z "$INTERPROSCAN_RESULTS" ] || [ -n "${INTERPROSCAN_VERSION:-}" ] || die "INTERPROSCAN_VERSION is not set"
for entry in "${DIAMOND_RESULTS[@]}"; do
  IFS='|' read -r file source version source_url accession_url <<< "$entry"
  [ -n "$accession_url" ] || die "DIAMOND_RESULTS entry needs 5 fields (file|source|version|source URL|accession URL): $entry"
  need_file "DIAMOND_RESULTS file" "$file"
done
for file in "${EXTRA_ANNOTATIONS[@]}"; do
  need_file "EXTRA_ANNOTATIONS file" "$file"
  head -20 "$file" | grep -q '^## Annotation Type:' || die "$file has no '## Annotation Type:' header (docs/ANNOTATION_TYPES.md)"
done
for tool in perl sqlite3 curl; do command -v "$tool" >/dev/null || die "$tool is not on PATH"; done
perl -MDBI -MDBD::SQLite -MURI::Escape -e 1 2>/dev/null || die "perl needs DBI, DBD::SQLite and URI::Escape"

# the genome browser places genes by the GFF's sequence names: all must be in the genome
if [ -n "$GENOME_FASTA" ]; then
  missing_seqids=$(zcat -f "$GENOME_FASTA" | sed -n 's/^>\([^[:space:]]*\).*/\1/p' | sort -u |
                   comm -13 - <(zcat -f "$GFF" | awk -F'\t' '!/^#/ && NF >= 9 {print $1}' | sort -u))
  [ -z "$missing_seqids" ] || die "sequence names in $GFF that are not in $GENOME_FASTA (first 5):
$(echo "$missing_seqids" | head -5)
       The genome browser could not place these genes. Use the genome the GFF was made on."
fi

ORGANISM=${GENUS}_${SPECIES}
ORG_DIR=$(mkdir -p "$OUT_DIR/$ORGANISM" && cd "$OUT_DIR/$ORGANISM" && pwd)
ASSEMBLY_DIR=$ORG_DIR/$ASSEMBLY
GENE_SET_DIR=$ASSEMBLY_DIR/$GENE_SET
WORK=$(mkdir -p "$WORK_DIR/$ORGANISM/$ASSEMBLY/$GENE_SET" && cd "$WORK_DIR/$ORGANISM/$ASSEMBLY/$GENE_SET" && pwd)
DB=$ORG_DIR/organism.sqlite
abs() { (cd "$(dirname "$1")" && echo "$(pwd)/$(basename "$1")"); }
GFF=$(abs "$GFF"); PROTEIN_FASTA=$(abs "$PROTEIN_FASTA")

# --- the site's contracts: search index layout and the columns the site reads ---------------------
step "Checking the core files against the MOOP site"
FTS_SQL_URL="${FTS_SQL_URL:-}" FTS_CHECK="${FTS_CHECK:-1}" \
  bash "$HERE/scripts/check_fts_sql.sh" "$HERE/data_loaders/build_fts_index.sql"
status=0
SITE_COLUMNS_URL="${SITE_COLUMNS_URL:-}" SITE_COLUMNS_CHECK="${SITE_COLUMNS_CHECK:-1}" \
  perl "$HERE/scripts/check_site_columns.pl" "$HERE/data_loaders/create_schema_sqlite.sql" || status=$?
[ "$status" -eq 0 ] || [ "$status" -eq 2 ] || exit 1   # 2 = list not fetched: warned, carry on

# --- the database -----------------------------------------------------------------------------
if [ "$FRESH" = 1 ] && [ -e "$DB" ]; then
  step "--fresh: removing $DB"
  rm -f "$DB"
fi
if [ -e "$DB" ]; then
  # adding to an existing organism: the same gene set twice would mix two loads
  existing=$(sqlite3 "$DB" "SELECT count(*) FROM gene_set gs JOIN genome g ON g.genome_id = gs.genome_id
                            WHERE gs.gene_set_name = '$GENE_SET' AND g.genome_accession = '$ASSEMBLY';")
  [ "$existing" = 0 ] || die "gene set $GENE_SET of $ASSEMBLY is already in $DB; use --fresh to rebuild the organism"
else
  step "Creating $DB"
  sqlite3 "$DB" < "$HERE/data_loaders/create_schema_sqlite.sql"
fi

cd "$WORK"
cat > metadata.yaml <<EOF
genus: $GENUS
species: $SPECIES
common-name: $COMMON_NAME
ncbi-taxon-id: $TAXON_ID
genome-accession: $ASSEMBLY
genome-name: $GENOME_NAME
genome-source: $GENOME_SOURCE
details: $GENOME_DETAILS
EOF

step "Genes from $GFF"
perl "$HERE/analysis_parsers/parse_GFF3_to_MOOP_TSV.pl" "$GFF" metadata.yaml \
  "$(if [ -n "$CDS_FASTA" ]; then abs "$CDS_FASTA"; fi)" "$PROTEIN_FASTA" > features.tsv
# Annotation files name features by ID alone, so IDs must not repeat across an organism's gene sets.
# Checked before loading, so a clash leaves the database as it was.
clash=$(grep -v '^#' features.tsv | cut -f1 | sort -u > ids.txt
        sqlite3 "$DB" "SELECT feature_uniquename FROM feature;" | sort -u | comm -12 - ids.txt | head -3)
[ -z "$clash" ] || die "feature IDs of $GENE_SET are already used by another gene set of $ORGANISM, e.g.:
$clash
       Annotations could not tell the two apart. Give this gene set distinct IDs (e.g. a prefix)."
perl "$HERE/data_loaders/load_genes_sqlite.pl" "$DB" features.tsv "$GENE_SET"
genes=$(sqlite3 "$DB" "SELECT count(*) FROM feature f JOIN gene_set gs ON gs.gene_set_id = f.gene_set_id
                       WHERE gs.gene_set_name = '$GENE_SET' AND f.feature_type = 'gene';")
[ "$genes" -gt 0 ] || die "no genes loaded from $GFF"
echo "  genes in $GENE_SET: $genes"

# --- annotations ------------------------------------------------------------------------------
rm -f ./*.moop.tsv
for entry in "${DIAMOND_RESULTS[@]}"; do
  IFS='|' read -r file source version source_url accession_url <<< "$entry"
  step "Homologs: $source ($file)"
  perl "$HERE/analysis_parsers/parse_DIAMOND_to_MOOP_TSV.pl" "$(abs "$file")" "$source" "$version" \
    "$source_url" "$accession_url"
done
if [ -n "$INTERPROSCAN_RESULTS" ]; then
  step "InterProScan ($INTERPROSCAN_RESULTS)"
  [ -z "$GO_TSV" ] || cp "$GO_TSV" go.tsv    # else the parser downloads go.obo and makes go.tsv
  perl "$HERE/analysis_parsers/parse_InterProScan_to_MOOP_TSV.pl" "$(abs "$INTERPROSCAN_RESULTS")" \
    "$INTERPROSCAN_VERSION"
fi
for file in "${EXTRA_ANNOTATIONS[@]}"; do
  cp "$file" "./extra_$(basename "$file" .tsv).moop.tsv"   # already in MOOP format: loaded as is
done
shopt -s nullglob
annotation_files=(./*.moop.tsv)
if [ ${#annotation_files[@]} -gt 0 ]; then
  step "Loading ${#annotation_files[@]} annotation file(s)"
  perl "$HERE/data_loaders/load_annotations_sqlite.pl" "$DB" "${annotation_files[@]}"
fi

step "Search index and annotation source counts"
sqlite3 "$DB" < "$HERE/data_loaders/build_fts_index.sql"
perl "$HERE/data_loaders/make_annotation_sources_cache.pl" "$DB" "$ORG_DIR/annotation_sources_cache.json"
[ "$(sqlite3 "$DB" 'PRAGMA quick_check;')" = ok ] || die "$DB fails sqlite's quick_check"

# --- the site's side files --------------------------------------------------------------------
if [ ! -f "$ORG_DIR/organism.json" ]; then
  perl "$HERE/analysis_parsers/make_organisms_config.pl" metadata.yaml gene "mRNA,transcript"
  mv organism.json "$ORG_DIR/organism.json"
fi

# FASTA copies (unpacked) + indexes. The site's BLAST tool needs the BLAST databases.
have_blast=0; command -v makeblastdb >/dev/null && have_blast=1
have_samtools=0; command -v samtools >/dev/null && have_samtools=1
add_fasta() {  # add_fasta <source> <destination> <nucl|prot>
  local source=$1 dest=$2 type=$3
  # unpacked and rewrapped to 60 per line: samtools faidx needs every line of a record the same
  # length, and many FASTA files are not (a record's last-but-one line cut short, CRLF ends)
  zcat -f "$source" | perl -ne '
    s/\r?\n\z//;
    if (/^>/) { print_seq(); print "$_\n"; next }
    $seq .= $_;
    END { print_seq() }
    sub print_seq { $seq =~ s/\s+//g; print "$1\n" while $seq =~ /(.{1,60})/g; $seq = "" }
  ' > "$dest.tmp" && mv "$dest.tmp" "$dest"
  if [ $have_blast = 1 ]; then
    makeblastdb -in "$dest" -dbtype "$type" -parse_seqids -title "$(basename "$dest")" >/dev/null
  fi
  if [ $have_samtools = 1 ]; then samtools faidx "$dest"; fi
  echo "  $dest"
}
json() {  # json <file> <source> [genome_kind]: the site's genome.json / geneset.json, kept if present
  local file=$1 accession=$2 source=$3 kind=${4:-}
  [ -f "$file" ] && return
  { printf '{\n  "accession": "%s",\n  "name": "",\n  "source": "%s",\n' "$accession" "$source"
    [ -z "$kind" ] || printf '  "genome_kind": "%s",\n' "$kind"
    printf '  "date_added": "%s"\n}\n' "$(date +%Y-%m-%d)"; } > "$file"
}

step "FASTA files"
mkdir -p "$GENE_SET_DIR"
json "$ASSEMBLY_DIR/genome.json" "$ASSEMBLY" "$GENOME_SOURCE" genome
json "$GENE_SET_DIR/geneset.json" "$GENE_SET" "$GENE_SET_SOURCE"
[ -z "$GENOME_FASTA" ]     || add_fasta "$GENOME_FASTA"     "$ASSEMBLY_DIR/genome.fa"           nucl
add_fasta "$PROTEIN_FASTA" "$GENE_SET_DIR/protein.aa.fa" prot
# the site's genome browser builds its gene track and gene-name search from genes.gff: the same
# GFF the database was loaded from, so the IDs match
zcat -f "$GFF" > "$GENE_SET_DIR/genes.gff.tmp" && mv "$GENE_SET_DIR/genes.gff.tmp" "$GENE_SET_DIR/genes.gff"
echo "  $GENE_SET_DIR/genes.gff"
[ -z "$CDS_FASTA" ]        || add_fasta "$CDS_FASTA"        "$GENE_SET_DIR/cds.nt.fa"           nucl
[ -z "$TRANSCRIPT_FASTA" ] || add_fasta "$TRANSCRIPT_FASTA" "$GENE_SET_DIR/transcript.nt.fa"    nucl
[ $have_blast = 1 ]    || echo "WARNING: makeblastdb not found: no BLAST databases, so BLAST on the site will not find this gene set"
[ $have_samtools = 1 ] || echo "WARNING: samtools not found: no FASTA indexes (.fai)"

step "Done: $ORG_DIR"
sqlite3 "$DB" "SELECT 'gene sets: ' || count(*) FROM gene_set;
               SELECT 'features: ' || count(*) FROM feature;
               SELECT 'annotations: ' || count(*) FROM feature_annotation;"
echo "Copy $ORG_DIR into the MOOP site's organisms/ folder, then add it to a group in the site's admin pages."
