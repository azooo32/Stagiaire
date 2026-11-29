// Anatomy 3D viewer, bundled into assets/anatomy_viewer/index.html.
// One instance lives in one WebView per PDF screen. Flutter drives it with
// viewer.cmd({...}) / viewer.chunk(...); it answers through the
// "AnatomyBridge" JavaScript channel (see PLAN.md section 7).

import {
  WebGLRenderer, Scene, PerspectiveCamera, HemisphereLight, DirectionalLight,
  Vector3, Vector2, Raycaster, Plane, Box3, Color, Spherical, MathUtils,
  FrontSide, DoubleSide, Mesh, SphereGeometry, MeshBasicMaterial, MeshStandardMaterial,
} from 'three';
import { GLTFLoader } from 'three/examples/jsm/loaders/GLTFLoader.js';
import { MeshoptDecoder } from 'three/examples/jsm/libs/meshopt_decoder.module.js';
import { OrbitControls } from 'three/examples/jsm/controls/OrbitControls.js';
import { createUI } from './ui.js';
import { LabelLayer } from './labels.js';

const VIEWER_VERSION = 3;

// Origin / insertion patch colours (same convention as the lecture figures:
// origins blue, insertions red). A widget can override them in config.
const ATT_COLORS = { origin: '#2b45c9', insertion: '#d42a2a' };

// Bone-part (landmark region) colours, given in landmark order so neighbours
// differ. A widget can override single ones with config.region_colors {id: hex}.
const REGION_PALETTE = [
  '#e8a33d', '#d9622b', '#b8487a', '#3e9b4f', '#1f9c9a', '#7b4fd0', '#d6457a', '#2f8fd8',
  '#e3c22e', '#8cbf3f', '#6a5acd', '#f07c5a', '#3d5fb8', '#2fae7a', '#c46a2a',
];

// ── Bridge ─────────────────────────────────────────────────────────────────
function emit(type, data = {}) {
  const msg = JSON.stringify({ type, ...data });
  try {
    if (window.AnatomyBridge && window.AnatomyBridge.postMessage) {
      window.AnatomyBridge.postMessage(msg);
      return;
    }
  } catch (_) { /* fall through */ }
  if (window.__anatomyTestSink) window.__anatomyTestSink(msg);
}

window.addEventListener('error', (e) => emit('error', { code: 'js', msg: String(e.message || e) }));

// ── State ──────────────────────────────────────────────────────────────────
const S = {
  theme: 'light', lang: 'en', quality: 'high', uiMode: 'inline',
  bg: null, hostToolbar: false,
  key: null, widget: null, meta: null, config: {},
  root: null, meshes: [], material: null,
  landmarks: [], attachments: [], attMeshes: [], regMeshes: [], items: [],
  center: new Vector3(), box: new Box3(), radius: 0.15,
  attVisible: false, regVisible: false,
  labelsVisible: true, labelIds: null,
  selected: null,
  clip: null, xray: false,
  quiz: null,
  stepIndex: -1,
  recording: false,
  paused: false,
  autoSnapshot: false,
  firstOpenWiggle: true,
};

const chunks = new Map();     // key -> string[]
const modelCache = new Map(); // key -> { scene, ms }

let renderer, scene, camera, controls, headlight;
let ui, labels;
const raycaster = new Raycaster();
const tmpV = new Vector3();

// ── Setup ──────────────────────────────────────────────────────────────────
function hasWebGL2() {
  try {
    const c = document.createElement('canvas');
    return !!c.getContext('webgl2');
  } catch (_) { return false; }
}

function setupRenderer() {
  const high = S.quality !== 'low';
  // alpha: the fullscreen viewer can be transparent so the PDF shows through.
  renderer = new WebGLRenderer({ antialias: high, alpha: true, powerPreference: 'high-performance' });
  renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, high ? 3 : 1.5));
  renderer.setSize(window.innerWidth, window.innerHeight);
  renderer.localClippingEnabled = true;
  document.getElementById('stage').appendChild(renderer.domElement);

  scene = new Scene();
  camera = new PerspectiveCamera(30, window.innerWidth / Math.max(1, window.innerHeight), 0.005, 20);
  camera.position.set(0, 0, 1);

  // Low warm ambient + strong key light: shadows go brown as in Z-Anatomy's
  // bone shading, so ridges, grooves and fossae read clearly.
  scene.add(new HemisphereLight(0xfff8ee, 0x4a3426, 1.0));
  headlight = new DirectionalLight(0xffffff, 2.5);
  camera.add(headlight);
  headlight.position.set(0.85, 0.9, 0.7); // off-axis key: shape reads from the shading
  scene.add(camera);

  controls = new OrbitControls(camera, renderer.domElement);
  controls.enableDamping = true;
  controls.dampingFactor = 0.12;
  controls.rotateSpeed = 0.9;
  controls.zoomSpeed = 0.9;
  controls.screenSpacePanning = true;
  controls.minPolarAngle = 0.02;
  controls.maxPolarAngle = Math.PI - 0.02;
  controls.addEventListener('change', onCameraChange);
  controls.addEventListener('start', onControlsStart);
  controls.addEventListener('end', onControlsEnd);

  applyTheme();

  window.addEventListener('resize', onResize);
  setupPointer();
}

function isDarkColor(hex) {
  const c = new Color(hex);
  return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b < 0.5;
}

function applyTheme() {
  const dark = S.theme === 'dark';
  // bg 'transparent': no background at all, the host shows the PDF behind.
  const clear = S.bg === 'transparent';
  const bg = clear ? 'transparent' : (S.bg || (dark ? '#1b1830' : '#ffffff'));
  scene.background = clear ? null : new Color(bg);
  renderer.setClearColor(0x000000, clear ? 0 : 1);
  document.documentElement.style.background = bg;
  document.body.style.background = bg;
  // Labels/cards follow the real background (inline and transparent sit on
  // the PDF page, which stays light even when the app is in dark mode).
  document.body.classList.toggle('dark', clear ? false : S.bg ? isDarkColor(S.bg) : dark);
  requestRender();
}

function onResize() {
  const w = window.innerWidth, h = Math.max(1, window.innerHeight);
  renderer.setSize(w, h);
  camera.aspect = w / h;
  camera.updateProjectionMatrix();
  if (ui) ui.setCompact(w < 300 || h < 260);
  requestRender();
}

// ── Render on demand ───────────────────────────────────────────────────────
let rafPending = false;
let tween = null;
function requestRender() {
  if (S.paused || rafPending) return;
  rafPending = true;
  requestAnimationFrame(frame);
}

function frame(now) {
  rafPending = false;
  let keep = false;
  if (tween) keep = stepTween(now) || keep;
  if (controls && controls.update()) keep = true;
  renderNow();
  if (keep) requestRender();
}

function renderNow() {
  if (!renderer) return;
  renderer.render(scene, camera);
  if (labels) labels.update();
}

// ── Camera ─────────────────────────────────────────────────────────────────
let lastCameraEmit = 0;
function onCameraChange() {
  requestRender();
  if (S.recording) {
    const now = performance.now();
    if (now - lastCameraEmit > 100) {
      lastCameraEmit = now;
      emit('camera', { w: S.widget, pose: cameraPose() });
    }
  }
}

let userInteracting = false;
let snapshotTimer = null;
function onControlsStart() {
  userInteracting = true;
  tween = null;
  clearTimeout(snapshotTimer);
  emit('interaction', { active: true });
}
function onControlsEnd() {
  userInteracting = false;
  emit('interaction', { active: false });
  scheduleSnapshot();
}

function scheduleSnapshot() {
  if (!S.autoSnapshot) return;
  clearTimeout(snapshotTimer);
  snapshotTimer = setTimeout(() => { if (!userInteracting && !tween) sendSnapshot(); }, 450);
}

function cameraPose() {
  const r = (v) => Math.round(v * 1000) / 1000;
  const p = camera.position, t = controls.target;
  return [r(p.x), r(p.y), r(p.z), r(t.x), r(t.y), r(t.z), Math.round(camera.fov)];
}

function axis(name) {
  const a = (S.meta && S.meta.axes) || {};
  const v = a[name] || ({ anterior: [0, 0, 1], superior: [0, 1, 0], lateral: [1, 0, 0] })[name];
  return new Vector3(v[0], v[1], v[2]).normalize();
}

function viewDirection(name) {
  const A = axis('anterior'), Sup = axis('superior'), L = axis('lateral');
  switch (name) {
    case 'posterior': return A.clone().negate();
    case 'lateral': return L.clone();
    case 'medial': return L.clone().negate();
    // Pole views are tilted a little so OrbitControls keeps a stable "up";
    // the tilt side puts anterior at the top of the screen.
    case 'superior': return Sup.clone().addScaledVector(A, -0.02).normalize();
    case 'inferior': return Sup.clone().negate().addScaledVector(A, 0.02).normalize();
    case 'anterior':
    default: return A.clone();
  }
}

/** Distance so the model's bounding box fits the viewport for this direction. */
function fitDistance(dir) {
  const up = new Vector3(0, 1, 0);
  let right = new Vector3().crossVectors(up, dir);
  if (right.lengthSq() < 1e-6) right.set(1, 0, 0);
  right.normalize();
  const upv = new Vector3().crossVectors(dir, right).normalize();
  const b = S.box;
  let hx = 0, hy = 0, hz = 0;
  for (let i = 0; i < 8; i++) {
    tmpV.set(i & 1 ? b.max.x : b.min.x, i & 2 ? b.max.y : b.min.y, i & 4 ? b.max.z : b.min.z).sub(S.center);
    hx = Math.max(hx, Math.abs(tmpV.dot(right)));
    hy = Math.max(hy, Math.abs(tmpV.dot(upv)));
    hz = Math.max(hz, Math.abs(tmpV.dot(dir)));
  }
  const t = Math.tan(MathUtils.degToRad(camera.fov / 2));
  const margin = labelsShownInColumns() ? 1.35 : 1.1;
  const d = Math.max(hy / t, hx / (t * camera.aspect)) * margin + hz;
  return Math.max(d, 0.05);
}

function labelsShownInColumns() {
  return S.labelsVisible && labels && labels.count() > 0 && window.innerWidth >= 220;
}

function poseForView(name) {
  const dir = viewDirection(name);
  const target = S.center.clone();
  const pos = target.clone().addScaledVector(dir, fitDistance(dir));
  return { pos, target };
}

function goTo(pose, ms = 420) {
  if (!pose) return;
  const from = { pos: camera.position.clone(), target: controls.target.clone() };
  if (ms <= 0) {
    camera.position.copy(pose.pos);
    controls.target.copy(pose.target);
    controls.update();
    requestRender();
    scheduleSnapshot();
    return;
  }
  // Interpolate on a sphere around the target so 180° turns orbit instead of
  // passing through the bone.
  const s0 = new Spherical().setFromVector3(from.pos.clone().sub(from.target));
  const s1 = new Spherical().setFromVector3(pose.pos.clone().sub(pose.target));
  let dTheta = s1.theta - s0.theta;
  if (dTheta > Math.PI) dTheta -= 2 * Math.PI;
  if (dTheta < -Math.PI) dTheta += 2 * Math.PI;
  tween = { t0: performance.now(), ms, s0, s1, dTheta, from, pose };
  requestRender();
}

function stepTween(now) {
  const tw = tween;
  const k = Math.min(1, (now - tw.t0) / tw.ms);
  const e = 1 - Math.pow(1 - k, 3);
  const target = tw.from.target.clone().lerp(tw.pose.target, e);
  const sph = new Spherical(
    MathUtils.lerp(tw.s0.radius, tw.s1.radius, e),
    MathUtils.lerp(tw.s0.phi, tw.s1.phi, e),
    tw.s0.theta + tw.dTheta * e,
  );
  controls.target.copy(target);
  camera.position.copy(target).add(new Vector3().setFromSpherical(sph));
  camera.lookAt(target);
  if (k >= 1) {
    tween = null;
    if (tw.onDone) tw.onDone();
    scheduleSnapshot();
    return false;
  }
  return true;
}

function setView(name, ms) {
  goTo(poseForView(name), ms);
}

function startPose() {
  const cfg = S.config || {};
  if (cfg.camera && cfg.camera.pos && cfg.camera.target) {
    const p = cfg.camera.pos, t = cfg.camera.target;
    return { pos: new Vector3(p[0], p[1], p[2]), target: new Vector3(t[0], t[1], t[2]) };
  }
  return poseForView(cfg.start_view || 'anterior');
}

function resetView(ms = 420) {
  goTo(startPose(), ms);
}

function wiggleHint() {
  // One small swing so the student sees the bone can be rotated.
  const base = { pos: camera.position.clone(), target: controls.target.clone() };
  const off = base.pos.clone().sub(base.target).applyAxisAngle(new Vector3(0, 1, 0), MathUtils.degToRad(15));
  const swing = { pos: base.target.clone().add(off), target: base.target.clone() };
  goTo(swing, 380);
  tween.onDone = () => goTo(base, 420);
}

// ── Model ──────────────────────────────────────────────────────────────────
const loader = new GLTFLoader();
loader.setMeshoptDecoder(MeshoptDecoder);

function b64ToBuffer(b64) {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out.buffer;
}

function joinChunks(key, n) {
  const parts = chunks.get(key);
  if (!parts || parts.length < n) return null;
  for (let i = 0; i < n; i++) if (typeof parts[i] !== 'string') return null;
  // Decode once on the joined text: chunk borders need not fall on 4-char
  // base64 groups.
  const buffer = b64ToBuffer(parts.slice(0, n).join(''));
  chunks.delete(key);
  return buffer;
}

function makeBoneMaterial(base, vertexColors) {
  // Models from v3 on carry baked shading (cavity + occlusion + cartilage
  // tint) as vertex colours; the material colour is then white.
  const m = new MeshStandardMaterial({
    color: vertexColors ? new Color(1, 1, 1) : (base && base.color ? base.color : new Color(0.9, 0.86, 0.77)),
    vertexColors: !!vertexColors,
    roughness: 0.78, metalness: 0.0, side: FrontSide,
  });
  // Faces seen from behind are only visible through a clipping plane:
  // paint them as a flat "cut surface" colour.
  m.onBeforeCompile = (shader) => {
    shader.fragmentShader = shader.fragmentShader.replace(
      '#include <dithering_fragment>',
      '#include <dithering_fragment>\n if (!gl_FrontFacing) { gl_FragColor = vec4(0.80, 0.42, 0.40, gl_FragColor.a); }',
    );
  };
  return m;
}

function makeAttMaterial(color) {
  // Thin patches lying on the bone: pulled towards the camera in depth so
  // they never flicker against the bone surface.
  return new MeshStandardMaterial({
    color: new Color(color), roughness: 0.6, metalness: 0.0, side: FrontSide,
    polygonOffset: true, polygonOffsetFactor: -2, polygonOffsetUnits: -4,
  });
}

function makeRegionMaterial(color, vertexColors) {
  // Copies of bone faces, lifted a fraction of a millimetre. Their RGB vertex
  // colours repeat the bone's baked shading (grooves and fossae stay readable
  // under the tint) and their alpha is the region weight, so the colour fades
  // out at the border. Drawn below the attachment patches.
  return new MeshStandardMaterial({
    color: new Color(color), vertexColors: !!vertexColors, roughness: 0.7, metalness: 0.0,
    side: FrontSide, transparent: true, depthWrite: false,
    polygonOffset: true, polygonOffsetFactor: -1, polygonOffsetUnits: -2,
  });
}

/** Region weight (vertex alpha) at a raycast hit, 1 when the mesh has none. */
function regionWeightAt(hit) {
  const col = hit.object.geometry.attributes.color;
  if (!col || col.itemSize < 4 || !hit.face) return 1;
  const { a, b, c } = hit.face;
  const bc = hit.barycoord;
  if (bc) return col.getW(a) * bc.x + col.getW(b) * bc.y + col.getW(c) * bc.z;
  return (col.getW(a) + col.getW(b) + col.getW(c)) / 3;
}

async function parseModel(key, buffer) {
  const t0 = performance.now();
  const gltf = await new Promise((resolve, reject) => loader.parse(buffer, '', resolve, reject));
  const entry = { scene: gltf.scene, ms: Math.round(performance.now() - t0) };
  modelCache.set(key, entry);
  // Keep at most 3 parsed models in memory.
  while (modelCache.size > 3) {
    const oldest = modelCache.keys().next().value;
    if (oldest === S.key) break;
    disposeScene(modelCache.get(oldest).scene);
    modelCache.delete(oldest);
  }
  return entry;
}

function disposeScene(root) {
  root.traverse((o) => {
    if (o.isMesh) {
      o.geometry.dispose();
      if (o.material && o.material.dispose) o.material.dispose();
    }
  });
}

async function loadModel(msg) {
  const t0 = performance.now();
  const key = msg.key;
  let entry = modelCache.get(key);
  if (!entry) {
    const buffer = joinChunks(key, msg.chunks || 0);
    if (!buffer) { emit('error', { code: 'no_data', msg: 'model bytes missing for ' + key }); return; }
    try {
      entry = await parseModel(key, buffer);
    } catch (e) {
      emit('error', { code: 'parse', msg: String(e && e.message || e) });
      return;
    }
  }

  if (S.root) scene.remove(S.root);
  S.key = key;
  S.widget = msg.widget || null;
  S.meta = msg.meta || {};
  S.config = msg.config || {};
  S.root = entry.scene;
  scene.add(S.root);

  S.meshes = [];
  S.attMeshes = [];
  S.regMeshes = [];
  S.material = null;
  const attColors = { ...ATT_COLORS, ...((S.config && S.config.attachment_colors) || {}) };
  const attByNode = new Map(((S.meta && S.meta.attachments) || []).map((a) => [a.node, a]));
  const regColors = (S.config && S.config.region_colors) || {};
  const regionColor = new Map();
  (S.meta.landmarks || []).forEach((l, i) => {
    regionColor.set(l.id, regColors[l.id] || l.color || REGION_PALETTE[i % REGION_PALETTE.length]);
  });
  const regByNode = new Map((S.meta.landmarks || []).filter((l) => l.region).map((l) => [l.region, l]));
  S.root.traverse((o) => {
    if (!o.isMesh) return;
    const reg = regByNode.get(o.name) || (o.parent && regByNode.get(o.parent.name));
    if (reg) {
      const c = regionColor.get(reg.id);
      o.userData.regId = reg.id;
      if (!o.userData.regMaterial) {
        o.userData.regMaterial = true;
        o.material = makeRegionMaterial(c, !!o.geometry.attributes.color);
      } else {
        o.material.color.set(c);
      }
      o.userData.regColor = c;
      o.renderOrder = 1;
      S.regMeshes.push(o);
      return;
    }
    const att = attByNode.get(o.name) || (o.parent && attByNode.get(o.parent.name));
    if (att) {
      o.userData.attId = att.id;
      if (!o.userData.attMaterial) {
        o.userData.attMaterial = true;
        o.material = makeAttMaterial(attColors[att.kind] || '#888888');
      } else {
        o.material.color.set(attColors[att.kind] || '#888888');
      }
      o.renderOrder = 2;
      S.attMeshes.push(o);
      return;
    }
    if (!o.userData.boneMaterial) {
      o.userData.boneMaterial = true;
      o.material = makeBoneMaterial(o.material, !!o.geometry.attributes.color);
    }
    S.meshes.push(o);
    S.material = S.material || o.material;
  });
  S.root.updateMatrixWorld(true);
  S.box.makeEmpty();
  for (const m of S.meshes) S.box.expandByObject(m);
  S.box.getCenter(S.center);
  S.radius = S.box.getSize(tmpV).length() / 2;
  camera.near = S.radius / 100;
  camera.far = S.radius * 40;
  camera.updateProjectionMatrix();
  controls.minDistance = S.radius * 0.25;
  controls.maxDistance = S.radius * 8;

  const toItem = (l) => ({
    ...l,
    pos: new Vector3(l.p[0], l.p[1], l.p[2]),
    nrm: new Vector3(l.n ? l.n[0] : 0, l.n ? l.n[1] : 0, l.n ? l.n[2] : 1).normalize(),
  });
  const regIds = new Set(S.regMeshes.map((m) => m.userData.regId));
  S.landmarks = (S.meta.landmarks || []).map((l) => {
    const it = toItem(l);
    if (regIds.has(l.id)) { it.regColor = regionColor.get(l.id); it.hasRegion = true; }
    return it;
  });
  S.attachments = (S.meta.attachments || []).map((a) => ({ ...toItem(a), att: a.kind, color: attColors[a.kind] }));
  S.items = [...S.landmarks, ...S.attachments];

  // Reset per-widget state.
  S.selected = null;
  S.quiz = null;
  S.stepIndex = -1;
  setClip(S.config.clip || null);
  setXray(!!S.config.xray);
  const visible = S.config.visible_parts;
  for (const m of S.meshes) m.visible = !visible || !visible.length || visible.includes(m.name);
  S.labelIds = Array.isArray(S.config.labels) && S.config.labels.length ? S.config.labels : null;
  if (typeof S.config.labels_visible === 'boolean') S.labelsVisible = S.config.labels_visible;
  labels.setModel(S.items, S.labelIds, S.config.custom_labels || []);
  labels.setVisible(S.labelsVisible);
  const layers = S.config.layers || {};
  setAttVisible(S.attachments.length > 0 && !!(layers.attachments ?? S.config.attachments), true);
  setRegVisible(S.regMeshes.length > 0 && !!(layers.regions ?? S.config.regions), true);
  ui.onModelLoaded(S);
  hideMarker();
  emitState();

  const pose = startPose();
  camera.position.copy(pose.pos);
  controls.target.copy(pose.target);
  controls.update();
  renderNow();

  emit('loaded', {
    key, widget: S.widget, ms: Math.round(performance.now() - t0), parseMs: entry.ms,
    tris: countTriangles(), version: VIEWER_VERSION,
  });
  if (S.firstOpenWiggle && msg.wiggle !== false) {
    S.firstOpenWiggle = false;
    setTimeout(wiggleHint, 350);
  } else {
    scheduleSnapshot();
  }
}

function countTriangles() {
  let n = 0;
  for (const m of [...S.meshes, ...S.attMeshes]) {
    const g = m.geometry;
    n += (g.index ? g.index.count : g.attributes.position.count) / 3;
  }
  return Math.round(n);
}

// ── Clipping & x-ray ───────────────────────────────────────────────────────
const clipPlane = new Plane(new Vector3(1, 0, 0), 0);
function setClip(c) {
  S.clip = c && c.axis ? { axis: c.axis, offset: +c.offset || 0, flip: !!c.flip } : null;
  for (const m of S.meshes) {
    m.material.clippingPlanes = S.clip ? [clipPlane] : [];
    m.material.side = S.clip ? DoubleSide : FrontSide;
    m.material.needsUpdate = true;
  }
  for (const m of [...S.attMeshes, ...S.regMeshes]) {
    m.material.clippingPlanes = S.clip ? [clipPlane] : [];
    m.material.needsUpdate = true;
  }
  if (S.clip) {
    const n = S.clip.axis === 'sagittal' ? axis('lateral') : S.clip.axis === 'coronal' ? axis('anterior') : axis('superior');
    if (S.clip.flip) n.negate();
    // offset in -1..1 of the half extent along the normal
    let ext = 0;
    for (let i = 0; i < 8; i++) {
      tmpV.set(i & 1 ? S.box.max.x : S.box.min.x, i & 2 ? S.box.max.y : S.box.min.y, i & 4 ? S.box.max.z : S.box.min.z).sub(S.center);
      ext = Math.max(ext, Math.abs(tmpV.dot(n)));
    }
    // Keep the side the normal points away from: points with n·p + c < 0 are cut.
    const d = S.center.dot(n) + S.clip.offset * ext;
    clipPlane.set(n.clone().negate(), d);
  }
  if (ui) ui.syncClip(S.clip);
  emitState();
  requestRender();
  scheduleSnapshot();
}

function setXray(on) {
  S.xray = !!on;
  for (const m of S.meshes) {
    m.material.transparent = S.xray;
    m.material.opacity = S.xray ? 0.32 : 1;
    m.material.depthWrite = !S.xray;
    m.material.needsUpdate = true;
  }
  if (S.regMeshes.length) refreshRegions();
  if (ui) ui.syncXray(S.xray);
  emitState();
  requestRender();
}

function setAttVisible(on, silent) {
  S.attVisible = !!on && S.attMeshes.length > 0;
  for (const m of S.attMeshes) m.visible = S.attVisible;
  if (labels) labels.setAttVisible(S.attVisible);
  if (!silent) emitState();
  requestRender();
  scheduleSnapshot();
}

/**
 * Bone-part colouring. Layer on: every region in its own colour. Layer off:
 * only the selected landmark's region (so a tap on a label or on the bone
 * colours that part). With a selection and the layer on, the other parts are
 * washed out so the selected one stands out.
 */
function regSelectedId() {
  const sel = S.selected && S.selected.landmark;
  return sel && S.regMeshes.some((m) => m.userData.regId === sel) ? sel : null;
}

function refreshRegions() {
  const sel = regSelectedId();
  const quizItem = S.quiz && S.quiz.reveal;
  for (const m of S.regMeshes) {
    const id = m.userData.regId;
    const on = S.regVisible || id === sel || id === quizItem;
    m.visible = on;
    if (!on) continue;
    m.material.color.set(m.userData.regColor);
    const faded = S.regVisible && sel && id !== sel;
    m.material.opacity = (faded ? 0.3 : 1) * (S.xray ? 0.55 : 1);
    m.material.emissive.set(id === sel ? m.userData.regColor : 0x000000);
    m.material.emissiveIntensity = id === sel ? 0.18 : 0;
  }
  labels.setRegionColors(S.regVisible || sel ? (S.regVisible ? null : [sel]) : []);
  requestRender();
}

function setRegVisible(on, silent) {
  S.regVisible = !!on && S.regMeshes.length > 0;
  refreshRegions();
  if (!silent) emitState();
  scheduleSnapshot();
}

/** Tool state for the Flutter toolbar (which draws all the buttons). */
function emitState() {
  const steps = (S.config && S.config.steps) || [];
  const st = S.stepIndex >= 0 ? steps[S.stepIndex] : null;
  const title = st && st.title ? (st.title[S.lang] || st.title.en || st.title.ar || '') : '';
  emit('state', {
    w: S.widget,
    labels: S.labelsVisible,
    att: S.attVisible,
    hasAtt: S.attMeshes.length > 0,
    reg: S.regVisible,
    hasReg: S.regMeshes.length > 0,
    xray: S.xray,
    clip: S.clip,
    quiz: !!S.quiz,
    step: S.stepIndex,
    steps: steps.length,
    stepTitle: title,
  });
}

// ── Picking ────────────────────────────────────────────────────────────────
const marker = new Mesh(new SphereGeometry(1, 16, 12), new MeshBasicMaterial({ color: 0x5b35f5, depthTest: false, transparent: true, opacity: 0.9 }));
marker.renderOrder = 10;
marker.visible = false;

function showMarker(pos, color = 0x5b35f5, size) {
  if (!marker.parent) scene.add(marker);
  marker.position.copy(pos);
  const s = size || S.radius * 0.022;
  marker.scale.setScalar(s);
  marker.material.color.set(color);
  marker.visible = true;
  requestRender();
}
function hideMarker() { marker.visible = false; requestRender(); }

function pick(clientX, clientY) {
  const rect = renderer.domElement.getBoundingClientRect();
  const ndc = new Vector2(((clientX - rect.left) / rect.width) * 2 - 1, -((clientY - rect.top) / rect.height) * 2 + 1);
  raycaster.setFromCamera(ndc, camera);
  const vis = [...S.meshes, ...S.attMeshes].filter((m) => m.visible);
  const keep = (h) => !S.clip || clipPlane.distanceToPoint(h.point) >= 0;
  const hits = raycaster.intersectObjects(vis, false).filter(keep);
  const hit = hits[0] || null;
  if (hit && !hit.object.userData.attId && S.regMeshes.length) {
    // Which bone part was touched: region patches lie on the bone surface,
    // so a region hit at (almost) the bone hit distance names the part,
    // whether or not the region layer is shown.
    // Regions fade out at their border: take the one with the most weight
    // at this point, and none where every region has faded out.
    let best = null, bestW = 0.3;
    for (const h of raycaster.intersectObjects(S.regMeshes, false)) {
      if (!keep(h) || Math.abs(h.distance - hit.distance) > S.radius * 0.01) continue;
      const w = regionWeightAt(h);
      if (w > bestW) { best = h; bestW = w; }
    }
    if (best) hit.regId = best.object.userData.regId;
  }
  return hit;
}

function landmarkForHit(hit, factor) {
  if (!hit) return null;
  if (hit.object.userData.attId) return S.attachments.find((a) => a.id === hit.object.userData.attId) || null;
  if (hit.regId) return S.landmarks.find((l) => l.id === hit.regId) || null;
  // Point landmarks without a region keep the old distance rule.
  return nearestLandmark(hit.point, factor, true);
}

function nearestLandmark(point, factor = 1.6, withoutRegionOnly = false) {
  let best = null, bestD = Infinity;
  for (const l of S.landmarks) {
    if (withoutRegionOnly && l.hasRegion) continue;
    const d = l.pos.distanceTo(point);
    const lim = Math.max((l.r || 0.008) * factor, S.radius * 0.03);
    if (d < lim && d < bestD) { best = l; bestD = d; }
  }
  return best;
}

function attKindText(kind) {
  return kind === 'origin' ? 'Origin' : 'Insertion';
}

function selectLandmark(l, fromUser) {
  S.selected = l ? { landmark: l.id } : null;
  if (l) {
    // A landmark with a region is shown by colouring that bone part; the
    // marker dot is kept for point landmarks and attachments.
    if (l.hasRegion) hideMarker();
    else showMarker(l.pos, l.att ? 0x111111 : 0x5b35f5);
    ui.showInfo(l.att
      ? { name: l.name, sub: attKindText(l.att), subColor: l.color, def: l.def }
      : { name: l.name, def: l.def, subColor: l.regColor });
    labels.setHighlight(l.id);
  } else {
    hideMarker();
    ui.hideInfo();
    labels.setHighlight(null);
  }
  refreshRegions();
  if (fromUser && S.recording) emit('event', { w: S.widget, k: 'sel', v: l ? l.id : null });
}

function selectPart(mesh, point) {
  const part = ((S.meta && S.meta.parts) || []).find((p) => p.id === mesh.name);
  S.selected = { part: mesh.name };
  showMarker(point, 0x2b8a6e, S.radius * 0.014);
  ui.showInfo({ name: part ? part.name : { en: mesh.name }, def: part && part.def });
  labels.setHighlight(null);
  refreshRegions();
}

function onTap(x, y) {
  const hit = pick(x, y);
  if (S.quiz && S.quiz.active) { quizAnswer(hit); return; }
  if (!hit) {
    selectLandmark(null, true);
    emit('tap', { part: null, landmark: null });
    return;
  }
  const l = landmarkForHit(hit);
  if (l) selectLandmark(l, true);
  else selectPart(hit.object, hit.point);
  if (navigator.vibrate) { try { navigator.vibrate(8); } catch (_) {} }
  emit('tap', { part: hit.object.name, landmark: l ? l.id : null, p: hit.point.toArray().map((v) => +v.toFixed(4)) });
}

function onDoubleTap(x, y) {
  const hit = pick(x, y);
  if (!hit) { resetView(); return; }
  const dir = camera.position.clone().sub(controls.target).normalize();
  const dist = camera.position.distanceTo(controls.target) * 0.55;
  goTo({ pos: hit.point.clone().addScaledVector(dir, Math.max(dist, controls.minDistance)), target: hit.point.clone() }, 380);
}

function setupPointer() {
  const el = renderer.domElement;
  let down = null;
  let lastTap = 0, lastTapPos = null;
  const pointers = new Set();
  el.addEventListener('pointerdown', (e) => {
    pointers.add(e.pointerId);
    down = pointers.size === 1 ? { x: e.clientX, y: e.clientY, t: performance.now() } : null;
  });
  el.addEventListener('pointercancel', (e) => { pointers.delete(e.pointerId); down = null; });
  el.addEventListener('pointerup', (e) => {
    pointers.delete(e.pointerId);
    if (!down) return;
    const moved = Math.hypot(e.clientX - down.x, e.clientY - down.y);
    const dt = performance.now() - down.t;
    down = null;
    if (moved > 8 || dt > 500) return;
    const now = performance.now();
    if (lastTapPos && now - lastTap < 320 && Math.hypot(e.clientX - lastTapPos.x, e.clientY - lastTapPos.y) < 30) {
      lastTap = 0; lastTapPos = null;
      onDoubleTap(e.clientX, e.clientY);
      return;
    }
    lastTap = now; lastTapPos = { x: e.clientX, y: e.clientY };
    onTap(e.clientX, e.clientY);
  });
}

// ── Quiz ───────────────────────────────────────────────────────────────────
function shuffle(a) {
  for (let i = a.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [a[i], a[j]] = [a[j], a[i]]; }
  return a;
}

function quizStart() {
  const cfgItems = S.config.quiz && Array.isArray(S.config.quiz.items) ? S.config.quiz.items : null;
  const pool = cfgItems
    ? S.items.filter((l) => cfgItems.includes(l.id))
    : (S.attVisible ? S.attachments : S.landmarks);
  if (!pool.length) return;
  S.quiz = { active: true, items: shuffle(pool.slice()), index: 0, score: 0, wrong: 0 };
  S.quiz.labelsWere = S.labelsVisible;
  S.quiz.attWere = S.attVisible;
  setLabelsVisible(false);
  // Questions about origins/insertions need the coloured patches visible.
  if (pool.some((l) => l.att)) setAttVisible(true);
  selectLandmark(null);
  ui.showQuiz(S.quiz, S.lang);
  emitState();
}

function quizAnswer(hit) {
  const q = S.quiz;
  const item = q.items[q.index];
  const near = landmarkForHit(hit, 1.8);
  const correct = !!near && near.id === item.id;
  if (correct) q.score++; else q.wrong++;
  if (item.hasRegion) {
    // Show the right answer by colouring its bone part.
    q.reveal = item.id;
    refreshRegions();
    hideMarker();
  } else {
    showMarker(item.pos, correct ? 0x1f9d55 : 0xd64545);
  }
  ui.quizFeedback(correct, item, near);
  emit('quizAnswer', { w: S.widget, landmark: item.id, picked: near ? near.id : null, correct });
  q.active = false;
  setTimeout(() => {
    if (S.quiz !== q) return;
    q.reveal = null;
    refreshRegions();
    q.index++;
    if (q.index >= q.items.length) {
      ui.quizDone(q.score, q.items.length);
      emit('quizDone', { w: S.widget, score: q.score, total: q.items.length });
      hideMarker();
      emitState();
      return;
    }
    q.active = true;
    hideMarker();
    ui.showQuiz(q, S.lang);
  }, 1300);
}

function quizStop() {
  if (!S.quiz) return;
  const was = S.quiz.labelsWere;
  const attWas = S.quiz.attWere;
  S.quiz = null;
  hideMarker();
  ui.hideQuiz();
  setLabelsVisible(was);
  setAttVisible(attWas);
  refreshRegions();
}

// ── Steps ──────────────────────────────────────────────────────────────────
function applyStep(i) {
  const steps = S.config.steps || [];
  if (!steps.length) return;
  S.stepIndex = Math.max(0, Math.min(steps.length - 1, i));
  const st = steps[S.stepIndex];
  if (st.camera && st.camera.pos) {
    const p = st.camera.pos, t = st.camera.target;
    goTo({ pos: new Vector3(p[0], p[1], p[2]), target: new Vector3(t[0], t[1], t[2]) });
  } else if (st.view) {
    setView(st.view);
  }
  if (Array.isArray(st.labels)) {
    labels.setModel(S.items, st.labels.length ? st.labels : null, S.config.custom_labels || []);
    setLabelsVisible(true);
  }
  if ('attachments' in st) setAttVisible(!!st.attachments);
  if ('regions' in st) setRegVisible(!!st.regions);
  if ('clip' in st) setClip(st.clip);
  if ('xray' in st) setXray(!!st.xray);
  ui.syncSteps(S.stepIndex, steps, S.lang);
  emitState();
  if (S.recording) emit('event', { w: S.widget, k: 'step', v: S.stepIndex });
}

// ── Labels ─────────────────────────────────────────────────────────────────
function setLabelsVisible(v) {
  S.labelsVisible = !!v;
  labels.setVisible(S.labelsVisible);
  ui.syncLabels(S.labelsVisible);
  emitState();
  requestRender();
}

function setLang(lang) {
  S.lang = lang;
  labels.setLang(lang);
  ui.setLang(lang);
  requestRender();
}

// ── Snapshot ───────────────────────────────────────────────────────────────
function sendSnapshot(maxSide = 1024) {
  if (!renderer || !S.root) return;
  renderer.render(scene, camera);
  const src = renderer.domElement;
  const k = Math.min(1, maxSide / Math.max(src.width, src.height));
  const c = document.createElement('canvas');
  c.width = Math.max(1, Math.round(src.width * k));
  c.height = Math.max(1, Math.round(src.height * k));
  const g = c.getContext('2d');
  // JPEG has no alpha: paint the background first (transparent -> white).
  g.fillStyle = S.bg && S.bg !== 'transparent' ? S.bg : '#ffffff';
  g.fillRect(0, 0, c.width, c.height);
  g.drawImage(src, 0, 0, c.width, c.height);
  const data = c.toDataURL('image/jpeg', 0.86).split(',')[1] || '';
  emit('snapshot', { w: S.widget, key: S.key, data });
}

// ── Commands ───────────────────────────────────────────────────────────────
const handlers = {
  init(m) {
    if (m.theme) S.theme = m.theme;
    if (m.lang) S.lang = m.lang;
    if (m.quality) S.quality = m.quality;
    if ('bg' in m) S.bg = m.bg;
    if ('hostToolbar' in m) { S.hostToolbar = !!m.hostToolbar; if (ui) ui.setHostToolbar(S.hostToolbar); }
    if (renderer) { applyTheme(); setLang(S.lang); }
  },
  load: loadModel,
  ui(m) {
    S.uiMode = m.mode || 'inline';
    if ('bg' in m) { S.bg = m.bg; applyTheme(); }
    ui.setMode(S.uiMode);
    requestRender();
  },
  view(m) {
    if (m.camera) {
      const c = m.camera;
      goTo({ pos: new Vector3(c[0], c[1], c[2]), target: new Vector3(c[3], c[4], c[5]) }, m.ms ?? 120);
    } else setView(m.name || 'anterior', m.ms ?? 420);
  },
  reset() { resetView(); },
  labels(m) { setLabelsVisible(m.visible); },
  attachments(m) { setAttVisible(m.visible); },
  regions(m) { setRegVisible(m.visible); },
  lang(m) { setLang(m.lang || 'en'); },
  select(m) {
    const l = S.items.find((x) => x.id === m.landmark);
    selectLandmark(l || null);
  },
  clip(m) { setClip(m && m.axis ? m : null); },
  xray(m) { setXray(m.on); },
  quiz(m) { if (m.start) quizStart(); else quizStop(); },
  step(m) {
    if ('delta' in m) applyStep(S.stepIndex < 0 ? 0 : S.stepIndex + (m.delta | 0));
    else applyStep(m.index | 0);
  },
  state() { emitState(); },
  snapshot(m) { sendSnapshot(m.maxSide || 1024); },
  autoSnapshot(m) { S.autoSnapshot = !!m.on; if (S.autoSnapshot) scheduleSnapshot(); },
  recording(m) { S.recording = !!m.on; },
  pause() { S.paused = true; },
  resume() { S.paused = false; onResize(); requestRender(); },
  ping() { emit('pong', {}); },
};

function cmd(m) {
  if (!m || !m.cmd) return;
  if (!renderer && m.cmd !== 'init') return;
  const h = handlers[m.cmd];
  if (!h) return;
  try {
    const r = h(m);
    if (r && r.catch) r.catch((e) => emit('error', { code: 'cmd_' + m.cmd, msg: String(e && e.message || e) }));
  } catch (e) {
    emit('error', { code: 'cmd_' + m.cmd, msg: String(e && e.message || e) });
  }
}

function chunk(key, index, b64) {
  if (!chunks.has(key)) chunks.set(key, []);
  chunks.get(key)[index] = b64;
}

function hasModel(key) { return modelCache.has(key); }

window.viewer = { cmd, chunk, hasModel, version: VIEWER_VERSION };

// ── Boot ───────────────────────────────────────────────────────────────────
function boot() {
  const params = new URLSearchParams(location.search);
  if (params.get('theme')) S.theme = params.get('theme');
  if (params.get('quality')) S.quality = params.get('quality');
  if (!hasWebGL2()) {
    document.getElementById('nowebgl').style.display = 'flex';
    emit('error', { code: 'no_webgl2', msg: 'WebGL2 not available' });
    emit('ready', { webgl2: false, version: VIEWER_VERSION });
    return;
  }
  setupRenderer();
  ui = createUI({
    root: document.getElementById('ui'),
    lang: S.lang,
    actions: {
      view: (n) => setView(n),
      reset: () => resetView(),
      labels: () => setLabelsVisible(!S.labelsVisible),
      lang: () => setLang(S.lang === 'en' ? 'la' : 'en'),
      clip: (c) => setClip(c),
      xray: () => setXray(!S.xray),
      quiz: () => (S.quiz ? quizStop() : quizStart()),
      step: (d) => applyStep((S.stepIndex < 0 ? 0 : S.stepIndex + d)),
      closeInfo: () => selectLandmark(null, true),
      action: (name) => emit('action', { name }),
    },
  });
  labels = new LabelLayer({
    root: document.getElementById('labels'),
    camera, getSize: () => ({ w: window.innerWidth, h: window.innerHeight }),
    lang: S.lang,
    isFacing: (l) => tmpV.copy(camera.position).sub(l.pos).dot(l.nrm) > 0,
    centerX: () => {
      const c = S.center.clone().project(camera);
      return (c.x * 0.5 + 0.5) * window.innerWidth;
    },
    onTapLabel: (id) => {
      const l = S.items.find((x) => x.id === id);
      if (l) selectLandmark(l, true);
    },
  });
  ui.setMode(S.uiMode);
  ui.setHostToolbar(S.hostToolbar);
  onResize();
  emit('ready', { webgl2: true, version: VIEWER_VERSION, dpr: window.devicePixelRatio || 1 });
}

boot();
