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
    try client.checkCancellation(cancel);
    if (coordinateComponents(query)) |point| {
        if (!point.valid()) return error.InvalidInput;
        return coordinateResult(client.allocator, point);
    }

    const text = std.mem.trim(u8, query, trim);
    if (text.len == 0 or text.len > 512 or !std.unicode.utf8ValidateSlice(text)) return error.InvalidInput;
    if (viewport_bias) |bias| if (!bias.valid()) return error.InvalidInput;

    const endpoint = client.options.photon_url;
    try types.validateEndpoint(endpoint);
    var url: std.Io.Writer.Allocating = .init(client.allocator);
    defer url.deinit();
    url.writer.print("{s}/api/?limit=12&lang=en&q=", .{std.mem.trimEnd(u8, endpoint, "/")}) catch
        return error.OutOfMemory;
    types.appendQueryValue(&url.writer, text) catch return error.OutOfMemory;
    if (viewport_bias) |bias| {
        // A soft preference for the viewport. Photon can still rank a prominent
        // exact match anywhere in the world ahead of a local partial match.
        url.writer.print("&lat={d:.6}&lon={d:.6}&zoom=8&location_bias_scale=0.7", .{ bias.lat, bias.lon }) catch
            return error.OutOfMemory;
    }
    return fetch(client, url.written(), text, cancel);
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
    return fetch(client, url, null, cancel);
}

fn fetch(client: *net.Client, url: []const u8, query: ?[]const u8, cancel: ?*const net.CancelFlag) net.Error!Results {
    const reply = try client.get(client.allocator, .photon, url, cancel);
    defer client.allocator.free(reply.body);
    var result = parseResponse(client.allocator, reply.body, query) catch |err| {
        client.reportParseFailure(.photon, err);
        return err;
    };
    errdefer result.deinit();
    try client.checkCancellation(cancel);
    client.cacheSuccess(.photon, url, reply);
    return result;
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
    const a = arena.allocator();
    const wire = std.json.parseFromSliceLeaky(struct { features: []const Feature }, a, json, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidResponse;

    const places = try a.alloc(Place, wire.features.len);
    var count: usize = 0;
    for (wire.features) |feature| {
        const geometry = feature.geometry orelse continue;
        if (!std.mem.eql(u8, geometry.type, "Point")) continue;
        const position = LatLon.fromLonLat(geometry.coordinates) orelse continue;
        const p = feature.properties;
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
        for (places[0..count]) |*existing| {
            if (duplicates(existing.*, place)) {
                if (quality(place) > quality(existing.*)) existing.* = place;
                break;
            }
        } else {
            places[count] = place;
            count += 1;
        }
    }
    if (query) |q| {
        // Keep the provider's soft-biased order within each group of equally
        // exact matches. Moving exact names first also surfaces a station above
        // a nearby amenity whose longer name happens to include the query.
        std.mem.sort(Place, places[0..count], q, struct {
            fn before(text: []const u8, a_place: Place, b_place: Place) bool {
                return std.ascii.eqlIgnoreCase(text, a_place.name) and
                    !std.ascii.eqlIgnoreCase(text, b_place.name);
            }
        }.before);
    }
    return .{ .arena = arena, .places = places[0..count] };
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
