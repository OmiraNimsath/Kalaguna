# forecast-api

The Ballerina service that Kalaguna runs on OpenRiti. Not built yet.

It will serve current weather and daily forecasts for Sri Lanka's 25 districts, with Open-Meteo as the upstream. OpenRiti builds this folder with its Ballerina buildpack, so everything the build needs lives here.

Planned contents:

- `Ballerina.toml`: the package definition
- `Config.toml`: local defaults only, never secrets
- `*.bal`: the service, the cache and the upstream client
- `data/districts.json`: district names, slugs and coordinates, with their source noted
- `tests/`: unit tests and service tests against a mocked Open-Meteo, run with `bal test`

Endpoints, caching, resilience and metrics are described in section 5 of [PROJECT_PLAN.md](../PROJECT_PLAN.md).
