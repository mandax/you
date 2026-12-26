# Release You

[release-please](https://github.com/googleapis/release-please) reads the
Conventional Commits on `main` and keeps one release PR.

```text
merge to main ─▶ release.yml ─▶ release PR (mix.exs + CHANGELOG.md)
                                   │ a maintainer merges it
                                   ▼
                        tag vX.Y.Z + GitHub release
                                   │
                                   ▼
                          tests ─▶ docker.yml: build, scan, tag
                                   image on GHCR, `release` branch
```

| Commit | From 0.5.0 |
| -- | -- |
| `fix:` | 0.5.1 |
| `feat:` | 0.6.0 |
| `feat!:`, `fix!:` or `BREAKING CHANGE:` | 0.6.0 (1.0.0 and later: the next major) |
| `docs:`, `test:`, `chore:`, `ci:`, `refactor:` | no release |

- The PR title becomes the commit on `main`. `pr-title.yml` checks its form.
- To choose a version, put `Release-As: 1.0.0` in the body of a commit.
- release-please writes the version in `.release-please-manifest.json`,
  `mix.exs` and `CHANGELOG.md`. Do not change the version by hand.
- The release PR has no CI run. The tests run after its merge, before the image.

## Tell the Operator what to do

When an Operator must act before or after the upgrade, put this block in the PR
body. release-please reads it in place of the commit message, and writes the
text under "⚠ BREAKING CHANGES":

```text
BEGIN_COMMIT_OVERRIDE
fix!: refuse a launch URL with no host (#181)

BREAKING CHANGE: The `launch_url` of an app must have a host. Correct the values before you upgrade.
END_COMMIT_OVERRIDE
```

## When the publish fails

- A job failed for a reason outside the code: run the failed jobs again from the
  Actions page. The tag stays the same.
- The tag exists, but no publish started: start "Docker" from the Actions page,
  with the tag.
- The scan failed: the image has a high or critical vulnerability with a fix,
  and it got no tag. When the fix is a package of Alpine, run the failed jobs
  again: each build gets the newest packages. If not, merge a `fix:` PR, and
  publish the next version.
- The scan could not download its vulnerability database: run the failed jobs
  again. The image got no tag, and the new run builds and scans it from the
  start.
- A test failed: the tag has the bad code. Merge a `fix:` PR, and publish the
  next version.

A tag that a person pushes also starts `docker.yml`, with no test run. A
pre-release tag (`v1.2.0-rc.1`) does not move the `release` branch, and its
image does not get the tag `latest`.

## Scan of the published image

`image.yml` scans the `latest` image each Monday. When the scan finds a high or
critical vulnerability with a fix, the run fails. Merge a `fix:` PR, for example
a new digest in the `Dockerfile`, and release it.

The scan reads the Alpine packages. It does not see the Hex packages in the
release, or the Erlang VM. Run `mix hex.audit` for the Hex packages.

## Repository settings

- Actions → General: "Allow GitHub Actions to create and approve pull requests".
- Pull requests: squash merge with the pull request title.
