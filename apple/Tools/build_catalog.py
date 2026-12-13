"""Build the redistributable, attributed ODbL catalog from independent regional extracts.

Only route/stop metadata is exported; no users, changesets, GPS or inferred arrival times.
Run with osmium 4.4.0 in a separate build environment; see docs/apple/RELEASE.md.
"""

import argparse
import hashlib
import json
from collections import Counter
from pathlib import Path

import osmium as osm

MODES = ("bus", "minibus", "share_taxi", "tram", "trolleybus")


def build(files: list[Path], target: Path) -> None:
    raw = {}
    needed: set[int] = set()
    for path in files:
        source = osm.FileProcessor(path, osm.osm.RELATION)
        for obj in source.with_filter(osm.filter.TagFilter(("type", "route"))):
            mode = obj.tags.get("route")
            ref = obj.tags.get("ref", "").strip()
            if mode not in MODES or not ref or len(ref) > 24:
                continue
            if obj.tags.get("access") == "private" or obj.tags.get("state") in {
                "proposed",
                "construction",
                "disused",
                "abandoned",
                "inactive",
            }:
                continue
            members = [(m.ref, m.role) for m in obj.members if m.type == "n"]
            if any(role.startswith(("forward", "backward")) for _, role in members):
                continue  # mixed legacy directions are not a boarding list
            groups = [
                [(i, role) for i, role in members if role.startswith(kind)]
                for kind in ("platform", "stop")
            ]
            if not any(len(group) >= 2 for group in groups):
                continue
            needed.update(i for group in groups for i, _ in group)
            raw[obj.id] = (
                ref,
                mode,
                obj.tags.get("operator", ""),
                obj.tags.get("to", ""),
                obj.tags.get("from", ""),
                groups,
            )
    nodes = {}
    for path in files:
        source = osm.FileProcessor(path, osm.osm.NODE)
        for obj in source.with_filter(osm.filter.IdFilter(list(needed))):
            name = obj.tags.get("name:ru") or obj.tags.get("name")
            if name and obj.location.valid():
                nodes[obj.id] = {
                    "name": name,
                    "lat": round(obj.location.lat, 6),
                    "lon": round(obj.location.lon, 6),
                }
    routes = []
    used = set()
    for rid, (ref, mode, operator, destination, origin, groups) in sorted(raw.items()):
        # Position and platform can refer to the same stop. Never concatenate both lists.
        group = max(groups, key=lambda g: sum(i in nodes for i, _ in g))
        points = [(i, role) for i, role in group if i in nodes]
        if len(points) < 2:
            continue
        last = points[-1][0]
        if not destination and group[-1][0] != last:
            continue
        used.update(i for i, _ in points)
        routes.append(
            {
                "id": f"osm-r{rid}",
                "number": ref,
                "mode": mode,
                "operatorName": operator,
                "from": origin or nodes[points[0][0]]["name"],
                "to": destination or nodes[last]["name"],
                "points": [
                    {
                        "id": f"osm-n{i}",
                        "board": j < len(points) - 1
                        and not role.endswith("exit_only")
                        and i not in [x for x, _ in points[:j]],
                        "exit": not role.endswith("entry_only"),
                    }
                    for j, (i, role) in enumerate(points)
                ],
            }
        )
    catalog = {
        "nodes": {f"osm-n{i}": nodes[i] for i in sorted(used)},
        "routes": routes,
        "sources": {f.name: hashlib.file_digest(f.open("rb"), "sha256").hexdigest() for f in files},
    }
    if not routes:
        raise ValueError("No usable route relations")
    target.write_text(json.dumps(catalog, separators=(",", ":"), ensure_ascii=False))
    print("Stops:", len(used), "directions:", len(routes), Counter(r["mode"] for r in routes))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("target", type=Path)
    parser.add_argument("sources", type=Path, nargs="+")
    args = parser.parse_args()
    build(args.sources, args.target)
