import ballerina/log;
import ballerina/observe;
// Serves all metrics, built-in and custom, in Prometheus format.
import ballerinax/prometheus as _;

// Ballerina's built-in metrics already count requests by status code.
// These add what they cannot show: how the cache and the upstream behave,
// and a latency histogram that can be aggregated across pods.
//
// Two quirks of Ballerina's Prometheus exporter shape this file:
// - it adds `_value` to counter and gauge names, and
// - it replaces characters such as `/`, `{` and `+` in label values with `_`.
// So route labels use plain words, and the `le="+Inf"` bucket (exported as
// `le="_Inf"`) is corrected when Prometheus scrapes the service.

// Upper bounds of the latency buckets, in seconds. 0.5 matches the
// latency SLO, so "requests under 500 ms" is read straight from a bucket.
final readonly & decimal[] LATENCY_BUCKETS = [0.05, 0.1, 0.25, 0.5, 1, 2.5, 5];

// One label value per route, so metric labels stay few and fixed.
final readonly & string[] ROUTES = ["districts", "weather", "forecast", "health_live", "health_ready", "other"];

// Gauges here hold a single current value. Turning off Ballerina's gauge
// statistics stops it exporting extra min, max, mean and quantile series.
final readonly & observe:StatisticConfig[] NO_STATISTICS = [];

final readonly & string[] UPSTREAM_OUTCOMES = ["success", "timeout", "server_error", "client_error", "circuit_open", "connection_error", "invalid_response"];

// Status classes for the request counter. The availability SLI counts 5xx
// as failed and everything else as good: a 4xx is the client's mistake.
final readonly & string[] STATUS_CLASSES = ["2xx", "3xx", "4xx", "5xx"];

# A set of counters that share a name and differ by one label.
isolated class LabelledCounter {
    private final map<observe:Counter> counters = {};

    isolated function init(string name, string description, string label, readonly & string[] values) {
        foreach string value in values {
            observe:Counter counter = new (name, description, {[label]: value});
            error? registered = counter.register();
            if registered is error {
                log:printWarn("Could not register metric", metric = name, 'error = registered);
            }
            lock {
                self.counters[value] = counter;
            }
        }
    }

    isolated function increment(string value) {
        lock {
            observe:Counter? counter = self.counters[value];
            if counter is observe:Counter {
                counter.increment();
            }
        }
    }
}

# A Prometheus-style histogram of request durations, per route.
isolated class LatencyHistogram {
    private final map<observe:Counter> buckets = {};
    private final map<observe:Counter> counts = {};
    private final map<observe:Gauge> sums = {};

    isolated function init(readonly & string[] routes) {
        string name = "forecast_api_request_duration_seconds";
        foreach string route in routes {
            foreach decimal bound in LATENCY_BUCKETS {
                self.add(route, bound.toString(), name);
            }
            self.add(route, "+Inf", name);
            observe:Counter count = new (name + "_count", "Requests measured", {route});
            observe:Gauge sum = new (name + "_sum", "Total time spent answering requests, in seconds", {route}, NO_STATISTICS);
            registerOrWarn(count.register(), name + "_count");
            registerOrWarn(sum.register(), name + "_sum");
            lock {
                self.counts[route] = count;
            }
            lock {
                self.sums[route] = sum;
            }
        }
    }

    private isolated function add(string route, string le, string name) {
        observe:Counter bucket = new (name + "_bucket", "Requests answered within the bucket's upper bound", {route, le});
        registerOrWarn(bucket.register(), name + "_bucket");
        lock {
            self.buckets[route + "|" + le] = bucket;
        }
    }

    isolated function observe(string route, decimal seconds) {
        lock {
            foreach decimal bound in LATENCY_BUCKETS {
                if seconds <= bound {
                    incrementIfPresent(self.buckets[route + "|" + bound.toString()]);
                }
            }
            incrementIfPresent(self.buckets[route + "|+Inf"]);
            incrementIfPresent(self.counts[route]);
            observe:Gauge? sum = self.sums[route];
            if sum is observe:Gauge {
                sum.increment(<float>seconds);
            }
        }
    }
}

# Requests per route and status class. Ballerina's built-in request counter
# has the status too, but it labels each request with its raw URL (one
# series per district) and also counts calls the service makes, so the
# SLIs use this one, with the same routes as the latency histogram.
isolated class RequestCounter {
    private final map<observe:Counter> counters = {};

    isolated function init(readonly & string[] routes) {
        string name = "forecast_api_requests_total";
        foreach string route in routes {
            foreach string statusClass in STATUS_CLASSES {
                // Registered up front, so the 5xx series exists (at 0)
                // before the first failure and rates over it work at once.
                observe:Counter counter = new (name, "Requests answered, by route and status class",
                    {route, status_class: statusClass});
                registerOrWarn(counter.register(), name);
                lock {
                    self.counters[route + "|" + statusClass] = counter;
                }
            }
        }
    }

    isolated function increment(string route, string statusClass) {
        lock {
            incrementIfPresent(self.counters[route + "|" + statusClass]);
        }
    }
}

isolated function incrementIfPresent(observe:Counter? counter) {
    if counter is observe:Counter {
        counter.increment();
    }
}

isolated function registerOrWarn(error? result, string metric) {
    if result is error {
        log:printWarn("Could not register metric", metric = metric, 'error = result);
    }
}

final LabelledCounter cacheResults = new ("forecast_api_cache_requests_total",
    "Weather lookups answered from fresh cache (hit) or not (miss)", "result", ["hit", "miss"]);

final LabelledCounter upstreamCalls = new ("forecast_api_upstream_calls_total",
    "Calls to Open-Meteo, by outcome", "outcome", UPSTREAM_OUTCOMES);

final LabelledCounter staleResponses = new ("forecast_api_stale_responses_total",
    "Responses served from stale cache because the upstream failed", "reason", ["upstream_failed"]);

final observe:Gauge breakerState = new ("forecast_api_circuit_breaker_state",
    "Upstream circuit breaker: 0 closed, 1 half-open, 2 open", (), NO_STATISTICS);

final observe:Counter upstreamRetries = new ("forecast_api_upstream_retries_total",
    "Extra attempts at an upstream call, after a 5xx response or a failed connection");

final LatencyHistogram requestLatency = new (ROUTES);

final RequestCounter requestCounts = new (ROUTES);

function init() {
    registerOrWarn(breakerState.register(), "forecast_api_circuit_breaker_state");
    registerOrWarn(upstreamRetries.register(), "forecast_api_upstream_retries_total");
}

isolated function recordCacheResult(string result) {
    cacheResults.increment(result);
}

isolated function recordUpstreamOutcome(string outcome) {
    upstreamCalls.increment(outcome);
}

isolated function recordStaleResponse() {
    staleResponses.increment("upstream_failed");
}

isolated function recordUpstreamRetry() {
    upstreamRetries.increment();
}

isolated function recordBreakerState(float value) {
    breakerState.setValue(value);
}

isolated function recordLatency(string route, decimal seconds) {
    requestLatency.observe(route, seconds);
}

isolated function recordRequest(string route, int statusCode) {
    requestCounts.increment(route, statusClassOf(statusCode));
}

# Groups an HTTP status code into its class.
#
# + statusCode - the response's status code
# + return - "5xx", "4xx" or "3xx"; anything below 300 counts as "2xx"
isolated function statusClassOf(int statusCode) returns string {
    if statusCode >= 500 {
        return "5xx";
    }
    if statusCode >= 400 {
        return "4xx";
    }
    if statusCode >= 300 {
        return "3xx";
    }
    return "2xx";
}

# Maps a request path to its route label, so labels stay few and fixed.
# The district itself is never a label: 25 districts times every other
# label would multiply the number of series for no benefit.
#
# + path - request path segments, without the leading slash
# + return - the route label
isolated function routeOf(string[] path) returns string {
    if path.length() == 1 && path[0] == "districts" {
        return "districts";
    }
    if path.length() == 2 {
        match path[0] {
            "weather" => {
                return "weather";
            }
            "forecast" => {
                return "forecast";
            }
            "health" => {
                if path[1] == "live" {
                    return "health_live";
                }
                if path[1] == "ready" {
                    return "health_ready";
                }
            }
        }
    }
    return "other";
}
