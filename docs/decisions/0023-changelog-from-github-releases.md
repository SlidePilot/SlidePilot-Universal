# 0023 – Changelog from the GitHub releases

- Status: Accepted
- Date: 2026-12-14
- Amends: [0021](0021-user-docs-on-github-pages.md)

## Context
Each version has a GitHub release (the free Mac download, ADR 0011) and an entry in the changelog of the user documentation. Both said the same thing in different words and had to be kept in step by hand. The maintainer writes and publishes the release notes on GitHub anyway.

Options:
- **Changelog file as the source:** the release script copies the version's section into the release. Reviewed in a PR, but the text is written in two places during a release.
- **GitHub releases as the source, loaded in the browser:** no build, but visitors' browsers contact `api.github.com`, the text is missing from the site search, and GitHub limits unauthenticated requests to 60 an hour per IP address.
- **GitHub releases as the source, loaded while the site is built:** the build fetches the releases, and publishing a release starts the build.

## Decision
- The changelog page (`site/src/content/docs/changelog.mdx`) lists the **published GitHub releases** of this repository, newest first, with title, date and notes. The component `site/src/components/Releases.astro` fetches them while the site is built, as HTML that GitHub renders and sanitizes. Drafts and pre-releases are left out. A fixed link to the releases of the original SlidePilot follows.
- `.github/workflows/docs-on-release.yml` starts the Docs workflow on `main` when a release is published, edited, unpublished or deleted. It does not build itself: a release event runs on its tag, and GitHub Pages deploys only from `main`.
- In CI a failed fetch fails the build, so a changelog without releases is never deployed. A local build shows a link to the releases instead.
- Notes of the upcoming version are collected in `docs/release-notes/<version>.md` (internal, not published from there); pull requests with user-visible changes add their line there.
- `scripts/release-free-download.sh` creates the draft from that file of the released commit, or from a placeholder, followed by the download section, instead of notes generated from the pull requests. `--publish` needs `--notes` with finished notes, so unfinished notes are never published.

## Consequences
- The release notes are written once, on GitHub, and appear in the documentation 1–2 minutes after publishing; later edits follow the same way.
- The collected notes are reviewed in PRs; the final wording is edited in the draft release and is not reviewed again.
- Every docs build depends on the GitHub API; a failure stops the deploy and keeps the previous site.
- A version without a GitHub release does not appear in the changelog.
- The zip's SHA-256 is no longer in the notes; GitHub shows the digest of each release asset, and the script prints it.
