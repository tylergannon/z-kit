# World Services

A standalone Zig 0.17.1 package for Photon search and reverse geocoding, OSRM directions, and optional Overpass place details. It depends on the Zig standard library.

Create one `world_services.Client` per app session with a thread-safe allocator and a concurrent `std.Io` implementation such as `std.Io.Threaded`. Keep the client at a stable address. Call `geocode.search`, `geocode.reverse`, `osrm.route`, `overpass.lookup`, and `overpass.nearby` from worker tasks. The place card can render with its current data while the enrichment worker runs. Cancel superseded requests with a fresh `Cancellation` token per request or through the caller's Zig I/O task. When applying results in the UI, also check that the request still belongs to the current query, route, or place. Join workers before calling `Client.deinit()`.

Each successful service call returns an owning `Results` value. Its slices and strings stay valid until `Results.deinit()`. For a local coordinate jump, use `geocode.parseCoordinates` or pass the coordinate string to `geocode.search`, which also works offline. Toggle offline via `Client.setOffline` from the session owner. Turning offline interrupts and joins admitted requests, bypasses cached online results, and prevents new network requests.

| Service | Request rules |
| --- | --- |
| Photon | Global search with a soft viewport bias. Reverse geocoding returns the nearest place. Queries request English names where the service provides them. |
| OSRM | Separate driving, walking, and cycling graphs. Pass ordered `osrm.Stop` values with optional display names. Estimates are without traffic. A stop snapped more than 1 km from the request yields `NoRoute`. The server may return one route even when alternatives were requested. |
| Overpass | Fetch by OSM node, way, or relation ID, or search a named-POI viewport up to 0.15° on each side. Present additional details as optional and handle missing tags as absent. |

Default request deadlines are eight seconds for Photon and OSRM and twelve seconds for Overpass, including admission. The client allows one in-flight request per service and waits at least one second after completion before starting another request to that service, or two seconds for Overpass. All routing modes share the OSRM limit. Requests identify as `ZKitMaps/0.2`. Rate limits initiate a pause of at least 30 seconds and honor longer numeric `Retry-After` values. Transient failures back off without retrying a request automatically. The session cache retains up to 16 validated replies of at most 128 KiB each for two to ten minutes, according to the service. `Client.clearCache()` removes those replies.

## Verification

Run in this directory with Zig 0.17.1.

```sh
zig build test
zig build test -Doptimize=ReleaseSafe
```

The tests use recorded service responses and an injected transport for cancellation, timeouts, rate limits, cache, and offline behavior. They open zero sockets. See [recordings and attribution](testdata/README.md).
