# World Services

A standalone Zig 0.17.1 package for Photon search and reverse geocoding, OSRM directions, and optional Overpass place details. It depends on the Zig standard library.

Create one `world_services.Client` per app session with a thread-safe allocator and a concurrent `std.Io` implementation such as `std.Io.Threaded`. Keep the client at a stable address. Call `geocode.search`, `geocode.reverse`, `osrm.route`, `overpass.lookup`, and `overpass.nearby` from worker tasks. The place card can render with its current data while the enrichment worker runs. When applying results in the UI, check that the request still belongs to the current query, route, or place. Join workers before calling `Client.deinit()`.

Pass the reactive worker's `control.flag` directly as the final argument to any service call. It borrows a `*const std.atomic.Value(bool)` until the call returns. Cancel superseded search, route, and place requests as soon as their inputs change so they release their worker and service slot promptly. Standalone callers can pass `&token.flag` from a fresh `Cancellation` and call `token.cancel()`, or pass `null` and cancel the caller's Zig I/O task. Both methods return `error.Canceled`. A worker flag is checked while waiting for admission and during transport.

Each successful service call returns an owning `Results` value. Its slices and strings stay valid until `Results.deinit()`. For a local coordinate jump, use `geocode.parseCoordinates` or pass the coordinate string to `geocode.search`, which also works offline. Have the session owner serialize `Client.setOffline` calls on a worker. Turning offline bypasses cached online results and blocks new network requests. Its return confirms admitted transport has stopped, so the UI can acknowledge the transition when the worker finishes.

Coordinates are latitude first. Both decimal degrees such as `48.8566, 2.3522` and degrees and minutes such as `48°51'N 2°21'E` or `48°51′N 2°21′E` are parsed locally.

| Service | Request rules |
| --- | --- |
| Photon | Global search with a soft viewport bias. Reverse geocoding returns the nearest place. Queries request English names where the service provides them. |
| OSRM | Separate driving, walking, and cycling graphs. Pass ordered `osrm.Stop` values with optional display names. Estimates are without traffic. A stop snapped more than 1 km from the request yields `NoRoute`. The server may return one route even when alternatives were requested. |
| Overpass | Fetch by OSM node, way, or relation ID, or search a named-POI viewport up to 0.15° on each side. Present additional details as optional and handle missing tags as absent. |

OSRM steps expose the maneuver kind, direction modifier, roundabout exit, and outgoing bearing alongside the human-readable instruction. Ferry travel and reported tolls appear in the instruction. `Step.toll == .unknown` means the service supplied no toll evidence. `Results.waypoints` preserves the reported road positions and gap distances in stop order, including repeat stops. Present a gap separately from the road route and its distance. [OSRM API objects](https://project-osrm.org/docs/v5.24.0/api/#result-objects)

Use `geocode.searchWithOptions` with `.bbox` for **Search This Area**. The client sends the bounds to Photon and checks every returned position against the original bounds. A bounding box that crosses the date line uses two requests under the same throttle. Leave `.bbox` unset for a global name search with viewport bias.

Use `geocode.categoryTags(query)` to decide whether a category term should search the visible area. For a bounded search, words such as `boulangerie` and `coffee` select their OSM categories and find local places regardless of their names. Callers can supply explicit `.osm_tags` filters such as `&.{"shop:bakery"}`. An empty query with explicit tags searches by category alone. [Photon category filters](https://github.com/komoot/photon/blob/master/docs/categories.md)

Default request deadlines are eight seconds for Photon and OSRM and twelve seconds for Overpass, including admission. The client allows one in-flight request per service and waits at least one second after each request before admitting another to that service, or two seconds for Overpass. All routing modes share the OSRM limit. Requests identify as `ZKitMaps/0.2`. Rate limits initiate a pause of at least 30 seconds and honor longer numeric `Retry-After` values.

An Overpass HTTP 502 or 504 can trigger one retry after a cancellable 1.5-second pause. A longer numeric `Retry-After` extends the pause. The pause and retry share the original request deadline. Failures that end the request use the service backoff. The session cache retains up to 16 validated replies of at most 128 KiB each for two to ten minutes, according to the service. `Client.clearCache()` removes those replies.

## Service endpoints

`Client.Options` defaults to the public HTTPS services and also accepts plain HTTP URLs for local fixtures. Keep the option strings alive for the lifetime of the client. Supply URLs without a query or fragment so the client can add the request parameters.

| Option | URL form |
| --- | --- |
| `photon_url` | Base URL such as `http://127.0.0.1:8000/photon`. The client appends `/api/` or `/reverse`. |
| `overpass_url` | Interpreter URL such as `http://127.0.0.1:8000/api/interpreter`. The client adds `?data=`. |
| `osrm_driving_url`, `osrm_walking_url`, `osrm_cycling_url` | Route prefix through the profile segment, such as `http://127.0.0.1:8000/route/v1/foot`. The client appends the coordinates and query. Each mode still requires its corresponding routing graph. |

## Verification

Run in this directory with Zig 0.17.1.

```sh
zig build test
zig build test -Doptimize=ReleaseSafe
```

The tests use recorded service responses and an injected transport for cancellation, timeouts, rate limits, cache, and offline behavior. They open zero sockets. See [recordings and attribution](testdata/README.md).
