# 0006. GitFlow

- Date: 2026-12-11
- Status: accepted

## Context

Even with one person working on it, the repository should show how a team works: every change reviewed and checked before it lands, and released versions kept apart from work in progress.

## Decision

Use GitFlow:

- `main` holds released versions only, and every merge into it is tagged (`v0.1.0`, `v0.2.0`, …).
- `develop` is the default and integration branch.
- Work happens on `feature/<name>` branches from `develop`, merged back by pull request after CI passes.
- `release/<version>` and `hotfix/<name>` branches merge into `main` (tagged) and back into `develop`.
- Nothing is pushed directly to `main` or `develop`. Commits are small, with a conventional subject and a body that says what changed and why.

## Consequences

- Every change has a pull request with CI results, which doubles as a record of the work.
- OpenRiti builds from `develop`, so only reviewed code reaches the cluster's environments.
- More ceremony than a solo project strictly needs.
