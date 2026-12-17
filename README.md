# moop-dbtools

Build a MOOP organism from your own files: a GFF3, FASTA files, and optional DIAMOND/BLAST and
InterProScan results. One command makes the organism folder a MOOP site reads; copy it into the site's
`organisms/` folder and add it to a group.

MOOP (Many Organisms One Platform): the site is [MOOPGDB/moop](https://github.com/MOOPGDB/moop).
This is the simple path. The Stowers MOOP installation builds its organisms with
[moop-pipeline](https://github.com/MOOPGDB/moop-pipeline), which adds gene naming, OMA orthologs, GO
transfer, KEGG and more; the database steps here are the same files (see [Same core as
moop-pipeline](#same-core-as-moop-pipeline)).

Run it anywhere (laptop, cluster), not on the web server: only the finished folder goes to the site.

## Install

```bash
conda env create -f environment.yml
conda activate moop-dbtools
```

Needed: perl with DBI, DBD::SQLite and URI::Escape; `sqlite3` with FTS5; `curl`. For BLAST on the site:
`makeblastdb`. Optional: `samtools` (FASTA indexes). `diamond` only if you run the searches yourself.

### Install InterProScan 5 (only to run it yourself)

Use InterProScan **5** from EBI, the version moop-dbtools is tested with (5.78-109.0, December 2026).
Not conda: bioconda's package is older (5.59) and does not include the data. The release is a 7 GB
download with everything included; it needs Linux, Java 11 or newer, Perl and Python 3.

```bash
V=5.78-109.0
U=http://ftp.ebi.ac.uk/pub/software/unix/iprscan/5/$V
curl -fLO $U/interproscan-$V-64-bit.tar.gz
curl -fLO $U/interproscan-$V-64-bit.tar.gz.md5
md5sum -c interproscan-$V-64-bit.tar.gz.md5
tar -xzf interproscan-$V-64-bit.tar.gz
cd interproscan-$V
python3 setup.py -f interproscan.properties   # indexes the models, once
export PATH=$PWD:$PATH
```

Check it with `interproscan.sh -i test_proteins.fasta -f tsv` in that folder
([InterProScan 5 docs](https://interproscan-docs.readthedocs.io/en/v5/)). InterProScan 6 (Nextflow, containers) is
not supported yet: in our test it gave no PANTHER GO terms. The parser does read its TSV.

## Build an organism

1. Copy `organism.conf.example` to `organism.conf` and fill it in: organism, assembly, gene set, and the
   paths to your files.
2. Run:
   ```bash
   bash build_organism.sh -c organism.conf
   ```
3. Copy `organisms/<Genus>_<species>/` into the site's `organisms/` folder, then add the organism to a
   group in the site's admin pages.

Add another gene set or assembly to the same organism by running again with a second settings file.
`--fresh` starts the organism's database over.

### Inputs

| Setting | File | Notes |
|---|---|---|
| `GFF` | GFF3 | gene and mRNA (or transcript) lines with `ID=`/`Parent=`, and CDS lines. `Name=` and `Note=` become the gene name and description. RefSeq and Ensembl GFF3 are recognised. |
| `PROTEIN_FASTA` | proteins | IDs = the mRNA IDs in the GFF (or `<mRNA ID>:pep`) |
| `CDS_FASTA`, `TRANSCRIPT_FASTA` | optional | |
| `GENOME_FASTA` | optional | genome BLAST on the site |
| `DIAMOND_RESULTS` | DIAMOND/BLAST tabular, one entry per search | columns `qseqid sseqid stitle evalue`; best hit first per protein |
| `INTERPROSCAN_RESULTS` | InterProScan TSV | with `--goterms` for GO terms; domains, families and GO are loaded per member database |
| `EXTRA_ANNOTATIONS` | any analysis | already in MOOP's annotation format: [docs/ANNOTATION_TYPES.md](docs/ANNOTATION_TYPES.md) |

With `GENOME_FASTA`, every sequence name in the GFF must be in the genome, or the genome browser cannot
place the genes. Annotation IDs (column 1) must match the mRNA or protein IDs. A gene set's IDs must not repeat another
gene set's IDs in the same organism: annotations name features by ID alone. The build checks both and
stops before changing the database.

### Running the searches

If you do not have results yet (needs `diamond`, and InterProScan 5 installed as above):

```bash
bash analysis/download_reference.sh sprot            # UniProtKB/Swiss-Prot -> references/sprot.dmnd
bash analysis/run_diamond.sh proteins.fa references/sprot.dmnd sprot.tsv 8
bash analysis/run_interproscan.sh proteins.fa iprscan 8
```

Each script prints the lines to add to `organism.conf`.

### Output

```text
organisms/<Genus>_<species>/
    organism.sqlite                 genes, annotations, search index
    organism.json                   names and feature types
    annotation_sources_cache.json   annotation counts per source
    <ASSEMBLY>/
        genome.json, genome.fa (+ BLAST database)
        <GENE_SET>/
            geneset.json, genes.gff (the input GFF: the genome browser's gene track)
            protein.aa.fa, cds.nt.fa, transcript.nt.fa (+ BLAST databases)
work/...                            parsed tables (not needed by the site)
```

## Checks against the site

Before building, `build_organism.sh` checks the two things a site depends on, against the current
MOOPGDB/moop:

- `scripts/check_fts_sql.sh`: the search index SQL is the site's exact copy;
- `scripts/check_site_columns.pl`: the schema has every column the site reads.

Without network, set `FTS_CHECK=0` and `SITE_COLUMNS_CHECK=0` in `organism.conf`.

## Same core as moop-pipeline

The schema, the loaders, the search index SQL and the GFF3, DIAMOND and InterProScan parsers are exact
copies of [moop-pipeline](https://github.com/MOOPGDB/moop-pipeline)'s files, at the same paths. They are
listed in [CORE_FILES.tsv](CORE_FILES.tsv), and CI (`tests/check_core_files.sh`, also daily) fails when a
copy differs. Do not edit them here: change moop-pipeline, then copy. (Plan: this repo becomes the owner
of the core, and moop-pipeline uses it.)

## Tests

```bash
bash tests/build_organism_test.sh   # end to end on test_data/ (offline)
bash tests/check_core_files.sh      # core files = moop-pipeline's
```

## License

MIT. To cite, see [CITATION.cff](CITATION.cff).
