# Portability leaderboard

A static page showing how hard each repo in the pinned corpus (`benchmarks/corpus.json`) is to
port to Fish, graded by `fishc survey` at each release, and what each release unblocked: the
features the previous release's ranking still waited on that this one no longer does, the change
in the share of the corpus's lines that are portable, and any repo whose grade moved.

## Building it locally

1. Record the release's ranking with the fishc being released. This fetches each pinned repo at
   its commit (git and the network), ranks the corpus and surveys each repo for its grade:

       fishc run scripts/corpus.fsh -- --fishc build/fishc --plan religion/build-plan.md --record

   It writes `benchmarks/rankings/v<version>.json`, the version being what that fishc prints.
   Commit it beside the earlier releases' records: the page is made from all of them.

2. Write the page:

       fishc run scripts/leaderboard.fsh -- [--rankings <dir>] [--out <dir>]

   It reads every `*.json` record in `benchmarks/rankings` and writes `build/leaderboard/index.html`
   by default. The page is one self-contained file with no scripts or outside assets, so it can be
   opened from disk. A record made before grades were kept shows `-` for each repo.

## Publishing it with a release

Nothing in this repository publishes the page yet; a release would add these steps after its
release commit is on `main`:

1. Record the ranking (step 1 above) with the released fishc, on a runner with git and the network,
   and commit the record with the release.
2. Write the page (step 2 above).
3. Upload `build/leaderboard/` to the static host chosen for it, for example as a GitHub Pages
   deployment from the release workflow (`actions/upload-pages-artifact` then
   `actions/deploy-pages`, with `pages: write` and `id-token: write` permissions), replacing the
   previous page whole. The page is rebuilt from every record each time, so nothing is appended
   on the host.

Choosing the host and adding the upload to `.github/workflows/release.yml` are left to the
maintainers; until then the page is built and read locally.
