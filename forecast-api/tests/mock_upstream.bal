import ballerina/http;
import ballerina/lang.runtime;

// A stand-in for Open-Meteo. Tests switch its mode to make it healthy,
// slow (longer than the client timeout) or failing with 503.

const string MODE_OK = "ok";
const string MODE_SLOW = "slow";
const string MODE_SERVER_ERROR = "server_error";

isolated string mockMode = MODE_OK;
isolated int mockCalls = 0;

isolated function setMockMode(string mode) {
    lock {
        mockMode = mode;
    }
}

isolated function currentMockMode() returns string {
    lock {
        return mockMode;
    }
}

isolated function mockCallCount() returns int {
    lock {
        return mockCalls;
    }
}

// A real Open-Meteo response for Colombo, recorded on 11 December 2026.
final readonly & json SAMPLE_RESPONSE = {
    "latitude": 6.924429,
    "longitude": 79.90725,
    "timezone": "Asia/Colombo",
    "current": {
        "time": "2026-12-11T11:15",
        "interval": 900,
        "temperature_2m": 29.8,
        "apparent_temperature": 33.7,
        "relative_humidity_2m": 67,
        "precipitation": 0.00,
        "wind_speed_10m": 19.3,
        "weather_code": 3
    },
    "daily": {
        "time": ["2026-12-11", "2026-12-12", "2026-12-13", "2026-12-14", "2026-12-15", "2026-12-16", "2026-12-17"],
        "weather_code": [51, 81, 81, 80, 80, 95, 3],
        "temperature_2m_max": [30.2, 30.0, 29.6, 29.2, 29.7, 30.1, 30.3],
        "temperature_2m_min": [24.6, 23.6, 24.0, 23.4, 23.9, 23.7, 23.6],
        "precipitation_probability_max": [30, 100, 98, 100, 100, 77, null],
        "precipitation_sum": [0.90, 6.00, 7.30, 2.80, 8.10, 15.30, 0.00]
    }
};

service /v1 on new http:Listener(9191) {
    isolated resource function get forecast() returns json|http:ServiceUnavailable {
        lock {
            mockCalls += 1;
        }
        string mode = currentMockMode();
        if mode == MODE_SERVER_ERROR {
            return <http:ServiceUnavailable>{body: "mock upstream is down"};
        }
        if mode == MODE_SLOW {
            runtime:sleep(1);
        }
        return SAMPLE_RESPONSE;
    }
}
