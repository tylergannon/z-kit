# Recorded responses

These are raw JSON responses captured on December 24–25, 2026 in America/Costa_Rica. Each was requested once for the fixture. Service updates can change place names, ranks, geometry, and durations. Tests embed these files and never refresh them over the network.

| Files | Source and request |
| --- | --- |
| `photon_tokyo.json` | Photon `/api/` for `Tokyo`, biased toward Portland (45.5152, −122.6784) |
| `photon_shibuya.json` | Photon `/api/` for `Shibuya Station`, biased toward Shibuya (35.658, 139.701) with English names |
| `photon_austin_reverse.json` | Photon `/reverse` near the Texas State Capitol (30.27467, −97.74035) |
| `photon_paris_bakeries.json` | Photon `/api/` with `include=osm.shop.bakery`, `bbox=2.29,48.83,2.42,48.9`, and bias at (48.8566, 2.3522). No text query. |
| `photon_tokyo_cafes.json` | Photon `/api/` with `include=osm.amenity.cafe`, `bbox=139.71,35.64,139.81,35.72`, and bias at (35.6812, 139.7671). No text query. |
| `osrm_paris*.json` | Eiffel Tower to Louvre Museum by car, foot, and bicycle, plus Eiffel → Louvre → Eiffel by car. All request alternatives, steps, a full overview and polyline6 geometry. |
| `osrm_no_route.json` | Portland to Tokyo by car. The OSRM server answered `NoRoute` with HTTP 400. |
| `overpass_paris.json` | Overpass Eiffel Tower way 5013364 with tags and center |
| `overpass_austin_nearby.json` | Overpass named points of interest in a small viewport around the Texas State Capitol |

Source data © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright), under the Open Database License. Service sources are [Photon](https://github.com/komoot/photon), [Project OSRM](https://project-osrm.org/), the [FOSSGIS OSRM routing servers](https://routing.openstreetmap.de/about.html), and the [Overpass API](https://overpass-api.de/).
