"""Surface detail and landmark regions for export_pack.py (runs inside Blender).

bake_vertex_colors(): Z-Anatomy bones carry no textures; their look comes from the
  "Bone" / "Cartilage" materials and viewport shading. We bake that into COLOR_0:
  cartilage tint + ambient occlusion + cavity, so grooves, fossae and ridges read
  clearly even on a phone.

compute_regions(): one soft-edged surface area per landmark (the bone area the
  landmark names), as per-vertex weights 0..1 on the exported bone mesh:
    geo              geodesic disc around the anchor (optionally stretched along
                     the bone axis, e.g. grooves and the deltoid tuberosity)
    cartilage        the articular surface (cartilage faces) nearest the anchor
    cartilage_split  part of that articular surface closest to this landmark
                     among a group (capitulum / trochlea)
    border           bone strip along the edge of another landmark's cartilage
                     (anatomical neck = margin of the head)
    band             horizontal ring of bone at the anchor height (surgical neck)
  Overlaps are shared out so weights never sum above 1, the smaller (more
  specific) region first: a groove inside a tubercle disc keeps its own colour.

region_patch(): the faces touched by a region, lifted a fraction of a millimetre,
  with RGBA vertex colours = (bone shade, bone shade, bone shade, weight). The
  viewer tints them, so the region keeps the bone's detail and fades out at its
  border instead of stopping on triangle edges.

Coordinates are Blender world space (Z = superior) in metres.
"""

import heapq
import math

from mathutils import Vector
from mathutils.bvhtree import BVHTree
from mathutils.kdtree import KDTree


def _neighbors(n, tris):
    adj = [set() for _ in range(n)]
    for a, b, c in tris:
        adj[a].update((b, c))
        adj[b].update((a, c))
        adj[c].update((a, b))
    return [list(s) for s in adj]


def _fibonacci_dirs(count):
    dirs = []
    golden = math.pi * (3 - math.sqrt(5))
    for i in range(count):
        y = 1 - (i + 0.5) * 2 / count
        r = math.sqrt(max(0.0, 1 - y * y))
        t = golden * i
        dirs.append(Vector((math.cos(t) * r, y, math.sin(t) * r)))
    return dirs


def bake_vertex_colors(verts, normals, tris, mats, cartilage_index,
                       bone_rgb=(0.90, 0.86, 0.77), cart_rgb=(0.80, 0.86, 0.92),
                       rays=96, max_dist=0.026, return_shade=False):
    """Return per-vertex linear RGB tuples (and the grey shade factors when
    return_shade is set, used to keep the same detail on region patches)."""
    n = len(verts)
    bvh = BVHTree.FromPolygons(verts, tris)
    dirs = _fibonacci_dirs(rays)

    # Ambient occlusion (cosine weighted, distance attenuated).
    ao = [1.0] * n
    for i in range(n):
        p = verts[i]
        nr = normals[i]
        origin = p + nr * 0.0002
        occ = 0.0
        wsum = 0.0
        for d in dirs:
            c = d.dot(nr)
            if c <= 0.05:
                continue
            wsum += c
            hit = bvh.ray_cast(origin, d, max_dist)
            if hit[0] is not None:
                occ += c * (1.0 - hit[3] / max_dist)
        ao[i] = 1.0 - (occ / wsum if wsum else 0.0)

    # Cavity: how far the 1-ring sits above the tangent plane (concave > 0).
    adj = _neighbors(n, tris)
    cav = [0.0] * n
    for i in range(n):
        nb = adj[i]
        if not nb:
            continue
        c = Vector((0, 0, 0))
        el = 0.0
        for j in nb:
            c += verts[j]
            el += (verts[j] - verts[i]).length
        c /= len(nb)
        el /= len(nb)
        cav[i] = (c - verts[i]).dot(normals[i]) / max(el, 1e-6)
    # Smooth twice (finer meshes have noisier 1-rings), then normalise by the
    # 95th percentile.
    for _ in range(2):
        cav = [(cav[i] + sum(cav[j] for j in adj[i])) / (1 + len(adj[i])) for i in range(n)]
    s = sorted(abs(v) for v in cav)
    scale = s[int(len(s) * 0.95)] or 1.0
    cav = [max(-1.0, min(1.0, v / scale)) for v in cav]

    # Cartilage weight from adjacent faces.
    cnt = [0] * n
    car = [0] * n
    for (a, b, c), m in zip(tris, mats):
        for v in (a, b, c):
            cnt[v] += 1
            if m == cartilage_index:
                car[v] += 1

    out = []
    shades = []
    for i in range(n):
        w = car[i] / cnt[i] if cnt[i] else 0.0
        base = [bone_rgb[k] * (1 - w) + cart_rgb[k] * w for k in range(3)]
        shade = (0.34 + 0.66 * ao[i]) * (1.0 - 0.42 * max(cav[i], 0.0) + 0.10 * max(-cav[i], 0.0))
        shade = max(0.22, min(1.08, shade))
        out.append(tuple(round(min(1.0, b * shade), 4) for b in base))
        shades.append(min(1.0, shade))
    return (out, shades) if return_shade else out


def _dijkstra(adj, verts, sources, max_d, stretch=(1.0, 1.0, 1.0)):
    sx, sy, sz = stretch
    dist = {}
    heap = [(0.0, s) for s in sources]
    heapq.heapify(heap)
    while heap:
        d, v = heapq.heappop(heap)
        if v in dist:
            continue
        dist[v] = d
        pv = verts[v]
        for w in adj[v]:
            if w in dist:
                continue
            e = verts[w] - pv
            nd = d + math.sqrt((e.x * sx) ** 2 + (e.y * sy) ** 2 + (e.z * sz) ** 2)
            if nd <= max_d:
                heapq.heappush(heap, (nd, w))
    return dist


def _smooth_fall(d, inner, outer):
    """1 inside `inner`, 0 beyond `outer`, smoothstep between."""
    if d <= inner:
        return 1.0
    if d >= outer:
        return 0.0
    t = (outer - d) / (outer - inner)
    return t * t * (3 - 2 * t)


def _cartilage_components(tris, mats, cartilage_index):
    """Lists of face indices, one per connected cartilage surface."""
    parent = {}

    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    vert_owner = {}
    faces = [f for f, m in enumerate(mats) if m == cartilage_index]
    for f in faces:
        parent[f] = f
    for f in faces:
        for v in tris[f]:
            if v in vert_owner:
                a, b = find(f), find(vert_owner[v])
                if a != b:
                    parent[a] = b
            else:
                vert_owner[v] = f
    groups = {}
    for f in faces:
        groups.setdefault(find(f), []).append(f)
    return list(groups.values())


def compute_regions(landmarks_spec, anchors, verts, normals, tris, mats, cartilage_index, report):
    """landmarks_spec: pack landmark dicts (with optional "region").
    anchors: id -> world Vector (landmark point on the bone).
    Returns id -> {vertex index: weight 0..1}."""
    n = len(verts)
    adj = _neighbors(n, tris)
    kd = KDTree(n)
    for i, v in enumerate(verts):
        kd.insert(v, i)
    kd.balance()
    centroids = [(verts[a] + verts[b] + verts[c]) / 3 for a, b, c in tris]
    is_cart = [m == cartilage_index for m in mats]
    comps = _cartilage_components(tris, mats, cartilage_index)

    # Per vertex: number of adjacent faces and how many are bone (not cartilage).
    face_cnt = [0] * n
    bone_cnt = [0] * n
    for f, tri in enumerate(tris):
        for v in tri:
            face_cnt[v] += 1
            if not is_cart[f]:
                bone_cnt[v] += 1
    bone_frac = [bone_cnt[i] / face_cnt[i] if face_cnt[i] else 0.0 for i in range(n)]

    def comp_near(p):
        best, bd = None, None
        for comp in comps:
            d = min((centroids[f] - p).length for f in comp)
            if bd is None or d < bd:
                best, bd = comp, d
        return best

    def face_weights(faces):
        """Vertex weight = share of the vertex's faces that are in `faces`."""
        cnt = {}
        for f in faces:
            for v in tris[f]:
                cnt[v] = cnt.get(v, 0) + 1
        return {v: c / face_cnt[v] for v, c in cnt.items()}

    regions = {}
    cart_faces = {}
    # Cartilage-based regions first (borders depend on them).
    order = sorted(landmarks_spec,
                   key=lambda l: 0 if (l.get("region") or {}).get("type", "").startswith("cartilage") else 1)
    for lm in order:
        spec = lm.get("region")
        lid = lm["id"]
        if not spec or lid not in anchors:
            continue
        p = anchors[lid]
        t = spec.get("type", "geo")
        if t == "geo":
            r = spec["r"]
            src = kd.find(p)[1]
            d = _dijkstra(adj, verts, [src], r * 1.2, tuple(spec.get("stretch", (1, 1, 1))))
            allow_cart = spec.get("cartilage", False)
            w = {v: _smooth_fall(dv, r * 0.75, r * 1.2) * (1.0 if allow_cart else bone_frac[v])
                 for v, dv in d.items()}
        elif t == "cartilage":
            faces = list(comp_near(p) or [])
            cart_faces[lid] = faces
            w = face_weights(faces)
        elif t == "cartilage_split":
            comp = comp_near(p) or []
            group = [g for g in spec["group"] if g in anchors]
            faces = [f for f in comp
                     if min(group, key=lambda g: (anchors[g] - centroids[f]).length) == lid]
            cart_faces[lid] = faces
            w = face_weights(faces)
        elif t == "border":
            base = cart_faces.get(spec["of"]) or []
            base_v = {v for f in base for v in tris[f]}
            edge_v = [v for v in base_v if bone_cnt[v] > 0]
            width = spec.get("width", 0.005)
            d = _dijkstra(adj, verts, edge_v, width * 1.3)
            w = {v: _smooth_fall(dv, width * 0.7, width * 1.3) * bone_frac[v] for v, dv in d.items()}
        elif t == "band":
            src = kd.find(p)[1]
            d = _dijkstra(adj, verts, [src], spec.get("limit", 0.06))
            half = spec.get("half", 0.006)
            w = {v: _smooth_fall(abs(verts[v].z - p.z), half * 0.6, half * 1.4) * bone_frac[v] for v in d}
        else:
            report.append(f"region {lid}: unknown type {t}")
            continue
        regions[lid] = {v: x for v, x in w.items() if x > 0.002}

    # Share out overlaps: smaller regions first, each vertex's weights sum <= 1.
    taken = [0.0] * n
    for lid in sorted(regions, key=lambda k: sum(regions[k].values())):
        mine = {}
        for v, x in regions[lid].items():
            x2 = x * (1.0 - taken[v])
            if x2 > 0.002:
                mine[v] = x2
                taken[v] += x2
        regions[lid] = mine
    for lm in landmarks_spec:
        if lm["id"] in regions:
            spec = lm.get("region") or {}
            wv = regions[lm["id"]]
            full = sum(1 for x in wv.values() if x > 0.5)
            report.append(f"region {lm['id']}: {spec.get('type', 'geo')}, {len(wv)} verts ({full} > 0.5)")
    return regions


def region_patch(weights, verts, normals, tris, shades=None, lift=0.00015):
    """Faces touched by a region (any vertex weight > 0), lifted along the
    normals. Returns (verts, normals, tris, RGBA colours)."""
    remap = {}
    pv, pn, pt, pc = [], [], [], []
    for a, b, c in tris:
        wa, wb, wc = weights.get(a, 0.0), weights.get(b, 0.0), weights.get(c, 0.0)
        if max(wa, wb, wc) < 0.02:
            continue
        tri = []
        for v in (a, b, c):
            if v not in remap:
                remap[v] = len(pv)
                pv.append(verts[v] + normals[v] * lift)
                pn.append(normals[v])
                g = round(shades[v], 4) if shades is not None else 1.0
                pc.append((g, g, g, round(weights.get(v, 0.0), 4)))
            tri.append(remap[v])
        pt.append(tuple(tri))
    return pv, pn, pt, pc
