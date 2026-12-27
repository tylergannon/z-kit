const std = @import("std");
const types = @import("types.zig");
const net = @import("client.zig");
const Allocator = std.mem.Allocator;
const Arena = std.heap.ArenaAllocator;
const LatLon = types.LatLon;
const OsmRef = types.OsmRef;
const Bounds = types.Bounds;

pub const Address = struct {
    street: []const u8 = "",
    housenumber: []const u8 = "",
    city: []const u8 = "",
    postcode: []const u8 = "",
    state: []const u8 = "",
    country: []const u8 = "",
    tags: []const Tag = &.{},
};

pub const Tag = struct { key: []const u8, value: []const u8 };

pub const Place = struct {
    osm: OsmRef,
    position: ?LatLon = null,
    name: []const u8 = "",
    category: []const u8 = "",
    opening_hours: []const u8 = "",
    phone: []const u8 = "",
    website: []const u8 = "",
    cuisine: []const u8 = "",
    wheelchair: []const u8 = "",
    outdoor_seating: []const u8 = "",
    internet_access: []const u8 = "",
    address: Address = .{},
    wikipedia: []const u8 = "",
};

pub const Results = struct {
    arena: Arena,
    places: []const Place,

    pub fn deinit(self: *Results) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

/// Run in a worker task. The request is cancellable and uses the session's
/// bounded Overpass cache. An absent OSM object yields an empty list.
pub fn lookup(client: *net.Client, osm: OsmRef, cancel: ?*const net.CancelFlag) net.Error!Results {
    try client.checkCancellation(cancel);
    if (osm.id == 0) return error.InvalidInput;
    var query: [128]u8 = undefined;
    const text = std.fmt.bufPrint(&query, "[out:json][timeout:10];{s}({d});out tags center;", .{
        @tagName(osm.type), osm.id,
    }) catch unreachable;
    return run(client, text, cancel);
}

/// Search a small viewport for named amenities, shops, tourism and leisure.
/// The endpoint returns at most 64 elements. The bounds can cross the date line.
pub fn nearby(client: *net.Client, area: Bounds, cancel: ?*const net.CancelFlag) net.Error!Results {
    try client.checkCancellation(cancel);
    if (!area.valid() or area.south == area.north or area.west == area.east) return error.InvalidInput;
    const width = if (area.east >= area.west) area.east - area.west else 360 + area.east - area.west;
    if (width <= 0 or width > 0.15 or area.north - area.south > 0.15) return error.InvalidInput;
    var query: [384]u8 = undefined;
    const text = std.fmt.bufPrint(&query, "[out:json][timeout:10];nwr[~\"^(amenity|shop|tourism|leisure)$\"~\".\"][name]({d:.6},{d:.6},{d:.6},{d:.6});out tags center qt 64;", .{
        area.south, area.west, area.north, area.east,
    }) catch unreachable;
    return run(client, text, cancel);
}

fn run(client: *net.Client, query: []const u8, cancel: ?*const net.CancelFlag) net.Error!Results {
    const endpoint = client.options.overpass_url;
    try types.validateEndpoint(endpoint);
    var url: std.Io.Writer.Allocating = .init(client.allocator);
    defer url.deinit();
    url.writer.print("{s}?data=", .{endpoint}) catch return error.OutOfMemory;
    types.appendQueryValue(&url.writer, query) catch return error.OutOfMemory;
    const reply = try client.get(client.allocator, .overpass, url.written(), cancel);
    defer client.allocator.free(reply.body);
    var result = parseResponse(client.allocator, reply.body) catch |err| {
        client.reportParseFailure(.overpass, err);
        return err;
    };
    errdefer result.deinit();
    try client.checkCancellation(cancel);
    client.cacheSuccess(.overpass, url.written(), reply);
    return result;
}

const Tags = std.json.ArrayHashMap([]const u8);
const Coordinate = struct { lat: f64, lon: f64 };
const Element = struct {
    type: []const u8,
    id: u64,
    lat: ?f64 = null,
    lon: ?f64 = null,
    center: ?Coordinate = null,
    tags: ?Tags = null,
};
const Wire = struct { elements: []const Element, remark: ?[]const u8 = null };

/// Parse the subset of Overpass JSON used by the place card and nearby search.
pub fn parseResponse(allocator: Allocator, json: []const u8) net.Error!Results {
    var arena = Arena.init(allocator);
    errdefer arena.deinit();
    const a = arena.allocator();
    const wire = std.json.parseFromSliceLeaky(Wire, a, json, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidResponse;

    if (wire.remark) |remark| {
        if (std.ascii.findIgnoreCase(remark, "timed out") != null or
            std.ascii.findIgnoreCase(remark, "timeout") != null) return error.Timeout;
        return error.Unavailable;
    }
    const places = try a.alloc(Place, wire.elements.len);
    var count: usize = 0;
    for (wire.elements) |element| {
        const kind = std.meta.stringToEnum(OsmRef.Type, element.type) orelse continue;
        if (element.id == 0) continue;
        var place: Place = .{
            .osm = .{ .type = kind, .id = element.id },
            .position = position(element),
        };
        if (element.tags) |tags| {
            const map = tags.map;
            place.name = map.get("name") orelse "";
            place.category = map.get("amenity") orelse map.get("shop") orelse map.get("tourism") orelse map.get("leisure") orelse "";
            place.opening_hours = map.get("opening_hours") orelse "";
            place.phone = map.get("phone") orelse map.get("contact:phone") orelse "";
            place.website = map.get("website") orelse map.get("contact:website") orelse "";
            place.cuisine = map.get("cuisine") orelse "";
            place.wheelchair = map.get("wheelchair") orelse "";
            place.outdoor_seating = map.get("outdoor_seating") orelse "";
            place.internet_access = map.get("internet_access") orelse "";
            place.wikipedia = map.get("wikipedia") orelse "";
            place.address = .{
                .street = map.get("addr:street") orelse "",
                .housenumber = map.get("addr:housenumber") orelse "",
                .city = map.get("addr:city") orelse "",
                .postcode = map.get("addr:postcode") orelse "",
                .state = map.get("addr:state") orelse "",
                .country = map.get("addr:country") orelse "",
                .tags = try addressTags(a, tags),
            };
        }
        places[count] = place;
        count += 1;
    }
    return .{ .arena = arena, .places = places[0..count] };
}

fn position(element: Element) ?LatLon {
    const point: LatLon = if (element.center) |center|
        .{ .lat = center.lat, .lon = center.lon }
    else
        .{ .lat = element.lat orelse return null, .lon = element.lon orelse return null };
    return if (point.valid()) point else null;
}

fn addressTags(a: Allocator, tags: Tags) Allocator.Error![]const Tag {
    var fields: std.ArrayList(Tag) = .empty;
    for (tags.map.keys(), tags.map.values()) |key, value| {
        if (std.mem.startsWith(u8, key, "addr:")) try fields.append(a, .{ .key = key, .value = value });
    }
    return fields.items;
}
