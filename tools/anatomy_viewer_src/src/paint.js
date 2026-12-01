// 3D pen: strokes painted onto the model surface (viewer v4).
//
// Each painted mesh gets a "paint skin": a second mesh that shares the
// source geometry (positions, normals, index) but has its own RGBA vertex
// colours, alpha 0 where nothing is painted. A stroke colours the vertices
// within its radius with a soft edge, so lines look smooth on the bone.
//
// Strokes are plain data, so they can be saved, synced to a lecture and
// replayed: {id, m: mesh key, c: '#rrggbb', o: opacity, r: radius (world),
// p: [[x, y, z], ...] world points, d: [ms since the stroke start, ...]}.
// `d` (one value per point) lets a lecture replay draw the stroke at the
// speed it was written; strokes without it are shown whole.

import { BufferAttribute, BufferGeometry, Color, Matrix4, Mesh, MeshStandardMaterial, Vector3 } from 'three';

const tmp = new Vector3();
const tmpColor = new Color();

export class PaintLayer {
  constructor({ onChange }) {
    this.onChange = onChange || (() => {});
    this.meshes = new Map(); // key -> source mesh
    this.skins = new Map();  // key -> { skin, colors, grid, cell, inv, scale }
    this.strokes = [];
  }

  /** Source meshes of the loaded model, keyed "partId#n" (stable per GLB). */
  setModel(meshes, keyOf) {
    this.clearSkins();
    this.meshes = new Map();
    for (const m of meshes) this.meshes.set(keyOf(m), m);
    this.strokes = [];
  }

  clearSkins() {
    for (const s of this.skins.values()) {
      if (s.skin.parent) s.skin.parent.remove(s.skin);
      s.skin.geometry.dispose();
      s.skin.material.dispose();
    }
    this.skins.clear();
  }

  keyOfMesh(mesh) {
    for (const [k, m] of this.meshes) if (m === mesh) return k;
    return null;
  }

  _skin(key) {
    let s = this.skins.get(key);
    if (s) return s;
    const src = this.meshes.get(key);
    if (!src) return null;
    // Coarse meshes (muscles, vessels) are split until vertices are about
    // 0.8 mm apart, so even a thin line looks smooth.
    const geo = densify(src.geometry, 0.0008 / (src.matrixWorld.getMaxScaleOnAxis() || 1));
    const pos = geo.attributes.position;
    const colors = new Float32Array(pos.count * 4);
    const colorAttr = new BufferAttribute(colors, 4);
    geo.setAttribute('color', colorAttr);
    const mat = new MeshStandardMaterial({
      color: 0xffffff, vertexColors: true, transparent: true, depthWrite: false,
      roughness: 0.55, metalness: 0,
      polygonOffset: true, polygonOffsetFactor: -3, polygonOffsetUnits: -6,
    });
    const skin = new Mesh(geo, mat);
    skin.name = '__paint';
    skin.renderOrder = 3;
    skin.raycast = () => {}; // never picked
    src.add(skin);
    // Vertex grid for radius queries (cell ~ a typical brush).
    src.updateMatrixWorld(true);
    const inv = new Matrix4().copy(src.matrixWorld).invert();
    const scale = src.matrixWorld.getMaxScaleOnAxis() || 1;
    geo.computeBoundingSphere();
    const cell = Math.max(geo.boundingSphere.radius * 0.02, 1e-5);
    const grid = new Map();
    const a = pos.array, n = pos.count, st = pos.itemSize;
    for (let i = 0; i < n; i++) {
      const k = cellKey(Math.floor(a[i * st] / cell), Math.floor(a[i * st + 1] / cell), Math.floor(a[i * st + 2] / cell));
      let list = grid.get(k);
      if (!list) grid.set(k, list = []);
      list.push(i);
    }
    // full: the whole colour buffer must go to the GPU (new skin, clear,
    // repaint). Otherwise a live stroke uploads only the vertices it changed.
    s = { skin, colors, grid, cell, inv, scale, src, full: true };
    colorAttr.onUpload(() => { s.full = false; });
    this.skins.set(key, s);
    return s;
  }

  /** Marks the whole colour buffer of a skin for upload. */
  _uploadAll(s) {
    const attr = s.skin.geometry.attributes.color;
    attr.clearUpdateRanges();
    s.full = true;
    attr.needsUpdate = true;
  }

  /** Visible only with its source mesh (layers / steps hide parts). */
  syncVisibility() {
    for (const s of this.skins.values()) s.skin.visible = s.src.visible;
  }

  /** Paints one dab: vertices within r of world point p. */
  _dab(s, p, r, col, opacity) {
    const lp = tmp.copy(p).applyMatrix4(s.inv);
    const lr = r / s.scale;
    const pos = s.skin.geometry.attributes.position;
    const a = pos.array, st = pos.itemSize;
    const c = s.colors;
    const cx = Math.floor(lp.x / s.cell), cy = Math.floor(lp.y / s.cell), cz = Math.floor(lp.z / s.cell);
    const span = Math.ceil(lr / s.cell);
    const r2 = lr * lr;
    for (let x = cx - span; x <= cx + span; x++) {
      for (let y = cy - span; y <= cy + span; y++) {
        for (let z = cz - span; z <= cz + span; z++) {
          const list = s.grid.get(cellKey(x, y, z));
          if (!list) continue;
          for (const i of list) {
            const dx = a[i * st] - lp.x, dy = a[i * st + 1] - lp.y, dz = a[i * st + 2] - lp.z;
            const d2 = dx * dx + dy * dy + dz * dz;
            if (d2 > r2) continue;
            // Soft edge: full colour in the inner 55%, fading to 0 at r.
            const t = Math.sqrt(d2) / lr;
            const w = t < 0.55 ? 1 : 1 - smooth((t - 0.55) / 0.45);
            const aNew = w * opacity;
            const o = i * 4;
            const aOld = c[o + 3];
            if (aNew <= 0.002) continue;
            // Mix towards the new colour by its weight; keep the strongest alpha.
            const k = aNew / Math.max(aNew, aOld + aNew * (1 - aOld));
            c[o] += (col.r - c[o]) * k;
            c[o + 1] += (col.g - c[o + 1]) * k;
            c[o + 2] += (col.b - c[o + 2]) * k;
            c[o + 3] = Math.max(aOld, aNew);
            if (i < this._lo) this._lo = i;
            if (i > this._hi) this._hi = i;
          }
        }
      }
    }
  }

  /** Applies points [from..] of a stroke, filling gaps between them. */
  _apply(st, from = 0) {
    const s = this._skin(st.m);
    if (!s) return;
    const col = tmpColor.set(st.c || '#e53935');
    const lin = { r: col.r, g: col.g, b: col.b };
    const pts = st.p;
    const step = Math.max(st.r * 0.35, 1e-5);
    const a = new Vector3(), b = new Vector3(), q = new Vector3();
    this._lo = Infinity;
    this._hi = -1;
    for (let i = Math.max(0, from); i < pts.length; i++) {
      b.fromArray(pts[i]);
      if (i === 0) { this._dab(s, b, st.r, lin, st.o ?? 1); continue; }
      a.fromArray(pts[i - 1]);
      const len = a.distanceTo(b);
      const n = Math.max(1, Math.ceil(len / step));
      for (let k = 1; k <= n; k++) this._dab(s, q.copy(a).lerp(b, k / n), st.r, lin, st.o ?? 1);
    }
    if (this._hi < this._lo) return;
    const attr = s.skin.geometry.attributes.color;
    if (!s.full) attr.addUpdateRange(this._lo * 4, (this._hi - this._lo + 1) * 4);
    attr.needsUpdate = true;
  }

  has(id) {
    return this.strokes.some((s) => s.id === id);
  }

  add(st) {
    if (!st || !Array.isArray(st.p) || !st.p.length || !this.meshes.has(st.m)) return false;
    if (st.id && this.has(st.id)) return false;
    this.strokes.push(st);
    this._apply(st);
    this.syncVisibility();
    return true;
  }

  /** Live stroke: extend with new points (already pushed to st.p). */
  extend(st, from) {
    this._apply(st, from);
  }

  /** Starts a stroke that grows with extend(); false = unknown mesh. */
  begin(st) {
    if (!st || !this.meshes.has(st.m)) return false;
    this.strokes.push(st);
    this._skin(st.m);
    this.syncVisibility();
    return true;
  }

  /** Removes strokes passing within r of world point p; returns their ids. */
  eraseAt(p, r) {
    const gone = [];
    const r2 = r * r;
    this.strokes = this.strokes.filter((st) => {
      const hit = st.p.some((q) => {
        const dx = q[0] - p.x, dy = q[1] - p.y, dz = q[2] - p.z;
        return dx * dx + dy * dy + dz * dz <= r2 + st.r * st.r;
      });
      if (hit) gone.push(st);
      return !hit;
    });
    if (gone.length) this._repaint(new Set(gone.map((s) => s.m)));
    return gone.map((s) => s.id);
  }

  removeIds(ids) {
    const set = new Set(ids || []);
    const gone = this.strokes.filter((s) => set.has(s.id));
    if (!gone.length) return;
    this.strokes = this.strokes.filter((s) => !set.has(s.id));
    this._repaint(new Set(gone.map((s) => s.m)));
  }

  clear() {
    this.strokes = [];
    for (const s of this.skins.values()) {
      s.colors.fill(0);
      this._uploadAll(s);
    }
  }

  _repaint(keys) {
    for (const k of keys) {
      const s = this.skins.get(k);
      if (!s) continue;
      s.colors.fill(0);
      this._uploadAll(s);
    }
    for (const st of this.strokes) if (keys.has(st.m)) this._apply(st);
  }
}

/**
 * Copy of a geometry with every triangle split in 4 (shared edge midpoints,
 * no cracks) until the mean edge is below `target` (local units). Positions
 * and normals only; at most ~400k vertices.
 */
function densify(g, target) {
  // getX/Y/Z: quantized models (meshopt) store normalized integers.
  const flat = (attr) => {
    const out = new Array(attr.count * 3);
    for (let i = 0; i < attr.count; i++) {
      out[i * 3] = attr.getX(i); out[i * 3 + 1] = attr.getY(i); out[i * 3 + 2] = attr.getZ(i);
    }
    return out;
  };
  let pos = flat(g.attributes.position);
  let nrm = g.attributes.normal ? flat(g.attributes.normal) : null;
  let idx = g.index ? Array.from(g.index.array) : [...Array(pos.length / 3).keys()];
  const edge = () => {
    let sum = 0, n = 0;
    const step = Math.max(3, Math.floor(idx.length / 3 / 400) * 3);
    for (let t = 0; t + 2 < idx.length; t += step) {
      const a = idx[t] * 3, b = idx[t + 1] * 3;
      sum += Math.hypot(pos[a] - pos[b], pos[a + 1] - pos[b + 1], pos[a + 2] - pos[b + 2]);
      n++;
    }
    return n ? sum / n : 0;
  };
  for (let level = 0; level < 3; level++) {
    if (edge() <= target || pos.length / 3 * 4 > 400000) break;
    const mid = new Map();
    const out = [];
    const midpoint = (i, j) => {
      const k = i < j ? i * 4194304 + j : j * 4194304 + i;
      let m = mid.get(k);
      if (m !== undefined) return m;
      m = pos.length / 3;
      pos.push((pos[i * 3] + pos[j * 3]) / 2, (pos[i * 3 + 1] + pos[j * 3 + 1]) / 2, (pos[i * 3 + 2] + pos[j * 3 + 2]) / 2);
      if (nrm) {
        const x = nrm[i * 3] + nrm[j * 3], y = nrm[i * 3 + 1] + nrm[j * 3 + 1], z = nrm[i * 3 + 2] + nrm[j * 3 + 2];
        const l = Math.hypot(x, y, z) || 1;
        nrm.push(x / l, y / l, z / l);
      }
      mid.set(k, m);
      return m;
    };
    for (let t = 0; t + 2 < idx.length; t += 3) {
      const a = idx[t], b = idx[t + 1], c = idx[t + 2];
      const ab = midpoint(a, b), bc = midpoint(b, c), ca = midpoint(c, a);
      out.push(a, ab, ca, ab, b, bc, ca, bc, c, ab, bc, ca);
    }
    idx = out;
  }
  const geo = new BufferGeometry();
  geo.setAttribute('position', new BufferAttribute(new Float32Array(pos), 3));
  if (nrm) geo.setAttribute('normal', new BufferAttribute(new Float32Array(nrm), 3));
  else geo.computeVertexNormals();
  const n = pos.length / 3;
  geo.setIndex(new BufferAttribute(n > 65535 ? new Uint32Array(idx) : new Uint16Array(idx), 1));
  return geo;
}

function cellKey(x, y, z) {
  // Integer cell coordinates packed in one number (collisions only cost a
  // few extra distance checks).
  return ((x * 73856093) ^ (y * 19349663) ^ (z * 83492791)) | 0;
}

function smooth(t) {
  const x = Math.min(1, Math.max(0, t));
  return x * x * (3 - 2 * x);
}
