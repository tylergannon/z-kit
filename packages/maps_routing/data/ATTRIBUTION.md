# Portland street routing data

**© OpenStreetMap contributors.** The derived database `portland.zkroute`
is available under the [Open Database License 1.0](https://opendatacommons.org/licenses/odbl/1-0/).
See the [OpenStreetMap copyright page](https://www.openstreetmap.org/copyright).

The Overpass extract covers downtown Portland, Oregon, including the Pearl District
and Old Town (45.5150 N to 45.5300 N, 122.6880 W to 122.6660 W). It includes full
ways returned for the bounding box. The OSM base timestamp was
`2026-12-22T17:24:21Z`, as reported by the Overpass Kumi mirror.

The converter retains OSM node and way IDs and projects coordinates into the
app’s metre grid. It emits directed edges with access and cycling flags,
numeric speed limits, and mode-specific turn restrictions. The current
fixture has 8,938 nodes, 22,384 directed edges, and 91 of 99 turn-restriction
relations. The other eight lack a complete traversable sequence for the relevant
modes in this extract.

From the package directory, regenerate with the provided query and converter.

```sh
curl --data-urlencode data@tools/portland.overpassql \
    https://overpass.kumi.systems/api/interpreter -o /tmp/portland-routing.json
python3 tools/build_fixture.py /tmp/portland-routing.json data/portland.zkroute
```
