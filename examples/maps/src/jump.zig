//! Quick jumps from the search box: typed coordinates and the world's major
//! cities. Pure lookups in a short built-in list, so they answer as you type
//! and work with no network at all.
const std = @import("std");

pub const LatLon = struct { lat: f64, lon: f64 };

pub const Hit = struct {
    title: []const u8,
    /// The country, or what kind of thing this is.
    note: []const u8,
    at: LatLon,
    /// The zoom level to arrive at.
    level: f32,
};

pub const max_hits = 4;

const City = struct { []const u8, []const u8, f64, f64 };

/// Capitals and the largest metropolitan areas, every inhabited continent.
const cities = [_]City{
    .{ "Tokyo", "Japan", 35.6812, 139.7671 },                     .{ "Delhi", "India", 28.6139, 77.2090 },
    .{ "Shanghai", "China", 31.2304, 121.4737 },
    .{ "São Paulo", "Brazil", -23.5505, -46.6333 },
    .{ "Mexico City", "Mexico", 19.4326, -99.1332 },              .{ "Cairo", "Egypt", 30.0444, 31.2357 },
    .{ "Mumbai", "India", 19.0760, 72.8777 },                     .{ "Beijing", "China", 39.9042, 116.4074 },
    .{ "Dhaka", "Bangladesh", 23.8103, 90.4125 },                 .{ "Osaka", "Japan", 34.6937, 135.5023 },
    .{ "New York", "United States", 40.7128, -74.0060 },          .{ "Karachi", "Pakistan", 24.8607, 67.0011 },
    .{ "Buenos Aires", "Argentina", -34.6037, -58.3816 },
    .{ "Istanbul", "Türkiye", 41.0082, 28.9784 },
    .{ "Kolkata", "India", 22.5726, 88.3639 },                    .{ "Manila", "Philippines", 14.5995, 120.9842 },
    .{ "Lagos", "Nigeria", 6.5244, 3.3792 },                      .{ "Rio de Janeiro", "Brazil", -22.9068, -43.1729 },
    .{ "Kinshasa", "DR Congo", -4.4419, 15.2663 },                .{ "Los Angeles", "United States", 34.0522, -118.2437 },
    .{ "Moscow", "Russia", 55.7558, 37.6173 },                    .{ "Paris", "France", 48.8566, 2.3522 },
    .{ "Bogotá", "Colombia", 4.7110, -74.0721 },
    .{ "Jakarta", "Indonesia", -6.2088, 106.8456 },               .{ "Lima", "Peru", -12.0464, -77.0428 },
    .{ "Bangkok", "Thailand", 13.7563, 100.5018 },                .{ "Seoul", "South Korea", 37.5665, 126.9780 },
    .{ "London", "United Kingdom", 51.5074, -0.1278 },            .{ "Tehran", "Iran", 35.6892, 51.3890 },
    .{ "Chicago", "United States", 41.8781, -87.6298 },           .{ "Ho Chi Minh City", "Vietnam", 10.8231, 106.6297 },
    .{ "Hong Kong", "China", 22.3193, 114.1694 },                 .{ "Baghdad", "Iraq", 33.3152, 44.3661 },
    .{ "Riyadh", "Saudi Arabia", 24.7136, 46.6753 },              .{ "Singapore", "Singapore", 1.3521, 103.8198 },
    .{ "Santiago", "Chile", -33.4489, -70.6693 },                 .{ "Madrid", "Spain", 40.4168, -3.7038 },
    .{ "Toronto", "Canada", 43.6532, -79.3832 },                  .{ "Johannesburg", "South Africa", -26.2041, 28.0473 },
    .{ "Nairobi", "Kenya", -1.2921, 36.8219 },                    .{ "Sydney", "Australia", -33.8688, 151.2093 },
    .{ "Melbourne", "Australia", -37.8136, 144.9631 },            .{ "Berlin", "Germany", 52.5200, 13.4050 },
    .{ "Rome", "Italy", 41.9028, 12.4964 },                       .{ "Barcelona", "Spain", 41.3874, 2.1686 },
    .{ "Amsterdam", "Netherlands", 52.3676, 4.9041 },             .{ "Vienna", "Austria", 48.2082, 16.3738 },
    .{ "Athens", "Greece", 37.9838, 23.7275 },                    .{ "Lisbon", "Portugal", 38.7223, -9.1393 },
    .{ "Stockholm", "Sweden", 59.3293, 18.0686 },                 .{ "Copenhagen", "Denmark", 55.6761, 12.5683 },
    .{ "Oslo", "Norway", 59.9139, 10.7522 },                      .{ "Helsinki", "Finland", 60.1699, 24.9384 },
    .{ "Dublin", "Ireland", 53.3498, -6.2603 },                   .{ "Brussels", "Belgium", 50.8503, 4.3517 },
    .{ "Zurich", "Switzerland", 47.3769, 8.5417 },                .{ "Prague", "Czechia", 50.0755, 14.4378 },
    .{ "Warsaw", "Poland", 52.2297, 21.0122 },                    .{ "Budapest", "Hungary", 47.4979, 19.0402 },
    .{ "Kyiv", "Ukraine", 50.4501, 30.5234 },                     .{ "Munich", "Germany", 48.1351, 11.5820 },
    .{ "Milan", "Italy", 45.4642, 9.1900 },                       .{ "Dubai", "United Arab Emirates", 25.2048, 55.2708 },
    .{ "Tel Aviv", "Israel", 32.0853, 34.7818 },                  .{ "Jerusalem", "Israel", 31.7683, 35.2137 },
    .{ "Casablanca", "Morocco", 33.5731, -7.5898 },               .{ "Addis Ababa", "Ethiopia", 9.0054, 38.7636 },
    .{ "Accra", "Ghana", 5.6037, -0.1870 },                       .{ "Cape Town", "South Africa", -33.9249, 18.4241 },
    .{ "Dar es Salaam", "Tanzania", -6.7924, 39.2083 },           .{ "Taipei", "Taiwan", 25.0330, 121.5654 },
    .{ "Kuala Lumpur", "Malaysia", 3.1390, 101.6869 },            .{ "Hanoi", "Vietnam", 21.0278, 105.8342 },
    .{ "Bengaluru", "India", 12.9716, 77.5946 },                  .{ "Chennai", "India", 13.0827, 80.2707 },
    .{ "Lahore", "Pakistan", 31.5204, 74.3587 },                  .{ "Kathmandu", "Nepal", 27.7172, 85.3240 },
    .{ "Kyoto", "Japan", 35.0116, 135.7681 },                     .{ "Shenzhen", "China", 22.5431, 114.0579 },
    .{ "Guangzhou", "China", 23.1291, 113.2644 },                 .{ "Auckland", "New Zealand", -36.8509, 174.7645 },
    .{ "Wellington", "New Zealand", -41.2866, 174.7756 },         .{ "Honolulu", "United States", 21.3069, -157.8583 },
    .{ "San Francisco", "United States", 37.7749, -122.4194 },    .{ "Seattle", "United States", 47.6062, -122.3321 },
    .{ "Portland", "Oregon, United States", 45.5152, -122.6784 }, .{ "Vancouver", "Canada", 49.2827, -123.1207 },
    .{ "Montréal", "Canada", 45.5017, -73.5673 },
    .{ "Washington", "United States", 38.9072, -77.0369 },        .{ "Boston", "United States", 42.3601, -71.0589 },
    .{ "Miami", "United States", 25.7617, -80.1918 },             .{ "Houston", "United States", 29.7604, -95.3698 },
    .{ "Austin", "United States", 30.2672, -97.7431 },            .{ "Denver", "United States", 39.7392, -104.9903 },
    .{ "Atlanta", "United States", 33.7490, -84.3880 },           .{ "Havana", "Cuba", 23.1136, -82.3666 },
    .{ "Caracas", "Venezuela", 10.4806, -66.9036 },               .{ "Quito", "Ecuador", -0.1807, -78.4678 },
    .{ "Montevideo", "Uruguay", -34.9011, -56.1645 },
    .{ "Reykjavík", "Iceland", 64.1466, -21.9426 },
    .{ "Edinburgh", "United Kingdom", 55.9533, -3.1883 },         .{ "Saint Petersburg", "Russia", 59.9311, 30.3609 },
    .{ "Tashkent", "Uzbekistan", 41.2995, 69.2401 },              .{ "Almaty", "Kazakhstan", 43.2220, 76.8512 },
    .{ "Ulaanbaatar", "Mongolia", 47.8864, 106.9057 },            .{ "Colombo", "Sri Lanka", 6.9271, 79.8612 },
    .{ "Doha", "Qatar", 25.2854, 51.5310 },                       .{ "Algiers", "Algeria", 36.7538, 3.0588 },
    .{ "Tunis", "Tunisia", 36.8065, 10.1815 },                    .{ "Dakar", "Senegal", 14.7167, -17.4677 },
    .{ "Luanda", "Angola", -8.8390, 13.2894 },                    .{ "Khartoum", "Sudan", 15.5007, 32.5599 },
    .{ "Perth", "Australia", -31.9523, 115.8613 },                .{ "Brisbane", "Australia", -27.4698, 153.0251 },
};

/// Folds the accents this list uses onto plain letters and lowers case, so
/// "sao paulo" finds "São Paulo". Returns what fitted in `buf`.
fn fold(buf: []u8, text: []const u8) []const u8 {
    var n: usize = 0;
    var it: std.unicode.Utf8Iterator = .{ .bytes = text, .i = 0 };
    while (it.nextCodepoint()) |cp| {
        if (n == buf.len) break;
        const plain: u8 = switch (cp) {
            'A'...'Z' => @intCast(cp + 32),
            0...'@', '['...0x7f => @intCast(cp),
            0xe0...0xe5, 0xc0...0xc5 => 'a',
            0xe8...0xeb, 0xc8...0xcb => 'e',
            0xec...0xef, 0xcc...0xcf => 'i',
            0xf2...0xf6, 0xd2...0xd6 => 'o',
            0xf9...0xfc, 0xd9...0xdc => 'u',
            0xe7, 0xc7 => 'c',
            0xf1, 0xd1 => 'n',
            else => '?',
        };
        buf[n] = plain;
        n += 1;
    }
    return buf[0..n];
}

/// "45.52, -122.68", "45.52 -122.68", "45.52N 122.68W", "48°51′N 2°21′E" style
/// pairs. Latitude first. Null when the text is not two numbers in range.
pub fn coordinates(text: []const u8) ?LatLon {
    var values: [2]f64 = undefined;
    var signs: [2]f64 = .{ 1, 1 };
    var count: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        const ch = text[i];
        if (ch == ' ' or ch == ',' or ch == ';' or ch == '\t') {
            i += 1;
            continue;
        }
        if (count == 2) return null;
        const begin = i;
        if (ch == '-' or ch == '+') i += 1;
        const digits = i;
        while (i < text.len and (std.ascii.isDigit(text[i]) or text[i] == '.')) i += 1;
        if (i == digits) return null;
        values[count] = std.fmt.parseFloat(f64, text[begin..i]) catch return null;
        // A degree sign, then maybe a letter for the hemisphere.
        if (std.mem.startsWith(u8, text[i..], "\u{00B0}")) i += 2;
        while (i < text.len and text[i] == ' ') i += 1;
        if (i < text.len) switch (std.ascii.toUpper(text[i])) {
            'N', 'E' => i += 1,
            'S', 'W' => {
                signs[count] = -1;
                i += 1;
            },
            else => {},
        };
        if (i < text.len and std.ascii.isAlphabetic(text[i])) return null;
        count += 1;
    }
    if (count != 2) return null;
    const lat = values[0] * signs[0];
    const lon = values[1] * signs[1];
    if (@abs(lat) > 85.05 or @abs(lon) > 180) return null;
    return .{ .lat = lat, .lon = lon };
}

/// The jumps a typed text offers, best first. Titles point into `buf` or the built-in list.
pub fn find(text: []const u8, buf: *[64]u8, out: *[max_hits]Hit) []Hit {
    const typed = std.mem.trim(u8, text, " \t");
    if (typed.len == 0) return out[0..0];
    if (coordinates(typed)) |at| {
        const title = std.fmt.bufPrint(buf, "{d:.5}, {d:.5}", .{ at.lat, at.lon }) catch "Coordinates";
        out[0] = .{ .title = title, .note = "Coordinates", .at = at, .level = 15 };
        return out[0..1];
    }
    if (typed.len < 2) return out[0..0];
    var key_buf: [48]u8 = undefined;
    const key = fold(&key_buf, typed);
    var n: usize = 0;
    // Names that start with the text come before names that have a later word starting with it.
    for ([_]bool{ true, false }) |first_word| for (cities) |city| {
        if (n == out.len) break;
        var name_buf: [48]u8 = undefined;
        const name = fold(&name_buf, city[0]);
        const starts = std.mem.startsWith(u8, name, key);
        const later = !starts and if (std.mem.find(u8, name, key)) |at| at > 0 and name[at - 1] == ' ' else false;
        if (if (first_word) !starts else !later) continue;
        out[n] = .{ .title = city[0], .note = city[1], .at = .{ .lat = city[2], .lon = city[3] }, .level = 11 };
        n += 1;
    };
    return out[0..n];
}

test "coordinates are read in the ways people type them" {
    const t = std.testing;
    try t.expectApproxEqAbs(@as(f64, -122.68), coordinates("45.52, -122.68").?.lon, 1e-9);
    try t.expectApproxEqAbs(@as(f64, 45.52), coordinates("45.52 -122.68").?.lat, 1e-9);
    try t.expectApproxEqAbs(@as(f64, -122.68), coordinates("45.52N 122.68W").?.lon, 1e-9);
    try t.expectApproxEqAbs(@as(f64, -33.87), coordinates("33.87\u{00B0} S, 151.21\u{00B0} E").?.lat, 1e-9);
    try t.expectEqual(null, coordinates("pizza"));
    try t.expectEqual(null, coordinates("10th"));
    try t.expectEqual(null, coordinates("12"));
    try t.expectEqual(null, coordinates("95, 10"));
    try t.expectEqual(null, coordinates("1, 2, 3"));
}

test "cities are found by how their names start, accents or not" {
    const t = std.testing;
    var buf: [64]u8 = undefined;
    var out: [max_hits]Hit = undefined;
    try t.expectEqualStrings("Tokyo", find("tok", &buf, &out)[0].title);
    try t.expectEqualStrings("São Paulo", find("sao p", &buf, &out)[0].title);
    try t.expectEqualStrings("Paris", find("Paris", &buf, &out)[0].title);
    // "york" is a later word of New York; "new" starts it.
    try t.expectEqualStrings("New York", find("york", &buf, &out)[0].title);
    try t.expectEqual(0, find("p", &buf, &out).len);
    try t.expectEqual(0, find("zzz", &buf, &out).len);
    const typed = find(" 48.8566, 2.3522 ", &buf, &out);
    try t.expectEqual(1, typed.len);
    try t.expectEqualStrings("Coordinates", typed[0].note);
    for (cities) |city| try t.expect(@abs(city[2]) < 85 and @abs(city[3]) <= 180);
}
