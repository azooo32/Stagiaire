// Fast ray picking for the 3D pen (viewer v5).
//
// The plain three.js raycast tests every triangle of a mesh. A bone has about
// 100k triangles, so one test costs several milliseconds on a phone, and the
// pen needs one per touch sample. Here the triangles of a mesh are put once
// in a uniform grid, and a ray only tests the triangles of the cells it walks
// through (3D DDA), nearest cell first.

import { Matrix4, Ray, Sphere, Vector3 } from 'three';

const MAX_CELLS = 64 * 64 * 64;

const inv = new Matrix4();
const localRay = new Ray();
const sphere = new Sphere();
const hitLocal = new Vector3();

export class MeshPicker {
  constructor(mesh) {
    const g = mesh.geometry;
    const pos = g.attributes.position;
    const nv = pos.count;
    // getX/Y/Z: quantized models (meshopt) store normalized integers.
    const p = new Float32Array(nv * 3);
    for (let i = 0; i < nv; i++) {
      p[i * 3] = pos.getX(i); p[i * 3 + 1] = pos.getY(i); p[i * 3 + 2] = pos.getZ(i);
    }
    const idx = g.index ? Uint32Array.from(g.index.array) : Uint32Array.from({ length: nv }, (_, i) => i);
    const nt = Math.floor(idx.length / 3);

    const min = [Infinity, Infinity, Infinity], max = [-Infinity, -Infinity, -Infinity];
    for (let i = 0; i < nv; i++) {
      for (let k = 0; k < 3; k++) {
        const v = p[i * 3 + k];
        if (v < min[k]) min[k] = v;
        if (v > max[k]) max[k] = v;
      }
    }
    const ext = [0, 1, 2].map((k) => Math.max(max[k] - min[k], 1e-9));
    // About 2 triangles per cell, and at most MAX_CELLS cells.
    const vol = ext[0] * ext[1] * ext[2];
    let cell = Math.cbrt(vol / Math.max(1, nt / 2));
    const dims = () => ext.map((e) => Math.max(1, Math.ceil(e / cell)));
    let d = dims();
    while (d[0] * d[1] * d[2] > MAX_CELLS) { cell *= 1.25; d = dims(); }

    // Cell lists in two flat arrays (count, then fill).
    const nc = d[0] * d[1] * d[2];
    const start = new Uint32Array(nc + 1);
    const span = (t, cb) => {
      const a = idx[t * 3] * 3, b = idx[t * 3 + 1] * 3, c = idx[t * 3 + 2] * 3;
      const lo = [0, 1, 2], hi = [0, 1, 2];
      for (let k = 0; k < 3; k++) {
        const mn = Math.min(p[a + k], p[b + k], p[c + k]);
        const mx = Math.max(p[a + k], p[b + k], p[c + k]);
        lo[k] = Math.min(d[k] - 1, Math.max(0, Math.floor((mn - min[k]) / cell)));
        hi[k] = Math.min(d[k] - 1, Math.max(0, Math.floor((mx - min[k]) / cell)));
      }
      for (let z = lo[2]; z <= hi[2]; z++) {
        for (let y = lo[1]; y <= hi[1]; y++) {
          for (let x = lo[0]; x <= hi[0]; x++) cb((z * d[1] + y) * d[0] + x);
        }
      }
    };
    for (let t = 0; t < nt; t++) span(t, (ci) => { start[ci + 1]++; });
    for (let i = 0; i < nc; i++) start[i + 1] += start[i];
    const fill = start.slice(0, nc);
    const tris = new Uint32Array(start[nc]);
    for (let t = 0; t < nt; t++) span(t, (ci) => { tris[fill[ci]++] = t; });

    Object.assign(this, { mesh, p, idx, min, cell, d, start, tris });
    this.stamp = new Uint32Array(nt);
    this.query = 0;
    if (!g.boundingSphere) g.computeBoundingSphere();
  }

  /** Nearest hit of a world ray: {distance, point, object} or null. */
  raycast(ray) {
    const m = this.mesh;
    sphere.copy(m.geometry.boundingSphere).applyMatrix4(m.matrixWorld);
    if (!ray.intersectsSphere(sphere)) return null;
    inv.copy(m.matrixWorld).invert();
    localRay.copy(ray).applyMatrix4(inv);
    const t = this._walk(localRay.origin, localRay.direction);
    if (t < 0) return null;
    hitLocal.copy(localRay.direction).multiplyScalar(t).add(localRay.origin);
    const point = hitLocal.clone().applyMatrix4(m.matrixWorld);
    return { distance: point.distanceTo(ray.origin), point, object: m };
  }

  /** Ray parameter of the nearest triangle hit in local space, or -1. */
  _walk(o, dir) {
    const { min, cell, d } = this;
    const O = [o.x, o.y, o.z], D = [dir.x, dir.y, dir.z];
    // Enter / leave the grid box.
    let t0 = 0, t1 = Infinity;
    for (let k = 0; k < 3; k++) {
      const lo = min[k], hi = min[k] + d[k] * cell;
      if (Math.abs(D[k]) < 1e-12) {
        if (O[k] < lo || O[k] > hi) return -1;
        continue;
      }
      let a = (lo - O[k]) / D[k], b = (hi - O[k]) / D[k];
      if (a > b) { const s = a; a = b; b = s; }
      t0 = Math.max(t0, a);
      t1 = Math.min(t1, b);
      if (t0 > t1) return -1;
    }
    const c = [0, 0, 0], step = [0, 0, 0], tMax = [0, 0, 0], tDelta = [0, 0, 0];
    for (let k = 0; k < 3; k++) {
      const x = O[k] + D[k] * t0;
      c[k] = Math.min(d[k] - 1, Math.max(0, Math.floor((x - min[k]) / cell)));
      if (D[k] > 0) {
        step[k] = 1;
        tMax[k] = (min[k] + (c[k] + 1) * cell - O[k]) / D[k];
        tDelta[k] = cell / D[k];
      } else if (D[k] < 0) {
        step[k] = -1;
        tMax[k] = (min[k] + c[k] * cell - O[k]) / D[k];
        tDelta[k] = -cell / D[k];
      } else {
        step[k] = 0;
        tMax[k] = Infinity;
        tDelta[k] = Infinity;
      }
    }
    const q = ++this.query;
    if (q === 0xffffffff) { this.stamp.fill(0); this.query = 1; }
    let best = Infinity;
    for (;;) {
      const ci = (c[2] * d[1] + c[1]) * d[0] + c[0];
      for (let i = this.start[ci], e = this.start[ci + 1]; i < e; i++) {
        const tri = this.tris[i];
        if (this.stamp[tri] === this.query) continue;
        this.stamp[tri] = this.query;
        const t = this._tri(tri, O, D);
        if (t >= 0 && t < best) best = t;
      }
      // The nearest hit is final once it lies before the exit of this cell.
      const exit = Math.min(tMax[0], tMax[1], tMax[2]);
      if (best <= exit || exit > t1) break;
      const k = tMax[0] === exit ? 0 : tMax[1] === exit ? 1 : 2;
      c[k] += step[k];
      if (c[k] < 0 || c[k] >= d[k]) break;
      tMax[k] += tDelta[k];
    }
    return best === Infinity ? -1 : best;
  }

  /** Möller–Trumbore, both faces; ray parameter or -1. */
  _tri(t, O, D) {
    const p = this.p, idx = this.idx;
    const a = idx[t * 3] * 3, b = idx[t * 3 + 1] * 3, c = idx[t * 3 + 2] * 3;
    const e1x = p[b] - p[a], e1y = p[b + 1] - p[a + 1], e1z = p[b + 2] - p[a + 2];
    const e2x = p[c] - p[a], e2y = p[c + 1] - p[a + 1], e2z = p[c + 2] - p[a + 2];
    const px = D[1] * e2z - D[2] * e2y, py = D[2] * e2x - D[0] * e2z, pz = D[0] * e2y - D[1] * e2x;
    const det = e1x * px + e1y * py + e1z * pz;
    if (Math.abs(det) < 1e-20) return -1;
    const f = 1 / det;
    const sx = O[0] - p[a], sy = O[1] - p[a + 1], sz = O[2] - p[a + 2];
    const u = f * (sx * px + sy * py + sz * pz);
    if (u < 0 || u > 1) return -1;
    const qx = sy * e1z - sz * e1y, qy = sz * e1x - sx * e1z, qz = sx * e1y - sy * e1x;
    const v = f * (D[0] * qx + D[1] * qy + D[2] * qz);
    if (v < 0 || u + v > 1) return -1;
    const tt = f * (e2x * qx + e2y * qy + e2z * qz);
    return tt > 1e-9 ? tt : -1;
  }
}
