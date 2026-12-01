"""Export one anatomy pack from the Z-Anatomy Startup.blend to a raw GLB + meta.json.

Run headless, with the .blend's embedded scripts disabled:

  blender -b --disable-autoexec --factory-startup Startup.blend \
      -P tools/anatomy_pipeline/export_pack.py -- \
      --pack tools/anatomy_pipeline/landmarks/humerus-left.json --out build/humerus-left

Output (in --out):
  model_raw.glb  one mesh per part, mesh/node names = part ids, Y-up, metres,
                 origin at the pack centre, anterior = +Z. Muscle attachment patches
                 (origins / insertions) are extra nodes named after their attachment id.
  meta.json      parts, landmarks (p, n, r, names, definitions), attachments, axes, bounds.
Then compress with compress.sh (gltf-transform meshopt).

A pack holds one bone (keys at the top, meta format 1) or several bones in "bones"
plus optional "layers": Z-Anatomy muscles, vessels (curves, exported as their beveled
tubes), nerves and ligaments, each its own node coloured by kind (meta format 2,
meta.parts[].kind / .layer and meta.layers).

Landmarks come from Z-Anatomy's label lines ("<label>.j"): a 2-vertex mesh whose
vertex closest to the bone is the anchor point. Labels exist on the right side only,
so for a left pack they are mirrored on X and snapped to the left bone surface.

Attachments come from the "2: Muscular insertions" collection: thin patch meshes
parented to the bone, named "<muscle>.<k><side>" where k = "o" (origin) or
"e" (insertion), e.g. "Deltoid muscle.el". They are exported with their own
modifiers (solidify + subsurf) and labelled at the bone point nearest their centre.
"""

import json
import os
import struct
import sys

import bpy
from mathutils import Vector
from mathutils.bvhtree import BVHTree

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import surface_detail  # noqa: E402  (sibling module, needs the path above)


def parse_args():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    args = {}
    i = 0
    while i < len(argv):
        if argv[i].startswith("--"):
            args[argv[i][2:]] = argv[i + 1]
            i += 2
        else:
            i += 1
    return args


def to_gltf(v):
    """Blender Z-up (x, y, z) -> glTF Y-up (x, z, -y)."""
    return Vector((v.x, v.z, -v.y))


def evaluated_world_mesh(obj, subdiv_levels=0):
    """Return (world_verts, world_vertex_normals, triangles, triangle_material_indices)."""
    tmp = None
    target = obj
    if subdiv_levels > 0:
        tmp = obj.copy()
        tmp.data = obj.data.copy()
        bpy.context.scene.collection.objects.link(tmp)
        tmp.matrix_world = obj.matrix_world.copy()
        mod = tmp.modifiers.new("export_subsurf", "SUBSURF")
        mod.levels = subdiv_levels
        mod.render_levels = subdiv_levels
        target = tmp
    dg = bpy.context.evaluated_depsgraph_get()
    ev = target.evaluated_get(dg)
    me = ev.to_mesh()
    mw = ev.matrix_world.copy()
    nmat = mw.to_3x3().inverted().transposed()
    verts = [mw @ v.co for v in me.vertices]
    normals = [(nmat @ v.normal).normalized() for v in me.vertices]
    me.calc_loop_triangles()
    tris = [tuple(t.vertices) for t in me.loop_triangles]
    mats = [t.material_index for t in me.loop_triangles]
    if mw.determinant() < 0:
        # Mirrored object (negative scale, e.g. Z-Anatomy ".l" parts): world-space
        # winding is reversed, so flip it to keep faces pointing outward.
        tris = [(a, c, b) for (a, b, c) in tris]
    ev.to_mesh_clear()
    if tmp is not None:
        bpy.data.objects.remove(tmp, do_unlink=True)
    return verts, normals, tris, mats


def line_anchor(label_name, bvh_side):
    """World position of the anchor end of the Z-Anatomy label line."""
    line = bpy.data.objects.get(label_name + ".j")
    if line is None or line.type != "MESH":
        return None
    dg = bpy.context.evaluated_depsgraph_get()
    ev = line.evaluated_get(dg)
    me = ev.to_mesh()
    pts = [ev.matrix_world @ v.co for v in me.vertices]
    ev.to_mesh_clear()
    if not pts:
        return None
    best = None
    for p in pts:
        hit = bvh_side.find_nearest(p)
        if hit[0] is None:
            continue
        if best is None or hit[3] < best[1]:
            best = (p, hit[3])
    return best[0] if best else None


def write_glb(path, meshes):
    """meshes: list of dicts {name, positions, normals, indices, color}; one node each."""

    def pad4(b, fill=b"\x00"):
        return b + fill * ((4 - len(b) % 4) % 4)

    binary = b""
    buffer_views, accessors, gl_meshes, nodes, materials = [], [], [], [], []
    for mi, m in enumerate(meshes):
        positions, normals, indices = m["positions"], m["normals"], m["indices"]
        colors = m.get("colors")
        pos_bytes = b"".join(struct.pack("<3f", *p) for p in positions)
        nrm_bytes = b"".join(struct.pack("<3f", *n) for n in normals)
        use32 = len(positions) > 65535
        idx_fmt = "<I" if use32 else "<H"
        idx_bytes = b"".join(struct.pack(idx_fmt, i) for tri in indices for i in tri)
        base = len(accessors)
        for raw, target in ((pos_bytes, 34962), (nrm_bytes, 34962), (idx_bytes, 34963)):
            buffer_views.append({"buffer": 0, "byteOffset": len(binary), "byteLength": len(raw),
                                 "target": target})
            binary += pad4(raw)
        mins = [min(p[i] for p in positions) for i in range(3)]
        maxs = [max(p[i] for p in positions) for i in range(3)]
        accessors += [
            {"bufferView": base, "componentType": 5126, "count": len(positions), "type": "VEC3",
             "min": mins, "max": maxs},
            {"bufferView": base + 1, "componentType": 5126, "count": len(normals), "type": "VEC3"},
            {"bufferView": base + 2, "componentType": 5125 if use32 else 5123,
             "count": len(indices) * 3, "type": "SCALAR"},
        ]
        attributes = {"POSITION": base, "NORMAL": base + 1}
        if colors:
            ncomp = len(colors[0])  # 3 = RGB, 4 = RGBA (region patches: alpha = weight)
            col_bytes = b"".join(struct.pack("<%df" % ncomp, *c) for c in colors)
            buffer_views.append({"buffer": 0, "byteOffset": len(binary), "byteLength": len(col_bytes),
                                 "target": 34962})
            binary += pad4(col_bytes)
            attributes["COLOR_0"] = len(accessors)
            accessors.append({"bufferView": len(buffer_views) - 1, "componentType": 5126,
                              "count": len(colors), "type": "VEC%d" % ncomp})
        materials.append({"name": m.get("material", m["name"]), "pbrMetallicRoughness": {
            "baseColorFactor": m["color"], "metallicFactor": 0.0, "roughnessFactor": 0.72}})
        gl_meshes.append({"name": m["name"], "primitives": [{
            "attributes": attributes, "indices": base + 2, "material": mi}]})
        nodes.append({"mesh": mi, "name": m["name"]})

    gltf = {
        "asset": {"version": "2.0", "generator": "stagiaire export_pack.py"},
        "scene": 0,
        "scenes": [{"nodes": list(range(len(nodes)))}],
        "nodes": nodes,
        "meshes": gl_meshes,
        "materials": materials,
        "buffers": [{"byteLength": len(binary)}],
        "bufferViews": buffer_views,
        "accessors": accessors,
    }
    js = pad4(json.dumps(gltf, separators=(",", ":")).encode("utf-8"), b" ")
    total = 12 + 8 + len(js) + 8 + len(binary)
    with open(path, "wb") as f:
        f.write(struct.pack("<III", 0x46546C67, 2, total))
        f.write(struct.pack("<II", len(js), 0x4E4F534A))
        f.write(js)
        f.write(struct.pack("<II", len(binary), 0x004E4942))
        f.write(binary)


# Layer objects (muscles, vessels, nerves, ligaments): base colour (linear RGB) per kind, and
# the colour of faces whose material is "Tendon" (muscles) in Z-Anatomy.
LAYER_RGB = {
    "muscle": (0.56, 0.12, 0.10),
    "artery": (0.74, 0.07, 0.06),
    "vein": (0.10, 0.20, 0.62),
    "nerve": (0.90, 0.76, 0.22),
    "ligament": (0.78, 0.76, 0.60),
    "bone": (0.82, 0.60, 0.38),
}
TENDON_RGB = (0.86, 0.83, 0.74)


def material_index(obj, prefix):
    return next((i for i, slot in enumerate(obj.material_slots)
                 if slot.material and slot.material.name.lower().startswith(prefix)), -1)


def main():
    args = parse_args()
    pack = json.load(open(args["pack"], encoding="utf-8"))
    out_dir = args["out"]
    os.makedirs(out_dir, exist_ok=True)

    # A pack is either one bone (keys at the top, format 1) or several bones in "bones"
    # plus optional "layers" (muscles, vessels, nerves, ligaments shown with the bones).
    multi = "bones" in pack or bool(pack.get("layers"))
    bones = pack.get("bones") or [pack]
    report = []

    geo = []
    for b in bones:
        src = bpy.data.objects[b["source_object"]]
        verts, normals, tris, tri_mats = evaluated_world_mesh(src, b.get("subdivision_levels", 0))
        geo.append({"verts": verts, "normals": normals, "tris": tris, "mats": tri_mats,
                    "cart": material_index(src, "cartilage")})
    layer_geo = []
    for L in pack.get("layers") or []:
        o = bpy.data.objects.get(L["source_object"])
        if o is None or o.type not in ("MESH", "CURVE"):
            report.append(f"MISSING layer object {L['source_object']}")
            continue
        v, n, t, m = evaluated_world_mesh(o, L.get("subdivision_levels", 0))
        if not t:
            report.append(f"SKIP layer {L['source_object']} (no faces)")
            continue
        layer_geo.append((L, v, n, t, m, material_index(o, "tendon")))

    every = [v for g in geo for v in g["verts"]] + [v for lg in layer_geo for v in lg[1]]
    lo = Vector((min(v.x for v in every), min(v.y for v in every), min(v.z for v in every)))
    hi = Vector((max(v.x for v in every), max(v.y for v in every), max(v.z for v in every)))
    center = (lo + hi) / 2

    landmarks = []
    attachments = []
    glb_meshes = []
    used_att_ids = set()
    for b, g in zip(bones, geo):
        verts, normals, tris, tri_mats, cart_index = g["verts"], g["normals"], g["tris"], g["mats"], g["cart"]
        bvh_pack = BVHTree.FromPolygons(verts, tris)
        side_obj = bpy.data.objects[b["label_parent"]]
        sv, _, st, _ = evaluated_world_mesh(side_obj, 0)
        bvh_side = BVHTree.FromPolygons(sv, st)

        bone_landmarks = []
        anchors = {}
        for lm in b["landmarks"]:
            a = line_anchor(lm["label"], bvh_side)
            if a is None:
                report.append(f"MISSING line for {lm['id']} ({lm['label']})")
                continue
            if b.get("mirror_labels_x"):
                a = Vector((-a.x, a.y, a.z))
            p, n, _, dist = bvh_pack.find_nearest(a)
            anchors[lm["id"]] = p
            report.append(f"{lm['id']}: snap distance {dist * 1000:.2f} mm")
            pg = to_gltf(p - center)
            ng = to_gltf(n).normalized()
            bone_landmarks.append({
                "id": lm["id"], "part": b["part_id"],
                "p": [round(c, 5) for c in pg], "n": [round(c, 4) for c in ng],
                "r": lm.get("r", 0.008), "name": lm["name"], "def": lm.get("def", {}),
            })

        positions = [tuple(round(c, 6) for c in to_gltf(v - center)) for v in verts]
        gl_normals = [tuple(to_gltf(n).normalized()) for n in normals]
        colors = shades = None
        if pack.get("bake_shading", True):
            colors, shades = surface_detail.bake_vertex_colors(
                verts, normals, tris, tri_mats, cart_index,
                bone_rgb=tuple(b.get("bone_rgb", pack.get("bone_rgb", (0.90, 0.86, 0.77)))),
                cart_rgb=tuple(b.get("cartilage_rgb", pack.get("cartilage_rgb", (0.80, 0.86, 0.92)))),
                return_shade=True)
            report.append(f"baked vertex shading (cartilage material index {cart_index})")
        glb_meshes.append({"name": b["part_id"], "material": "bone", "positions": positions,
                           "normals": gl_normals, "indices": tris, "colors": colors,
                           "color": [1.0, 1.0, 1.0, 1.0] if colors else [0.90, 0.86, 0.77, 1.0]})

        # Landmark regions: the bone area each landmark names (highlighted on tap).
        regions = surface_detail.compute_regions(b["landmarks"], anchors, verts, normals, tris,
                                                 tri_mats, cart_index, report)
        for lmk in bone_landmarks:
            weights = regions.get(lmk["id"])
            if not weights:
                continue
            rv, rn, rt, rc = surface_detail.region_patch(weights, verts, normals, tris, shades)
            node = "reg_" + lmk["id"]
            glb_meshes.append({
                "name": node, "material": "region",
                "positions": [tuple(round(x, 6) for x in to_gltf(v - center)) for v in rv],
                "normals": [tuple(to_gltf(nv).normalized()) for nv in rn],
                "indices": rt, "colors": rc, "color": [1.0, 1.0, 1.0, 1.0],
            })
            lmk["region"] = node
        landmarks += bone_landmarks

        # Muscle attachments (origins / insertions).
        att_cfg = b.get("attachments")
        if att_cfg:
            kinds = att_cfg.get("kinds", {"o": "origin", "e": "insertion"})
            info = att_cfg.get("info", {})
            coll = bpy.data.collections.get(att_cfg["collection"])
            objs = sorted((o for o in (coll.all_objects if coll else [])
                           if o.type == "MESH" and o.parent is not None
                           and o.parent.name == att_cfg["parent"]), key=lambda o: o.name)
            for o in objs:
                base, _, code = o.name.rpartition(".")
                kind = kinds.get(code[:1])
                if not base or kind is None:
                    report.append(f"SKIP attachment {o.name} (unknown suffix)")
                    continue
                meta_info = info.get(base, {})
                att_id = meta_info.get("id") or base.lower().replace(" muscle", "").replace(" ", "_")
                att_id = f"{att_id}_{'o' if kind == 'origin' else 'i'}"
                if att_id in used_att_ids:
                    # Same muscle on two bones of one model (deltoid on clavicle and scapula).
                    att_id = f"{att_id}_{b['part_id']}"
                used_att_ids.add(att_id)
                av, an, at, _ = evaluated_world_mesh(o, 0)
                if not at:
                    report.append(f"SKIP attachment {o.name} (no faces)")
                    continue
                c = Vector((0, 0, 0))
                for v in av:
                    c += v
                c /= len(av)
                bp, bn, _, dist = bvh_pack.find_nearest(c)
                radius = max((v - c).length for v in av)
                report.append(f"att {att_id}: {o.name}, {len(at)} tris, centre->bone {dist * 1000:.2f} mm,"
                              f" radius {radius * 1000:.1f} mm")
                glb_meshes.append({
                    "name": att_id, "material": kind,
                    "positions": [tuple(round(x, 6) for x in to_gltf(v - center)) for v in av],
                    "normals": [tuple(to_gltf(n).normalized()) for n in an],
                    "indices": at,
                    "color": [0.17, 0.27, 0.79, 1.0] if kind == "origin" else [0.83, 0.16, 0.16, 1.0],
                })
                name = meta_info.get("name") or {"en": base.replace(" muscle", "")}
                attachments.append({
                    "id": att_id, "kind": kind, "node": att_id, "part": b["part_id"],
                    "source": o.name,
                    "p": [round(x, 5) for x in to_gltf(bp - center)],
                    "n": [round(x, 4) for x in to_gltf(bn).normalized()],
                    "r": round(min(max(radius * 0.6, 0.004), 0.02), 4),
                    "name": name, "def": meta_info.get("def", {}),
                })

    # Layer objects: one mesh each, named by its part id, coloured by kind with light shading.
    layer_parts = []
    layer_tris = 0
    for L, v, n, t, m, tendon in layer_geo:
        kind = L.get("kind", "muscle")
        rgb = tuple(L.get("rgb") or LAYER_RGB.get(kind, LAYER_RGB["muscle"]))
        colors = surface_detail.bake_vertex_colors(v, n, t, m, tendon, bone_rgb=rgb, cart_rgb=TENDON_RGB,
                                                   rays=24, max_dist=0.02)
        glb_meshes.append({
            "name": L["part_id"], "material": kind,
            "positions": [tuple(round(x, 6) for x in to_gltf(p - center)) for p in v],
            "normals": [tuple(to_gltf(nv).normalized()) for nv in n],
            "indices": t, "colors": colors, "color": [1.0, 1.0, 1.0, 1.0],
        })
        layer_tris += len(t)
        layer_parts.append({"id": L["part_id"], "name": L.get("part_name") or {"en": L["source_object"]},
                            "kind": kind, "layer": L.get("layer") or kind, "source": L["source_object"],
                            **({"def": L["def"]} if L.get("def") else {})})
        report.append(f"layer {L['part_id']}: {L['source_object']} ({kind}), {len(t)} tris")

    write_glb(os.path.join(out_dir, "model_raw.glb"), glb_meshes)

    size = to_gltf(hi - lo)
    side = pack.get("side", "left")
    if multi:
        parts = [{"id": b["part_id"], "name": b["part_name"], "kind": "bone", "layer": "bones"} for b in bones]
        parts += layer_parts
    else:
        parts = [{"id": pack["part_id"], "name": pack["part_name"]}]
    meta = {
        "format": 2 if multi else 1,
        "slug": pack["slug"],
        "version": pack["version"],
        "units": "m",
        "up": "y",
        # Anatomical directions in model space (anatomical position).
        "axes": {
            "anterior": [0, 0, 1],
            "superior": [0, 1, 0],
            "lateral": [1, 0, 0] if side == "left" else [-1, 0, 0],
        },
        "bounds": {"size": [round(abs(c), 5) for c in size],
                   "radius": round((hi - lo).length / 2, 5)},
        "parts": parts,
        "landmarks": landmarks,
        "attachments": attachments,
        "triangles": sum(len(m["indices"]) for m in glb_meshes),
        "vertices": sum(len(g["verts"]) for g in geo),
    }
    if multi:
        groups = {}
        for p in parts:
            groups.setdefault(p["layer"], []).append(p["id"])
        meta["layers"] = [{"id": k, "parts": v} for k, v in groups.items()]
    with open(os.path.join(out_dir, "meta.json"), "w", encoding="utf-8") as f:
        json.dump(meta, f, ensure_ascii=False, indent=1)
    bone_v = sum(len(g["verts"]) for g in geo)
    bone_t = sum(len(g["tris"]) for g in geo)
    with open(os.path.join(out_dir, "export_report.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(report) + f"\nvertices {bone_v} triangles {bone_t}"
                + (f"\nlayer triangles {layer_tris}" if layer_geo else "") + "\n")
    print("@@EXPORT_DONE", bone_v, bone_t, len(landmarks), len(attachments))


main()
