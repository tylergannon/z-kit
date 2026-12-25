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
- Use one Store per cache directory. Use a thread-safe allocator and concurrent
  std.Io. Keep the Store at a stable address after first use. Join workers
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
  The application owns offline region membership and budget. Call
  `removeProtected(coord)` only after the last region releases that tile.
  Temporary cache write failures still allow online drawing.

## Verification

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
