import ballerina/http;
import ballerina/lang.runtime;
import ballerina/test;
import ballerina/time;

// Service tests: real HTTP calls to the API on port 9190, which talks to
// the mock Open-Meteo in mock_upstream.bal.

final http:Client api = check new ("http://localhost:9190");

@test:BeforeEach
function resetState() {
    setMockMode(MODE_OK);
    clearCache();
    resetUpstreamHealth();
}

# Asks for current weather and measures how long the answer took.
#
# + district - district slug
# + return - the response body and the time taken in seconds, or an error
function timedWeather(string district) returns [WeatherResponse, decimal]|error {
    time:Utc started = time:utcNow();
    WeatherResponse body = check api->get("/weather/" + district);
    return [body, time:utcDiffSeconds(time:utcNow(), started)];
}

@test:Config {}
function testListDistricts() returns error? {
    DistrictSummary[] districts = check api->get("/districts");
    test:assertEquals(districts.length(), 25);
    test:assertEquals(districts[0], {slug: "ampara", name: "Ampara", latitude: 7.29754d, longitude: 81.68202d});
}

@test:Config {}
function testCurrentWeather() returns error? {
    http:Response response = check api->get("/weather/colombo");
    test:assertEquals(response.statusCode, 200);
    test:assertEquals(check response.getHeader("X-Data-Stale"), "false");
    test:assertEquals(check response.getHeader("Age"), "0");

    WeatherResponse body = check (check response.getJsonPayload()).cloneWithType();
    test:assertEquals(body.district.slug, "colombo");
    test:assertEquals(body.current.temperatureC, 29.8d);
    test:assertEquals(body.current.feelsLikeC, 33.7d);
    test:assertEquals(body.current.humidityPercent, 67);
    test:assertEquals(body.current.weatherCode, 3);
    test:assertFalse(body.stale);
    test:assertEquals(body.attribution, ATTRIBUTION);
}

@test:Config {}
function testDistrictIsCaseInsensitive() returns error? {
    WeatherResponse body = check api->get("/weather/Nuwara-Eliya");
    test:assertEquals(body.district.slug, "nuwara-eliya");
}

@test:Config {}
function testUnknownDistrict() returns error? {
    foreach string path in ["/weather/atlantis", "/forecast/atlantis"] {
        http:Response response = check api->get(path);
        test:assertEquals(response.statusCode, 404, path);
        ErrorBody body = check (check response.getJsonPayload()).cloneWithType();
        test:assertEquals(body.'error, "not_found");
    }
}

@test:Config {}
function testForecastDefaultsToThreeDays() returns error? {
    ForecastResponse body = check api->get("/forecast/kandy");
    test:assertEquals(body.days, 3);
    test:assertEquals(body.daily.length(), 3);
    test:assertEquals(body.daily[0], {
        date: "2026-12-11",
        minTemperatureC: 24.6d,
        maxTemperatureC: 30.2d,
        rainChancePercent: 30,
        rainMm: 0.90d,
        weatherCode: 51
    });
}

@test:Config {}
function testForecastDays() returns error? {
    ForecastResponse oneDay = check api->get("/forecast/kandy?days=1");
    test:assertEquals(oneDay.daily.length(), 1);
    ForecastResponse week = check api->get("/forecast/kandy?days=7");
    test:assertEquals(week.daily.length(), 7);
    test:assertEquals(week.daily[6].rainChancePercent, (), "a null from Open-Meteo stays null");
}

@test:Config {}
function testInvalidDays() returns error? {
    foreach string days in ["0", "8", "-1", "abc"] {
        http:Response response = check api->get("/forecast/kandy?days=" + days);
        test:assertEquals(response.statusCode, 400, "days=" + days);
    }
}

@test:Config {}
function testRepeatRequestsUseTheCache() returns error? {
    int callsBefore = mockCallCount();
    WeatherResponse first = check api->get("/weather/galle");
    ForecastResponse second = check api->get("/forecast/galle");
    test:assertEquals(mockCallCount() - callsBefore, 1, "current weather and forecast share one upstream call");
    test:assertEquals(first.fetchedAt, second.fetchedAt);
}

@test:Config {}
function testStaleDataIsServedWhenUpstreamFails() returns error? {
    WeatherResponse fresh = check api->get("/weather/matara");
    test:assertFalse(fresh.stale);

    setMockMode(MODE_SERVER_ERROR);
    runtime:sleep(2.5); // past freshSeconds (2), within staleLimitSeconds (5)

    http:Response staleResponse = check api->get("/weather/matara");
    test:assertEquals(staleResponse.statusCode, 200);
    test:assertEquals(check staleResponse.getHeader("X-Data-Stale"), "true");
    WeatherResponse stale = check (check staleResponse.getJsonPayload()).cloneWithType();
    test:assertTrue(stale.stale);
    test:assertEquals(stale.fetchedAt, fresh.fetchedAt, "stale data is the data fetched earlier");

    runtime:sleep(3); // now past staleLimitSeconds
    http:Response expired = check api->get("/weather/matara");
    test:assertEquals(expired.statusCode, 503, "data older than the stale limit is never served");
}

@test:Config {}
function testStaleDataIsServedAtOnceWhileUpstreamIsFailing() returns error? {
    WeatherResponse fresh = check api->get("/weather/kalutara");
    test:assertFalse(fresh.stale);

    setMockMode(MODE_SLOW);
    runtime:sleep(2.5); // past freshSeconds (2), within staleLimitSeconds (5)

    // The first lookup is how the service learns the upstream is failing:
    // it waits for one timeout (0.5 s, not retried), then gets the older data.
    [WeatherResponse, decimal] [first, firstTook] = check timedWeather("kalutara");
    test:assertTrue(first.stale);
    test:assertTrue(firstTook > 0.4d && firstTook < 1.0d, string `first lookup took ${firstTook} s`);

    // Later lookups get the older data at once, and however many come in,
    // only one background refresh runs for the district.
    int callsBefore = mockCallCount();
    foreach int i in 1 ... 5 {
        [WeatherResponse, decimal] [later, took] = check timedWeather("kalutara");
        test:assertTrue(later.stale, string `lookup ${i}`);
        test:assertTrue(took < 0.3d, string `lookup ${i} took ${took} s while the upstream was failing`);
    }
    runtime:sleep(0.1);
    test:assertEquals(mockCallCount() - callsBefore, 1, "one background refresh at a time");

    // When the upstream recovers, the next background refresh brings fresh
    // data back without any request having to wait for it.
    setMockMode(MODE_OK);
    runtime:sleep(0.7); // the slow refresh times out
    WeatherResponse stillStale = check api->get("/weather/kalutara");
    test:assertTrue(stillStale.stale, "the older data is served while the refresh runs");
    runtime:sleep(0.3);
    WeatherResponse recovered = check api->get("/weather/kalutara");
    test:assertFalse(recovered.stale);
    test:assertNotEquals(recovered.fetchedAt, fresh.fetchedAt);
}

@test:Config {}
function testUpstreamTimeoutGivesServiceUnavailable() returns error? {
    setMockMode(MODE_SLOW);
    int callsBefore = mockCallCount();
    time:Utc started = time:utcNow();
    http:Response response = check api->get("/weather/jaffna");
    decimal took = time:utcDiffSeconds(time:utcNow(), started);

    test:assertEquals(response.statusCode, 503);
    ErrorBody body = check (check response.getJsonPayload()).cloneWithType();
    test:assertEquals(body.'error, "unavailable");
    // One attempt of 0.5 s: a timeout is not retried.
    test:assertEquals(mockCallCount() - callsBefore, 1, "a timeout is not retried");
    test:assertTrue(took < 1.0d, string `timed-out request took ${took} s`);
}

@test:Config {}
function testUpstreamServerErrorIsRetried() returns error? {
    setMockMode(MODE_SERVER_ERROR);
    int callsBefore = mockCallCount();
    http:Response response = check api->get("/forecast/vavuniya");
    test:assertEquals(response.statusCode, 503);
    test:assertEquals(mockCallCount() - callsBefore, 2, "one call plus one retry");
}

@test:Config {}
function testHealthEndpoints() returns error? {
    foreach string path in ["/health/live", "/health/ready"] {
        HealthStatus status = check api->get(path);
        test:assertEquals(status.status, "UP", path);
    }
}

@test:Config {}
function testReadinessDoesNotDependOnUpstream() returns error? {
    setMockMode(MODE_SERVER_ERROR);
    http:Response response = check api->get("/health/ready");
    test:assertEquals(response.statusCode, 200, "an upstream outage must not take pods out of service");
}
