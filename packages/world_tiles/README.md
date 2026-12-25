# world_tiles

Standalone Zig 0.17.1 module for OpenFreeMap. No UI or graph dependencies.
Use the exported `world_tiles` module or import `src/root.zig`.

```zig
const dir = try wt.store.defaultCacheDir(init.gpa, init.environ_map);
defer init.gpa.free(dir);
var store = try wt.store.Store.init(init.gpa, init.io, .{ .cache_dir = dir });
defer store.deinit();
const world = wt.mercator.project(.{ .lat = 35.6812, .lon = 139.7671 });
var tile = try store.load(wt.mercator.tileAt(world, 17), null);
defer tile.deinit();
if (tile.layer("poi")) |pois| {
    for (pois.features) |feature| {
        // feature.name() prefers English, then Latin, then the local name.
        // feature.str("name") and feature.number("rank") read specific tags.
        _ = feature;
    }
}
```

- `mercator.visibleTiles` writes one placement per visible source rectangle
  in a caller buffer. Allocate enough for the viewport, including partial
  tiles. Each side is at least 512 logical pixels. Use `p.parent()` for
  progressive drawing. Map local points to `p.x + p.size * point.x / extent`
  and likewise for y. Clip to the tile. Polygon rings are implicitly closed.
- `mvt.decode` takes gzip or uncompressed [MVT](https://github.com/mapbox/vector-tile-spec/tree/master/2.1).
  Both forms are bounded at 8 MiB. All feature data belong to the returned
  tile. Call `deinit()` once per handle. Use `tile.retain()` to share read-only
  data while drawing. `mvt.decode` keeps all translations. Store loads keep
  local, English and Latin names plus `Options.language` (default "en").
  Set it to null to retain every translation. Select a language explicitly
  with `feature.str("name:fr")` before falling back to `feature.name()`.
- Use one Store per cache directory. `Store.init` takes a nonblocking
  exclusive lock before scanning. A second owner receives `error.CacheInUse`
  until the first Store closes. Leave `owner.lock` in place between runs.
  Use a thread-safe allocator and concurrent std.Io. Keep the Store at a
  stable address after first use. Join workers
  before teardown. Initialization scans disk. Run loads and cache management
  off the UI thread, including `cached`. Pass a job's atomic cancellation
  flag to `load`. Concurrent misses for one source tile share the fetch
  and decoded result until all waiters leave. Each caller can cancel
  independently, including when the disk budget is zero. Disk hits decode
  independently. Schedule one load per source tile and retain its handle
  for additional views. Count its `byteSize()` once across those handles.
- At most four distinct source tiles can fetch concurrently. A shared
  cooldown applies to 429 and server errors. Retry later from the scheduler.
  `setOffline(true)` rejects new network work and signals outstanding requests
  to cancel. The wait loop checks flags every 25 ms. `loadCached` always
  avoids the network. Missing offline tiles return `error.Offline`.
- The default temporary budget is 256 MiB and 65,536 PBFs.
  `diskUsageBytes()` counts their payloads. A small TileJSON URL template
  lives alongside the PBFs. `clearTemporaryCache()` clears both.
  `protect(coord)` moves a downloaded tile to the separate protected
  directory. Use `protectedUsageBytes()` for the running total and
  `listProtected(gpa)` for coordinates and payload sizes. Both read the
  in-memory index rebuilt on startup. An online load can repair a damaged
  protected tile after validating the replacement. A late repair is
  discarded if the region was deleted or its tile was replaced.
  `removeProtected(coord)` returns `error.TileInUse` for a region member.
  Temporary cache write failures still allow online drawing.

## Offline regions

Preview a user-framed WGS84 box with no I/O. West greater than east crosses
the date line. Exact tile edges include north and west, exclude south and
east. Latitudes clip to Web Mercator. Zooms 15–19 reuse z14 parents.

```zig
const spec = wt.regions.Spec{
    .bounds = .{ .west = 2.28, .east = 2.32, .south = 48.85, .north = 48.87 },
    .min_zoom = 10, .max_zoom = 19,
};
const preview = try wt.regions.estimate(spec);
if (!preview.allowed) return error.SmallerAreaNeeded;
// After user confirmation, on a worker
const id = try store.saveRegion("Paris", spec);
const progress = try store.downloadRegion(id, .{ .cancel = cancel_flag });
if (progress.complete()) {
    const hits = try store.searchOffline(init.gpa, "Eiffel", .{ .region_id = id });
    defer init.gpa.free(hits);
    for (hits) |*hit| std.debug.print("{s}\n", .{hit.name()});
}
```

- `total_tiles` counts unique source tiles. `estimated_bytes` uses a rough
  per-zoom average for encoded PBF payloads. Density, shared tiles and
  filesystem overhead affect actual storage. `regions.tiles(gpa, spec)`
  returns the ordered coordinates for frames up to 3,000 tiles.
  `saveRegion` rejects more than 3,000 tiles or an estimate over 50,000,000
  bytes. Downloads check actual payload bytes. Refreshes and repairs also
  check the resulting published total for every sharing area. An oversized
  replacement can render online without replacing protected bytes. Ask
  the user to shrink oversized frames. Never split them automatically.
- Keep all Store operations on workers. `saveRegion` persists a paused
  area. `listRegions(gpa)` returns snapshots with stable IDs, UTF-8 names
  (up to 160 bytes), state, progress and last complete Unix timestamp.
  Free each returned slice with its allocator. `name()` borrows from its
  Info or Hit value. `renameRegion(id, name)` preserves the ID.
- `downloadRegion` starts or resumes. One area tile transfers at a time
  across the Store, sharing the four HTTP slots with browsing. Each
  validated tile is committed before synchronous worker notification
  via `progress(context, Progress)` outside locks. Failure stops the batch
  and returns the error. Retry by calling again. For shorter jobs, pass
  `.max_tiles = 1` and `.expected_generation = info.progress.generation`.
  A stale generation returns `error.StaleGeneration`. Only one active
  download per ID is allowed. Gate late UI events on the ID and generation.
- `pauseRegion(id)` or an atomic cancellation flag interrupts active work
  with `error.Canceled`. Progress survives a restart. `updateRegion(id)`
  prepares a refresh of a complete area. Read its new generation and call
  `downloadRegion` again. The original remains readable until all replacements
  validate and the manifest switches atomically. Previous staged files are
  checked against their validated contents before publication. A damaged
  file is fetched again on resume. Shared tiles update together.
  A concurrent refresh may need to refetch a superseded staged tile.
  `cancelRegion(id)` discards a partial initial download or just the pending
  update. `deleteRegion(id)` removes the area and releases unshared tiles.
- `covers(z,x,y)` and `regionCovers(id, coord)` check published tile coverage,
  which may extend past the frame. Clear Cache leaves all protected data
  intact. `protectedUsageBytes()` includes pending updates. `listProtected`
  lists published files. A failed protected decode removes that tile from
  coverage and completed counts in every sharing area until a validated
  repair. The damaged file still occupies disk space. Per-area progress
  counts shared payloads in each area, so summing area sizes can overstate
  physical use. On startup, an unresolved published reference suspends
  orphan removal to preserve potentially recoverable files.
- Debounce `searchOffline` and pass `.cancel` to stop superseded scans.
  Each query scans one published tile at a time for names of places, POIs
  and streets inside saved bounds. Set `.near` to favor nearby matches,
  `.region_id` to select one area and `.limit` for up to 100 hits (default
  20). Matching ignores ASCII case and otherwise compares UTF-8 bytes.
  Street locations are approximate. Coverage depends on available map
  labels and zooms. This local search has no address geocoder or routing.

## Verification

For local integration tests set `store.Options.tilejson_url` to an HTTP
URL such as `http://127.0.0.1:8080/planet`. The only accepted hosts are
`127.0.0.1`, `[::1]` and `localhost`, with an explicit port. Invalid
overrides fail at initialization with `error.InvalidTileJsonUrl`.
Serve an absolute XYZ template such as
`http://127.0.0.1:8080/tiles/{z}/{x}/{y}.pbf` on the exact same origin.
The override uses direct loopback sockets without DNS or redirects.
Use a separate disposable cache directory since payloads are keyed by
coordinate. With the default null option only OpenFreeMap is accepted.

`zig build test` and the same command with `-Doptimize=ReleaseSafe` or
`-Doptimize=ReleaseFast` run entirely offline. An optional live Portland
check can be run with a dedicated disposable XDG cache as follows.

```sh
zig build-exe src/smoke.zig -femit-bin=.zig-cache/check
XDG_CACHE_HOME="$PWD/.zig-cache/smoke" .zig-cache/check
```

Display [OpenFreeMap](https://openfreemap.org/quick_start/) ©
[OpenMapTiles](https://openmaptiles.org/) Data from
[OpenStreetMap contributors](https://www.openstreetmap.org/copyright).
See [testdata](testdata/README.md) for capture provenance.
