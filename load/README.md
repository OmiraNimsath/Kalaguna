# load

k6 load test scripts. Not written yet.

- **Steady:** about 20 requests a second for 15 minutes, spread across districts and endpoints.
- **Spike:** a short jump to ten times that, to see how response times and CPU change.

The tests always run against staging, where `forecast-api` calls a stub instead of Open-Meteo. This keeps test traffic off a free public API and makes results comparable between runs. Each run's results are saved with the date and the image version tested.
