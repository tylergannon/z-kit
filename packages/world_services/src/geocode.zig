const std = @import("std");
const types = @import("types.zig");
const net = @import("client.zig");
const Allocator = std.mem.Allocator;
const Arena = std.heap.ArenaAllocator;
const LatLon = types.LatLon;
const Bounds = types.Bounds;
const OsmRef = types.OsmRef;
const trim = &std.ascii.whitespace;

pub const Place = struct {
    position: LatLon,
    extent: ?Bounds = null,
    osm: ?OsmRef = null,
    name: []const u8 = "",
    category: []const u8 = "",
    osm_key: []const u8 = "",
    osm_value: []const u8 = "",
    street: []const u8 = "",
    housenumber: []const u8 = "",
    district: []const u8 = "",
    locality: []const u8 = "",
    city: []const u8 = "",
    state: []const u8 = "",
    country: []const u8 = "",
    postcode: []const u8 = "",
    formatted_address: []const u8 = "",
};

pub const Results = struct {
    arena: Arena,
    places: []const Place,

    pub fn deinit(self: *Results) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

pub const SearchOptions = struct {
    viewport_bias: ?LatLon = null,
    /// Strict bounds of the visible area, including antimeridian crossings.
    bbox: ?Bounds = null,
    /// Match any of these positive key:value tags. An empty query with tags
    /// searches by category alone. Without explicit tags, a bounded search
    /// recognizes the category terms returned by categoryTags.
    osm_tags: []const []const u8 = &.{},
};

/// Recognize complete category terms, leaving partial queries and place names
/// available for normal text search. The returned tag slices are static.
pub fn categoryTags(query: []const u8) []const []const u8 {
    const text = std.mem.trim(u8, query, trim);
    const categories = [_]struct { terms: []const u8, tags: []const []const u8 }{
        .{ .terms = "coffee|coffee shop|cafe|café|cafés|kaffee|cafetería|caffè|مقهى|كافيه|カフェ|喫茶店", .tags = &.{"amenity:cafe"} },
        .{ .terms = "bakery|bakeries|boulangerie|boulangeries|bäckerei|panadería|panificio|مخبز|مخابز|パン屋|ベーカリー", .tags = &.{"shop:bakery"} },
        .{ .terms = "pharmacy|pharmacies|pharmacie|apotheke|farmacia|صيدلية|薬局", .tags = &.{"amenity:pharmacy"} },
        .{ .terms = "restaurant|restaurants|restaurante|مطعم|レストラン", .tags = &.{"amenity:restaurant"} },
        .{ .terms = "hotel|hotels|hôtel|فندق|ホテル", .tags = &.{"tourism:hotel"} },
        .{ .terms = "hospital|hôpital|مستشفى|病院", .tags = &.{"amenity:hospital"} },
        .{ .terms = "supermarket|supermarkets|supermarché|スーパーマーケット", .tags = &.{"shop:supermarket"} },
        .{ .terms = "grocery|groceries|grocery store|épicerie", .tags = &.{ "shop:supermarket", "shop:convenience" } },
        .{ .terms = "park|parks|parc|公園", .tags = &.{"leisure:park"} },
        .{ .terms = "museum|museums|musée|museo|博物館", .tags = &.{"tourism:museum"} },
        .{ .terms = "fuel|gas|gas station|petrol station|station-service|ガソリンスタンド", .tags = &.{"amenity:fuel"} },
        .{ .terms = "atm|distributeur|geldautomat", .tags = &.{"amenity:atm"} },
        .{ .terms = "bank|banks|banque|銀行", .tags = &.{"amenity:bank"} },
        .{ .terms = "bar|bars|pub|pubs", .tags = &.{ "amenity:bar", "amenity:pub" } },
        .{ .terms = "library|libraries|bibliothèque|図書館", .tags = &.{"amenity:library"} },
        .{ .terms = "cinema|cinéma|movie theater|映画館", .tags = &.{"amenity:cinema"} },
        .{ .terms = "parking|car park|parking lot|駐車場", .tags = &.{"amenity:parking"} },
        .{ .terms = "station|transit|train station|gare|bahnhof|駅", .tags = &.{ "railway:station", "public_transport:station", "amenity:bus_station" } },
    };
    for (categories) |category| {
        var terms = std.mem.splitScalar(u8, category.terms, '|');
        while (terms.next()) |term| {
            if (std.ascii.eqlIgnoreCase(text, term)) return category.tags;
        }
    }
    return &.{};
}

/// Parse a latitude-first pair in decimal degrees or degrees and minutes.
pub fn parseCoordinates(text: []const u8) ?LatLon {
    const point = coordinateComponents(text) orelse return null;
    return if (point.valid()) point else null;
}

fn coordinateComponents(text: []const u8) ?LatLon {
    const input = std.mem.trim(u8, text, trim);
    const lat_end, const lon_start = if (std.mem.findAny(u8, input, ",;")) |i|
        .{ i, i + 1 }
    else if (std.mem.findAny(u8, input, "NSns")) |i|
        .{ i + 1, i + 1 }
    else if (std.mem.findAny(u8, input, trim)) |i|
        .{ i, i }
    else
        return null;
    const lat = parseComponent(input[0..lat_end], 'N', 'S') orelse return null;
    const lon = parseComponent(input[lon_start..], 'E', 'W') orelse return null;
    return .{ .lat = lat, .lon = lon };
}

fn parseComponent(text: []const u8, positive: u8, negative: u8) ?f64 {
    var digits = std.mem.trim(u8, text, trim);
    if (digits.len == 0) return null;
    const last = std.ascii.toUpper(digits[digits.len - 1]);
    const has_hemisphere = last == positive or last == negative;
    if (has_hemisphere) digits = std.mem.trimEnd(u8, digits[0 .. digits.len - 1], trim);
    if (digits.len == 0 or (has_hemisphere and digits[0] == '-')) return null;
    const value = parseAngle(digits) orelse return null;
    return if (last == negative) -value else value;
}

fn parseAngle(digits: []const u8) ?f64 {
    const degree_mark = std.mem.find(u8, digits, "°") orelse return parseDecimal(digits);
    const degrees = parseDecimal(std.mem.trimEnd(u8, digits[0..degree_mark], trim)) orelse return null;
    const remainder = std.mem.trimStart(u8, digits[degree_mark + "°".len ..], trim);
    if (remainder.len == 0) return degrees;

    const without_prime = std.mem.cutSuffix(u8, remainder, "′") orelse
        std.mem.cutSuffix(u8, remainder, "'") orelse return null;
    const minute_text = std.mem.trimEnd(u8, without_prime, trim);
    const minutes = parseDecimal(minute_text) orelse return null;
    if (@trunc(degrees) != degrees or minutes < 0 or minutes >= 60) return null;
    if (minute_text[0] == '-' or minute_text[0] == '+') return null;
    return if (std.math.signbit(degrees)) degrees - minutes / 60 else degrees + minutes / 60;
}

fn parseDecimal(digits: []const u8) ?f64 {
    for (digits, 0..) |ch, i| {
        if (!std.ascii.isDigit(ch) and ch != '.' and !(i == 0 and (ch == '-' or ch == '+'))) return null;
    }
    return std.fmt.parseFloat(f64, digits) catch null;
}

pub fn search(client: *net.Client, query: []const u8, viewport_bias: ?LatLon, cancel: ?*const net.CancelFlag) net.Error!Results {
    return searchWithOptions(client, query, .{ .viewport_bias = viewport_bias }, cancel);
}

pub fn searchWithOptions(client: *net.Client, query: []const u8, options: SearchOptions, cancel: ?*const net.CancelFlag) net.Error!Results {
    try client.checkCancellation(cancel);
    if (options.bbox) |bbox| if (!bbox.valid()) return error.InvalidInput;
    if (coordinateComponents(query)) |point| {
        if (!point.valid()) return error.InvalidInput;
        if (options.bbox) |bbox| if (!bbox.contains(point)) {
            return .{ .arena = Arena.init(client.allocator), .places = &.{} };
        };
        return coordinateResult(client.allocator, point);
    }

    const text = std.mem.trim(u8, query, trim);
    if (text.len > 512 or !std.unicode.utf8ValidateSlice(text)) return error.InvalidInput;
    if (options.viewport_bias) |bias| if (!bias.valid()) return error.InvalidInput;

    const inferred_tags = if (options.bbox != null and options.osm_tags.len == 0) categoryTags(text) else &.{};
    const filter: Filter = .{
        .query = if (inferred_tags.len != 0 or text.len == 0) null else text,
        .bbox = options.bbox,
        .osm_tags = if (inferred_tags.len != 0) inferred_tags else options.osm_tags,
    };
    if (filter.query == null and filter.osm_tags.len == 0) return error.InvalidInput;

    var arena = Arena.init(client.allocator);
    errdefer arena.deinit();
    var places: std.ArrayList(Place) = .empty;
    const endpoint = client.options.photon_url;
    try types.validateEndpoint(endpoint);
    const bias = options.viewport_bias orelse if (options.bbox) |bbox| center(bbox) else null;
    const boxes = requestBoxes(options.bbox);
    for (boxes.values[0..boxes.len]) |bbox| {
        const url = try searchUrl(client.allocator, endpoint, filter, bias, bbox);
        defer client.allocator.free(url);
        try fetchInto(client, url, filter, cancel, arena.allocator(), &places);
    }
    rankPlaces(places.items, filter.query, if (filter.query == null or boxes.len > 1) bias else null);
    const count = if (boxes.len > 1) @min(max_search_results, places.items.len) else places.items.len;
    return .{ .arena = arena, .places = places.items[0..count] };
}

const max_search_results = 12;
const Filter = struct {
    query: ?[]const u8 = null,
    bbox: ?Bounds = null,
    osm_tags: []const []const u8 = &.{},
};

fn searchUrl(allocator: Allocator, endpoint: []const u8, filter: Filter, bias: ?LatLon, bbox: ?Bounds) net.Error![]u8 {
    var url: std.Io.Writer.Allocating = .init(allocator);
    errdefer url.deinit();
    url.writer.print("{s}/api/?limit={d}&lang=en", .{ std.mem.trimEnd(u8, endpoint, "/"), max_search_results }) catch
        return error.OutOfMemory;
    if (filter.query) |text| {
        url.writer.writeAll("&q=") catch return error.OutOfMemory;
        types.appendQueryValue(&url.writer, text) catch return error.OutOfMemory;
    }
    if (bias) |point| {
        url.writer.print("&lat={d:.6}&lon={d:.6}&zoom=8&location_bias_scale=0.7", .{ point.lat, point.lon }) catch
            return error.OutOfMemory;
    }
    if (bbox) |box| {
        url.writer.print("&bbox={d},{d},{d},{d}", .{ box.west, box.south, box.east, box.north }) catch
            return error.OutOfMemory;
    }
    if (filter.osm_tags.len > 16) return error.InvalidInput;
    if (filter.osm_tags.len != 0) {
        // One comma-separated include matches any of the requested OSM tags.
        url.writer.writeAll("&include=") catch return error.OutOfMemory;
        for (filter.osm_tags, 0..) |tag, i| {
            const separator = tagSeparator(tag) orelse return error.InvalidInput;
            if (i != 0) url.writer.writeByte(',') catch return error.OutOfMemory;
            url.writer.print("osm.{s}.{s}", .{ tag[0..separator], tag[separator + 1 ..] }) catch
                return error.OutOfMemory;
        }
    }
    return url.toOwnedSlice();
}

fn tagSeparator(tag: []const u8) ?usize {
    if (tag.len > 64) return null;
    const separator = std.mem.findScalar(u8, tag, ':') orelse return null;
    if (separator == 0 or separator + 1 == tag.len) return null;
    for (tag, 0..) |char, i| {
        if (i != separator and !std.ascii.isAlphanumeric(char) and char != '_' and char != '-') return null;
    }
    return separator;
}

fn center(bbox: Bounds) LatLon {
    const east = if (bbox.east < bbox.west) bbox.east + 360 else bbox.east;
    const lon = (bbox.west + east) * 0.5;
    return .{ .lat = (bbox.south + bbox.north) * 0.5, .lon = if (lon > 180) lon - 360 else lon };
}

fn requestBoxes(bbox: ?Bounds) struct { values: [2]?Bounds, len: usize } {
    if (bbox) |box| {
        // Photon models a bbox as an ordered longitude interval.
        if (box.west > box.east) return .{
            .values = .{
                .{ .west = box.west, .south = box.south, .east = 180, .north = box.north },
                .{ .west = -180, .south = box.south, .east = box.east, .north = box.north },
            },
            .len = 2,
        };
    }
    return .{ .values = .{ bbox, null }, .len = 1 };
}

pub fn reverse(client: *net.Client, point: LatLon, cancel: ?*const net.CancelFlag) net.Error!Results {
    try client.checkCancellation(cancel);
    if (!point.valid()) return error.InvalidInput;
    const endpoint = client.options.photon_url;
    try types.validateEndpoint(endpoint);
    const url = try std.fmt.allocPrint(client.allocator, "{s}/reverse?lat={d:.6}&lon={d:.6}&limit=1&distance_sort=true&lang=en", .{
        std.mem.trimEnd(u8, endpoint, "/"), point.lat, point.lon,
    });
    defer client.allocator.free(url);
    var arena = Arena.init(client.allocator);
    errdefer arena.deinit();
    var places: std.ArrayList(Place) = .empty;
    try fetchInto(client, url, .{}, cancel, arena.allocator(), &places);
    return .{ .arena = arena, .places = places.items };
}

fn fetchInto(client: *net.Client, url: []const u8, filter: Filter, cancel: ?*const net.CancelFlag, a: Allocator, places: *std.ArrayList(Place)) net.Error!void {
    const reply = try client.get(client.allocator, .photon, url, cancel);
    defer client.allocator.free(reply.body);
    appendResponse(a, reply.body, filter, places) catch |err| {
        client.reportParseFailure(.photon, err);
        return err;
    };
    try client.checkCancellation(cancel);
    client.cacheSuccess(.photon, url, reply);
}

fn coordinateResult(allocator: Allocator, point: LatLon) Allocator.Error!Results {
    var arena = Arena.init(allocator);
    errdefer arena.deinit();
    const a = arena.allocator();
    const places = try a.alloc(Place, 1);
    places[0] = .{
        .position = point,
        .name = try std.fmt.allocPrint(a, "{d:.6}, {d:.6}", .{ point.lat, point.lon }),
        .category = "coordinate",
    };
    return .{ .arena = arena, .places = places };
}

const Properties = struct {
    name: ?[]const u8 = null,
    type: ?[]const u8 = null,
    osm_key: ?[]const u8 = null,
    osm_value: ?[]const u8 = null,
    osm_type: ?[]const u8 = null,
    osm_id: ?u64 = null,
    street: ?[]const u8 = null,
    housenumber: ?[]const u8 = null,
    district: ?[]const u8 = null,
    locality: ?[]const u8 = null,
    city: ?[]const u8 = null,
    state: ?[]const u8 = null,
    country: ?[]const u8 = null,
    postcode: ?[]const u8 = null,
    extent: ?[4]f64 = null,
};

const Feature = struct {
    const Geometry = struct { type: []const u8, coordinates: []const f64 };
    geometry: ?Geometry = null,
    properties: Properties,
};

/// Parse a Photon FeatureCollection. A query enables forward-search ranking.
/// All strings and slices remain valid until Results.deinit().
pub fn parseResponse(allocator: Allocator, json: []const u8, query: ?[]const u8) net.Error!Results {
    var arena = Arena.init(allocator);
    errdefer arena.deinit();
    var places: std.ArrayList(Place) = .empty;
    try appendResponse(arena.allocator(), json, .{}, &places);
    rankPlaces(places.items, query, null);
    return .{ .arena = arena, .places = places.items };
}

fn appendResponse(a: Allocator, json: []const u8, filter: Filter, places: *std.ArrayList(Place)) net.Error!void {
    const wire = std.json.parseFromSliceLeaky(struct { features: []const Feature }, a, json, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidResponse;

    try places.ensureUnusedCapacity(a, wire.features.len);
    for (wire.features) |feature| {
        const geometry = feature.geometry orelse continue;
        if (!std.mem.eql(u8, geometry.type, "Point")) continue;
        const position = LatLon.fromLonLat(geometry.coordinates) orelse continue;
        if (filter.bbox) |bbox| if (!bbox.contains(position)) continue;
        const p = feature.properties;
        if (!matchesTags(filter.osm_tags, p.osm_key orelse "", p.osm_value orelse "")) continue;
        var place: Place = .{
            .position = position,
            .osm = osmRef(p.osm_type, p.osm_id),
            .extent = bounds(p.extent),
            .category = p.osm_value orelse p.type orelse "",
            .name = p.name orelse "",
            .osm_key = p.osm_key orelse "",
            .osm_value = p.osm_value orelse "",
            .street = p.street orelse "",
            .housenumber = p.housenumber orelse "",
            .district = p.district orelse "",
            .locality = p.locality orelse "",
            .city = p.city orelse "",
            .state = p.state orelse "",
            .country = p.country orelse "",
            .postcode = p.postcode orelse "",
        };
        place.formatted_address = try formatAddress(a, place);
        if (place.name.len == 0) place.name = if (place.street.len != 0) place.street else place.formatted_address;
        for (places.items) |*existing| {
            if (duplicates(existing.*, place)) {
                if (quality(place) > quality(existing.*)) existing.* = place;
                break;
            }
        } else {
            places.appendAssumeCapacity(place);
        }
    }
}

fn matchesTags(tags: []const []const u8, key: []const u8, value: []const u8) bool {
    if (tags.len == 0) return true;
    for (tags) |tag| {
        const separator = std.mem.findScalar(u8, tag, ':') orelse continue;
        if (std.mem.eql(u8, tag[0..separator], key) and std.mem.eql(u8, tag[separator + 1 ..], value)) return true;
    }
    return false;
}

fn rankPlaces(places: []Place, query: ?[]const u8, proximity: ?LatLon) void {
    if (query == null and proximity == null) return;
    const Rank = struct {
        query: ?[]const u8,
        proximity: ?LatLon,

        fn before(ctx: @This(), left: Place, right: Place) bool {
            if (ctx.query) |text| {
                const left_exact = std.ascii.eqlIgnoreCase(text, left.name);
                const right_exact = std.ascii.eqlIgnoreCase(text, right.name);
                if (left_exact != right_exact) return left_exact;
            }
            if (ctx.proximity) |at| return distanceMeters(at, left.position) < distanceMeters(at, right.position);
            // Preserve the provider's ordering for equivalent text matches.
            return false;
        }
    };
    std.mem.sort(Place, places, Rank{ .query = query, .proximity = proximity }, Rank.before);
}

fn osmRef(kind: ?[]const u8, id: ?u64) ?OsmRef {
    const code = kind orelse return null;
    const number = id orelse return null;
    if (number == 0 or code.len != 1) return null;
    return .{
        .id = number,
        .type = switch (code[0]) {
            'N' => .node,
            'W' => .way,
            'R' => .relation,
            else => return null,
        },
    };
}

fn bounds(extent: ?[4]f64) ?Bounds {
    const e = extent orelse return null;
    // Photon sends [west, north, east, south].
    const box: Bounds = .{ .west = e[0], .north = e[1], .east = e[2], .south = e[3] };
    return if (box.valid()) box else null;
}

fn formatAddress(allocator: Allocator, p: Place) Allocator.Error![]const u8 {
    var output: std.Io.Writer.Allocating = .init(allocator);
    errdefer output.deinit();
    if (p.housenumber.len != 0 and p.street.len != 0) {
        output.writer.print("{s} {s}", .{ p.housenumber, p.street }) catch return error.OutOfMemory;
    } else {
        output.writer.writeAll(if (p.street.len != 0) p.street else p.housenumber) catch return error.OutOfMemory;
    }
    const fields = [_][]const u8{ p.district, p.locality, p.city, p.state, p.postcode, p.country };
    for (fields, 0..) |field, index| {
        if (field.len == 0) continue;
        for (fields[0..index]) |prior| {
            if (std.ascii.eqlIgnoreCase(prior, field)) break;
        } else {
            if (output.written().len != 0) output.writer.writeAll(", ") catch return error.OutOfMemory;
            output.writer.writeAll(field) catch return error.OutOfMemory;
        }
    }
    return output.toOwnedSlice();
}

fn transitQuality(p: Place) u8 {
    const key = p.osm_key;
    const value = p.osm_value;
    if (std.mem.eql(u8, key, "railway")) {
        if (std.mem.eql(u8, value, "station") or std.mem.eql(u8, value, "halt")) return 4;
        if (std.mem.eql(u8, value, "subway_entrance")) return 3;
        if (std.mem.eql(u8, value, "stop") or std.mem.eql(u8, value, "tram_stop")) return 2;
    }
    if (std.mem.eql(u8, value, "train_station")) return 4;
    if (std.mem.eql(u8, key, "public_transport")) {
        if (std.mem.eql(u8, value, "station")) return 4;
        if (std.mem.eql(u8, value, "stop_position") or std.mem.eql(u8, value, "platform")) return 2;
    }
    if (std.mem.eql(u8, key, "highway") and
        (std.mem.eql(u8, value, "bus_stop") or std.mem.eql(u8, value, "elevator"))) return 1;
    return 0;
}

fn quality(p: Place) u8 {
    return transitQuality(p) * 8 + @as(u8, if (p.extent != null) 4 else 0) +
        @as(u8, if (p.street.len != 0) 2 else 0) + @as(u8, if (p.osm != null) 1 else 0);
}

fn duplicates(a: Place, b: Place) bool {
    if (a.osm) |ref| if (b.osm) |other| if (ref.eql(other)) return true;
    if (a.name.len == 0 or !std.ascii.eqlIgnoreCase(a.name, b.name)) return false;
    const nearby = distanceMeters(a.position, b.position);
    if (transitQuality(a) != 0 and transitQuality(b) != 0) return nearby <= 700;
    return nearby <= 65 and a.osm_value.len != 0 and std.mem.eql(u8, a.osm_key, b.osm_key) and
        std.mem.eql(u8, a.osm_value, b.osm_value) and std.mem.eql(u8, a.street, b.street) and
        std.mem.eql(u8, a.housenumber, b.housenumber);
}

fn distanceMeters(a: LatLon, b: LatLon) f64 {
    const radians = std.math.pi / 180.0;
    const vertical = @sin((a.lat - b.lat) * radians / 2);
    const horizontal = @sin((a.lon - b.lon) * radians / 2);
    const half_chord = vertical * vertical +
        @cos(a.lat * radians) * @cos(b.lat * radians) * horizontal * horizontal;
    return 12_742_000 * std.math.asin(@sqrt(std.math.clamp(half_chord, 0, 1)));
}

test "Photon sends bounded name searches and category-only filters" {
    const a = std.testing.allocator;
    const endpoint = "http://127.0.0.1:8000";
    const paris: Bounds = .{ .west = 2.29, .south = 48.83, .east = 2.42, .north = 48.9 };
    const bias: LatLon = .{ .lat = 48.8566, .lon = 2.3522 };

    const named = try searchUrl(a, endpoint, .{ .query = "Paris & café" }, bias, paris);
    defer a.free(named);
    try std.testing.expectEqualStrings(endpoint ++ "/api/?limit=12&lang=en&q=Paris%20%26%20caf%C3%A9&lat=48.856600&lon=2.352200&zoom=8&location_bias_scale=0.7&bbox=2.29,48.83,2.42,48.9", named);

    const bakery = try searchUrl(a, endpoint, .{ .osm_tags = categoryTags(" Boulangerie ") }, null, paris);
    defer a.free(bakery);
    try std.testing.expectEqualStrings(endpoint ++ "/api/?limit=12&lang=en&bbox=2.29,48.83,2.42,48.9&include=osm.shop.bakery", bakery);

    const drinks = try searchUrl(a, endpoint, .{ .osm_tags = categoryTags("pub") }, null, paris);
    defer a.free(drinks);
    try std.testing.expect(std.mem.endsWith(u8, drinks, "&include=osm.amenity.bar,osm.amenity.pub"));
    try std.testing.expectEqual(@as(usize, 0), categoryTags("Tokyo Tower").len);
    try std.testing.expectError(error.InvalidInput, searchUrl(a, endpoint, .{ .osm_tags = &.{"amenity:cafe&limit=50"} }, null, paris));
}

test "common multilingual category terms map to their OSM tags" {
    const testing = std.testing;
    const categories = [_]struct { tag: []const u8, terms: []const []const u8 }{
        .{ .tag = "shop:bakery", .terms = &.{ "مخبز", "مخابز", "パン屋", "ベーカリー", "Bäckerei", "panadería", "panificio" } },
        .{ .tag = "amenity:cafe", .terms = &.{ "مقهى", "كافيه", "カフェ", "喫茶店", "Kaffee", "cafetería", "caffè" } },
        .{ .tag = "amenity:pharmacy", .terms = &.{ "صيدلية", "薬局", "Apotheke", "farmacia" } },
        .{ .tag = "amenity:restaurant", .terms = &.{ "مطعم", "レストラン" } },
        .{ .tag = "tourism:hotel", .terms = &.{ "فندق", "ホテル" } },
        .{ .tag = "amenity:hospital", .terms = &.{ "مستشفى", "病院" } },
    };
    for (categories) |category| {
        for (category.terms) |term| {
            const tags = categoryTags(term);
            try testing.expectEqual(@as(usize, 1), tags.len);
            try testing.expectEqualStrings(category.tag, tags[0]);
        }
    }
    try testing.expectEqual(@as(usize, 0), categoryTags("مخبز القاهرة").len);
}

test "bounded Photon replies drop out-of-area hits and wrong categories before deduplication" {
    var arena = Arena.init(std.testing.allocator);
    defer arena.deinit();
    var places: std.ArrayList(Place) = .empty;
    const filter: Filter = .{
        .bbox = .{ .west = 2.29, .south = 48.83, .east = 2.42, .north = 48.9 },
        .osm_tags = categoryTags("boulangerie"),
    };
    try appendResponse(arena.allocator(),
        \\{"features":[
        \\{"geometry":{"type":"Point","coordinates":[10.6,55]},"properties":{"name":"Boulangerie","osm_key":"amenity","osm_value":"cafe"}},
        \\{"geometry":{"type":"Point","coordinates":[2.6,48.85]},"properties":{"name":"Outer Bakery","osm_type":"N","osm_id":7,"osm_key":"shop","osm_value":"bakery","street":"Rue A"}},
        \\{"geometry":{"type":"Point","coordinates":[2.35,48.85]},"properties":{"name":"Corner Café","osm_key":"amenity","osm_value":"cafe"}},
        \\{"geometry":{"type":"Point","coordinates":[2.29,48.9]},"properties":{"name":"Inside Bakery","osm_type":"N","osm_id":7,"osm_key":"shop","osm_value":"bakery"}}
        \\]}
    , filter, &places);
    try std.testing.expectEqual(@as(usize, 1), places.items.len);
    try std.testing.expectEqualStrings("Inside Bakery", places.items[0].name);
}

test "a date-line viewport sends two longitude intervals" {
    const box: Bounds = .{ .west = 175, .south = -20, .east = -175, .north = -10 };
    const boxes = requestBoxes(box);
    try std.testing.expectEqual(@as(usize, 2), boxes.len);
    try std.testing.expectEqual(Bounds{ .west = 175, .south = -20, .east = 180, .north = -10 }, boxes.values[0].?);
    try std.testing.expectEqual(Bounds{ .west = -180, .south = -20, .east = -175, .north = -10 }, boxes.values[1].?);
    try std.testing.expect(box.contains(.{ .lat = -15, .lon = 179 }));
    try std.testing.expect(box.contains(.{ .lat = -15, .lon = -179 }));
    try std.testing.expect(!box.contains(.{ .lat = -15, .lon = 0 }));
}
