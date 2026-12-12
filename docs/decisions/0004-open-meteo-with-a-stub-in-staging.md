# 0004. Open-Meteo, with a stub in staging

- Date: 2026-12-11
- Status: accepted

## Context

The service needs real weather data from an upstream it does not control, so that upstream failures are real. Load tests and failure drills, though, must not send traffic to someone else's free API, and the drills need an upstream that can be made slow or cut off on demand.

## Decision

- Use Open-Meteo: free, no API key, and good coverage of Sri Lanka. Production calls it directly.
- In staging, point `forecast-api` at Toxiproxy, which forwards to a small stub serving recorded Open-Meteo responses over plain HTTP inside the cluster.

## Consequences

- No key or secret to manage for the data source.
- Drills are repeatable: Toxiproxy adds latency or cuts the connection on command.
- Toxiproxy works at the TCP level, so it could not sit in front of Open-Meteo's HTTPS anyway: the certificate's hostname check would fail. The stub avoids that.
- Staging does not test the real upstream. Production, with light traffic only, does.
