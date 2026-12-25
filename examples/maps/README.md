# Maps

A map of the whole world for GTK 4, written in Zig, with places to browse, save and
plan trips between in downtown Portland, Oregon. It exists to prove the `reactive_graph`
and `reactive_stores` packages with a real desktop app.

The world's ground comes from [OpenFreeMap](https://openfreemap.org) vector tiles,
fetched as you look and kept on disk by [`packages/world_tiles`](../../packages/world_tiles).
Portland's places, streets for directions and a base map ship inside the app, so those
work with no network at all.

```sh
cd examples/maps
zig build run        # opens the window
zig build test       # unit tests, no display needed
```

Needs Zig 0.17.1 and GTK 4 development files (`pkg-config gtk4`).

## Using it

| Do this | To |
| --- | --- |
| Drag the map | Pan, anywhere on the planet and round the date line. A flick keeps coasting. |
| Mouse wheel, double-click, `+` / `−` | Zoom about the pointer, levels 2 to 19 |
| Two fingers on a trackpad; pinch | Move the map; zoom about the fingers |
| Type a city or `48.8566, 2.3522` in the search box, then Enter or click the row | Fly there |
| Arrow keys, `0` | Nudge the map, go back to the start |
| Click a pin or a sidebar row | Open the place's details. A row also brings it into view. |
| Type in the search box (`/` or Ctrl+F) | Filter pins and list by name, street, kind, cuisine or amenity. Matching street names are listed first; clicking one goes to that street and highlights it for a few seconds. |
| **Map Style** | Explore, Muted or Transit colours, and Light, Dark or Match the System. The window's own colours follow. |
| **Directions** | Show or hide the trip panel |
| Share button | Copy a link to this view (it opens in a browser), or its coordinates |
| Menu button (☰) | Show or hide Compare Two Maps, Overview Map, Coordinates Readout and the Offline Regions button; open Preferences |
| Ctrl+, | Preferences: theme, map style, kilometres or miles, what the mouse wheel does, reduce motion, **Offline only**, the map cache's size limit, how full it is and **Clear Cache**, and the list of data services the app can contact |
| **Regions** (after switching it on in the menu) | Make offline packs of four neighbourhoods, several at once, each with its own progress, Cancel and Remove. With the list closed, the button shows a spinner and how many are packing, then names a pack when it is ready. |
| Category chips (Coffee, Food, Bars, …) | Show only those categories. Several chips combine. Typed words search every category, and the chips fade while they do. |
| **Saved** | List every place you saved from a details card. Only the search narrows it. |
| **Copy Address**, **Copy Coordinates** | Put that text on the clipboard |
| **Add to Trip** on a details card | Add a visit to that place at the end of the trip. Adding again makes a second visit. |
| Esc | Close the details card; with none open, clear the search |
| Ctrl+Q | Quit |

With **Offline only** on, nothing is fetched: the map shows what is already on this
computer, and over Portland the bundled base map. The same happens by itself when the
tile server cannot be reached, with a **Try Again** button.

Saved places, the map position, the panel switches and every preference are kept in
`$XDG_STATE_HOME/z-kit-maps/session.ini`. Set `ZKIT_MAPS_STATE=<path>` to move it or
`ZKIT_MAPS_STATE=none` to turn it off. `ZKIT_MAPS_STATS=1` prints the live reactive
node counts at exit; all zero means nothing leaked, and frame timings for each map.
Map tiles are cached in `$XDG_CACHE_HOME/z-kit-maps/tiles`; `ZKIT_MAPS_CACHE=<dir>` moves
that and `ZKIT_MAPS_CACHE=none` runs with no cache and no network. `ZKIT_MAPS_AT="lat,lon,zoom"`
opens the map at a place.

The world is drawn by worker threads into 256-pixel pictures, each handed to GTK once as
a GPU texture and only moved after that, so a pan or zoom draws nothing new on the
window's thread. Ground that has not arrived is shown from a coarser picture, stretched;
four pictures of the whole planet are kept for good so there is always one. Names are a
separate layer of small textures laid over the ground: upright, never overlapping, and
kept in place while the map moves. One view holds at most 64 MiB of ground and 16 MiB of names.

The bundled Portland base map, used offline, is drawn once into 256-pixel tiles per zoom and
reused while you pan, so a drag repaints only names and pins. The tiles are drawn on
background threads. Until one arrives, that ground is shown from the previous zoom's
tiles, stretched, over a small picture of the whole map, so zooming shows a softer map
for a moment instead of stalling. One view holds at most 64 MiB of tiles.
`ZKIT_MAPS_TILES=off` draws the base map afresh on every frame instead, for comparing speed.

Street names, place names and pins are each drawn once into a small picture and stamped
from then on, since outlined text is the costly part of a frame. One view holds at most
32 MiB of them; past that the least recently used are drawn again when needed. `ZKIT_MAPS_SPRITES=off` draws them afresh on every frame.

Searching, region packs, directions and tile drawing all run on background threads; the
window never waits for them. Region packs are a stand-in: they are cut from the map that
ships with the app, nothing is fetched, and each part waits a little so the progress shows.

A details card says "Open · Closes 9 PM" or "Closed · Opens 7 AM" only when the place's
OpenStreetMap `opening_hours` are in a form the app fully understands (weekday and time
ranges, including ones that run past midnight). Anything else is shown as written, and a
place with no hours says "Hours not listed". The time used is Portland's.
`ZKIT_MAPS_NOW="Fri 19:30"` pins it for screenshots and tests.

The list is A to Z. While a place is open it runs nearest first from that place (from the last visit while a trip is being planned), with the
straight-line distance on each row, and rows say "Open" or "Closed" when the hours are
understood. The open place, your saved places and your trip's visits stay on the map
whatever the search and chips say.

Pins are coloured by category and saved places are always magenta with a star. A plain
view shows at most 25 of the best-known places as named badges, and bare dots only from
about zoom level 17; searching or picking a category brings in every match. Where the
pins stand, the app names the streets itself, so pins and street names never overlap.

## Planning a trip

The trip panel lists your visits in order. Each one can be moved up or down or removed,
and clicking one opens it in the inspector at the bottom, where you can write a note and
set a time to arrive by. The inspector stays on that visit while you reorder the trip.

Walk, Cycle and Drive each have one option of their own. Directions between visits follow
real streets and are drawn on the map, dotted when on foot; the panel shows the distance and
time for each leg and for the whole trip. Directions come from
[`packages/maps_routing`](../../packages/maps_routing), whose street data is a separate
OpenStreetMap extract of the same area. Times are estimates from typical speeds, not live traffic.

Directions are worked out in the background. While they are, the map keeps the last route,
washed out, the panel says "Previous route · recalculating" and greys the old turn list in place, and both show a spinner.
Several quick edits are answered once, for the newest trip. When there is a second
way no more than half again as slow, it is drawn dashed: click it, or **Route B**, to take it. Under the visits is
the turn-by-turn list; clicking a step shows that turn on the map. **Show All** fits the whole trip in view.

**Record** walks the route on show at 30 times normal speed and draws where it has been.
It is a simulated GPS trail, not a real position. **Export…** writes it as a GPX file.

| Button | What it does |
| --- | --- |
| **Save** | Writes the trip to `trip.zktrip` beside the session file. It opens again next time. |
| **Reopen** | Drops unsaved changes and loads the saved trip. |
| **Merge…** | Folds another copy of the trip (a `.zktrip` file) into the open one. Visits are matched by their id: the copy's order, notes, times, name and travel mode win, visits missing from the copy are removed, and new ones are added. The panel and an open inspector stay where they are. |
| **New** | Starts an empty trip. A trip with visits in it asks for a second press first. |

`ZKIT_MAPS_TRIP=<path>` moves the trip file and `ZKIT_MAPS_TRIP=none` turns saving off.
A trip holds up to 24 visits. The file is plain text, one `stop=` line per visit.

A known cost of a long-lived trip: every visit ever added keeps about 1.9 kB in the trip's
store after it is removed, roughly 1.9 MB per thousand visits added and removed. This is
how the adopted upstream store design behaves, not something this app added. **New**,
**Reopen** and quitting release all of it.

## Knobs for testing

These make background work slow enough to watch. All are milliseconds.

| Variable | Effect |
| --- | --- |
| `ZKIT_MAPS_SEARCH_DELAY_MS` | Every search waits this long |
| `ZKIT_MAPS_SEARCH_SLOW=<text>` | With the above, only a search for exactly this text waits. Type `po` then `pow` to see an older, slower search finish last and not replace the newer one. |
| `ZKIT_MAPS_REGION_DELAY_MS` | Wait per part of a region pack (350 when unset) |
| `ZKIT_MAPS_ROUTE_DELAY_MS` | Directions wait this long |
| `ZKIT_MAPS_TILE_DELAY_MS` | Each map tile waits this long, which shows the stretched stand-in |

## Map data

The world map is © OpenStreetMap contributors (ODbL), served as tiles by OpenFreeMap in
the OpenMapTiles layout; the credit line is always on the map. The city list for quick
jumps is built into `src/jump.zig`.

`data/portland.zkmap` is a small binary extract of OpenStreetMap, © OpenStreetMap
contributors, ODbL. See [`data/ATTRIBUTION.md`](data/ATTRIBUTION.md) for the source,
the query and what was changed. Place details are copied from OSM tags; nothing is invented.

## How it is put together

| File | Job |
| --- | --- |
| `src/state.zig` | All app state as signals and memos. No GTK. |
| `src/pane.zig` | One map view: pointer and key handlers, animation, its effects |
| `src/shell.zig` | Window, sidebar, details card, overview, comparison pane |
| `src/header.zig`, `src/prefs_dialog.zig` | Header buttons and menus; the Preferences window |
| `src/prefs.zig`, `src/netctl.zig` | Preferences as signals; carrying the offline switch and cache limit to the tile store on a worker |
| `src/geo.zig` | The planet as one Web Mercator square, the camera, and the rise-travel-descend flight path |
| `src/carto.zig` | Draws one vector tile in a map style, and picks out its names |
| `src/worldview.zig`, `src/canvas.zig` | The world under a view: pictures as GPU textures, stand-ins, names; the widget they are drawn in |
| `src/jump.zig` | Cities and typed coordinates for the search box |
| `src/render.zig`, `src/pins.zig` | Cairo and Pango drawing; pin layout and hit-testing |
| `src/tiles.zig` | The bundled Portland base map as image tiles drawn by worker threads |
| `src/sprites.zig` | Ready-drawn pictures of labels and pins, bounded in memory |
| `src/bridge.zig` | Runs the reactive executor and delivers finished background work from a GLib main-loop source |
| `src/search.zig` | Search for places and streets, as background work |
| `src/regions.zig`, `src/regions_panel.zig` | Region packs and their popover |
| `src/route.zig` | Directions for a whole trip, with an alternate and turn list, as background work |
| `src/trail.zig` | The simulated GPS trail and its GPX export |
| `src/trip.zig` | The trip as a `reactive_stores` Store, its directions, the trip file format. No GTK. |
| `src/trip_panel.zig`, `src/trip_file.zig` | Trip panel and inspector; reading and writing the trip file |
| `src/hours.zig`, `src/clock.zig` | Opening hours, and the Portland clock they are checked against |
| `src/persist.zig` | Autosave |
| `src/mapdata.zig`, `tools/` | Fixture reader and the script that builds the fixture |

The rule the code follows: a GTK event handler only writes signals. Each view updates
itself from its own effects, and no view calls into another.

All reactive state comes from [`packages/reactive_graph`](../../packages/reactive_graph).
The trip is one [`packages/reactive_stores`](../../packages/reactive_stores) Store in its own
Owner. **New** and **Reopen** make a fresh Owner and Store and dispose the old ones;
**Merge…** patches the open Store in place. The inspector's note and time fields are bound
to one visit with `attached()` and scoped to the inspector with `erase(owner)`.

Background work uses the package's own pieces, each where upstream Leptos uses its namesake:

| Feature | Primitive | Why that one |
| --- | --- | --- |
| Search | `Action` | Only the newest answer counts; an older one finishing late is ignored |
| Region packs | `MultiAction` | Every download counts and is tracked on its own |
| Directions | `AsyncDerived` + `Suspense` | A value that follows the trip, keeps the old answer while reloading, and tells each view it is waiting |
| GPS trail | `Stream` | Points arrive one by one until the recording closes |
| Map tiles | raw `Worker.submit` | Hundreds of small jobs whose results are pixels, not state |
| World pictures | `Worker.submitScoped` | The same, tied to the view's Owner: closing the view cancels its orders and nothing arrives late |
| Offline switch, cache limit, Clear | `Worker.submitScoped`, one at a time | The store's calls can wait, so they never run on the window's thread |

The tile path is this app's own design, not an upstream one. Finished tiles come back to a
hub in `main` that outlives the worker, and name their view by a seat number and generation,
so a tile for a closed view is dropped. A view learns of new tiles through one signal that
its repaint effect reads.
