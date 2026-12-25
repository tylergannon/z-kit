# Map data attribution

`portland.zkmap` is derived from OpenStreetMap.

**© OpenStreetMap contributors.** The data is available under the
[Open Database License (ODbL) 1.0](https://opendatacommons.org/licenses/odbl/1-0/).
See <https://www.openstreetmap.org/copyright>.

- Area: downtown Portland, Oregon and the Pearl District / Old Town
  (45.5150 N to 45.5300 N, 122.6880 W to 122.6660 W).
- Source: Overpass API, OSM base timestamp `2026-12-24T23:40:48Z`.
- Query: [`../tools/portland.overpassql`](../tools/portland.overpassql).
- Converter: [`../tools/build_fixture.py`](../tools/build_fixture.py).

## What was changed

This is a derived database under ODbL: share-alike applies to the fixture itself.

- Coordinates are projected to ground metres from the box centre and simplified
  (Douglas-Peucker, 0.3 to 0.4 m), and geometry is clipped 250 m outside the box.
- Streets sharing a name and class are joined end to end; sidewalks and crossings are dropped.
- Street names on map labels are abbreviated ("Southwest Broadway" to "SW Broadway").
- Named places are taken from these OSM tags: cafés, restaurants, fast food, food courts,
  ice cream, bars, pubs, beer gardens, nightclubs, breweries, shops, hotels and other
  lodging, cinemas, theatres, arts centres, libraries, museums, galleries, attractions,
  parks, and rail, tram and bus stops. Unnamed elements are left out.
- A place's name, branch, address, opening hours, cuisine, website, phone number and
  amenity flags are copied from its OSM tags unchanged, with its OSM element type and id.
  Nothing about a place is invented; a field missing in OSM is missing in the app.
- Two things are added by the converter and are not OSM data: one of eight display
  categories (Coffee, Food, Bars, Shops, Hotels, Culture, Parks, Transit) with a plain
  word for the kind ("Bookshop"), and a 0 to 3 prominence rank that decides how far out
  a pin is drawn. The rank is a rule of thumb from which tags are present (for example a
  Wikidata link of its own, a website, opening hours); a branch of a chain is ranked
  lower, not higher. It is not a rating.

The Maps window shows "© OpenStreetMap contributors" on every map view.

## `planet.pbf`

The whole planet as one vector tile (zoom 0, tile 0/0/0), an unmodified gzip
response from OpenFreeMap
(`https://tiles.openfreemap.org/planet/20261220_080001_pt/0/0/0.pbf`).
[OpenFreeMap](https://openfreemap.org/) © [OpenMapTiles](https://openmaptiles.org/).
Data from [OpenStreetMap contributors](https://www.openstreetmap.org/copyright)
under the ODbL 1.0. The app draws its coarsest picture of the world from it, so
there is ground to show before anything is fetched and when offline.
