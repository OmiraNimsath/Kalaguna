# 0002. Ballerina for the service

- Date: 2026-12-11
- Status: accepted

## Context

The service is small on purpose: a weather API for Sri Lanka's 25 districts. It still has to be a real service with the behaviour an SLO is about: calls to an upstream that can be slow or fail, retries, a circuit breaker, a cache, and metrics.

## Decision

Write `forecast-api` in Ballerina, Choreo Labs' language for APIs.

## Consequences

- OpenRiti builds Ballerina directly with its Ballerina buildpack, so no Dockerfile is needed.
- HTTP clients come with retries, timeouts and a circuit breaker, and the runtime exports Prometheus metrics, so the service code stays short.
- The buildpack decides which Ballerina versions build. With OpenRiti v1.3.4 that means 2201.13 at most: 2201.14 needs Java 25, and the buildpack installs Java 21.
- Ballerina's exporter has quirks (a `_value` suffix on metric names, `le="_Inf"`), and its built-in request metrics label each request with its raw URL. Both are handled in [0008](0008-slis-from-the-service-s-own-metrics.md).
