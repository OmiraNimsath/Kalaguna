import ballerina/http;
import ballerina/time;

const string ATTRIBUTION = "Weather data by Open-Meteo.com (CC BY 4.0)";
const string START_TIME_KEY = "requestStart";
const string ROUTE_KEY = "requestRoute";

type DistrictSummary record {|
    string slug;
    string name;
    decimal latitude;
    decimal longitude;
|};

type CurrentWeather record {|
    # Observation time, local to Sri Lanka (Asia/Colombo)
    string time;
    decimal? temperatureC;
    decimal? feelsLikeC;
    int? humidityPercent;
    # Precipitation in the last 15 minutes: rain, showers and any other kind
    decimal? rainMm;
    decimal? windSpeedKmh;
    # WMO weather interpretation code
    int? weatherCode;
|};

type DailyForecast record {|
    string date;
    decimal? minTemperatureC;
    decimal? maxTemperatureC;
    int? rainChancePercent;
    decimal? rainMm;
    int? weatherCode;
|};

type WeatherResponse record {|
    DistrictSummary district;
    CurrentWeather current;
    string fetchedAt;
    boolean stale;
    string attribution;
|};

type ForecastResponse record {|
    DistrictSummary district;
    int days;
    DailyForecast[] daily;
    string fetchedAt;
    boolean stale;
    string attribution;
|};

type ErrorBody record {|
    string 'error;
    string message;
|};

type HealthStatus record {|
    string status;
|};

# Notes when each request starts, and which route it is for.
isolated service class RequestTimer {
    *http:RequestInterceptor;

    isolated resource function 'default [string... path](http:RequestContext ctx) returns http:NextService|error? {
        ctx.set(START_TIME_KEY, time:monotonicNow());
        ctx.set(ROUTE_KEY, routeOf(path));
        return ctx.next();
    }
}

# Records each response's status class and how long the request took.
isolated service class ResponseTimer {
    *http:ResponseInterceptor;

    isolated remote function interceptResponse(http:RequestContext ctx, http:Response res) returns http:NextService|error? {
        decimal|error started = ctx.getWithType(START_TIME_KEY);
        string|error route = ctx.getWithType(ROUTE_KEY);
        if route is string {
            recordRequest(route, res.statusCode);
            if started is decimal {
                recordLatency(route, time:monotonicNow() - started);
            }
        }
        return ctx.next();
    }
}

isolated service http:InterceptableService / on new http:Listener(port) {

    public function createInterceptors() returns [RequestTimer, ResponseTimer] {
        return [new RequestTimer(), new ResponseTimer()];
    }

    # Lists the 25 districts and their coordinates.
    #
    # + return - all districts, in alphabetical order
    isolated resource function get districts() returns DistrictSummary[] {
        return from District d in districtList
            select {slug: d.slug, name: d.name, latitude: d.latitude, longitude: d.longitude};
    }

    # Current conditions for one district.
    #
    # + district - district slug, such as `colombo` or `nuwara-eliya`
    # + return - current weather, 404 for an unknown district, or 503 if no data is available
    isolated resource function get weather/[string district]() returns http:Ok|http:NotFound|http:ServiceUnavailable {
        District? found = findDistrict(district);
        if found is () {
            return unknownDistrict(district);
        }
        ForecastResult|NoDataError result = getForecast(found);
        if result is NoDataError {
            return noData();
        }
        OpenMeteoCurrent c = result.data.current;
        WeatherResponse body = {
            district: summarise(found),
            current: {
                time: c.time,
                temperatureC: c.temperature_2m,
                feelsLikeC: c.apparent_temperature,
                humidityPercent: c.relative_humidity_2m,
                rainMm: c.precipitation,
                windSpeedKmh: c.wind_speed_10m,
                weatherCode: c.weather_code
            },
            fetchedAt: time:utcToString(result.fetchedAt),
            stale: result.stale,
            attribution: ATTRIBUTION
        };
        return <http:Ok>{body, headers: freshnessHeaders(result)};
    }

    # Daily forecast for one district.
    #
    # + district - district slug, such as `colombo` or `nuwara-eliya`
    # + days - number of days, from 1 to 7 (default 3)
    # + return - the forecast, 400 for a bad `days` value, 404 for an unknown district, or 503 if no data is available
    isolated resource function get forecast/[string district](int? days) returns http:Ok|http:BadRequest|http:NotFound|http:ServiceUnavailable {
        int|error dayCount = resolveDays(days);
        if dayCount is error {
            return <http:BadRequest>{body: <ErrorBody>{'error: "bad_request", message: dayCount.message()}};
        }
        District? found = findDistrict(district);
        if found is () {
            return unknownDistrict(district);
        }
        ForecastResult|NoDataError result = getForecast(found);
        if result is NoDataError {
            return noData();
        }
        ForecastResponse body = {
            district: summarise(found),
            days: dayCount,
            daily: toDaily(result.data.daily, dayCount),
            fetchedAt: time:utcToString(result.fetchedAt),
            stale: result.stale,
            attribution: ATTRIBUTION
        };
        return <http:Ok>{body, headers: freshnessHeaders(result)};
    }

    # Liveness: the process is running.
    #
    # + return - always UP
    isolated resource function get health/live() returns HealthStatus {
        return {status: "UP"};
    }

    # Readiness: the service can take traffic. This deliberately does not
    # check Open-Meteo. If it did, an upstream outage would take every pod
    # out of service, turning a partial problem into a full outage.
    #
    # + return - always UP once the service has started
    isolated resource function get health/ready() returns HealthStatus {
        return {status: "UP"};
    }
}

isolated function summarise(District d) returns DistrictSummary =>
    {slug: d.slug, name: d.name, latitude: d.latitude, longitude: d.longitude};

isolated function toDaily(OpenMeteoDaily daily, int days) returns DailyForecast[] {
    int count = int:min(days, daily.time.length());
    DailyForecast[] result = [];
    foreach int i in 0 ..< count {
        result.push({
            date: daily.time[i],
            minTemperatureC: valueAt(daily.temperature_2m_min, i),
            maxTemperatureC: valueAt(daily.temperature_2m_max, i),
            rainChancePercent: intAt(daily.precipitation_probability_max, i),
            rainMm: valueAt(daily.precipitation_sum, i),
            weatherCode: intAt(daily.weather_code, i)
        });
    }
    return result;
}

// Open-Meteo arrays should all be the same length, but a short one must
// not crash the service, so missing values become null.
isolated function valueAt((decimal?)[] values, int i) returns decimal? => i < values.length() ? values[i] : ();

isolated function intAt((int?)[] values, int i) returns int? => i < values.length() ? values[i] : ();

# Headers that tell clients how old the data is.
#
# + result - the weather that is being returned
# + return - `Age` in seconds, and `X-Data-Stale` set to true or false
isolated function freshnessHeaders(ForecastResult result) returns map<string> => {
    "Age": result.ageSeconds.toString(),
    "X-Data-Stale": result.stale.toString()
};

isolated function unknownDistrict(string district) returns http:NotFound => {
    body: <ErrorBody>{'error: "not_found", message: string `Unknown district '${district}'. See GET /districts for the list.`}
};

isolated function noData() returns http:ServiceUnavailable => {
    body: <ErrorBody>{'error: "unavailable", message: "Weather data is unavailable right now. Please try again later."}
};
