# Map data attribution

`portland.zkmap` is derived from OpenStreetMap.

**© OpenStreetMap contributors.** The data is available under the
[Open Database License (ODbL) 1.0](https://opendatacommons.org/licenses/odbl/1-0/).
See <https://www.openstreetmap.org/copyright>.

- Area: downtown Portland, Oregon and the Pearl District / Old Town
  (45.5150 N to 45.5300 N, 122.6880 W to 122.6660 W).
- Source: Overpass API, OSM base timestamp `2026-12-24T23:04:20Z`.
- Query: [`../tools/portland.overpassql`](../tools/portland.overpassql).
- Converter: [`../tools/build_fixture.py`](../tools/build_fixture.py).

## What was changed

This is a derived database under ODbL: share-alike applies to the fixture itself.

- Coordinates are projected to ground metres from the box centre and simplified
  (Douglas-Peucker, 0.3 to 0.4 m), and geometry is clipped 250 m outside the box.
- Streets sharing a name and class are joined end to end; sidewalks and crossings are dropped.
- Street names on map labels are abbreviated ("Southwest Broadway" to "SW Broadway").
- Café names, addresses, hours, cuisine, websites, phone numbers and amenity flags are copied
  from OSM tags unchanged, with their OSM element ids. Nothing about a café is invented;
  a field missing in OSM is missing in the app.

The Maps window shows "© OpenStreetMap contributors" on every map view.
