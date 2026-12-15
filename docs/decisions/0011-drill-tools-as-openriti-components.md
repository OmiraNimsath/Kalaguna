# 0011. The stub and Toxiproxy run as OpenRiti components

- Date: 2026-12-13
- Status: accepted

## Context

Staging needs an upstream that load tests can hammer and drills can break, without touching Open-Meteo ([0004](0004-open-meteo-with-a-stub-in-staging.md)): a stub serving recorded responses, behind Toxiproxy. The plan's open question 6 was whether these can be OpenRiti components, or need plain manifests in the data plane. Two risks were noted: Toxiproxy has two ports, and OpenRiti only creates a release for a component when `autoDeploy` is on.

## Decision

- Both are OpenRiti components in the `kalaguna` project, with prebuilt images (nginx and Toxiproxy 2.13.0) and their configuration as Workload files. Nothing is built.
- They use `autoDeploy: true`, so OpenRiti deploys them to development like every component. `scripts/promote.sh` then promotes the exact release to staging with small staging settings. With `autoDeploy: false`, OpenRiti created no release at all, so there was nothing to promote.
- Toxiproxy declares both of its ports as endpoints with project visibility: 8666 for the proxied traffic, 8474 for its admin API.
- forecast-api's staging ReleaseBinding replaces its `Config.toml` to call `http://toxiproxy:8666`, with shorter cache times so drills show results in minutes.
- The stub's responses are recorded by a script, keyed by the exact coordinates forecast-api sends, and stored in the stub's manifest.

## Consequences

- Open question 6 is answered: both work as ordinary components, and Toxiproxy's two ports became one Service with both ports.
- OpenRiti's own NetworkPolicies already allow traffic between components in the same environment, so nothing else was needed.
- The tools appear in OpenRiti's portal next to forecast-api, are versioned and promoted like it, and are removed with the project.
- They also run in development, which costs about 15 MiB and is never used there: development's forecast-api still calls Open-Meteo.
- The stub's data never changes. That is right for load and failure tests, but staging's weather is always the day it was recorded.
- Toxics live in Toxiproxy's memory, so staging runs one replica, and a restart clears any toxic left on by mistake.
