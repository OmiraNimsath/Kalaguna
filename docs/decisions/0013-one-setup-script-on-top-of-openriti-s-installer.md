# 0013. One setup script, on top of OpenRiti's own installer

- Date: 2026-12-14
- Status: accepted

## Context

By day 8, building Kalaguna from nothing took about 30 commands spread over seven READMEs. They covered:
- OpenRiti's install
- four Helm upgrades that fix OpenRiti's defaults on a laptop
- the build cache
- a patch to OpenRiti's service type
- the project and component, and the first build
- Prometheus rules and alerts
- Grafana
- the drill tools
- the promotions

The AWS proof evening needs the same setup to run unattended on a new EC2 machine. Grading or reviewing the project needs it to run from one command. Three ways were considered:

- **Fork OpenRiti's installer** and add Kalaguna's changes to it. It would be one script, but a copy of OpenRiti's that drifts from upstream and hides which changes are Kalaguna's.
- **Helm umbrella chart or Argo CD.** Neater on paper, but the steps are not all Kubernetes objects: a build has to finish before anything can be promoted, the Discord webhook has to be typed in, and the Helm changes must keep the values OpenRiti's install chose.
- **One bash script that calls OpenRiti's installer unchanged, then applies Kalaguna's files in order.**

## Decision

`scripts/setup.sh` is one bash script that:

- **runs OpenRiti's own k3d installer** with `--install-openriti`, pinned to v1.3.4 and checked against a recorded SHA-256 before it runs. Without the flag, it uses the OpenRiti already installed.
- **applies every file from the repository**, nothing written inline: Kalaguna's changes to OpenRiti's install, then the project and component, rules, alerts, Grafana and drill tools. The build is started from the component's own workflow settings, so they are written once.
- **converges.** Helm upgrades use `--reuse-values`, manifests use `kubectl apply`, Secrets are created only when missing, and the first build only runs when `forecast-api` has never been built. Running it again changes nothing.
- **never promotes on a re-run.** Staging and production are promoted only when they have no release yet. Otherwise setup would quietly push whatever is in development to production.
- **creates secrets without leaving them anywhere.** Grafana's password is generated in place. The Discord URL is read with echo off and passed on stdin, so it is never in the shell history or a process list. Without a terminal, the webhook is skipped and the command to set it later is printed.
- **ends by checking** that every environment answers.

`scripts/teardown.sh` deletes the k3d cluster, after you type its name, or with `--yes` for automation.

## Consequences

- One command from a fresh machine with the tools installed: `scripts/setup.sh --install-openriti`. The AWS user data can run the same line.
- OpenRiti's install stays OpenRiti's. Upgrading OpenRiti means changing the pinned version and checksum, and checking that Kalaguna's Helm changes still apply.
- Re-running setup is safe, which makes it the way to repair a cluster that drifted, for example after a Helm upgrade failed halfway.
- Setup on an existing cluster still runs every Helm upgrade. It changes nothing, but takes a few minutes, and adds a Helm revision to each release.
- It is bash, so it is tested by running it. The re-run path was tested on the laptop's cluster. The full path from nothing runs first on the AWS proof evening, on a clean EC2 machine. CI runs ShellCheck on every script.
