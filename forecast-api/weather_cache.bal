import ballerina/cache;
import ballerina/log;
import ballerina/time;

type CachedForecast record {|
    OpenMeteoResponse data;
    time:Utc fetchedAt;
|};

# Weather for one district, with how old it is.
type ForecastResult record {|
    # Current conditions and the 7-day forecast, as Open-Meteo returned them
    OpenMeteoResponse data;
    # When the data was fetched from Open-Meteo
    time:Utc fetchedAt;
    # Age of the data in whole seconds
    int ageSeconds;
    # True when the upstream failed and older cached data was served instead
    boolean stale;
|};

# Returned when the upstream failed and there was no usable cached data.
type NoDataError distinct error;

// Entries live until the stale limit. Whether an entry is fresh is decided
// from its fetch time, so one entry can be served fresh and, later, stale.
final cache:Cache forecastCache = new ({
    capacity: 100,
    evictionFactor: 0.2,
    defaultMaxAge: <decimal>staleLimitSeconds,
    cleanupInterval: 600
});

# Returns weather for a district: from the cache while fresh, otherwise
# from the upstream, and from older cached data if the upstream fails.
#
# + district - the district to look up
# + return - the weather and its age, or a `NoDataError` if none is available
isolated function getForecast(District district) returns ForecastResult|NoDataError {
    time:Utc now = time:utcNow();
    CachedForecast? cached = lookup(district.slug);

    if cached is CachedForecast {
        int age = ageInSeconds(cached.fetchedAt, now);
        if isFresh(age) {
            recordCacheResult("hit");
            return {data: cached.data, fetchedAt: cached.fetchedAt, ageSeconds: age, stale: false};
        }
    }
    recordCacheResult("miss");

    OpenMeteoResponse|error fetched = fetchFromUpstream(district);
    recordBreakerState(breakerStateValue());

    if fetched is OpenMeteoResponse {
        recordUpstreamOutcome("success");
        CachedForecast & readonly entry = {data: fetched.cloneReadOnly(), fetchedAt: now};
        error? stored = forecastCache.put(district.slug, entry);
        if stored is error {
            log:printWarn("Could not store weather in the cache", district = district.slug, 'error = stored);
        }
        return {data: entry.data, fetchedAt: now, ageSeconds: 0, stale: false};
    }

    string outcome = classifyUpstreamError(fetched);
    recordUpstreamOutcome(outcome);
    // The message is enough to diagnose; the full error adds a stack trace
    // to every line, which only buries the signal in the logs.
    log:printWarn("Upstream call failed", district = district.slug, outcome = outcome, reason = fetched.message());

    if cached is CachedForecast {
        int age = ageInSeconds(cached.fetchedAt, now);
        if isServableWhenStale(age) {
            recordStaleResponse();
            return {data: cached.data, fetchedAt: cached.fetchedAt, ageSeconds: age, stale: true};
        }
    }
    return error NoDataError(string `no weather data available for ${district.slug}`);
}

isolated function lookup(string slug) returns CachedForecast? {
    any|cache:Error value = forecastCache.get(slug);
    if value is CachedForecast & readonly {
        return value;
    }
    return ();
}

# Whole seconds between two points in time, never negative.
#
# + fetchedAt - when the data was fetched
# + now - the current time
# + return - the age in seconds
isolated function ageInSeconds(time:Utc fetchedAt, time:Utc now) returns int {
    decimal seconds = time:utcDiffSeconds(now, fetchedAt);
    return seconds <= 0d ? 0 : <int>seconds.floor();
}

# + age - age of cached data in seconds
# + return - true if data of this age can be served as fresh
isolated function isFresh(int age) returns boolean => age < freshSeconds;

# + age - age of cached data in seconds
# + return - true if data of this age may be served when the upstream fails
isolated function isServableWhenStale(int age) returns boolean => age < staleLimitSeconds;

# Empties the cache. Used by tests so each test starts from a known state.
isolated function clearCache() {
    error? cleared = forecastCache.invalidateAll();
    if cleared is error {
        log:printWarn("Could not clear the cache", 'error = cleared);
    }
}
