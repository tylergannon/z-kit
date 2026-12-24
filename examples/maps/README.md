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
| Click a pin or a sidebar row | Open the café's details. A row also brings it into view. |
| Type in the search box (`/` or Ctrl+F) | Filter pins and list by name, street, cuisine or amenity |
| **Saved** | List the cafés you saved from a details card |
| **Coordinates**, **Overview**, **Compare** | Show or hide the readout, the overview map, a second map |
| Esc | Clear the search box, or close the details card |

Saved cafés, the map position and the panel switches are kept in
`$XDG_STATE_HOME/z-kit-maps/session.ini`. Set `ZKIT_MAPS_STATE=<path>` to move it or
`ZKIT_MAPS_STATE=none` to turn it off. `ZKIT_MAPS_STATS=1` prints the live reactive
node counts at exit; all zero means nothing leaked.

## Map data

`data/portland.zkmap` is a small binary extract of OpenStreetMap, © OpenStreetMap
contributors, ODbL. See [`data/ATTRIBUTION.md`](data/ATTRIBUTION.md) for the source,
the query and what was changed. Café details are copied from OSM tags; nothing is invented.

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

**`src/interim_graph.zig` is temporary.** It stands in for `packages/reactive_graph`
with the same public names until that package merges. Build against the real one with
`zig build -Dgraph=<path to its root source file>`.
