// Sri Lanka's 25 districts, each located at its main town.
//
// Coordinates come from GeoNames (https://www.geonames.org), looked up
// through the Open-Meteo Geocoding API on 11 December 2026. Each entry keeps
// its GeoNames ID, so it can be checked at https://www.geonames.org/<id>.
//
// The data is part of the code, not a file read at startup: OpenRiti's
// Ballerina buildpack deletes the source folder from the image, so a data
// file would not be there at runtime.

final readonly & District[] districtData = [
    {slug: "ampara", name: "Ampara", latitude: 7.29754, longitude: 81.68202, geonamesId: 1251459},
    {slug: "anuradhapura", name: "Anuradhapura", latitude: 8.31223, longitude: 80.41306, geonamesId: 1251081},
    {slug: "badulla", name: "Badulla", latitude: 6.9802, longitude: 81.0577, geonamesId: 1250615},
    {slug: "batticaloa", name: "Batticaloa", latitude: 7.7102, longitude: 81.6924, geonamesId: 1250161},
    {slug: "colombo", name: "Colombo", latitude: 6.93548, longitude: 79.84868, geonamesId: 1248991},
    {slug: "galle", name: "Galle", latitude: 6.0461, longitude: 80.2103, geonamesId: 1246294},
    {slug: "gampaha", name: "Gampaha", latitude: 7.0897, longitude: 79.9925, geonamesId: 1246007},
    {slug: "hambantota", name: "Hambantota", latitude: 6.1241, longitude: 81.1185, geonamesId: 1244926},
    {slug: "jaffna", name: "Jaffna", latitude: 9.66845, longitude: 80.00742, geonamesId: 1242833},
    {slug: "kalutara", name: "Kalutara", latitude: 6.5831, longitude: 79.9593, geonamesId: 1241964},
    {slug: "kandy", name: "Kandy", latitude: 7.2906, longitude: 80.6336, geonamesId: 1241622},
    {slug: "kegalle", name: "Kegalle", latitude: 7.2523, longitude: 80.3436, geonamesId: 1240723},
    {slug: "kilinochchi", name: "Kilinochchi", latitude: 9.3961, longitude: 80.3982, geonamesId: 1240372},
    {slug: "kurunegala", name: "Kurunegala", latitude: 7.4839, longitude: 80.3683, geonamesId: 1237980},
    {slug: "mannar", name: "Mannar", latitude: 8.98945, longitude: 79.87842, geonamesId: 1236150},
    {slug: "matale", name: "Matale", latitude: 7.4698, longitude: 80.6217, geonamesId: 1235855},
    {slug: "matara", name: "Matara", latitude: 5.94851, longitude: 80.53528, geonamesId: 1235846},
    {slug: "monaragala", name: "Monaragala", latitude: 6.8714, longitude: 81.3487, geonamesId: 1234808},
    {slug: "mullaitivu", name: "Mullaitivu", latitude: 9.268, longitude: 80.815, geonamesId: 1234393},
    {slug: "nuwara-eliya", name: "Nuwara Eliya", latitude: 6.97078, longitude: 80.78286, geonamesId: 1232783},
    {slug: "polonnaruwa", name: "Polonnaruwa", latitude: 7.93965, longitude: 81.00274, geonamesId: 1229901},
    {slug: "puttalam", name: "Puttalam", latitude: 8.0362, longitude: 79.8283, geonamesId: 1229293},
    {slug: "ratnapura", name: "Ratnapura", latitude: 6.6858, longitude: 80.4036, geonamesId: 1228730},
    {slug: "trincomalee", name: "Trincomalee", latitude: 8.5778, longitude: 81.2289, geonamesId: 1226260},
    {slug: "vavuniya", name: "Vavuniya", latitude: 8.7514, longitude: 80.4971, geonamesId: 1225018}
];
