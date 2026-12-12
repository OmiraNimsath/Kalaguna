# One of Sri Lanka's 25 districts, located at its main town.
type District record {|
    # URL-safe lowercase name, such as `nuwara-eliya`
    string slug;
    # Display name, such as `Nuwara Eliya`
    string name;
    # Latitude of the main town, in degrees
    decimal latitude;
    # Longitude of the main town, in degrees
    decimal longitude;
    # GeoNames ID of the main town, so the coordinates can be checked
    int geonamesId;
|};

const int MIN_DAYS = 1;
const int MAX_DAYS = 7;
const int DEFAULT_DAYS = 3;

// Indexed once at startup. A duplicate slug stops the service from starting,
// which is louder and safer than serving the wrong district.
final readonly & map<District> districtsBySlug = check indexDistricts(districtData);
final readonly & District[] districtList = districtsBySlug.toArray().cloneReadOnly();

# Indexes districts by slug and rejects duplicates.
#
# + districts - the district data
# + return - districts keyed by slug, or an error if a slug appears twice
isolated function indexDistricts(readonly & District[] districts) returns readonly & map<District>|error {
    map<District> bySlug = {};
    foreach District district in districts {
        if bySlug.hasKey(district.slug) {
            return error(string `duplicate district slug '${district.slug}'`);
        }
        bySlug[district.slug] = district;
    }
    return bySlug.cloneReadOnly();
}

# Finds a district by slug, ignoring case.
#
# + slug - district slug from the request path
# + return - the district, or nil if there is no such district
isolated function findDistrict(string slug) returns District? {
    return districtsBySlug[slug.toLowerAscii()];
}

# Applies the default and checks the range of the `days` query parameter.
#
# + days - value from the request, or nil if it was not given
# + return - the number of days to return, or an error if out of range
isolated function resolveDays(int? days) returns int|error {
    int resolved = days ?: DEFAULT_DAYS;
    if resolved < MIN_DAYS || resolved > MAX_DAYS {
        return error(string `days must be between ${MIN_DAYS} and ${MAX_DAYS}`);
    }
    return resolved;
}
