//! The world's best-known sights, so the map names them from the city view on.
//!
//! OpenMapTiles ranks places by where they fall in a grid, not by fame, and
//! leaves some of the most famous out altogether (the Eiffel Tower is not in
//! its place layer), so the tiles cannot say which sights matter. This short
//! list can.
//!
//! The positions were written by hand and are not surveyed. A check against a
//! public geocoder put 58 of the 82 within about 120 m of its match; the other
//! 24 could not be matched either way (a wrong or missing match, or a large
//! site where one point is a matter of choice). None was shown to be wrong.
//! Good enough to name a sight at city zoom; not a source for where it is.
const std = @import("std");

pub const Landmark = struct {
    name: []const u8,
    lat: f64,
    lon: f64,

    /// Where it is, as fractions of the Web Mercator square.
    pub fn unit(l: Landmark) [2]f64 {
        const lat = std.math.degreesToRadians(l.lat);
        return .{
            (l.lon + 180.0) / 360.0,
            (1 - std.math.asinh(@tan(lat)) / std.math.pi) / 2,
        };
    }
};

pub const all = [_]Landmark{
    // Europe
    .{ .name = "Eiffel Tower", .lat = 48.8584, .lon = 2.2945 },
    .{ .name = "Louvre", .lat = 48.8606, .lon = 2.3376 },
    .{ .name = "Notre-Dame", .lat = 48.8530, .lon = 2.3499 },
    .{ .name = "Arc de Triomphe", .lat = 48.8738, .lon = 2.2950 },
    .{ .name = "Sacré-Cœur", .lat = 48.8867, .lon = 2.3431 },
    .{ .name = "Big Ben", .lat = 51.5007, .lon = -0.1246 },
    .{ .name = "Tower Bridge", .lat = 51.5055, .lon = -0.0754 },
    .{ .name = "Buckingham Palace", .lat = 51.5014, .lon = -0.1419 },
    .{ .name = "British Museum", .lat = 51.5194, .lon = -0.1270 },
    .{ .name = "St Paul\u{2019}s Cathedral", .lat = 51.5138, .lon = -0.0984 },
    .{ .name = "London Eye", .lat = 51.5033, .lon = -0.1196 },
    .{ .name = "Edinburgh Castle", .lat = 55.9486, .lon = -3.1999 },
    .{ .name = "Stonehenge", .lat = 51.1789, .lon = -1.8262 },
    .{ .name = "Colosseum", .lat = 41.8902, .lon = 12.4922 },
    .{ .name = "Pantheon", .lat = 41.8986, .lon = 12.4769 },
    .{ .name = "Trevi Fountain", .lat = 41.9009, .lon = 12.4833 },
    .{ .name = "St Peter\u{2019}s Basilica", .lat = 41.9022, .lon = 12.4539 },
    .{ .name = "Leaning Tower of Pisa", .lat = 43.7230, .lon = 10.3966 },
    .{ .name = "Milan Cathedral", .lat = 45.4641, .lon = 9.1919 },
    .{ .name = "Florence Cathedral", .lat = 43.7731, .lon = 11.2560 },
    .{ .name = "St Mark\u{2019}s Basilica", .lat = 45.4345, .lon = 12.3397 },
    .{ .name = "Sagrada Família", .lat = 41.4036, .lon = 2.1744 },
    .{ .name = "Alhambra", .lat = 37.1761, .lon = -3.5881 },
    .{ .name = "Brandenburg Gate", .lat = 52.5163, .lon = 13.3777 },
    .{ .name = "Reichstag", .lat = 52.5186, .lon = 13.3762 },
    .{ .name = "Cologne Cathedral", .lat = 50.9413, .lon = 6.9583 },
    .{ .name = "Neuschwanstein Castle", .lat = 47.5576, .lon = 10.7498 },
    .{ .name = "Atomium", .lat = 50.8949, .lon = 4.3415 },
    .{ .name = "Rijksmuseum", .lat = 52.3600, .lon = 4.8852 },
    .{ .name = "The Little Mermaid", .lat = 55.6929, .lon = 12.5993 },
    .{ .name = "Prague Castle", .lat = 50.0909, .lon = 14.4005 },
    .{ .name = "Charles Bridge", .lat = 50.0865, .lon = 14.4114 },
    .{ .name = "Schönbrunn Palace", .lat = 48.1845, .lon = 16.3122 },
    .{ .name = "St Stephen\u{2019}s Cathedral", .lat = 48.2085, .lon = 16.3731 },
    .{ .name = "Hungarian Parliament", .lat = 47.5071, .lon = 19.0457 },
    .{ .name = "Acropolis", .lat = 37.9715, .lon = 23.7267 },
    .{ .name = "Hagia Sophia", .lat = 41.0086, .lon = 28.9802 },
    .{ .name = "Blue Mosque", .lat = 41.0054, .lon = 28.9768 },
    .{ .name = "Kremlin", .lat = 55.7520, .lon = 37.6175 },
    .{ .name = "St Basil\u{2019}s Cathedral", .lat = 55.7525, .lon = 37.6231 },
    // The Americas
    .{ .name = "Statue of Liberty", .lat = 40.6892, .lon = -74.0445 },
    .{ .name = "Empire State Building", .lat = 40.7484, .lon = -73.9857 },
    .{ .name = "Times Square", .lat = 40.7580, .lon = -73.9855 },
    .{ .name = "Brooklyn Bridge", .lat = 40.7061, .lon = -73.9969 },
    .{ .name = "White House", .lat = 38.8977, .lon = -77.0365 },
    .{ .name = "United States Capitol", .lat = 38.8899, .lon = -77.0091 },
    .{ .name = "Lincoln Memorial", .lat = 38.8893, .lon = -77.0502 },
    .{ .name = "Golden Gate Bridge", .lat = 37.8199, .lon = -122.4783 },
    .{ .name = "Hollywood Sign", .lat = 34.1341, .lon = -118.3215 },
    .{ .name = "Space Needle", .lat = 47.6205, .lon = -122.3493 },
    .{ .name = "CN Tower", .lat = 43.6426, .lon = -79.3871 },
    .{ .name = "Chichén Itzá", .lat = 20.6843, .lon = -88.5678 },
    .{ .name = "Christ the Redeemer", .lat = -22.9519, .lon = -43.2105 },
    .{ .name = "Sugarloaf Mountain", .lat = -22.9492, .lon = -43.1545 },
    .{ .name = "Machu Picchu", .lat = -13.1631, .lon = -72.5450 },
    // Africa and the Middle East
    .{ .name = "Great Pyramid of Giza", .lat = 29.9792, .lon = 31.1342 },
    .{ .name = "Great Sphinx", .lat = 29.9753, .lon = 31.1376 },
    .{ .name = "Burj Khalifa", .lat = 25.1972, .lon = 55.2744 },
    .{ .name = "Petra", .lat = 30.3285, .lon = 35.4444 },
    .{ .name = "Western Wall", .lat = 31.7767, .lon = 35.2345 },
    .{ .name = "Dome of the Rock", .lat = 31.7780, .lon = 35.2354 },
    // Asia and Oceania
    .{ .name = "Taj Mahal", .lat = 27.1751, .lon = 78.0421 },
    .{ .name = "Gateway of India", .lat = 18.9220, .lon = 72.8347 },
    .{ .name = "Forbidden City", .lat = 39.9163, .lon = 116.3972 },
    .{ .name = "Temple of Heaven", .lat = 39.8822, .lon = 116.4066 },
    .{ .name = "Oriental Pearl Tower", .lat = 31.2397, .lon = 121.4998 },
    .{ .name = "Tokyo Tower", .lat = 35.6586, .lon = 139.7454 },
    .{ .name = "Tokyo Skytree", .lat = 35.7101, .lon = 139.8107 },
    .{ .name = "Sensō-ji", .lat = 35.7148, .lon = 139.7967 },
    .{ .name = "Imperial Palace", .lat = 35.6852, .lon = 139.7528 },
    .{ .name = "Meiji Shrine", .lat = 35.6764, .lon = 139.6993 },
    .{ .name = "Fushimi Inari Shrine", .lat = 34.9671, .lon = 135.7727 },
    .{ .name = "Kinkaku-ji", .lat = 35.0394, .lon = 135.7292 },
    .{ .name = "Gyeongbokgung", .lat = 37.5796, .lon = 126.9770 },
    .{ .name = "N Seoul Tower", .lat = 37.5512, .lon = 126.9882 },
    .{ .name = "Marina Bay Sands", .lat = 1.2834, .lon = 103.8607 },
    .{ .name = "Merlion", .lat = 1.2868, .lon = 103.8545 },
    .{ .name = "Petronas Towers", .lat = 3.1579, .lon = 101.7116 },
    .{ .name = "Grand Palace", .lat = 13.7500, .lon = 100.4913 },
    .{ .name = "Angkor Wat", .lat = 13.4125, .lon = 103.8670 },
    .{ .name = "Sydney Opera House", .lat = -33.8568, .lon = 151.2153 },
    .{ .name = "Sydney Harbour Bridge", .lat = -33.8523, .lon = 151.2108 },
};

test "landmarks sit on the planet where they should" {
    // Greenwich's meridian is the middle; the equator is half way down.
    const eiffel = all[0].unit();
    try std.testing.expectApproxEqAbs(0.50637, eiffel[0], 0.00001);
    try std.testing.expectApproxEqAbs(0.34401, eiffel[1], 0.00002);
    for (all) |l| {
        const u = l.unit();
        try std.testing.expect(u[0] > 0 and u[0] < 1 and u[1] > 0.1 and u[1] < 0.9);
        try std.testing.expect(l.name.len != 0);
    }
}
