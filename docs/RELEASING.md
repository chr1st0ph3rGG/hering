# Publishing Hering from GitHub Actions

The release workflow never publishes on a push or pull request. The owner
explicitly selects the version and whether to publish. The production
measurement/report contracts, existing acceptance gates and the release
evidence requirements are unchanged.

## One-time browser setup

1. Sign in at [Hex](https://hex.pm/) and confirm the account. Check that the
   desired public package name is available before the first publish.
2. On the [Hex keys page](https://hex.pm/dashboard/keys), create a narrowly
   scoped, expiring key with publish permission for `hering` and API read.
   Use [Hex's publishing instructions](https://hex.pm/docs/publish) if the first
   package needs an initial broader publish permission. Never paste the key
   into a commit, issue, PR or chat.
3. In GitHub repository Settings → Environments, create `hex-release` and
   add the environment secret `HEX_API_KEY`. Restrict deployment to main
   and configure a required reviewer if desired. After the first release,
   the owner can choose to configure Hex Workload Identity instead of a key
   in a future change.

## For every release

Before dispatching a publishing run, prepare the release commit on main,
including the intended version in mix.exs, public-facing README, release
notes and any owner-approved scope decisions. Review the existing WP22/WP40
release evidence independently; ordinary CI alone does not replace it.
This workflow does not modify the source version, weaken acceptance
criteria or rerun the opt-in ecosystem benchmark.

1. Open Actions → Hex release → Run workflow (main).
2. Enter the exact version from mix.exs. Leave **publish** unchecked for a
   release rehearsal, or select it after owner acceptance.
3. The workflow reuses the ordinary CI matrix, builds the docs and package,
   and smoke-tests the unpacked package from a new Mix project. It exposes
   preview artifacts without credentials. Hex 2.8 requires authentication
   even for the publish dry run, so previews use `mix hex.build` only.
4. Only when publishing was selected and all jobs succeeded does the
   environment-protected publish job use the Hex secret. It runs the
   authenticated publish dry run, then publishes package and docs together. If Hex stages the release, use its approval
   link from the job log promptly; the job waits for approval.
5. The GitHub tag and release are created only after successful Hex publish.
   GitHub automatically generates release notes.

The workflow does not overwrite existing package versions or GitHub releases.
If Hex succeeds but creating the GitHub release fails, inspect the existing
Hex version and the run's commit, then create the missing tag/release through
GitHub's Releases UI. Do not retry publication or change the version blindly.

ExDoc is installed as a pinned, standalone escript on the release runner.
It is not a dependency of Hering and does not create a project lockfile.
The ordinary CI project remains dependency-free.

The package and documentation are rebuilt from the same commit in the
publishing job. Preview tarballs and docs are inspection artifacts, not
asserted to be byte-identical to Hex's final upload.

Official docs: [Hex publishing](https://hex.pm/docs/publish),
[Hex publish task](https://hex.hexdocs.pm/Mix.Tasks.Hex.Publish.html).
