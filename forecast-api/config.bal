// Every tunable value comes from configuration, not code. This is what
// lets staging point at Toxiproxy and the tests point at a mock upstream.

# Port the API listens on.
configurable int port = 8080;

# Base URL of the Open-Meteo API, without a trailing slash.
configurable string upstreamBaseUrl = "https://api.open-meteo.com";

# How long to wait for one upstream call before giving up, in seconds.
configurable decimal upstreamTimeoutSeconds = 2;

# Extra attempts after a failed upstream call (timeouts and 5xx only).
configurable int upstreamRetryCount = 2;

# Wait before the first retry, in seconds. Each later retry waits longer.
configurable decimal upstreamRetryIntervalSeconds = 0.2;

# Multiplier applied to the retry wait after each attempt.
configurable float upstreamRetryBackOffFactor = 2.0;

# Longest wait between two retries, in seconds.
configurable decimal upstreamRetryMaxWaitSeconds = 1;

# Length of the window the circuit breaker looks at, in seconds.
configurable decimal breakerWindowSeconds = 30;

# Size of each bucket inside that window, in seconds.
configurable decimal breakerBucketSeconds = 3;

# Upstream calls needed in the window before the breaker may open.
configurable int breakerMinRequests = 3;

# Share of failed upstream calls (0 to 1) that opens the breaker.
configurable float breakerFailureThreshold = 0.5;

# How long the breaker stays open before trying the upstream again, in seconds.
configurable decimal breakerResetSeconds = 30;

# Cached weather younger than this is served as fresh, in seconds.
configurable int freshSeconds = 900;

# Cached weather younger than this may be served as stale when the
# upstream is failing, in seconds. Older data is never served.
configurable int staleLimitSeconds = 21600;

# Path to the district data file, relative to the working directory.
configurable string districtsFile = "data/districts.json";
