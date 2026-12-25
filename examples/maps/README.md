# Maps

An offline map of downtown Portland, Oregon for GTK 4, written in Zig. It exists to
prove the `reactive_graph` and `reactive_stores` packages with a real desktop app.

```sh
cd examples/maps
zig build run        # opens the window
zig build test       # unit tests, no display needed
```

Needs Zig 0.17.1 and GTK 4 development files (`pkg-config gtk4`).

## Using it

| Do this | To |
| --- | --- |
| Drag the map | Pan. A flick keeps coasting. |
| Scroll, double-click, `+` / `−` | Zoom about the pointer |
| Arrow keys, `0` | Nudge the map, go back to the start |
| Click a pin or a sidebar row | Open the place's details. A row also brings it into view. |
| Type in the search box (`/` or Ctrl+F) | Filter pins and list by name, street, kind, cuisine or amenity |
| Category chips (Coffee, Food, Bars, …) | Show only those categories. Several chips combine. Typed words search every category, and the chips fade while they do. |
| **Saved** | List every place you saved from a details card. Only the search narrows it. |
| **Copy Address**, **Copy Coordinates** | Put that text on the clipboard |
| **Add to Trip** on a details card | Add a visit to that place at the end of the trip. Adding again makes a second visit. |
| **Trip** | Show or hide the trip panel |
| **Coordinates**, **Overview**, **Compare** | Show or hide the readout, the overview map, a second map |
| Esc | Close the details card; with none open, clear the search |
| Ctrl+Q | Quit |

Saved places, the map position and the panel switches are kept in
`$XDG_STATE_HOME/z-kit-maps/session.ini`. Set `ZKIT_MAPS_STATE=<path>` to move it or
`ZKIT_MAPS_STATE=none` to turn it off. `ZKIT_MAPS_STATS=1` prints the live reactive
node counts at exit; all zero means nothing leaked.

The base map (land, buildings, streets) is drawn once into 256-pixel tiles per zoom and
reused while you pan, so a drag repaints only names and pins. `ZKIT_MAPS_TILES=off`
draws it afresh every frame, for comparing speed.

A details card says "Open · Closes 9 PM" or "Closed · Opens 7 AM" only when the place's
OpenStreetMap `opening_hours` are in a form the app fully understands (weekday and time
ranges, including ones that run past midnight). Anything else is shown as written, and a
place with no hours says "Hours not listed". The time used is Portland's.
`ZKIT_MAPS_NOW="Fri 19:30"` pins it for screenshots and tests.

The list is A to Z. While a place is open it runs nearest first from that place (from the last visit while a trip is being planned), with the
straight-line distance on each row, and rows say "Open" or "Closed" when the hours are
understood. The open place, your saved places and your trip's visits stay on the map
whatever the search and chips say.

Pins are coloured by category and saved places are always magenta with a star. Zoomed
out, only the best-known places are drawn; zooming in, searching or picking a category
brings in the rest.

## Planning a trip

The trip panel lists your visits in order. Each one can be moved up or down or removed,
and clicking one opens it in the inspector at the bottom, where you can write a note and
set a time to arrive by. The inspector stays on that visit while you reorder the trip.

Walk, Cycle and Drive each have one option of their own. Directions between visits follow
real streets and are drawn on the map, dotted when on foot; the panel shows the distance and
time for each leg and for the whole trip. Directions come from
[`packages/maps_routing`](../../packages/maps_routing), whose street data is a separate
OpenStreetMap extract of the same area. Times are estimates from typical speeds, not live traffic.

| Button | What it does |
| --- | --- |
| **Save** | Writes the trip to `trip.zktrip` beside the session file. It opens again next time. |
| **Reopen** | Drops unsaved changes and loads the saved trip. |
| **Merge…** | Folds another copy of the trip (a `.zktrip` file) into the open one. Visits are matched by their id: the copy's order, notes, times, name and travel mode win, visits missing from the copy are removed, and new ones are added. The panel and an open inspector stay where they are. |
| **New** | Starts an empty trip. A trip with visits in it asks for a second press first. |

`ZKIT_MAPS_TRIP=<path>` moves the trip file and `ZKIT_MAPS_TRIP=none` turns saving off.
A trip holds up to 24 visits. The file is plain text, one `stop=` line per visit.

## Map data

`data/portland.zkmap` is a small binary extract of OpenStreetMap, © OpenStreetMap
contributors, ODbL. See [`data/ATTRIBUTION.md`](data/ATTRIBUTION.md) for the source,
the query and what was changed. Place details are copied from OSM tags; nothing is invented.

## How it is put together

| File | Job |
| --- | --- |
| `src/state.zig` | All app state as signals and memos. No GTK. |
| `src/pane.zig` | One map view: pointer and key handlers, animation, its effects |
| `src/shell.zig` | Window, sidebar, details card, overview, comparison pane |
| `src/render.zig`, `src/pins.zig` | Cairo and Pango drawing; pin layout and hit-testing |
| `src/tiles.zig` | The base map kept as image tiles while panning |
| `src/bridge.zig` | Runs the reactive executor from a GLib main-loop source |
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
