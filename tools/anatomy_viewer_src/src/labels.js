// HTML labels with leader lines. Two layouts:
//  - "atlas": labels in a left and a right column, sorted by height (wide views)
//  - "tags":  small pills next to the point (narrow inline boxes)
// Labels whose landmark faces away from the camera are hidden.

import { Vector3 } from 'three';

const SVG_NS = 'http://www.w3.org/2000/svg';

export class LabelLayer {
  constructor({ root, camera, getSize, lang, isFacing, centerX, onTapLabel }) {
    this.root = root;
    this.camera = camera;
    this.getSize = getSize;
    this.lang = lang || 'en';
    this.attVisible = false;
    this.isFacing = isFacing;
    this.centerX = centerX;
    this.onTapLabel = onTapLabel;
    this.visible = true;
    this.highlight = null;
    this.entries = [];
    this.svg = document.createElementNS(SVG_NS, 'svg');
    this.svg.setAttribute('class', 'label-lines');
    root.appendChild(this.svg);
    this.box = document.createElement('div');
    this.box.className = 'label-box';
    root.appendChild(this.box);
    this._v = new Vector3();
  }

  count() { return this.entries.length; }

  setModel(landmarks, ids, custom) {
    for (const e of this.entries) { e.el.remove(); e.line.remove(); e.dot.remove(); }
    this.entries = [];
    const pick = ids ? landmarks.filter((l) => ids.includes(l.id)) : landmarks;
    for (const l of pick) this._add({ id: l.id, pos: l.pos, nrm: l.nrm, name: l.name, landmark: l, att: l.att || null, color: l.color, regColor: l.regColor || null });
    for (const c of custom || []) {
      if (!c || !c.p) continue;
      this._add({ id: c.id || ('c' + this.entries.length), pos: new Vector3(c.p[0], c.p[1], c.p[2]), nrm: null, name: c.text || {}, custom: true });
    }
    this._renderText();
  }

  _add(e) {
    e.el = document.createElement('div');
    e.el.className = 'label' + (e.custom ? ' custom' : '') + (e.att ? ' att' : '');
    if (e.att && e.color) e.el.style.setProperty('--att', e.color);
    e.el.addEventListener('pointerup', (ev) => { ev.stopPropagation(); if (this.onTapLabel) this.onTapLabel(e.id); });
    e.el.addEventListener('pointerdown', (ev) => ev.stopPropagation());
    this.box.appendChild(e.el);
    e.line = document.createElementNS(SVG_NS, 'line');
    e.dot = document.createElementNS(SVG_NS, 'circle');
    e.dot.setAttribute('r', '2.6');
    if (e.att && e.color) e.dot.style.fill = e.color;
    this.svg.appendChild(e.line);
    this.svg.appendChild(e.dot);
    this.entries.push(e);
    this._applyRegion(e);
  }

  /**
   * Bone-part colours on landmark labels: null = every label that has a
   * region, [] = none, [id...] = only those.
   */
  setRegionColors(ids) {
    this.regionIds = ids;
    for (const e of this.entries) this._applyRegion(e);
  }

  _applyRegion(e) {
    if (e.att || !e.regColor) return;
    const ids = this.regionIds === undefined ? [] : this.regionIds;
    const on = ids === null || ids.includes(e.id);
    e.el.classList.toggle('att', on);
    if (on) e.el.style.setProperty('--att', e.regColor);
    else e.el.style.removeProperty('--att');
    e.dot.style.fill = on ? e.regColor : '';
  }

  _renderText() {
    const { w } = this.getSize();
    const showSecond = this.lang === 'ar' && w >= 380;
    for (const e of this.entries) {
      const n = e.name || {};
      const main = n[this.lang] || n.en || n.la || n.ar || e.id;
      const second = showSecond ? (n.en || '') : '';
      e.el.dir = this.lang === 'ar' ? 'rtl' : 'ltr';
      e.el.innerHTML = '';
      const a = document.createElement('span');
      a.className = 'l1';
      a.textContent = main;
      e.el.appendChild(a);
      if (second && second !== main) {
        const b = document.createElement('span');
        b.className = 'l2';
        b.textContent = second;
        e.el.appendChild(b);
      }
      e.el.classList.toggle('hl', e.id === this.highlight);
      e._measured = false;
    }
  }

  setLang(lang) { this.lang = lang; this._renderText(); }
  setVisible(v) { this.visible = !!v; this.root.style.display = this.visible ? '' : 'none'; }
  setAttVisible(v) { this.attVisible = !!v; }
  setHighlight(id) {
    this.highlight = id;
    for (const e of this.entries) e.el.classList.toggle('hl', e.id === id);
  }

  update() {
    if (!this.visible || !this.entries.length) return;
    const { w, h } = this.getSize();
    this.svg.setAttribute('width', w);
    this.svg.setAttribute('height', h);
    const tags = w < 300;
    this.root.classList.toggle('tags', tags);

    const shown = [];
    for (const e of this.entries) {
      const v = this._v.copy(e.pos).project(this.camera);
      const onScreen = v.z < 1 && v.x > -1.05 && v.x < 1.05 && v.y > -1.05 && v.y < 1.05;
      const facing = e.nrm ? this.isFacing(e) : true;
      e.sx = (v.x * 0.5 + 0.5) * w;
      e.sy = (-v.y * 0.5 + 0.5) * h;
      const layerOn = !e.att || this.attVisible;
      const show = layerOn && onScreen && (facing || e.id === this.highlight);
      e.show = show;
      if (!show) {
        e.el.style.display = 'none';
        e.line.style.display = 'none';
        e.dot.style.display = 'none';
        continue;
      }
      e.el.style.display = '';
      e.dot.style.display = '';
      e.line.style.display = '';
      if (!e._measured) {
        e.w = e.el.offsetWidth;
        e.h = e.el.offsetHeight;
        e._measured = true;
      }
      shown.push(e);
    }
    if (tags) this._layoutTags(shown, w, h);
    else this._layoutAtlas(shown, w, h);
  }

  _layoutTags(shown, w, h) {
    // Pill next to the point, outward from the model when there is room,
    // shifted down until it does not overlap an already placed pill.
    const cx = this.centerX ? this.centerX() : w / 2;
    shown.sort((a, b) => a.sy - b.sy);
    const placed = [];
    const hits = (x, y, e) => placed.some((r) => x < r.x + r.w + 2 && x + e.w + 2 > r.x && y < r.y + r.h + 2 && y + e.h + 2 > r.y);
    for (const e of shown) {
      const outwardRight = e.sx >= cx;
      const fitsRight = w - e.sx - 10 >= e.w;
      const fitsLeft = e.sx - 10 >= e.w;
      const sides = outwardRight ? [true, false] : [false, true];
      sides.sort((a, b) => ((a ? fitsRight : fitsLeft) ? 0 : 1) - ((b ? fitsRight : fitsLeft) ? 0 : 1));
      let best = null;
      for (const right of sides) {
        let x = right ? e.sx + 10 : e.sx - 10 - e.w;
        x = Math.max(2, Math.min(w - e.w - 2, x));
        for (let k = 0; k < 8; k++) {
          // Try offsets 0, -1, +1, -2, +2 ... pill heights from the point.
          const step = Math.ceil(k / 2) * (k % 2 ? -1 : 1);
          const y = Math.max(2, Math.min(h - e.h - 2, e.sy - e.h / 2 + step * (e.h + 2)));
          if (!hits(x, y, e)) { best = { x, y, right }; break; }
        }
        if (best) break;
      }
      if (!best) best = { x: Math.max(2, Math.min(w - e.w - 2, e.sx + 10)), y: Math.max(2, Math.min(h - e.h - 2, e.sy - e.h / 2)), right: true };
      placed.push({ x: best.x, y: best.y, w: e.w, h: e.h });
      this._place(e, best.x, best.y, best.right ? best.x : best.x + e.w, best.y + e.h / 2);
    }
  }

  _layoutAtlas(shown, w, h) {
    const cx = this.centerX ? this.centerX() : w / 2;
    const left = [], right = [];
    for (const e of shown) (e.sx < cx ? left : right).push(e);
    const pad = 8;
    const colW = Math.min(170, w * 0.3);
    const place = (list, isLeft) => {
      list.sort((a, b) => a.sy - b.sy);
      const ys = [];
      let prev = pad;
      for (const e of list) {
        const y = Math.max(e.sy - e.h / 2, prev);
        ys.push(y);
        prev = y + e.h + 4;
      }
      // Push back up when the column overflows the bottom.
      let limit = h - pad;
      for (let i = list.length - 1; i >= 0; i--) {
        if (ys[i] + list[i].h > limit) ys[i] = limit - list[i].h;
        limit = ys[i] - 4;
      }
      list.forEach((e, i) => {
        const y = Math.max(pad, ys[i]);
        const width = Math.min(e.w, colW);
        const x = isLeft ? pad + (colW - width) : w - pad - colW;
        const ax = isLeft ? pad + colW + 3 : w - pad - colW - 3;
        this._place(e, x, y, ax, y + e.h / 2);
      });
    };
    place(left, true);
    place(right, false);
  }

  _place(e, x, y, ax, ay) {
    e.el.style.transform = `translate(${x.toFixed(1)}px, ${y.toFixed(1)}px)`;
    e.line.setAttribute('x1', ax.toFixed(1));
    e.line.setAttribute('y1', ay.toFixed(1));
    e.line.setAttribute('x2', e.sx.toFixed(1));
    e.line.setAttribute('y2', e.sy.toFixed(1));
    e.dot.setAttribute('cx', e.sx.toFixed(1));
    e.dot.setAttribute('cy', e.sy.toFixed(1));
    const hl = e.id === this.highlight;
    e.line.setAttribute('class', hl ? 'hl' : '');
    e.dot.setAttribute('class', hl ? 'hl' : '');
  }
}
