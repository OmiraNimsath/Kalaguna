import ballerina/http;
import ballerina/test;
import ballerina/time;

// Unit tests: plain functions, no HTTP. Freshness limits come from
// tests/Config.toml (fresh for 2 s, servable when stale for 5 s).

@test:Config {}
function testAllDistrictsLoaded() {
    test:assertEquals(districtList.length(), 25);
    test:assertEquals(districtList[0].slug, "ampara");
    test:assertEquals(districtList[24].slug, "vavuniya");
}

@test:Config {}
function testDistrictDataIsSane() {
    foreach District d in districtList {
        test:assertTrue(d.slug.matches(re `[a-z]+(-[a-z]+)*`), string `bad slug '${d.slug}'`);
        // Every main town must fall inside Sri Lanka's bounding box.
        test:assertTrue(d.latitude > 5.8d && d.latitude < 9.9d, string `${d.slug}: latitude ${d.latitude} is outside Sri Lanka`);
        test:assertTrue(d.longitude > 79.5d && d.longitude < 82.0d, string `${d.slug}: longitude ${d.longitude} is outside Sri Lanka`);
        test:assertTrue(d.geonamesId > 0, string `${d.slug}: missing GeoNames ID`);
    }
}

@test:Config {}
function testFindDistrict() {
    test:assertEquals(findDistrict("kandy")?.name, "Kandy");
    test:assertEquals(findDistrict("KANDY")?.name, "Kandy");
    test:assertEquals(findDistrict("nuwara-eliya")?.name, "Nuwara Eliya");
    test:assertEquals(findDistrict("atlantis"), ());
    test:assertEquals(findDistrict(""), ());
}

@test:Config {}
function testDuplicateSlugsAreRejected() {
    readonly & District[] withDuplicate = [
        {slug: "colombo", name: "Colombo", latitude: 6.93548, longitude: 79.84868, geonamesId: 1248991},
        {slug: "colombo", name: "Colombo again", latitude: 6.9, longitude: 79.8, geonamesId: 1}
    ];
    readonly & map<District>|error indexed = indexDistricts(withDuplicate);
    test:assertTrue(indexed is error, "district data with duplicate slugs must be rejected");
}

@test:Config {}
function testDistrictNamesAreUnique() {
    map<boolean> seen = {};
    foreach District d in districtData {
        test:assertFalse(seen.hasKey(d.name), string `district name '${d.name}' appears twice`);
        seen[d.name] = true;
    }
}

@test:Config {}
function testResolveDays() {
    test:assertEquals(resolveDays(()), 3);
    test:assertEquals(resolveDays(1), 1);
    test:assertEquals(resolveDays(7), 7);
    test:assertTrue(resolveDays(0) is error);
    test:assertTrue(resolveDays(8) is error);
    test:assertTrue(resolveDays(-1) is error);
}

@test:Config {}
function testAgeInSeconds() {
    time:Utc fetchedAt = time:utcNow();
    test:assertEquals(ageInSeconds(fetchedAt, time:utcAddSeconds(fetchedAt, 90.7)), 90);
    // A clock that moves backwards must not produce a negative age.
    test:assertEquals(ageInSeconds(fetchedAt, time:utcAddSeconds(fetchedAt, -5)), 0);
}

@test:Config {}
function testFreshnessLimits() {
    test:assertTrue(isFresh(0));
    test:assertTrue(isFresh(1));
    test:assertFalse(isFresh(2));
    test:assertTrue(isServableWhenStale(4));
    test:assertFalse(isServableWhenStale(5));
}

@test:Config {}
function testRouteLabels() {
    test:assertEquals(routeOf(["districts"]), "districts");
    test:assertEquals(routeOf(["weather", "colombo"]), "weather");
    test:assertEquals(routeOf(["forecast", "nuwara-eliya"]), "forecast");
    test:assertEquals(routeOf(["health", "live"]), "health_live");
    test:assertEquals(routeOf(["health", "ready"]), "health_ready");
    test:assertEquals(routeOf(["health", "other"]), "other");
    test:assertEquals(routeOf([]), "other");
    test:assertEquals(routeOf(["weather", "colombo", "extra"]), "other");
}

@test:Config {}
function testStatusClasses() {
    test:assertEquals(statusClassOf(200), "2xx");
    test:assertEquals(statusClassOf(304), "3xx");
    test:assertEquals(statusClassOf(400), "4xx");
    test:assertEquals(statusClassOf(404), "4xx");
    test:assertEquals(statusClassOf(499), "4xx");
    test:assertEquals(statusClassOf(500), "5xx");
    test:assertEquals(statusClassOf(503), "5xx");
}

@test:Config {}
function testUpstreamErrorClassification() {
    test:assertEquals(classifyUpstreamError(error http:IdleTimeoutError("timed out")), "timeout");
    test:assertEquals(classifyUpstreamError(error http:UpstreamServiceUnavailableError("breaker open")), "circuit_open");
    test:assertEquals(classifyUpstreamError(error("could not parse the response")), "invalid_response");
}

@test:Config {}
function testOnlyRetryableFailuresAreRetried() {
    test:assertTrue(isRetryable(error http:ClientConnectorError("connection refused")));
    test:assertFalse(isRetryable(error http:IdleTimeoutError("timed out")), "a timeout is not retried");
    test:assertFalse(isRetryable(error http:UpstreamServiceUnavailableError("breaker open")));
    test:assertFalse(isRetryable(error("could not parse the response")));
}

@test:Config {}
function testDailyForecastHandlesShortArrays() {
    OpenMeteoDaily daily = {
        time: ["2026-12-11", "2026-12-12"],
        weather_code: [3],
        temperature_2m_max: [30.2, 30.0],
        temperature_2m_min: [24.6, 23.6],
        precipitation_probability_max: [30, ()],
        precipitation_sum: []
    };
    DailyForecast[] result = toDaily(daily, 7);
    test:assertEquals(result.length(), 2, "never more days than Open-Meteo returned");
    test:assertEquals(result[1].weatherCode, (), "a missing value becomes null instead of failing");
    test:assertEquals(result[1].rainChancePercent, ());
    test:assertEquals(result[0].rainMm, ());
    test:assertEquals(result[1].maxTemperatureC, 30.0d);
}
