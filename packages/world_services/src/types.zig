const std = @import("std");

pub const LatLon = struct {
    lat: f64,
    lon: f64,

    pub fn valid(self: LatLon) bool {
        return @abs(self.lat) <= 90 and @abs(self.lon) <= 180;
    }

    pub fn fromLonLat(values: []const f64) ?LatLon {
        if (values.len != 2) return null;
        const point: LatLon = .{ .lat = values[1], .lon = values[0] };
        return if (point.valid()) point else null;
    }
};

pub const Bounds = struct {
    south: f64,
    west: f64,
    north: f64,
    east: f64,

    /// East can be less than west for a bounds that crosses the antimeridian.
    pub fn valid(self: Bounds) bool {
        return (LatLon{ .lat = self.south, .lon = self.west }).valid() and
            (LatLon{ .lat = self.north, .lon = self.east }).valid() and self.south <= self.north;
    }

    pub fn contains(self: Bounds, point: LatLon) bool {
        if (!(point.lat >= self.south and point.lat <= self.north)) return false;
        return if (self.west <= self.east)
            point.lon >= self.west and point.lon <= self.east
        else
            point.lon >= self.west or point.lon <= self.east;
    }
};

pub const OsmRef = struct {
    type: Type,
    id: u64,

    pub const Type = enum { node, way, relation };

    pub fn eql(a: OsmRef, b: OsmRef) bool {
        return a.type == b.type and a.id == b.id;
    }
};

/// The service appends its own path or query to this HTTP endpoint.
pub fn validateEndpoint(url: []const u8) error{InvalidInput}!void {
    for (url) |byte| {
        if (std.ascii.isControl(byte) or byte == ' ') return error.InvalidInput;
    }
    const uri = std.Uri.parse(url) catch return error.InvalidInput;
    if (uri.host == null or uri.query != null or uri.fragment != null) return error.InvalidInput;
    if (!std.mem.eql(u8, uri.scheme, "https") and !std.mem.eql(u8, uri.scheme, "http")) return error.InvalidInput;
}

pub fn appendQueryValue(writer: *std.Io.Writer, value: []const u8) std.Io.Writer.Error!void {
    try std.Uri.Component.percentEncode(writer, value, isUnreserved);
}

fn isUnreserved(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or std.mem.findScalar(u8, "-._~", byte) != null;
}
