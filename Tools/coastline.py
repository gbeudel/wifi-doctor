#!/usr/bin/env python3
"""Makes Sources/Coastline.swift from Natural Earth's 1:50m land polygons (public domain).

usage: coastline.py ne_50m_land.geojson > Sources/Coastline.swift
https://github.com/nvkelso/natural-earth-vector/blob/master/geojson/ne_50m_land.geojson

Points are simplified and rounded to 0.1 degree. Each takes four characters: two base-64 digits for
longitude + 180 and two for latitude + 90, both in tenths. "/" separates the outlines.
"""
import json, sys

DIGITS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-"
TOLERANCE, MIN_AREA = 0.12, 0.25


def simplify(p):
    """Douglas-Peucker, without recursion."""
    keep, todo = {0, len(p) - 1}, [(0, len(p) - 1)]
    while todo:
        a, b = todo.pop()
        (ax, ay), (bx, by) = p[a], p[b]
        dx, dy = bx - ax, by - ay
        length = (dx * dx + dy * dy) ** 0.5
        far, best = 0, None
        for i in range(a + 1, b):
            x, y = p[i][0] - ax, p[i][1] - ay
            d = abs(x * dy - y * dx) / length if length else (x * x + y * y) ** 0.5
            if d > far:
                far, best = d, i
        if best and far > TOLERANCE:
            keep.add(best)
            todo += [(a, best), (best, b)]
    return [p[i] for i in sorted(keep)]


def number(v):
    return DIGITS[v // 64] + DIGITS[v % 64]


outlines = []
for feature in json.load(open(sys.argv[1]))["features"]:
    g = feature["geometry"]
    for polygon in [g["coordinates"]] if g["type"] == "Polygon" else g["coordinates"]:
        ring = [(x, y) for x, y, *_ in polygon[0]]
        area = abs(sum(a[0] * b[1] - b[0] * a[1] for a, b in zip(ring, ring[1:]))) / 2
        if area < MIN_AREA or max(y for _, y in ring) < -58:      # tiny islands and Antarctica
            continue
        points = [number(round((x + 180) * 10)) + number(round((y + 90) * 10)) for x, y in simplify(ring)]
        outlines.append("".join(q for i, q in enumerate(points) if i == 0 or q != points[i - 1]))
outlines.sort(key=len, reverse=True)
text = "/".join(outlines)
print('// Made by Tools/coastline.py from Natural Earth data (public domain). Do not edit.\n')
print('let coastlineData = """')
for i in range(0, len(text), 160):
    print(text[i:i + 160] + ("\\" if i + 160 < len(text) else ""))
print('"""')
print(f"{len(outlines)} outlines, {sum(len(o) // 4 for o in outlines)} points, {len(text)} characters", file=sys.stderr)
