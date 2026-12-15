import ballerina/http;
import ballerina/lang.runtime;

// Fields requested from Open-Meteo. One call returns current conditions
// and a 7-day daily forecast, so each district needs only one upstream call.
const string CURRENT_FIELDS = "temperature_2m,apparent_temperature,relative_humidity_2m,precipitation,wind_speed_10m,weather_code";
const string DAILY_FIELDS = "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,precipitation_sum";

// Values can be null in Open-Meteo responses, so every measurement is nilable.
type OpenMeteoCurrent record {
    string time;
    decimal? temperature_2m;
    decimal? apparent_temperature;
    int? relative_humidity_2m;
    decimal? precipitation;
    decimal? wind_speed_10m;
    int? weather_code;
};

type OpenMeteoDaily record {
    string[] time;
    (int?)[] weather_code;
    (decimal?)[] temperature_2m_max;
    (decimal?)[] temperature_2m_min;
    (int?)[] precipitation_probability_max;
    (decimal?)[] precipitation_sum;
};

type OpenMeteoResponse record {
    OpenMeteoCurrent current;
    OpenMeteoDaily daily;
};

// The circuit breaker covers longer outages: once most recent calls fail,
// it stops calling the upstream for a while, so calls fail at once instead
// of waiting. Retries for short blips are done in fetchFromUpstream rather
// than by the client, because the client's retries would also retry
// timeouts (see docs/decisions/0012).
final http:Client openMeteo = check new (upstreamBaseUrl, {
    timeout: upstreamTimeoutSeconds,
    circuitBreaker: {
        rollingWindow: {
            timeWindow: breakerWindowSeconds,
            bucketSize: breakerBucketSeconds,
            requestVolumeThreshold: breakerMinRequests
        },
        failureThreshold: breakerFailureThreshold,
        resetTime: breakerResetSeconds,
        statusCodes: [500, 502, 503, 504]
    }
});

# Fetches current conditions and a 7-day forecast for one district.
#
# A failed call is tried again, with a growing wait in between, only when
# another try may succeed: a 5xx response, or a connection that could not
# be made. A timeout is not retried. It means the upstream is slow, and
# waiting for it again makes the request slower still and adds to its load.
# An open circuit breaker is not retried either.
#
# + district - the district to fetch
# + return - the parsed upstream response, or the last attempt's error
isolated function fetchFromUpstream(District district) returns OpenMeteoResponse|error {
    string path = string `/v1/forecast?latitude=${district.latitude}&longitude=${district.longitude}`
        + string `&current=${CURRENT_FIELDS}&daily=${DAILY_FIELDS}`
        + string `&timezone=Asia%2FColombo&forecast_days=${MAX_DAYS}`;
    decimal pause = upstreamRetryIntervalSeconds;
    OpenMeteoResponse|error response = error("no upstream call was made");
    foreach int attempt in 0 ... upstreamRetryCount {
        if attempt > 0 {
            // Wait only between attempts, never after the last one.
            recordUpstreamRetry();
            runtime:sleep(pause);
            pause = decimal:min(pause * <decimal>upstreamRetryBackOffFactor, upstreamRetryMaxWaitSeconds);
        }
        response = openMeteo->get(path);
        if response is OpenMeteoResponse {
            return response;
        }
        if !isRetryable(response) {
            return response;
        }
    }
    return response;
}

# + err - the error from one upstream call
# + return - true if trying the call again may succeed
isolated function isRetryable(error err) returns boolean {
    string outcome = classifyUpstreamError(err);
    return outcome == "server_error" || outcome == "connection_error";
}

# Names the kind of upstream failure, for metrics and logs.
#
# + err - the error returned by the upstream call
# + return - a short outcome label
isolated function classifyUpstreamError(error err) returns string {
    if err is http:IdleTimeoutError {
        return "timeout";
    }
    if err is http:UpstreamServiceUnavailableError {
        return "circuit_open";
    }
    if err is http:RemoteServerError {
        return "server_error";
    }
    if err is http:ClientRequestError {
        return "client_error";
    }
    if err is http:ClientError {
        return "connection_error";
    }
    return "invalid_response";
}

# Reports the circuit breaker's state as a number for the metrics gauge.
#
# + return - 0 when closed, 1 when half-open, 2 when open
isolated function breakerStateValue() returns float {
    http:CircuitState state = openMeteo.getCircuitBreakerCurrentState();
    match state {
        http:CB_OPEN_STATE => {
            return 2.0;
        }
        http:CB_HALF_OPEN_STATE => {
            return 1.0;
        }
    }
    return 0.0;
}
