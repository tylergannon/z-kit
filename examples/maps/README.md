# Maps

An offline map of downtown Portland, Oregon for GTK 4, written in Zig. It exists to
prove the `reactive_graph` package with a real desktop app.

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
| Category chips (Coffee, Food, Bars, …) | Show only those categories. Several chips combine, and combine with the search. |
| **Saved** | List the places you saved from a details card |
| **Copy Address**, **Copy Coordinates** | Put that text on the clipboard |
| **Coordinates**, **Overview**, **Compare** | Show or hide the readout, the overview map, a second map |
| Esc | Close the details card; with none open, clear the search |
| Ctrl+Q | Quit |

Saved places, the map position and the panel switches are kept in
`$XDG_STATE_HOME/z-kit-maps/session.ini`. Set `ZKIT_MAPS_STATE=<path>` to move it or
`ZKIT_MAPS_STATE=none` to turn it off. `ZKIT_MAPS_STATS=1` prints the live reactive
node counts at exit; all zero means nothing leaked.

A details card says "Open · Closes 9 PM" or "Closed · Opens 7 AM" only when the place's
OpenStreetMap `opening_hours` are in a form the app fully understands (weekday and time
ranges, including ones that run past midnight). Anything else is shown as written, and a
place with no hours says "Hours not listed". The time used is Portland's.
`ZKIT_MAPS_NOW="Fri 19:30"` pins it for screenshots and tests.

Pins are coloured by category and saved places are always magenta with a star. Zoomed
out, only the best-known places are drawn; zooming in, searching or picking a category
brings in the rest.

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
| `src/bridge.zig` | Runs the reactive executor from a GLib main-loop source |
| `src/persist.zig` | Autosave |
| `src/mapdata.zig`, `tools/` | Fixture reader and the script that builds the fixture |

The rule the code follows: a GTK event handler only writes signals. Each view updates
itself from its own effects, and no view calls into another.

All reactive state comes from [`packages/reactive_graph`](../../packages/reactive_graph).
