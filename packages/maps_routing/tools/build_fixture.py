#!/usr/bin/env python3
"""Build a ZKROUT01 file from tools/portland.overpassql JSON. Standard library only."""
import argparse
from collections import defaultdict, deque
import json
import math
from pathlib import Path
import re
import struct

LAT0, LON0 = 45.5225, -122.67699999999999  # Portland drawing fixture origin
WALK, BIKE, DRIVE = 1, 2, 4
CLASSES = {
    "motorway": (0, DRIVE), "motorway_link": (0, DRIVE),
    "trunk": (1, DRIVE), "trunk_link": (1, DRIVE),
    "primary": (2, 7), "primary_link": (2, 7),
    "secondary": (3, 7), "secondary_link": (3, 7),
    "tertiary": (4, 7), "tertiary_link": (4, 7), "busway": (4, 0),
    "unclassified": (5, 7), "residential": (5, 7), "living_street": (5, 7),
    "service": (6, 7), "pedestrian": (7, WALK),
    "footway": (8, WALK), "path": (8, WALK), "corridor": (8, WALK),
    "cycleway": (9, WALK | BIKE), "steps": (10, WALK),
}
ALLOWED = {"yes", "designated", "permissive", "official"}
DENIED = {"no", "private", "destination", "customers", "delivery", "agricultural", "forestry", "dismount"}
MODE_TAGS = {
    WALK: ("access", "foot"),
    BIKE: ("access", "vehicle", "bicycle"),
    DRIVE: ("access", "vehicle", "motor_vehicle", "motorcar"),
}
DIRECTIONS = {"yes": 1, "true": 1, "1": 1, "-1": -1, "no": 0, "false": 0, "0": 0}


def project(g):
    return (
        math.radians(g["lon"] - LON0) * 6378137.0 * math.cos(math.radians(LAT0)),
        math.radians(LAT0 - g["lat"]) * 6378137.0,
    )


def mode_masks(tags, default):
    bike_facilities = [tags.get(key) for key in ("cycleway", "cycleway:left", "cycleway:right", "cycleway:both")]
    street_direction = DIRECTIONS.get(tags.get("oneway"), int(tags.get("junction") == "roundabout"))
    directions = {
        WALK: DIRECTIONS.get(tags.get("oneway:foot"), 0),
        BIKE: DIRECTIONS.get(tags.get("oneway:bicycle"), 0 if any(
            facility and facility.startswith("opposite") for facility in bike_facilities
        ) else street_direction),
        DRIVE: DIRECTIONS.get(tags.get("oneway:motorcar"), DIRECTIONS.get(tags.get("oneway:motor_vehicle"), street_direction)),
    }
    masks = []
    for suffix, sign in ((":forward", 1), (":backward", -1)):
        mask = 0
        for mode, keys in MODE_TAGS.items():
            allowed = bool(default & mode)
            for key in keys:
                for value in (tags.get(key), tags.get(key + suffix)):
                    if value in ALLOWED:
                        # A generic permission leaves the class defaults in place.
                        if key not in ("access", "vehicle"):
                            allowed = True
                    elif value in DENIED:
                        allowed = False
            if allowed and directions[mode] in (0, sign):
                mask |= mode
        masks.append(mask)
    return masks


def style(tags, road_class):
    speed = re.fullmatch(r"(\d+(?:\.\d+)?)\s*(mph|km/h|kph)?", tags.get("maxspeed", ""))
    limit = 0 if speed is None else round(float(speed[1]) * (16.09344 if speed[2] == "mph" else 10))
    bike_tags = ("cycleway", "cycleway:left", "cycleway:right", "cycleway:both")
    bike_facility = road_class == 9 or any(
        tags.get(key) in {"track", "lane", "opposite_track", "opposite_lane"} for key in bike_tags
    ) or any(tags.get(key) == "yes" for key in ("bicycle_road", "cyclestreet"))
    return limit, int(bike_facility)


def namestring(tags):
    name = tags.get("name", "")
    for prefix, short in (("Northeast", "NE"), ("Northwest", "NW"), ("Southeast", "SE"),
                          ("Southwest", "SW"), ("North", "N"), ("South", "S"), ("West", "W"), ("East", "E")):
        if name.startswith(prefix + " "):
            name = short + name[len(prefix):]
            break
    for suffix, short in (("Avenue", "Ave"), ("Street", "St"), ("Boulevard", "Blvd"), ("Drive", "Dr")):
        if name.endswith(" " + suffix):
            name = name[:-len(suffix)] + short
            break
    return name.encode("utf-8")


def extract(elements):
    nodes, roads, arcs = {}, [], []
    by_way = {}
    strings = bytearray()
    names = {}
    for way in sorted((e for e in elements if e["type"] == "way"), key=lambda e: e["id"]):
        tags = way.get("tags", {})
        highway = tags.get("highway")
        if highway not in CLASSES or tags.get("area") == "yes":
            continue
        road_class, default = CLASSES[highway]
        forward, backward = mode_masks(tags, default)
        if not (forward or backward):
            continue
        name = namestring(tags)
        if name not in names:
            names[name] = len(strings)
            strings += name
        road = len(roads)
        limit, flags = style(tags, road_class)
        roads.append((way["id"], names[name], len(name), road_class, flags, limit))
        way_nodes = way["nodes"]
        assert len(way_nodes) == len(way["geometry"]), way["id"]
        for osm_id, geometry in zip(way_nodes, way["geometry"]):
            point = project(geometry)
            if osm_id in nodes and nodes[osm_id] != point:
                raise ValueError(f"Different coordinates for OSM node {osm_id}")
            nodes[osm_id] = point

        out, inc = defaultdict(list), defaultdict(list)
        for src, dst in zip(way_nodes, way_nodes[1:]):
            if src == dst or nodes[src] == nodes[dst]:
                continue
            for first, last, modes in ((src, dst, forward), (dst, src, backward)):
                if modes:
                    out[first].append(len(arcs))
                    inc[last].append(len(arcs))
                    arcs.append((first, last, modes, road))
        by_way[way["id"]] = (out, inc)
    return nodes, roads, arcs, by_way, strings


def via_paths(arcs, by_way, via, start, ends):
    """Find directed paths through a via way from the entry to its to-way junction."""
    out, _ = by_way[via]
    pending = [(start, (), frozenset({start}))]
    while pending:
        node, used, seen = pending.pop()
        if used and node in ends:
            yield node, used
            continue
        for edge in out.get(node, ()):
            dst = arcs[edge][1]
            if dst not in seen:
                pending.append((dst, used + (edge,), seen | {dst}))


def restriction_sequences(rel, arcs, by_way, kind):
    members = rel["members"]
    from_ways = [m["ref"] for m in members if m["role"] == "from" and m["type"] == "way"]
    to_ways = [m["ref"] for m in members if m["role"] == "to" and m["type"] == "way"]
    vias = [m for m in members if m["role"] == "via"]
    if len(vias) != 1:
        return
    via = vias[0]
    for from_way in from_ways:
        for to_way in to_ways:
            if from_way not in by_way or to_way not in by_way:
                continue
            _, arriving = by_way[from_way]
            leaving, _ = by_way[to_way]
            if via["type"] == "node":
                paths = [(via["ref"], via["ref"], ())]
            elif via["type"] == "way" and via["ref"] in by_way:
                paths = (
                    (entry, exit, path) for entry in sorted(arriving)
                    for exit, path in via_paths(arcs, by_way, via["ref"], entry, leaving)
                )
            else:
                continue
            for entry, exit, path in paths:
                for first in arriving.get(entry, ()):
                    for last in leaving.get(exit, ()):
                        if not path and from_way == to_way:
                            reverses = arcs[first][0] == arcs[last][1]
                            if reverses != kind.endswith("u_turn"):
                                continue
                        yield (first, *path, last)


def restrictions(elements, arcs, by_way):
    # Build a trie over directed arc IDs, with Aho–Corasick suffix links. This
    # retains via-way history through intermediate nodes and overlapping rules.
    moves, denied, required = [{}], [0], [0]
    def transition(state, edge):
        if edge not in moves[state]:
            moves[state][edge] = [len(moves), 0]
            moves.append({})
            denied.append(0)
            required.append(0)
        return moves[state][edge]

    relation_count = 0
    skipped = []
    by_mode = {WALK: ("foot",), BIKE: ("bicycle",), DRIVE: ("motorcar", "motor_vehicle", "vehicle")}
    for rel in (e for e in elements if e["type"] == "relation"):
        tags = rel.get("tags", {})
        excepted = set(re.split(r"[;,]\s*", tags.get("except", "")))
        modeled = False
        for mode, keys in by_mode.items():
            if any(key in excepted for key in keys):
                continue
            kind = next((tags["restriction:" + key] for key in keys if "restriction:" + key in tags),
                        tags.get("restriction", "") if mode != WALK else "")
            if not kind.startswith(("no_", "only_")):
                continue
            if kind.startswith("only_"):
                # A required exit can be outside the extract or unavailable for
                # this mode. Keep the arrival restriction at an in-scope via node.
                via_nodes = [m["ref"] for m in rel["members"] if m["role"] == "via" and m["type"] == "node"]
                for member in rel["members"]:
                    if member["role"] != "from" or member["type"] != "way" or member["ref"] not in by_way:
                        continue
                    _, incoming = by_way[member["ref"]]
                    for node in via_nodes:
                        for edge in incoming.get(node, ()):
                            if not arcs[edge][2] & mode:
                                continue
                            next_state, _ = transition(0, edge)
                            required[next_state] |= mode
                            modeled = True
            for path in restriction_sequences(rel, arcs, by_way, kind):
                if not all(arcs[edge][2] & mode for edge in path):
                    continue
                modeled = True
                state = 0
                for edge in path:
                    step = transition(state, edge)
                    if state and kind.startswith("only_"):
                        required[state] |= mode
                        step[1] |= mode
                    state = step[0]
                if kind.startswith("no_"):
                    denied[state] |= mode
        if modeled:
            relation_count += 1
        else:
            skipped.append(rel["id"])

    queue = deque([0])
    order = []
    failure = [0] * len(moves)
    while queue:
        state = queue.popleft()
        order.append(state)
        for edge, (dest, _) in sorted(moves[state].items()):
            queue.append(dest)
            suffix = failure[state]
            while suffix and edge not in moves[suffix]:
                suffix = failure[suffix]
            if state and edge in moves[suffix]:
                failure[dest] = moves[suffix][edge][0]
    index = {state: i for i, state in enumerate(order)}
    states = [(index[failure[s]], denied[s], required[s]) for s in order]
    transitions = [(index[s], edge, index[dest], mask) for s in order
                   for edge, (dest, mask) in sorted(moves[s].items())]
    print(f"Encoded {relation_count} restriction relations; omitted {len(skipped)}: {skipped}")
    return states, transitions


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("overpass_json", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    data = json.loads(args.overpass_json.read_bytes())
    elements = data["elements"]
    nodes, roads, arcs, by_way, strings = extract(elements)
    states, transitions = restrictions(elements, arcs, by_way)
    node_ids = {osm_id: index for index, osm_id in enumerate(sorted(nodes))}
    with args.output.open("wb") as out:
        out.write(struct.pack("<8sdd6I", b"ZKROUT01", LAT0, LON0, len(nodes), len(roads),
                              len(arcs), len(states), len(transitions), len(strings)))
        for osm_id, point in sorted(nodes.items()):
            out.write(struct.pack("<Qff", osm_id, *point))
        for road in roads:
            out.write(struct.pack("<QIHBBH2x", *road))
        for src, dst, modes, road in arcs:
            out.write(struct.pack("<IIB3xI", node_ids[src], node_ids[dst], modes, road))
        for state in states:
            out.write(struct.pack("<IBB2x", *state))
        for transition in transitions:
            out.write(struct.pack("<IIIB3x", *transition))
        out.write(strings)
    print(f"{len(nodes)} OSM nodes, {len(arcs)} directed arcs, {len(roads)} ways, "
          f"{len(transitions)} turn transitions; OSM base {data['osm3s']['timestamp_osm_base']}")


if __name__ == "__main__":
    main()
