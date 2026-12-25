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
| Menu button (☰) | Show or hide Compare Two Maps, Overview Map, Coordinates Readout and the Offline Areas button; open Preferences |
| Overview Map | The whole world, with a box where each map is looking. Click or drag in it to move the active map there; a flight in progress stops. |
| Ctrl+, | Preferences: theme, map style, kilometres or miles, what the mouse wheel does, reduce motion, **Offline only**, the map cache's size limit, how full it is and **Clear Cache** (which asks first, and says that offline areas are not touched), your offline areas, and the list of data services the app can contact |
| **Offline Areas** (in the header once you have an area or switch it on in the menu; also **Manage…** in Preferences) | Keep parts of the world map on this computer. See *Offline areas* below. |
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
`ZKIT_MAPS_STATE=none` to turn it off. Each pin and each saved place of the world is
written with its own number (`id=`), given once and never again, so it is the same
one after a restart whatever else was removed. A session file from before those
numbers opens as it is; before it is first written over it is copied, byte for byte,
to `session.ini.pre-w4.bak`, and the copy is read back. A copy already there is never
replaced: one that differs is passed by and the new copy is named `.pre-w4.bak.1`.

The file is only ever written when all of it was read and understood. If it is there
but cannot be opened, is cut short or damaged (a pin without half its coordinates, a
gap in the list, a setting that says nothing known), was written by a newer version,
cannot be copied aside first, or was changed by another window of the app since this
one read it, then this window writes nothing to that file for as long as it is open (trips have their own files and are still saved), the file stays
exactly as it was, and a band across the top of the window says so and where the file
is. What could be read is still shown, and Offline Only is on if the file could not
say. A change made just before the window closes is written. `ZKIT_MAPS_STATS=1` prints the live reactive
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

New ground asks first for one or two pictures of all of it three steps coarser, so a
window fills with a soft real map after one fetch and then sharpens. A change of map
style or of light and dark is shown all at once. The look chosen and the look on show
are two values (`src/ground/lookgate.zig`): the choice is saved and sets the workers going at
once, and the window, the Overview, every map and the names change together in one
frame, once each map on screen has the new look whole, or one of its pictures turns out
not to be had (at most three seconds). Every change of look asks first for a cover of the window two steps coarser in the new
look (a sixteenth of the pictures). A window that can hold both looks within its 64 MiB
then waits for its own pictures and changes from sharp to sharp; one that cannot changes
to the cover, whole but soft, and sharpens. If the wait runs out, the cover is what
fills any square still missing, so the ground stays continuous. A
frame never borrows a picture from another look, and nothing in the window fades
between the two. Offline, the new look of the map that ships with the app is drawn at
once from the app itself; the wait before the network is asked again is untouched by it.

Two things ship inside the app so there is ground with no network at all. The whole
planet as one vector tile (`data/planet.pbf`, 49 KB) draws the coarsest picture of the
world, and pictures up to continent scale when nothing better can be had. The Portland
map (`data/portland.zkmap`) stands in for the world's pictures of downtown Portland when
those cannot be fetched: workers draw it into the same pictures, in the light or dark
look, see-through past the edge of what it covers. The notice on the map says which of
the two cases you are looking at, and over ground that was never saved it offers the way
back to Portland. A picture that could not be fetched is asked for again when its wait
is over (2, 5, 15, then 45 seconds), by one timer, with no hand on the map.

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

## Places around the world

Type in the search box and, after a pause of about a third of a second, the
text is looked up in [Photon](https://photon.komoot.io), with the middle of the
map sent along so nearby places come first. Results are listed under the box
with what each one is, where it is and how far away, and stand on the map as
red dots. Up, Down and Enter work from the box without leaving it; Esc closes
the open card first and clears the box second. The list always belongs to the
text in the box: a question that has been overtaken is called back at once, and
an answer is shown only for the question now standing. Moving the map leaves
the list alone and offers **Search This Area**; **Show All on Map** fits every
result into the part of the map no panel covers.

Coordinates (`48.8566, 2.3522`, `48°51'N 2°21'E`) are read on this computer and
never sent anywhere. With an empty box in focus the recent searches are listed;
each can be removed, or all at once. Nothing found, too slow, asked to pause and
out of reach each say so in a line under the box, with **Retry** where that helps.

Choosing a result opens its card in the same frame from what the result
already said: name, kind, where, address, coordinates. The six buttons (Save,
Directions To, Directions From, Copy Coordinates, Copy Address, Website) are
always in the same place. Hours, phone, cuisine, wheelchair access and the
website are then asked of [Overpass](https://overpass-api.de) and arrive below
the buttons, so nothing under the pointer moves; facts the place does not state
are left out, and if they cannot be fetched the card says "More details
unavailable" with Retry. Opening another card, or closing this one, calls the
request back. Hours are shown as recorded; the card does not claim a place is
open or closed now, because it does not know the place's time zone. Directions
To and Directions From make the place the end or the start of the trip (see
"Directions anywhere" below).

Saved world places are kept in the session file with everything
that was known about them, are listed on the Saved tab, stand on the map as gold
stars, and open with no network. With **Offline only** on, nothing here opens a
connection: Portland search and coordinates go on working. Where you have
downloaded an offline area, the names on that map are searched instead, in the
background (a newer search puts an older one away): places, places of interest and
streets, the best match first and the nearer of equals before the farther. A name that
stands on the map several times close together (each entrance of a station) is one row.
When an area is deleted, an answer read from it goes too. The rows stand under **From downloaded maps** with the notice
"Search names on the downloaded map. Street locations are approximate. House numbers
and some businesses won't appear." The same happens with a connection when the search
service fails or is slow. With no area downloaded the list says that searching the
world needs a connection.

A word for a kind of place (bakery, cafe, pharmacy, fuel) is looked for around
the view, nearest first; **Search This Area** keeps to the part of the map on
show, and Retry asks for the same area again. A name printed on the map can be
clicked: its card opens at once with the name, what kind of place it is and its
coordinates, and its details follow if the services know a place of that name
at that spot.

Deleting a guide never removes anything you starred, saved by hand, or use as
Home, Work or in another guide. What leaves with it is what is here only for
it: a place with no star, and a pin that came in with an imported guide and
has not been saved, renamed, noted or moved since (its card says "Came with a
guide · leaves with it unless saved"). The second press of Delete says both
numbers first ("1 place goes with it. 2 stay because you saved or use them."),
and Undo brings all of it back.

## Offline areas

**Offline Areas → New Area…** puts a frame on the main map. Move and zoom the map
until the frame holds what you want; it may cross the date line. Before anything is
downloaded the card says what the frame would take: the number of tiles (exact), the
size (a guess, said as one: "Roughly ~16 MB"), the free room on the disk, and the limit
for one area, 3,000 tiles and 50 MB, which is what the free map service allows a guest.
A frame over the limit turns red and cannot be downloaded; zoom in and save a second
area for the rest. Nothing is split for you. The card also says what will work there
without a connection: the map and your saved places and guides, yes; search by the
names on the downloaded map, roughly (a street is found at about the right spot, house
numbers and some businesses are not); directions outside Portland, no.

An area holds zoom levels 0 to 14; closer views are drawn sharp from level 14. Each
area downloads by itself, one tile at a time, beside any others. Its row shows its
name, its size on disk, the day it was last whole, how many tiles of how many are in,
and why it stopped if it did. **Pause** keeps everything so far and **Resume** or
**Retry** carries on from there, also after the app was closed. **Cancel** throws away
a first download that never finished; on an area being updated it throws away only the
unfinished update. **Update** downloads the area afresh while the copy you have stays
in use until the new one is whole. **Delete** asks first and says what goes; tiles
another area also covers stay with that area. **Go To** shows the whole area.

The list also gives the total for all offline areas and, apart from it, the size of
the map you have only looked at, which is what **Clear Cache** in Preferences removes.

While the list is open, while a new area is framed, and whenever **Offline only** is
on, each area is outlined on the map with its name ("not whole yet" until it is).
Offline, the map inside an outline is whole down to street level; outside it the map
shows what little it has, coarser, with a notice that says the map is only saved
inside the outlined areas. It is never left blank with a spinner.

Only one Maps at a time can use the map folder. A second one says so in this list and
in Preferences, and shows and changes no areas.

Areas are recorded in the tile store's own folder, not in the session file.

## The Transit style

**Map Style ▸ Transit** brings forward the lines people ride and hushes the
streets. Each kind of line has its own weight and pattern as well as its own
colour, so they are told apart in grey too:

| Kind | Drawn as |
| --- | --- |
| Rail | a dark line with ties across it, the heaviest |
| Metro | a broad plain blue line, fainter where it is underground |
| Light rail | two teal lines side by side |
| Tram | a thin purple line |
| Ferry | dashes and dots over the water, so it is not taken for a gap in a line |

A small key at the bottom left of the map shows the five and says what the map
does not know: the colours are of the kind of line, never of a service, because
the map's data carries no line colours or line numbers. Nothing is joined up
that the data does not join. Yard, siding and spur tracks are thin and faint
under the lines people ride. No line is drawn as wide as the line of the trip
being planned, which stays on top.

Mainline stations are named from the city view. A metro, light-rail or tram
stop is named a step sooner than in the other styles only where its own kind
of line is in the data beside it; where the tracks are missing (the map's data
leaves metro lines out when zoomed far out) the stop waits, so none seems to
stand on a line that is not drawn. Bus stops are named only close in, one step
sooner in this style, and always give way to a station's name. Clicking a
station's name opens its card, as for any named place.

## Guides, Home and Work

**Guides** is the third tab beside *On the map* and *Saved*. A guide is a list of
places you choose, each with a note that belongs to that guide: the same place in
two guides has two notes, and one name everywhere. A guide's row shows its symbol,
its name (cut short, never pushing the count away) and how many places it holds;
one click opens it. Every place card and every dropped pin has **Add to Guide,
Home or Work**: it ticks the guides the place is in, adds it to one or takes it
out, and makes a new guide with it. Under the button one line says where the
place is kept already. Up to 12 guides of 32 places each.

**Home** and **Work** sit in one row at the top of the sidebar. Not set, they read
*Set Home* and *Set Work* and one click offers what to set them to; set, one click
shows the place on the map and the button beside it changes or clears it. They
can also be set from any card, any pin, and the menu at any point of the map. In
Directions, *From* and *To* beside Home or Work make it the start or the end in
one click; the other end is asked for and never guessed.

A place put in a guide, or made Home or Work, is kept without becoming one of the
Saved: it has no star until you give it one, and it is let go when nothing points
at it any more. A dropped pin that is Home, Work or in a guide is removed only at
a second press, which says what goes with it; Undo puts all of it back. On the
map a kept place wears one mark: Home or Work before the star, the star before a
guide's diamond. Guides, their notes, Home and Work are kept in the session file
(`[guides]`, `[guide.N]`) and open with no network; with **Offline only** on, a
guide says that the map behind a place may be blank while its places and notes
are all there. Session files of every earlier version open as they are.

A note is read whole in its guide, on as many lines as it takes; press it to
change it. Names and notes are kept up to a fixed size counted in bytes (a guide
note 200, so about 66 Japanese characters or 200 Latin letters). Typing or pasting
that would not fit whole is turned away, with the box outlined in red; nothing
already there is ever cut to make room. A dropped pin that is Home or Work wears
the house or the case on the map and is named Home or Work there. A place or a pin
in a guide wears that guide's symbol on its colour, in Portland as anywhere. A
trip's numbers are drawn over every other mark, so a visit that is also Home, a
star or a pin still shows its number.

**Organizing a guide.** The symbol beside a guide's name is a button: it offers
six symbols and six colours that read in light and in dark, and the map draws a
guide's places as that symbol on that colour. A place moves up or down with the
arrows on its row, with Alt+Up and Alt+Down while the keyboard is on it, or by
dragging it by its name onto another place (a line shows where it will land;
below the last place it stands last). Taking a place out, or deleting a guide,
can be taken back with **Undo** at the foot of the list or Ctrl+Z: it returns to
where it stood with its notes, once, and Home and Work are left as they are now.
The next change to any guide, or closing the app, forgets it.

**Show All** brings every place of a guide into view, the short way round the
planet. **Start Trip** makes a trip of the guide's places in the guide's order,
copied once: the guide is not changed, the trip does not follow it afterwards,
and trips made before are untouched. If the open trip has visits, or the guide
has more places than a trip holds (24), nothing happens until you answer: the
question says what would be put away and how many places would be left out, and
Cancel leaves everything as it was. A note longer than a visit's note holds is
cut to fit in the trip; the guide keeps the whole.

**Export…** writes one guide, and only that guide, to a `.zkguide` file: its
name, symbol, colour, and each place in order with what was known of it and the
guide's note on it; a pin's own note is not written, since the guide shows it nowhere. **Import…** reads one back. Both work with no connection. A
file is taken whole or not at all: one that is cut short, damaged, from a newer
version, not a guide, or too big for the room there is says which and changes
nothing. When the file shares a name or places with what you already keep, it
asks first: the new guide is added beside the old one, points at the places you
have and makes no copies; Cancel changes nothing.

While the session file is not being written, something saved before is still
*Saved*; something saved since reads *Not on disk* and *Kept in this window
only*, or *Not saved yet* after a write that did not arrive.

## The menu at a point, pins and measuring

Right-click the map, or press the Menu key or Shift+F10, for a menu at that
point. It is whole the moment it opens: coordinates in the heading, the address
filled in below them when it arrives without the menu changing size, and a mark
on the map showing the point. Every item acts on that point: **Directions From
Here**, **Directions To Here**, **Drop Pin**, **What's Here?**, **Search
Nearby**, **Measure Distance**, **Copy Coordinates** (`lat, lon`, which the
search box reads back) and **Center Map Here**. On a pin, a place or a measured
point the menu adds what suits it. With **Offline only** on, the items that need
the services are greyed with the reason written on them; dropping, measuring,
copying and centring work.

A dropped pin stands with the foot of its stem on the exact point. Its card
shows the coordinates at once and the address when known, and lets you name it,
add a note, move it (drag the pin, or **Move** and click), save it and remove
it; **Undo** puts a removed pin back. A pin not saved is hollow and lasts until
the app closes; a saved one is filled, is listed on the Saved tab and is kept in
the session file. An address that arrives late is kept only if the pin is still
where it was when asked; it never replaces a name you typed.

**Measure Distance** draws a line through the points you click, each leg the
shortest way over the globe (so Portland to Tokyo bends north, and a line across
the date line goes the short way). Each leg's length is at its middle, the total
at the last point and in the bar at the top, in the units chosen in Preferences.
Points can be dragged; **Undo** takes the last one back, **Clear** all of them,
and **Done** or Esc ends it. While measuring, clicks add points and open no
cards. It needs no connection.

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

**Record** walks the route on show and draws where it has been, for a Portland trip
or a route anywhere in the world, through every visit and along the way you chose
(Route A or B). It plays at 30 times normal speed, or faster for a long route so that
none takes more than a minute and a half; the strip says the speed. It is a simulated
GPS trail, not a real position. Changing the route in any way (a visit, the way of
travel, the other route) puts the trail away: two routes are never joined into one
trail. **Export…** writes the recorded trail as a GPX 1.1 file: the trail as it stood
when Export was pressed, and never an empty one over a file you chose.

| Button | What it does |
| --- | --- |
| **Save** | Writes the trip to `trip.zktrip` beside the session file. Between saves the trip as it stands (visits, way of travelling, the road chosen) is kept in a draft, `trip.zktrip.draft`, so closing the app loses nothing; **Reopen** goes back to what Save last wrote. If the trip file is changed by something else, it wins over the draft at the next start. |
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
| `ZKIT_MAPS_AREA_DELAY_MS` | Wait before each tile of an offline area's download, so its progress can be watched |
| `ZKIT_MAPS_ROUTE_DELAY_MS` | Directions wait this long |
| `ZKIT_MAPS_TILE_DELAY_MS` | Each map tile waits this long, which shows the stretched stand-in |
| `ZKIT_MAPS_TILES_URL=<url>` | World tiles (and offline area downloads) are asked of a stand-in on this computer instead of OpenFreeMap: its TileJSON address, `http://127.0.0.1:<port>/…` only. Any other address is refused and the app shows the bundled map |
| `ZKIT_MAPS_PHOTON_URL=<url>` | Place search is asked here instead of photon.komoot.io. Plain `http://127.0.0.1:…` works, so tests and loops talk to a stand-in on this computer |
| `ZKIT_MAPS_OVERPASS_URL=<url>` | The same for place details, instead of overpass-api.de |
| `ZKIT_MAPS_OSRM_DRIVING_URL=<url>`, `ZKIT_MAPS_OSRM_WALKING_URL=<url>`, `ZKIT_MAPS_OSRM_CYCLING_URL=<url>` | Directions by car, on foot and by bike are asked here instead of the public routing servers. The visits follow as `/<lon>,<lat>;<lon>,<lat>` |
| `ZKIT_MAPS_SERVICE_DELAY_MS` | Every place search, details and directions request waits this long first, to try overlapping ones |

## Directions anywhere

The trip panel is one panel for the whole planet. **Directions From Here** and
**Directions To Here** in the right-click menu, and **Directions From** and
**Directions To** on a place's card, add that point as the trip's first or last
visit; nothing already in the trip is replaced, and the same point named twice
at the same end is added once. Visits can be bundled Portland places and points
anywhere, mixed.

Who works the directions out depends on where the visits are, and the panel
says which under the summary:

- Every visit in downtown Portland: the bundled street network, **on this
  computer**, with no connection, as before. This includes points you
  right-clicked there, also with Offline Only on.
- Any visit elsewhere: the whole trip is asked of an
  [OSRM](https://project-osrm.org) routing server (router.project-osrm.org by
  car, routing.openstreetmap.de on foot and by bike). Only the visits'
  coordinates are sent. Times are without traffic.

The route is drawn in blue with numbered visits; a second way, when the server
offers one, is the lighter line, chosen by clicking it or its button, which
says how it compares. Each turn is a line in plain words with how far it goes;
clicking one brings that corner into view and rings it. Changing how you
travel calls the question on its way back and asks the new one: the route
before stays, washed out and marked "Previous route · recalculating", until
the new one lands. A new route after a change of visits is brought into view
once.

When there are no directions the panel says why and keeps the visits: no way
between them (for example across an ocean), Offline Only on (nothing is asked),
the server busy, slow or out of reach (with **Try Again**), or an answer too
long to take. No straight line is ever drawn in place of a route.

Not here: live navigation, voice, traffic, transit and avoiding tolls or
ferries. The trip file
(`.zktrip`) keeps points as `spot=` lines, which older versions skip.

## Map data

The world map is © OpenStreetMap contributors (ODbL), served as tiles by OpenFreeMap in
the OpenMapTiles layout; the credit line is always on the map. The city list for quick
jumps is built into `src/places/jump.zig`.

`data/portland.zkmap` is a small binary extract of OpenStreetMap, © OpenStreetMap
contributors, ODbL. See [`data/ATTRIBUTION.md`](data/ATTRIBUTION.md) for the source,
the query and what was changed. Place details are copied from OSM tags; nothing is invented.

## How it is put together

| File | Job |
| --- | --- |
| `src/state.zig` | The app: one field for each feature's own state, the open panes, and what crosses features. No GTK. |
| `src/shell/layout.zig` | Which parts of the window are on show |
| `src/pane/pane.zig` | One map view: its floating controls, its effects, and the order everything is painted in |
| `src/pane/gestures.zig`, `src/pane/motion.zig`, `src/pane/pick.zig` | What the hand does to a map; how it moves; what is under a point |
| `src/pane/marks.zig`, `src/pane/transit_key.zig` | Pins, places and the measured line, drawn and hit by the same numbers; the key to the transit look |
| `src/pane/requests.zig` | What the rest of the app asks the map in front to show |
| `src/shell/shell.zig` | Window, comparison pane, window keys, and the one stylesheet: `src/theme.css` and then each directory's own, in a fixed order |
| `src/shell/sidebar.zig`, `src/shell/overview.zig`, `src/shell/save_notice.zig` | Search, chips and lists; the small world map; the message when saving stops |
| `src/portland/browse.zig`, `src/portland/place_card.zig` | What is searched for, filtered, chosen and listed; the card of a chosen place |
| `src/shell/header.zig`, `src/shell/prefs_dialog.zig` | Header buttons and menus; the Preferences window |
| `src/prefs.zig`, `src/offline/netctl.zig` | Preferences as signals; carrying the offline switch (at once) and the cache limit (on a worker) to the tile store |
| `src/geo.zig` | The planet as one Web Mercator square, the camera, and the rise-travel-descend flight path |
| `src/ground/carto.zig` | Draws one vector tile in a map style, and picks out its names |
| `src/ground/transit.zig` | The transit look: line colours, stops, rails and the key |
| `src/ground/worldview.zig`, `src/pane/canvas.zig` | The world under a view: pictures as GPU textures, stand-ins; the widget they are drawn in |
| `src/ground/layer.zig`, `src/ground/names.zig` | Which pictures a view needs, asks for and holds; which names get a place |
| `src/places/jump.zig` | Cities and typed coordinates for the search box |
| `src/ground/landmarks.zig` | About eighty of the world's best-known sights, named from the city view on (the tiles do not say which sights are famous, and leave some out) |
| `src/portland/render.zig`, `src/portland/pins.zig` | Cairo and Pango drawing; pin layout and hit-testing |
| `src/portland/sprites.zig` | Ready-drawn pictures of labels and pins, bounded in memory |
| [`../../hosts/gtk_support/bridge.zig`](../../hosts/gtk_support/bridge.zig) | Runs the reactive executor and delivers finished background work from a GLib main-loop source |
| `src/portland/search.zig` | Search for places and streets, as background work |
| `src/offline/areas.zig`, `src/offline/areas_ui.zig` | Offline areas: the list kept in step with the tile store, one download chain per area; the header list and the card for framing a new one |
| `src/offline/overlay.zig` | The saved areas drawn over a map |
| `src/trips/route.zig` | Directions for a whole trip, with an alternate and turn list, as background work |
| `src/trips/trail.zig` | The simulated GPS trail and its GPX export |
| `src/trips/trip.zig` | The trip as a `reactive_stores` Store, its directions, the trip file format. No GTK. |
| `src/trips/trip_panel.zig`, `src/trips/trip_file.zig` | Trip panel and inspector; reading and writing the trip file |
| `src/portland/hours.zig`, `src/portland/clock.zig` | Opening hours, and the Portland clock they are checked against |
| `src/session/session.zig` | Autosave: whether the file may be written, its version, the copy set aside |
| `src/session/check.zig` | The strict reader, and every key the file may hold |
| `src/session/settings.zig`, `src/session/kept.zig` | Preferences and window switches in the file; stars, pins, places and guides, checked together |
| `src/session/saving.zig` | Whether what the user keeps is on disk, and the words for it |
| `src/portland/mapdata.zig`, `tools/` | Fixture reader and the script that builds the fixture |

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
| World pictures | `Worker.submitScoped` | Hundreds of small jobs whose results are pixels, tied to the view's Owner: closing the view cancels its orders and nothing arrives late |
| Cache limit, Clear, measuring the cache | `Worker.submitScoped`, one at a time | These take the store's lock and can wait, so they never run on the window's thread. The offline switch itself only flips flags, so it is applied at once, on the click |

The picture path is this app's own design, not an upstream one. Every order belongs to
its view's Owner and carries its own number, so an answer for a closed view never arrives
and a late answer to an order that was called back and placed again is dropped. A view
learns of new pictures through one `Trigger` that its repaint effect reads.
A window too narrow for everything folds the sidebar away first; the sidebar button
still opens it, in place of the directions.
