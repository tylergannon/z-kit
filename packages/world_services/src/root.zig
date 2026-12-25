const types = @import("types.zig");
const net = @import("client.zig");

pub const LatLon = types.LatLon;
pub const Bounds = types.Bounds;
pub const OsmRef = types.OsmRef;
pub const Client = net.Client;
pub const CancelFlag = net.CancelFlag;
pub const Cancellation = net.Cancellation;
pub const Error = net.Error;

pub const geocode = @import("geocode.zig");
pub const osrm = @import("osrm.zig");
pub const overpass = @import("overpass.zig");

test {
    _ = net;
    _ = geocode;
    _ = osrm;
    _ = overpass;
}
