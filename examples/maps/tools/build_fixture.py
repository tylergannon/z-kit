#!/usr/bin/env python3
"""Convert an Overpass JSON extract into the compact binary map the Maps app embeds.

    curl --data-urlencode data@tools/portland.overpassql \
        https://overpass-api.de/api/interpreter -o /tmp/pdx.json
    python3 tools/build_fixture.py /tmp/pdx.json data/portland.zkmap

Coordinates become ground metres from the box centre (x east, y south) as f32.
Layout (little endian) is documented in src/mapdata.zig, which reads it.
"""
import json
import math
import struct
import sys

BBOX = (45.5150, -122.6880, 45.5300, -122.6660)  # south, west, north, east
LAT0 = (BBOX[0] + BBOX[2]) / 2
LON0 = (BBOX[1] + BBOX[3]) / 2
R = 6378137.0
MARGIN = 250.0  # metres kept outside the box so edges never show while panning

ROAD = {
    "motorway": 0, "trunk": 1, "motorway_link": 1, "trunk_link": 1,
    "primary": 2, "primary_link": 2, "secondary": 3, "secondary_link": 3,
    "tertiary": 4, "tertiary_link": 4, "busway": 4,
    "unclassified": 5, "residential": 5, "living_street": 5,
    "service": 6, "pedestrian": 7, "footway": 8, "path": 8,
    "cycleway": 9, "steps": 10,
}
RAIL = {"tram": 11, "light_rail": 11, "rail": 12}
PARK, GRASS, WOOD, WATER, BUILDING, PITCH, PLAZA = range(7)


def project(lat, lon):
    x = math.radians(lon - LON0) * R * math.cos(math.radians(LAT0))
    y = -math.radians(lat - LAT0) * R
    return (x, y)


def extent():
    x0, y1 = project(BBOX[0], BBOX[1])
    x1, y0 = project(BBOX[2], BBOX[3])
    return (x0, y0, x1, y1)


def simplify(pts, tol):
    """Douglas-Peucker; keeps both ends."""
    if len(pts) < 3:
        return pts
    keep = [False] * len(pts)
    keep[0] = keep[-1] = True
    stack = [(0, len(pts) - 1)]
    while stack:
        a, b = stack.pop()
        ax, ay = pts[a]
        bx, by = pts[b]
        dx, dy = bx - ax, by - ay
        norm = math.hypot(dx, dy) or 1e-9
        worst, at = 0.0, -1
        for i in range(a + 1, b):
            d = abs((pts[i][0] - ax) * dy - (pts[i][1] - ay) * dx) / norm
            if d > worst:
                worst, at = d, i
        if worst > tol:
            keep[at] = True
            stack += [(a, at), (at, b)]
    return [p for p, k in zip(pts, keep) if k]


def clip_ring(ring, box):
    """Sutherland-Hodgman against an axis-aligned box."""
    x0, y0, x1, y1 = box
    edges = [
        (lambda p: p[0] >= x0, lambda a, b: (x0, a[1] + (b[1] - a[1]) * (x0 - a[0]) / (b[0] - a[0]))),
        (lambda p: p[0] <= x1, lambda a, b: (x1, a[1] + (b[1] - a[1]) * (x1 - a[0]) / (b[0] - a[0]))),
        (lambda p: p[1] >= y0, lambda a, b: (a[0] + (b[0] - a[0]) * (y0 - a[1]) / (b[1] - a[1]), y0)),
        (lambda p: p[1] <= y1, lambda a, b: (a[0] + (b[0] - a[0]) * (y1 - a[1]) / (b[1] - a[1]), y1)),
    ]
    out = ring
    for inside, cut in edges:
        if not out:
            break
        src, out = out, []
        prev = src[-1]
        for cur in src:
            if inside(cur):
                if not inside(prev):
                    out.append(cut(prev, cur))
                out.append(cur)
            elif inside(prev):
                out.append(cut(prev, cur))
            prev = cur
    return out


def clip_line(pts, box):
    """Split a polyline into the runs that stay inside the box (whole segments kept)."""
    x0, y0, x1, y1 = box
    inside = [x0 <= x <= x1 and y0 <= y <= y1 for x, y in pts]
    runs, cur = [], []
    for i, p in enumerate(pts):
        near = inside[i] or (i > 0 and inside[i - 1]) or (i + 1 < len(pts) and inside[i + 1])
        if near:
            cur.append(p)
        elif cur:
            runs.append(cur)
            cur = []
    if cur:
        runs.append(cur)
    return [r for r in runs if len(r) >= 2]


def assemble(ways):
    """Join member ways end to end into closed rings."""
    ways = [list(w) for w in ways if len(w) >= 2]
    rings = []
    while ways:
        ring = ways.pop()
        while ring[0] != ring[-1]:
            for i, w in enumerate(ways):
                if w[0] == ring[-1]:
                    ring += w[1:]
                elif w[-1] == ring[-1]:
                    ring += w[-2::-1]
                else:
                    continue
                ways.pop(i)
                break
            else:
                break
        if ring[0] == ring[-1] and len(ring) >= 4:
            rings.append(ring)
    return rings


ABBREV = {"Southwest": "SW", "Northwest": "NW", "Southeast": "SE", "Northeast": "NE",
          "North": "N", "South": "S", "Street": "St", "Avenue": "Ave", "Boulevard": "Blvd",
          "Parkway": "Pkwy", "Drive": "Dr", "Road": "Rd", "Place": "Pl", "Court": "Ct"}


def short(name):
    """Map-label form of a street name; café addresses keep the full OSM spelling."""
    if not name:
        return name
    words = name.split()
    return " ".join(ABBREV.get(w, w) if (i == 0 or i == len(words) - 1) else w for i, w in enumerate(words))


def chain(pieces):
    """Join same-street polylines end to end so labels have room to sit."""
    by_key = {}
    for key, pts in pieces:
        by_key.setdefault(key, []).append(list(pts))
    out = []
    for key, runs in by_key.items():
        if not key[2]:
            out += [(key, r) for r in runs]
            continue
        while runs:
            cur = runs.pop()
            grown = True
            while grown:
                grown = False
                for i, r in enumerate(runs):
                    if r[0] == cur[-1]:
                        cur = cur + r[1:]
                    elif r[-1] == cur[0]:
                        cur = r + cur[1:]
                    elif r[-1] == cur[-1]:
                        cur = cur + r[-2::-1]
                    elif r[0] == cur[0]:
                        cur = r[::-1] + cur[1:]
                    else:
                        continue
                    runs.pop(i)
                    grown = True
                    break
            out.append((key, cur))
    return out


def polygon_class(t):
    if "building" in t:
        return BUILDING
    if t.get("natural") == "water" or t.get("waterway") == "riverbank" or t.get("amenity") == "fountain":
        return WATER
    if t.get("leisure") == "park":
        return PARK
    if t.get("leisure") == "garden" or t.get("landuse") in ("grass", "recreation_ground", "village_green"):
        return GRASS
    if t.get("natural") == "wood":
        return WOOD
    if t.get("leisure") in ("pitch", "playground"):
        return PITCH
    if t.get("highway") == "pedestrian" and t.get("area") == "yes":
        return PLAZA
    return None


COFFEE, FOOD, BARS, SHOPS, HOTELS, CULTURE, PARKS, TRANSIT = range(8)

# What the place is, in words, straight from its main OSM tag.
KIND_WORDS = {
    "cafe": "Café", "fast_food": "Fast food", "food_court": "Food court", "ice_cream": "Ice cream",
    "biergarten": "Beer garden", "nightclub": "Nightclub", "arts_centre": "Arts centre",
    "theatre": "Theatre", "guest_house": "Guest house", "tram_stop": "Streetcar & MAX stop",
    "station": "Station", "halt": "Station", "bus_stop": "Bus stop", "brewery": "Brewery",
    "convenience": "Convenience store", "department_store": "Department store",
    "clothes": "Clothing shop", "books": "Bookshop", "shoes": "Shoe shop", "jewelry": "Jeweller",
    "alcohol": "Bottle shop", "gift": "Gift shop", "art": "Art shop", "bicycle": "Bike shop",
    "mobile_phone": "Phone shop", "furniture": "Furniture shop", "cannabis": "Cannabis shop",
    "beauty": "Beauty salon", "cosmetics": "Cosmetics shop", "yes": "Shop", "coffee": "Coffee shop",
    "tea": "Tea shop", "tattoo": "Tattoo studio", "massage": "Massage", "optician": "Optician",
    "outdoor": "Outdoor shop", "sports": "Sports shop", "music": "Music shop", "toys": "Toy shop",
    "second_hand": "Second-hand shop", "variety_store": "Variety store", "chocolate": "Chocolate shop",
    "confectionery": "Sweet shop", "florist": "Florist", "electronics": "Electronics shop",
}


def classify(t):
    """(category, kind word) for a named place, or None when it is not one we show."""
    a, shop, tour = t.get("amenity"), t.get("shop"), t.get("tourism")
    word = lambda v: KIND_WORDS.get(v, v.replace("_", " ").capitalize())
    if a == "cafe" or shop in ("coffee", "tea"):
        return COFFEE, word(a if a == "cafe" else shop)
    if a in ("restaurant", "fast_food", "food_court", "ice_cream"):
        return FOOD, word(a)
    if shop in ("bakery", "pastry", "deli"):
        return FOOD, word(shop)
    if a in ("bar", "pub", "biergarten", "nightclub"):
        return BARS, word(a)
    if t.get("craft") == "brewery":
        return BARS, "Brewery"
    if tour in ("hotel", "hostel", "motel", "guest_house"):
        return HOTELS, word(tour)
    if tour in ("museum", "gallery", "attraction") or a in ("cinema", "theatre", "arts_centre", "library"):
        return CULTURE, word(tour if tour in ("museum", "gallery", "attraction") else a)
    if shop and shop not in ("vacant", "no"):
        return SHOPS, word(shop)
    if t.get("leisure") == "park":
        return PARKS, "Park"
    if t.get("railway") in ("station", "tram_stop", "halt"):
        return TRANSIT, word(t["railway"])
    if t.get("highway") == "bus_stop":
        return TRANSIT, "Bus stop"
    return None


def rank_of(category, t):
    """0 (shown from far out) to 3 (shown only close in), from how much OSM knows about it."""
    score = {HOTELS: 2, CULTURE: 2, PARKS: 2, COFFEE: 1, FOOD: 1, BARS: 1, SHOPS: 0, TRANSIT: 2}[category]
    if t.get("highway") == "bus_stop":
        score = -2
    # A place's own encyclopedia entry counts. A chain's entry does not: being a
    # branch of something well known does not make this branch a landmark.
    score += 3 if (t.get("wikidata") or t.get("wikipedia")) else 0
    score -= 1 if (t.get("brand") or t.get("brand:wikidata")) else 0
    score += 2 if (t.get("website") or t.get("contact:website")) else 0
    score += 1 if t.get("opening_hours") else 0
    score += 1 if (t.get("phone") or t.get("contact:phone")) else 0
    return 0 if score >= 6 else 1 if score >= 4 else 2 if score >= 2 else 3


def flag(t, key):
    v = t.get(key, "")
    return v not in ("", "no")


def main(src, dst):
    data = json.load(open(src))
    box = extent()
    wide = (box[0] - MARGIN, box[1] - MARGIN, box[2] + MARGIN, box[3] + MARGIN)

    strings = bytearray()
    interned = {}

    def s(text):
        raw = (text or "").encode()
        if raw not in interned:
            interned[raw] = len(strings)
            strings.extend(raw)
        return (interned[raw], len(raw))

    points, lines, polys, rings, places, pieces = [], [], [], [], [], []

    def add_points(pts):
        first = len(points)
        points.extend(pts)
        return first, len(pts)

    def add_poly(cls, name, outer_inner):
        kept = []
        for ring in outer_inner:
            ring = clip_ring(ring[:-1] if ring[0] == ring[-1] else ring, wide)
            if len(ring) >= 4:
                far = max(range(len(ring)), key=lambda i: math.dist(ring[i], ring[0]))
                ring = simplify(ring[:far + 1], 0.4)[:-1] + simplify(ring[far:] + ring[:1], 0.4)[:-1]
            if len(ring) >= 3:
                kept.append(ring)
        if not kept:
            return
        first_ring = len(rings)
        for ring in kept:
            rings.append(add_points(ring))
        polys.append((cls, s(name), len(kept), first_ring))

    def centroid(el):
        if el["type"] == "node":
            return project(el["lat"], el["lon"])
        b = el.get("bounds")
        return project((b["minlat"] + b["maxlat"]) / 2, (b["minlon"] + b["maxlon"]) / 2)

    seen_places = set()
    for el in data["elements"]:
        t = el.get("tags", {})
        found = classify(t) if t.get("name") else None
        if found:
            category, kind_word = found
            x, y = centroid(el)
            if box[0] <= x <= box[2] and box[1] <= y <= box[3] and (el["type"], el["id"]) not in seen_places:
                seen_places.add((el["type"], el["id"]))
                street = " ".join(v for v in (t.get("addr:housenumber"), t.get("addr:street")) if v)
                if street and t.get("addr:unit"):
                    street += " #" + t["addr:unit"]
                city = ", ".join(v for v in (t.get("addr:city"), t.get("addr:state")) if v)
                if t.get("addr:postcode"):
                    city = (city + " " + t["addr:postcode"]).strip()
                wifi = t.get("internet_access", "")
                bits = 0
                bits |= 1 if wifi in ("wlan", "yes") else 0
                bits |= 2 if wifi == "no" else 0
                bits |= 4 if t.get("internet_access:fee") == "no" else 0
                bits |= 8 if flag(t, "outdoor_seating") else 0
                bits |= 16 if t.get("outdoor_seating") == "no" else 0
                bits |= 32 if flag(t, "takeaway") else 0
                bits |= 64 if t.get("wheelchair") == "yes" else 0
                bits |= 128 if t.get("wheelchair") == "limited" else 0
                bits |= 256 if flag(t, "indoor_seating") else 0
                bits |= 512 if flag(t, "toilets") else 0
                detail = t.get("cuisine") or ""
                if category == TRANSIT:
                    detail = t.get("route_ref") or t.get("network") or ""
                places.append((
                    el["id"], "nwr".index(el["type"][0]), category, bits, x, y, rank_of(category, t),
                    [s(t["name"]), s(street), s(city), s(t.get("opening_hours")),
                     s(detail.replace(";", ", ").replace("_", " ")),
                     s(t.get("website") or t.get("contact:website")),
                     s(t.get("phone") or t.get("contact:phone")), s(t.get("branch")), s(kind_word)],
                ))

        if el["type"] == "way" and "geometry" in el:
            pts = [project(g["lat"], g["lon"]) for g in el["geometry"]]
            cls = polygon_class(t)
            closed = len(pts) >= 4 and pts[0] == pts[-1]
            if cls is not None and closed:
                add_poly(cls, t.get("name"), [pts])
                continue
            road = ROAD.get(t.get("highway")) if "highway" in t else RAIL.get(t.get("railway"))
            if road is None or t.get("area") == "yes":
                continue
            if t.get("footway") == "sidewalk" or t.get("footway") == "crossing":
                continue  # sidewalks double every street; the casing already reads as one
            bits = (1 if t.get("oneway") == "yes" else 0) | (2 if flag(t, "bridge") else 0) \
                | (4 if flag(t, "tunnel") else 0)
            for run in clip_line(pts, wide):
                pieces.append(((road, bits, short(t.get("name"))), run))
        elif el["type"] == "relation":
            cls = polygon_class(t)
            if cls is None:
                continue
            outer = [[project(g["lat"], g["lon"]) for g in m["geometry"]]
                     for m in el["members"] if m.get("geometry") and m.get("role") != "inner"]
            inner = [[project(g["lat"], g["lon"]) for g in m["geometry"]]
                     for m in el["members"] if m.get("geometry") and m.get("role") == "inner"]
            add_poly(cls, t.get("name"), assemble(outer) + assemble(inner))

    for (road, bits, name), run in chain(pieces):
        if len(run) >= 4 and run[0] == run[-1]:
            # A loop has no chord to measure against: split it at its far point.
            far = max(range(len(run)), key=lambda i: math.dist(run[i], run[0]))
            run = simplify(run[:far + 1], 0.3)[:-1] + simplify(run[far:], 0.3)
        else:
            run = simplify(run, 0.3)
        first, count = add_points(run)
        lines.append((road, bits, s(name), first, count))
    lines.sort(key=lambda l: l[0])

    name_of = lambda p: strings[p[7][0][0]:p[7][0][0] + p[7][0][1]].decode().lower()
    places.sort(key=lambda p: (name_of(p), p[0]))
    out = bytearray()
    out += b"ZKMAP02\0"
    out += struct.pack("<dd4f", LAT0, LON0, *box)
    out += struct.pack("<6I", len(points), len(lines), len(polys), len(rings), len(places), len(strings))
    for x, y in points:
        out += struct.pack("<2f", x, y)
    for cls, bits, (off, ln), first, count in lines:
        out += struct.pack("<BBHIII", cls, bits, ln, off, first, count)
    for cls, (off, ln), nrings, first_ring in polys:
        out += struct.pack("<BBHIHHI", cls, 0, ln, off, nrings, 0, first_ring)
    for first, count in rings:
        out += struct.pack("<II", first, count)
    for osm_id, kind, category, bits, x, y, rank, refs in places:
        out += struct.pack("<QBBH2fB3x", osm_id, kind, category, bits, x, y, rank)
        for off, ln in refs:
            out += struct.pack("<II", off, ln)
    out += strings
    open(dst, "wb").write(out)
    import collections
    print(sorted(collections.Counter(p[2] for p in places).items()), "by category;",
          sorted(collections.Counter(p[6] for p in places).items()), "by rank")
    print(f"{len(points)} points, {len(lines)} lines, {len(polys)} polygons, "
          f"{len(places)} places, {len(out)} bytes, osm base {data['osm3s']['timestamp_osm_base']}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
