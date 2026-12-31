# Browser coverage previews

The Coverage Pages workflow publishes the two successful self-coverage HTML
reports from the existing CI workflow. Downloadable JSON, HTML and release
trace artifacts remain unchanged.

## One-time setup

In repository Settings → Pages, select **GitHub Actions** as the publishing
source. The `github-pages` deployment environment should allow the default
branch. No extra API token or Hex credential is required.

After merging the workflow, run CI on main or an eligible pull request.
When it succeeds, the Coverage Pages workflow publishes the report site.
An eligible PR gets one bot comment with direct links for both tested
runtime pairs, updated on future successful runs.

## Security and visibility

The Pages site is public. Hering HTML includes source text and JavaScript.
Only successful CI on the current main commit, or the current head of an
open PR into main created by the repository owner from the same repository
and originally triggered by the owner, is eligible. Forks are rejected even
when rerun by the owner. Failed/incomplete CI never replaces a good preview.

The privileged workflow runs from the default branch. It never checks out
the candidate PR, runs its code, evaluates its HTML, or reads its secrets.
It downloads the two exact artifacts and copies only their report HTML to
an independent `coverage-pages` Git branch used as static storage. Deployment
uses the official GitHub Pages actions; the PR comment is written only after
a successful deployment.

The branch stores the latest successful preview for each PR (including
closed PRs) and for main. The report landing pages and PR comment state the
measured commit. A failed or outdated run does not update the preview.
Ordinary GitHub Actions concurrency and artifact expiry apply; rerun CI if
a preview was skipped or canceled. To remove an old preview, remove its
directory from the storage branch and deploy again via a successful eligible
CI run. This does not mutate the source branch.

If Pages is used for another site in the future, move or combine the
publishing setup explicitly rather than silently replacing that site.
