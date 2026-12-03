import * as THREE from './vendor/three/three.module.min.js';
import { GLTFLoader } from './vendor/three/GLTFLoader.js';
import { KTX2Loader } from './vendor/three/KTX2Loader.js';
import { OrbitControls } from './vendor/three/OrbitControls.js';

var CEILING_CLASS = 3;
var CEILING_TINT = 0xa8a59f;
var WALL_CLASS = 1;
var FLOOR_CLASS = 2;
var CAP_CELL_M = 0.2;
var CAP_CLOSE_CELLS = 2;
var CAP_BEHIND_M = 0.03;
var CAP_MAX_CELLS = 400000;
var OCCLUSION_IDLE_MS = 250;
var OCCLUSION_SLOW_MS = 60;
var OCCLUSION_GAP_M = 0.15;
var MODES = ['photo', 'clay', 'mesh'];
var SCAN_HEMI = 1.6;
var SCAN_SUN = 1.4;
var PLAN_HEMI = 3.0;
var PLAN_SUN = 1.4;
var PLAN_BACKGROUND = 0xf4f2ee;
var HIDE_SLOTS = 32;
var HIDE_OUTSIDE_M = 0.5;
var HIDE_DEPTH_M = 0.2;
var HIDE_HEIGHT_M = 0.3;
var ZOOM_SPEED = 1.0;
var WALK_EYE_M = 1.5;
var WALK_FOV_MIN = 22;
var WALK_FOV_MAX = 95;
var WALK_REACH_M = 14;
var WALK_GLIDE_MS = 550;
var WALK_TAP_PX = 8;
var WALK_TAP_MS = 500;
var WALK_YAW_GAIN = 2;
var WALK_PITCH_GAIN = 3;
var FLOOR_NORMAL_Y = 0.7;
var STAND_STEP_M = 0.35;
var WALK_GAP_M = 0.8;
var WALK_FOV_DEFAULT = 65;
var ORBIT_BACK_M = 3.5;
var ORBIT_UP_M = 3.2;
var PICK_VERTEX = ['varying vec3 vP;', 'void main() {', '  vec4 mv = modelViewMatrix * vec4(position, 1.0);', '  vP = mv.xyz;', '  gl_Position = projectionMatrix * mv;', '}'].join(String.fromCharCode(10));
var PICK_DEPTH_FRAGMENT = [
  'uniform float uFar;',
  'varying vec3 vP;',
  'void main() {',
  '  float v = clamp(length(vP) / uFar, 0.0, 0.99);',
  '  vec4 enc = vec4(1.0, 255.0, 65025.0, 16581375.0) * v;',
  '  enc = fract(enc);',
  '  enc -= enc.yzww * vec4(1.0 / 255.0, 1.0 / 255.0, 1.0 / 255.0, 0.0);',
  '  gl_FragColor = enc;',
  '}'
].join(String.fromCharCode(10));
var PICK_NORMAL_FRAGMENT = [
  'varying vec3 vP;',
  'void main() {',
  '  vec3 n = normalize(cross(dFdx(vP), dFdy(vP)));',
  '  if (dot(n, vP) > 0.0) { n = -n; }',
  '  gl_FragColor = vec4(n * 0.5 + 0.5, 1.0);',
  '}'
].join(String.fromCharCode(10));
var active = null;
var shared = null;
var ENTER_LOOK_STEPS = 16;

function t(key, params) {
  return window.TourStrings ? window.TourStrings.t(key, params) : key;
}

function clearNode(node) {
  while (node.firstChild) {
    node.removeChild(node.firstChild);
  }
}

function status(viewport, text, isError) {
  clearNode(viewport);
  var stage = document.createElement('div');
  stage.className = 'tour-model';
  var p = document.createElement('p');
  p.className = 'tour-status' + (isError ? ' is-error' : '');
  p.textContent = text;
  stage.appendChild(p);
  viewport.appendChild(stage);
  return p;
}

function stop() {
  if (active) {
    active.dispose();
    active = null;
  }
}

function classOf(material) {
  var data = material && material.userData ? material.userData : {};
  return typeof data.class === 'number' ? data.class : null;
}

var HIDE_DECLARE = ['uniform vec4 uHideA[' + HIDE_SLOTS + '];', 'uniform vec4 uHideB[' + HIDE_SLOTS + '];', 'uniform vec3 uHideC[' + HIDE_SLOTS + '];', 'varying vec3 vHideWorld;'].join('\n');
var HIDE_TEST = [
  'for (int i = 0; i < ' + HIDE_SLOTS + '; i++) {',
  '  if (uHideC[i].x > 0.5) {',
  '    float u = dot(vHideWorld.xz, uHideA[i].xy);',
  '    float n = dot(vHideWorld.xz, uHideB[i].xy);',
  '    if (u > uHideA[i].z && u < uHideA[i].w && n > uHideB[i].z && n < uHideB[i].w && vHideWorld.y > uHideC[i].y && vHideWorld.y < uHideC[i].z) { discard; }',
  '  }',
  '}'
].join('\n');

function patchHide(material, uniforms) {
  if (!material || !material.userData || material.userData.hidePatched) {
    return;
  }
  material.userData.hidePatched = true;
  material.onBeforeCompile = function (shader) {
    shader.uniforms.uHideA = uniforms.uHideA;
    shader.uniforms.uHideB = uniforms.uHideB;
    shader.uniforms.uHideC = uniforms.uHideC;
    shader.vertexShader = shader.vertexShader
      .replace('#include <common>', '#include <common>\nvarying vec3 vHideWorld;')
      .replace('#include <begin_vertex>', '#include <begin_vertex>\nvHideWorld = (modelMatrix * vec4(transformed, 1.0)).xyz;');
    shader.fragmentShader = shader.fragmentShader
      .replace('#include <common>', '#include <common>\n' + HIDE_DECLARE)
      .replace('#include <clipping_planes_fragment>', '#include <clipping_planes_fragment>\n' + HIDE_TEST);
  };
  material.customProgramCacheKey = function () { return 'wallhide' + HIDE_SLOTS; };
  material.needsUpdate = true;
}

function buildCeilingCap(parts) {
  var floorCells = {};
  var ceilingTop = {};
  var minX = Infinity;
  var minZ = Infinity;
  var maxX = -Infinity;
  var maxZ = -Infinity;
  var point = new THREE.Vector3();
  var any = false;
  parts.forEach(function (part) {
    if (part.classId !== FLOOR_CLASS && part.classId !== CEILING_CLASS) {
      return;
    }
    part.mesh.updateWorldMatrix(true, false);
    var position = part.mesh.geometry.getAttribute('position');
    var index = part.mesh.geometry.index;
    var count = index ? index.count : position.count;
    for (var k = 0; k + 2 < count; k += 3) {
      var cx = 0;
      var cy = 0;
      var cz = 0;
      var top = -Infinity;
      for (var c = 0; c < 3; c++) {
        point.fromBufferAttribute(position, index ? index.getX(k + c) : k + c).applyMatrix4(part.mesh.matrixWorld);
        cx += point.x / 3;
        cy += point.y / 3;
        cz += point.z / 3;
        top = Math.max(top, point.y);
      }
      if (!isFinite(cx) || !isFinite(cz)) {
        continue;
      }
      var key = Math.floor(cx / CAP_CELL_M) + ',' + Math.floor(cz / CAP_CELL_M);
      if (part.classId === FLOOR_CLASS) {
        floorCells[key] = true;
      } else {
        ceilingTop[key] = Math.max(ceilingTop[key] === undefined ? -Infinity : ceilingTop[key], top);
        any = true;
      }
      minX = Math.min(minX, cx);
      minZ = Math.min(minZ, cz);
      maxX = Math.max(maxX, cx);
      maxZ = Math.max(maxZ, cz);
    }
  });
  if (!any) {
    return null;
  }
  var pad = CAP_CLOSE_CELLS + 1;
  var i0 = Math.floor(minX / CAP_CELL_M) - pad;
  var j0 = Math.floor(minZ / CAP_CELL_M) - pad;
  var w = Math.floor(maxX / CAP_CELL_M) + pad - i0 + 1;
  var h = Math.floor(maxZ / CAP_CELL_M) + pad - j0 + 1;
  if (w * h > CAP_MAX_CELLS) {
    return null;
  }
  var inside = new Uint8Array(w * h);
  var height = new Float32Array(w * h).fill(NaN);
  Object.keys(floorCells).concat(Object.keys(ceilingTop)).forEach(function (key) {
    var ij = key.split(',');
    var at = (Number(ij[1]) - j0) * w + (Number(ij[0]) - i0);
    inside[at] = 1;
    if (ceilingTop[key] !== undefined) {
      height[at] = ceilingTop[key];
    }
  });
  inside = closeCells(inside, w, h, CAP_CLOSE_CELLS);
  fillEnclosed(inside, w, h);
  spreadHeights(inside, height, w, h);

  var vertexHeight = function (vi, vj) {
    var sum = 0;
    var n = 0;
    for (var dj = -1; dj <= 0; dj++) {
      for (var di = -1; di <= 0; di++) {
        var ci = vi + di;
        var cj = vj + dj;
        if (ci >= 0 && cj >= 0 && ci < w && cj < h && inside[cj * w + ci] && isFinite(height[cj * w + ci])) {
          sum += height[cj * w + ci];
          n++;
        }
      }
    }
    return n ? sum / n + CAP_BEHIND_M : NaN;
  };
  var positions = [];
  for (var j = 0; j < h; j++) {
    for (var i = 0; i < w; i++) {
      if (!inside[j * w + i]) {
        continue;
      }
      var corners = [[i, j], [i + 1, j], [i + 1, j + 1], [i, j + 1]].map(function (v) {
        return [(v[0] + i0) * CAP_CELL_M, vertexHeight(v[0], v[1]), (v[1] + j0) * CAP_CELL_M];
      });
      if (!corners.every(function (v) { return isFinite(v[1]); })) {
        continue;
      }
      [0, 1, 2, 0, 2, 3].forEach(function (c) {
        positions.push(corners[c][0], corners[c][1], corners[c][2]);
      });
    }
  }
  if (positions.length === 0) {
    return null;
  }
  var geometry = new THREE.BufferGeometry();
  geometry.setAttribute('position', new THREE.Float32BufferAttribute(positions, 3));
  geometry.computeVertexNormals();
  var tint = new THREE.MeshLambertMaterial({ color: CEILING_TINT, side: THREE.DoubleSide });
  var cap = new THREE.Mesh(geometry, tint);
  cap.userData.tint = tint;
  return cap;
}

function closeCells(cells, w, h, radius) {
  var grow = function (source, value) {
    var out = new Uint8Array(source.length);
    for (var j = 0; j < h; j++) {
      for (var i = 0; i < w; i++) {
        var hit = !value;
        for (var dj = -radius; dj <= radius && hit !== value; dj++) {
          for (var di = -radius; di <= radius; di++) {
            var ci = i + di;
            var cj = j + dj;
            var on = ci >= 0 && cj >= 0 && ci < w && cj < h ? source[cj * w + ci] === 1 : false;
            if (on === value) {
              hit = value;
              break;
            }
          }
        }
        out[j * w + i] = hit ? 1 : 0;
      }
    }
    return out;
  };
  return grow(grow(cells, true), false);
}

function fillEnclosed(cells, w, h) {
  var outside = new Uint8Array(cells.length);
  var queue = [];
  for (var i = 0; i < w; i++) {
    queue.push(i, (h - 1) * w + i);
  }
  for (var j = 0; j < h; j++) {
    queue.push(j * w, j * w + w - 1);
  }
  while (queue.length) {
    var at = queue.pop();
    if (outside[at] || cells[at]) {
      continue;
    }
    outside[at] = 1;
    var x = at % w;
    var y = (at - x) / w;
    if (x > 0) queue.push(at - 1);
    if (x < w - 1) queue.push(at + 1);
    if (y > 0) queue.push(at - w);
    if (y < h - 1) queue.push(at + w);
  }
  for (var k = 0; k < cells.length; k++) {
    if (!outside[k]) {
      cells[k] = 1;
    }
  }
}

function spreadHeights(cells, height, w, h) {
  var queue = [];
  for (var k = 0; k < cells.length; k++) {
    if (cells[k] && isFinite(height[k])) {
      queue.push(k);
    }
  }
  for (var head = 0; head < queue.length; head++) {
    var at = queue[head];
    var x = at % w;
    var y = (at - x) / w;
    var next = [x > 0 ? at - 1 : -1, x < w - 1 ? at + 1 : -1, y > 0 ? at - w : -1, y < h - 1 ? at + w : -1];
    for (var n = 0; n < 4; n++) {
      var to = next[n];
      if (to >= 0 && cells[to] && !isFinite(height[to])) {
        height[to] = height[at];
        queue.push(to);
      }
    }
  }
}

function prepare(root) {
  var parts = [];
  root.traverse(function (object) {
    if (!object.isMesh) {
      return;
    }
    if (!object.geometry.getAttribute('normal')) {
      object.geometry.computeVertexNormals();
    }
    parts.push({ mesh: object, photo: object.material, classId: classOf(object.material) });
  });
  return parts;
}

var PHONE_TEXTURE_PIXELS = 12000000;
var DESKTOP_TEXTURE_PIXELS = 48000000;

function isPhone() {
  return !!(window.matchMedia && window.matchMedia('(pointer: coarse)').matches);
}

function textureBudget() {
  return isPhone() ? PHONE_TEXTURE_PIXELS : DESKTOP_TEXTURE_PIXELS;
}

var KTX2_PARSE_TIMEOUT_MS = 45000;
var TRANSCODER_PATH = new URL('./vendor/three/basis/', import.meta.url).href;
var WORKER_PATH = new URL('./vendor/three/basis/ktx2_worker.js', import.meta.url).href;

function compressedLoader() {
  if (typeof WebAssembly !== 'object' || typeof Worker !== 'function') {
    return null;
  }
  var canvas = document.createElement('canvas');
  var gl = canvas.getContext('webgl2');
  if (!gl) {
    return null;
  }
  var probe = { extensions: { has: function (name) { return !!gl.getExtension(name); } } };
  var loader = new KTX2Loader().setTranscoderPath(TRANSCODER_PATH).setWorkerPath(WORKER_PATH).detectSupport(probe);
  var config = loader.workerConfig || {};
  var lose = gl.getExtension('WEBGL_lose_context');
  if (lose) {
    lose.loseContext();
  }
  if (!config.astcSupported && !config.etc2Supported && !config.dxtSupported && !config.bptcSupported) {
    loader.dispose();
    return null;
  }
  return loader;
}

function fitTextures(root, budget) {
  var textures = [];
  root.traverse(function (object) {
    if (!object.isMesh || !object.material || !object.material.map) {
      return;
    }
    var map = object.material.map;
    if (map.isCompressedTexture) {
      return;
    }
    if (textures.indexOf(map) === -1 && map.image && map.image.width > 0 && map.image.height > 0) {
      textures.push(map);
    }
  });
  var total = textures.reduce(function (sum, map) { return sum + map.image.width * map.image.height; }, 0);
  if (total <= budget) {
    return 1;
  }
  var scale = Math.sqrt(budget / total);
  textures.forEach(function (map) {
    var image = map.image;
    var canvas = document.createElement('canvas');
    canvas.width = Math.max(1, Math.round(image.width * scale));
    canvas.height = Math.max(1, Math.round(image.height * scale));
    var context = canvas.getContext('2d');
    if (!context) {
      return;
    }
    context.drawImage(image, 0, 0, canvas.width, canvas.height);
    if (typeof image.close === 'function') {
      image.close();
    }
    map.image = canvas;
    map.needsUpdate = true;
  });
  return scale;
}

var PORTRAIT_MAX_PULL_BACK = 3;
var LABEL_LIFT_M = 0.1;
var ROOM_AREA_SLACK_M2 = 0.15;
var ROOM_AREA_SLACK_SHARE = 0.03;

function finiteTriple(value) {
  return Array.isArray(value) && value.length === 3 && value.every(function (v) { return typeof v === 'number' && isFinite(v); });
}

function startViewOf(extras) {
  var start = extras && extras.start_view;
  if (!start || !finiteTriple(start.position) || !finiteTriple(start.target)) {
    return null;
  }
  var position = new THREE.Vector3().fromArray(start.position);
  var target = new THREE.Vector3().fromArray(start.target);
  if (position.distanceTo(target) < 0.1) {
    return null;
  }
  return { position: position, target: target };
}

function outlineExtent(outline) {
  if (!Array.isArray(outline) || outline.length < 3) {
    return null;
  }
  var xs = outline.map(function (p) { return Number(p[0]); });
  var ys = outline.map(function (p) { return Number(p[1]); });
  if (!xs.concat(ys).every(isFinite)) {
    return null;
  }
  return [Math.max.apply(null, xs) - Math.min.apply(null, xs), Math.max.apply(null, ys) - Math.min.apply(null, ys)];
}

function matchRoomLabels(marks, rooms) {
  if (!Array.isArray(marks) || !Array.isArray(rooms)) {
    return [];
  }
  var pairs = [];
  marks.forEach(function (mark, markIndex) {
    if (!mark || !finiteTriple(mark.center) || !(mark.area_m2 > 0)) {
      return;
    }
    rooms.forEach(function (room, roomIndex) {
      var area = Number(room && room.floor_area_m2);
      if (!room || !room.label || !(area > 0)) {
        return;
      }
      var diff = Math.abs(area - mark.area_m2);
      if (diff > Math.max(ROOM_AREA_SLACK_M2, mark.area_m2 * ROOM_AREA_SLACK_SHARE)) {
        return;
      }
      var score = diff / mark.area_m2;
      var extent = outlineExtent(room.outline_m);
      if (extent && mark.width_m > 0 && mark.length_m > 0) {
        var straight = Math.abs(extent[0] - mark.width_m) + Math.abs(extent[1] - mark.length_m);
        var turned = Math.abs(extent[0] - mark.length_m) + Math.abs(extent[1] - mark.width_m);
        score += Math.min(straight, turned) / (mark.width_m + mark.length_m);
      }
      pairs.push({ mark: markIndex, room: roomIndex, score: score });
    });
  });
  pairs.sort(function (a, b) { return a.score - b.score; });
  var usedMarks = {};
  var usedRooms = {};
  var labels = [];
  pairs.forEach(function (pair) {
    if (usedMarks[pair.mark] || usedRooms[pair.room]) {
      return;
    }
    usedMarks[pair.mark] = true;
    usedRooms[pair.room] = true;
    var center = marks[pair.mark].center;
    labels.push({ room: pair.room, center: center, text: String(rooms[pair.room].label), position: new THREE.Vector3(center[0], center[1] + LABEL_LIFT_M, center[2]) });
  });
  return labels;
}
var KEEP_SHARE = 0.9;
var KEEP_MARGIN_M = 2;

function weightedValue(entries, share, total) {
  var passed = 0;
  for (var i = 0; i < entries.length; i++) {
    passed += entries[i].weight;
    if (passed >= total * share) {
      return entries[i].value;
    }
  }
  return entries.length ? entries[entries.length - 1].value : 0;
}

function framingBox(parts, root) {
  var full = new THREE.Box3().setFromObject(root);
  var boxes = [];
  var total = 0;
  parts.forEach(function (part) {
    if (part.classId === CEILING_CLASS) {
      return;
    }
    var geometry = part.mesh.geometry;
    var weight = geometry.index ? geometry.index.count / 3 : geometry.getAttribute('position').count / 3;
    var box = new THREE.Box3().setFromObject(part.mesh);
    if (!(weight > 0) || box.isEmpty()) {
      return;
    }
    boxes.push({ box: box, center: box.getCenter(new THREE.Vector3()), weight: weight });
    total += weight;
  });
  if (!total) {
    return full;
  }
  var middle = new THREE.Vector3();
  ['x', 'y', 'z'].forEach(function (axis) {
    var sorted = boxes.map(function (b) { return { value: b.center[axis], weight: b.weight }; }).sort(function (a, b) { return a.value - b.value; });
    middle[axis] = weightedValue(sorted, 0.5, total);
  });
  var distances = boxes.map(function (b) { return { value: b.center.distanceTo(middle), weight: b.weight }; }).sort(function (a, b) { return a.value - b.value; });
  var reach = weightedValue(distances, KEEP_SHARE, total);
  var limit = Math.max(reach * 2, reach + KEEP_MARGIN_M);
  var kept = new THREE.Box3();
  boxes.forEach(function (b) {
    if (b.center.distanceTo(middle) <= limit) {
      kept.union(b.box);
    }
  });
  return kept.isEmpty() ? full : kept;
}

function Viewer(viewport, gltf, info, rooms, loadPlan, planOnly, options) {
  var self = this;
  this.viewport = viewport;
  this.mode = 'photo';
  this.layer = 'scan';
  this.loadPlan = loadPlan;
  this.planRoot = null;
  this.planWalls = [];
  this.planPath = null;
  this.pathBar = null;
  this.pathMarker = null;
  this.disposed = false;
  this.showCeiling = false;
  this.showLabels = true;
  this.frameId = 0;

  clearNode(viewport);
  var stage = document.createElement('div');
  stage.className = 'tour-model';
  var canvas = document.createElement('canvas');
  canvas.className = 'tour-model-canvas';
  stage.appendChild(canvas);
  this.bar = document.createElement('div');
  this.bar.className = 'tour-model-bar';
  stage.appendChild(this.bar);
  if (info) {
    var caption = document.createElement('p');
    caption.className = 'tour-model-caption';
    caption.textContent = info;
    stage.appendChild(caption);
  }
  this.labelLayer = document.createElement('div');
  this.labelLayer.className = 'tour-model-labels';
  stage.appendChild(this.labelLayer);
  viewport.appendChild(stage);
  this.stage = stage;

  this.renderer = new THREE.WebGLRenderer({ canvas: canvas, antialias: true });
  this.renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
  this.scene = new THREE.Scene();
  this.hemi = new THREE.HemisphereLight(0xffffff, 0x8a8a8a, SCAN_HEMI);
  this.scene.add(this.hemi);
  this.sun = new THREE.DirectionalLight(0xffffff, SCAN_SUN);
  this.sun.position.set(3, 8, 5);
  this.scene.add(this.sun);
  this.root = gltf.scene;
  this.scene.add(this.root);
  this.parts = prepare(this.root);
  this.ceilingCap = planOnly ? null : buildCeilingCap(this.parts);
  if (this.ceilingCap) {
    this.ceilingCap.visible = false;
    this.scene.add(this.ceilingCap);
  }
  this.clay = new THREE.MeshLambertMaterial({ color: 0xd1d1d1, side: THREE.DoubleSide });
  this.wire = new THREE.MeshBasicMaterial({ color: 0x7373ff, wireframe: true });
  this.hideSlabs = [];
  this.hideUniforms = { uHideA: { value: [] }, uHideB: { value: [] }, uHideC: { value: [] } };
  for (var slot = 0; slot < HIDE_SLOTS; slot++) {
    this.hideUniforms.uHideA.value.push(new THREE.Vector4());
    this.hideUniforms.uHideB.value.push(new THREE.Vector4());
    this.hideUniforms.uHideC.value.push(new THREE.Vector3());
  }
  this.parts.forEach(function (part) {
    patchHide(part.photo, self.hideUniforms);
    if (part.classId === CEILING_CLASS && part.photo.color) {
      part.photo.color.setHex(CEILING_TINT);
    }
  });
  patchHide(this.clay, this.hideUniforms);
  this.planLoad = null;

  var full = new THREE.Box3().setFromObject(this.root);
  var box = framingBox(this.parts, this.root);
  var center = box.getCenter(new THREE.Vector3());
  var size = Math.max(box.getSize(new THREE.Vector3()).length(), 1);
  var fullSize = Math.max(full.getSize(new THREE.Vector3()).length(), size);
  this.camera = new THREE.PerspectiveCamera(50, 1, 0.02, fullSize * 20);
  this.camera.position.copy(center).add(new THREE.Vector3(0, size * 0.8, size * 0.7));
  this.controls = new OrbitControls(this.camera, canvas);
  this.controls.target.copy(center);
  this.controls.enableDamping = true;
  this.controls.screenSpacePanning = true;
  this.controls.maxDistance = size * 5;
  this.controls.minDistance = size * 0.02;
  this.controls.zoomSpeed = ZOOM_SPEED;
  this.controls.update();
  this.home = { position: this.camera.position.clone(), target: center.clone() };
  this.homeOffset = new THREE.Vector3(0, size * 0.8, size * 0.7);
  this.homeFollowsAspect = true;
  var extras = gltf.scene.userData || {};
  var start = startViewOf(extras);
  if (start) {
    this.home.target.copy(start.target);
    this.homeOffset.copy(start.position).sub(start.target);
    this.homeFollowsAspect = false;
    this.controls.maxDistance = Math.max(this.controls.maxDistance, this.homeOffset.length() * 3);
  }
  var matched = matchRoomLabels(extras.rooms, rooms);
  this.labels = matched.map(function (label) {
    var node = document.createElement('span');
    node.className = 'tour-model-label';
    node.textContent = label.text;
    self.labelLayer.appendChild(node);
    return { node: node, position: label.position, behind: false };
  });
  this.projected = new THREE.Vector3();
  this.occlusionRay = new THREE.Raycaster();
  this.occlusionOn = true;
  this.cameraKey = '';
  this.idleSince = 0;
  this.labelsToCheck = 0;
  this.nextLabel = 0;
  this.hasWalls = this.parts.some(function (part) { return part.classId === WALL_CLASS; });
  this.atHome = true;
  this.onControlStart = function () { self.atHome = false; };
  this.controls.addEventListener('start', this.onControlStart);

  this.raycaster = new THREE.Raycaster();
  this.onDoubleClick = function (event) { self.focusAt(event.clientX, event.clientY); };
  canvas.addEventListener('dblclick', this.onDoubleClick);
  this.lastTap = 0;
  this.onTouchEnd = function (event) {
    if (event.changedTouches.length !== 1 || event.touches.length !== 0) {
      return;
    }
    var now = Date.now();
    if (now - self.lastTap < 300) {
      var touch = event.changedTouches[0];
      self.focusAt(touch.clientX, touch.clientY);
      self.lastTap = 0;
    } else {
      self.lastTap = now;
    }
  };
  canvas.addEventListener('touchend', this.onTouchEnd);
  this.setupWalk(canvas, center, box);
  this.onResize = function () { self.resize(); };
  window.addEventListener('resize', this.onResize);

  this.planOnly = !!planOnly;
  if (planOnly) {
    this.planRoot = this.root;
    this.setupPlan();
    this.layer = 'plan';
    this.applyLayer();
  }
  this.apply();
  this.resize();
  if (shared && shared.stand) {
    this.stand.set(shared.stand[0], shared.stand[1], shared.stand[2]);
    this.yaw = shared.yaw;
    this.pitch = shared.pitch;
    this.fov = shared.fov;
    this.hasStand = true;
    this.setNav(shared.nav || 'orbit');
  } else if (shared && shared.orbit) {
    this.camera.position.fromArray(shared.orbit.position);
    this.controls.target.fromArray(shared.orbit.target);
    this.atHome = false;
    this.controls.update();
  }
  this.buildBar();
  this.buildWalkButton();
  if (options && typeof options.enterRoom === 'number') {
    this.enterRoom(options.enterRoom, matched, Array.isArray(rooms) ? rooms.length : 0);
  }
  if (!planOnly && this.loadPlan) {
    this.planLoad = this.loadPlan();
    this.planLoad.then(function (gltf) { self.setupHide(gltf); }, function () { self.planLoad = null; });
  }
  var loop = function () {
    self.frameId = requestAnimationFrame(loop);
    self.controls.update();
    self.updateWalk();
    self.updatePlanWalls();
    self.updateHide();
    self.renderer.render(self.scene, self.camera);
    self.placeLabels();
  };
  loop();
}

Viewer.prototype.buildBar = function () {
  var self = this;
  clearNode(this.bar);
  (this.layer === 'scan' ? MODES : []).forEach(function (mode) {
    var btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'tour-model-btn' + (self.mode === mode ? ' is-active' : '');
    btn.textContent = t('model_mode_' + mode);
    btn.setAttribute('aria-pressed', self.mode === mode ? 'true' : 'false');
    btn.setAttribute('data-model-mode', mode);
    btn.addEventListener('click', function () {
      self.mode = mode;
      self.apply();
      self.buildBar();
    });
    self.bar.appendChild(btn);
  });
  if (this.labels.length > 0) {
    var names = document.createElement('button');
    names.type = 'button';
    names.className = 'tour-model-btn' + (this.showLabels ? ' is-active' : '');
    names.textContent = t('model_labels');
    names.setAttribute('aria-pressed', this.showLabels ? 'true' : 'false');
    names.setAttribute('data-model-mode', 'labels');
    names.addEventListener('click', function () {
      self.showLabels = !self.showLabels;
      self.labelLayer.hidden = !self.showLabels;
      self.buildBar();
    });
    this.bar.appendChild(names);
  }
  var reset = document.createElement('button');
  reset.type = 'button';
  reset.className = 'tour-model-btn';
  reset.textContent = t('model_reset_view');
  reset.setAttribute('data-model-mode', 'reset');
  reset.addEventListener('click', function () { self.resetView(); });
  this.bar.appendChild(reset);
};

Viewer.prototype.applyLayer = function () {
  var plan = this.layer === 'plan';
  this.root.visible = !plan;
  if (this.planRoot) {
    this.planRoot.visible = plan;
  }
  this.hemi.intensity = plan ? PLAN_HEMI : SCAN_HEMI;
  this.sun.intensity = plan ? PLAN_SUN : SCAN_SUN;
  if (this.pathBar) {
    this.pathBar.hidden = !plan;
  }
  this.apply();
};

Viewer.prototype.setupPlan = function () {
  var self = this;
  this.planWalls = [];
  this.planRoot.traverse(function (object) {
    var data = object.userData || {};
    if (object.isMesh && data.wall && data.inward && data.mid) {
      object.material = object.material.clone();
      self.planWalls.push({ mesh: object, mid: data.mid, inward: data.inward, fade: 1 });
    }
  });
  var extras = this.planRoot.userData || {};
  var points = Array.isArray(extras.path) ? extras.path.filter(function (p) { return Array.isArray(p) && p.length >= 6; }) : [];
  if (points.length < 2) {
    return;
  }
  this.planPath = { points: points, total: Math.max(Number(extras.path_total) || points.length, points.length) };
  var marker = new THREE.Group();
  var material = new THREE.MeshBasicMaterial({ color: 0x6b5bff, depthTest: false, transparent: true });
  var body = new THREE.Mesh(new THREE.SphereGeometry(0.1, 16, 12), material);
  var cone = new THREE.Mesh(new THREE.ConeGeometry(0.07, 0.28, 12), material);
  cone.rotation.x = Math.PI / 2;
  cone.position.z = 0.22;
  body.renderOrder = 10;
  cone.renderOrder = 10;
  marker.add(body);
  marker.add(cone);
  this.pathMarker = marker;
  this.planRoot.add(marker);
  var bar = document.createElement('div');
  bar.className = 'tour-model-path';
  var slider = document.createElement('input');
  slider.type = 'range';
  slider.min = '0';
  slider.max = String(points.length - 1);
  slider.value = '0';
  slider.step = '1';
  slider.setAttribute('data-model-path', 'slider');
  var label = document.createElement('span');
  label.className = 'tour-model-path-label';
  bar.appendChild(slider);
  bar.appendChild(label);
  var update = function () { self.showPathPoint(Number(slider.value), label); };
  slider.addEventListener('input', update);
  this.stage.appendChild(bar);
  this.pathBar = bar;
  update();
};

Viewer.prototype.showPathPoint = function (index, label) {
  var path = this.planPath;
  var point = path.points[Math.max(0, Math.min(index, path.points.length - 1))];
  this.pathMarker.position.set(point[1], point[2], point[3]);
  this.pathMarker.rotation.y = Math.atan2(point[4], point[5]);
  var count = Math.round(index * (path.total - 1) / Math.max(path.points.length - 1, 1)) + 1;
  label.textContent = t('model_path_label', { n: count, total: path.total });
};

Viewer.prototype.setupHide = function (gltf) {
  var slabs = [];
  gltf.scene.updateMatrixWorld(true);
  var point = new THREE.Vector3();
  gltf.scene.traverse(function (object) {
    var data = object.userData || {};
    if (!object.isMesh || !data.wall || !data.inward || !data.mid || slabs.length >= HIDE_SLOTS) {
      return;
    }
    var ix = data.inward[0];
    var iz = data.inward[1];
    var dx = -iz;
    var dz = ix;
    var position = object.geometry.getAttribute('position');
    var box = { u0: Infinity, u1: -Infinity, n0: Infinity, n1: -Infinity, y0: Infinity, y1: -Infinity };
    for (var i = 0; i < position.count; i++) {
      point.fromBufferAttribute(position, i).applyMatrix4(object.matrixWorld);
      var u = point.x * dx + point.z * dz;
      var n = point.x * ix + point.z * iz;
      box.u0 = Math.min(box.u0, u);
      box.u1 = Math.max(box.u1, u);
      box.n0 = Math.min(box.n0, n);
      box.n1 = Math.max(box.n1, n);
      box.y0 = Math.min(box.y0, point.y);
      box.y1 = Math.max(box.y1, point.y);
    }
    if (!isFinite(box.u0)) {
      return;
    }
    slabs.push({ mid: data.mid, inward: data.inward, dx: dx, dz: dz, box: box });
  });
  var a = this.hideUniforms.uHideA.value;
  var b = this.hideUniforms.uHideB.value;
  var c = this.hideUniforms.uHideC.value;
  slabs.forEach(function (slab, slot) {
    a[slot].set(slab.dx, slab.dz, slab.box.u0, slab.box.u1);
    b[slot].set(slab.inward[0], slab.inward[1], slab.box.n0 - HIDE_OUTSIDE_M, slab.box.n1 + HIDE_DEPTH_M);
    c[slot].set(0, slab.box.y0 - 0.05, slab.box.y1 + HIDE_HEIGHT_M);
  });
  this.hideSlabs = slabs;
};

Viewer.prototype.updateHide = function () {
  if (this.hideSlabs.length === 0) {
    return;
  }
  var camera = this.camera.position;
  var c = this.hideUniforms.uHideC.value;
  var on = this.layer === 'scan';
  this.hideSlabs.forEach(function (slab, slot) {
    var outside = (camera.x - slab.mid[0]) * slab.inward[0] + (camera.z - slab.mid[1]) * slab.inward[1] < -0.05;
    c[slot].x = on && outside ? 1 : 0;
  });
};

Viewer.prototype.updatePlanWalls = function () {
  if (this.layer !== 'plan' || this.planWalls.length === 0) {
    return;
  }
  var camera = this.camera.position;
  this.planWalls.forEach(function (wall) {
    var outside = (camera.x - wall.mid[0]) * wall.inward[0] + (camera.z - wall.mid[1]) * wall.inward[1] < -0.05;
    var target = outside ? 0 : 1;
    wall.fade += (target - wall.fade) * 0.25;
    if (Math.abs(target - wall.fade) < 0.02) {
      wall.fade = target;
    }
    var material = wall.mesh.material;
    wall.mesh.visible = wall.fade > 0.02;
    material.transparent = wall.fade < 0.99;
    material.opacity = wall.fade;
    material.depthWrite = wall.fade >= 0.99;
  });
};

Viewer.prototype.apply = function () {
  var self = this;
  this.scene.background = new THREE.Color(this.layer === 'plan' ? PLAN_BACKGROUND : this.mode === 'mesh' ? 0x000000 : 0xededed);
  if (this.planOnly) {
    return;
  }
  this.parts.forEach(function (part) {
    part.mesh.material = self.mode === 'photo' ? part.photo : self.mode === 'clay' ? self.clay : self.wire;
    part.mesh.visible = part.classId !== CEILING_CLASS || self.showCeiling || self.mode === 'mesh';
  });
  if (this.ceilingCap) {
    this.ceilingCap.visible = this.showCeiling && this.mode !== 'mesh';
    this.ceilingCap.material = this.mode === 'clay' ? this.clay : this.ceilingCap.userData.tint;
  }
};

Viewer.prototype.focusAt = function (clientX, clientY) {
  if (this.nav === 'walk') {
    return;
  }
  var rect = this.renderer.domElement.getBoundingClientRect();
  var pointer = new THREE.Vector2(((clientX - rect.left) / rect.width) * 2 - 1, -((clientY - rect.top) / rect.height) * 2 + 1);
  this.raycaster.setFromCamera(pointer, this.camera);
  var hits = this.raycaster.intersectObject(this.layer === 'plan' && this.planRoot ? this.planRoot : this.root, true).filter(function (hit) { return hit.object.visible; });
  if (hits.length === 0) {
    return;
  }
  var offset = this.camera.position.clone().sub(this.controls.target);
  this.atHome = false;
  this.controls.target.copy(hits[0].point);
  this.camera.position.copy(hits[0].point).add(offset.multiplyScalar(0.6));
  this.controls.update();
  if (hits[0].face && this.hitNormal(hits[0]).y >= FLOOR_NORMAL_Y) {
    this.stand.copy(hits[0].point);
    this.hasStand = true;
    this.marker.visible = true;
    this.marker.position.copy(this.stand);
    this.save();
  }
};

Viewer.prototype.checkOcclusion = function () {
  var key = this.camera.position.toArray().concat(this.controls.target.toArray()).map(function (v) { return v.toFixed(3); }).join(',') + this.mode + this.showCeiling + this.layer;
  var now = performance.now();
  if (key !== this.cameraKey) {
    this.cameraKey = key;
    this.idleSince = now;
    this.labelsToCheck = this.labels.length;
    return;
  }
  if (!this.occlusionOn || this.labelsToCheck === 0 || now - this.idleSince < OCCLUSION_IDLE_MS) {
    return;
  }
  var label = this.labels[this.nextLabel % this.labels.length];
  this.nextLabel = (this.nextLabel + 1) % this.labels.length;
  this.labelsToCheck -= 1;
  if (this.mode === 'mesh' || this.layer === 'plan') {
    label.behind = false;
    return;
  }
  var hasWalls = this.hasWalls;
  var occluders = this.parts.filter(function (part) {
    return part.mesh.visible && (hasWalls ? part.classId === WALL_CLASS : true);
  }).map(function (part) { return part.mesh; });
  var direction = label.position.clone().sub(this.camera.position);
  var distance = direction.length();
  if (distance <= OCCLUSION_GAP_M * 2) {
    label.behind = false;
    return;
  }
  this.occlusionRay.set(this.camera.position, direction.divideScalar(distance));
  this.occlusionRay.near = 0;
  this.occlusionRay.far = distance - OCCLUSION_GAP_M;
  var started = performance.now();
  label.behind = this.occlusionRay.intersectObjects(occluders, false).length > 0;
  if (performance.now() - started > OCCLUSION_SLOW_MS) {
    this.occlusionOn = false;
    this.labels.forEach(function (each) { each.behind = false; });
  }
};

Viewer.prototype.placeLabels = function () {
  if (this.labels.length === 0 || !this.showLabels) {
    return;
  }
  this.checkOcclusion();
  var width = this.stage.clientWidth;
  var height = this.stage.clientHeight;
  var self = this;
  this.labels.forEach(function (label) {
    self.projected.copy(label.position).project(self.camera);
    var visible = self.projected.z > -1 && self.projected.z < 1 && Math.abs(self.projected.x) <= 1 && Math.abs(self.projected.y) <= 1;
    label.node.hidden = !visible;
    label.node.classList.toggle('is-behind', label.behind);
    if (visible) {
      var x = (self.projected.x + 1) / 2 * width;
      var y = (1 - self.projected.y) / 2 * height;
      label.node.style.transform = 'translate(' + x.toFixed(1) + 'px, ' + y.toFixed(1) + 'px) translate(-50%, -50%)';
    }
  });
};

Viewer.prototype.activeRoot = function () {
  return this.layer === 'plan' && this.planRoot ? this.planRoot : this.root;
};

Viewer.prototype.pick = function (clientX, clientY) {
  var rect = this.renderer.domElement.getBoundingClientRect();
  var pointer = new THREE.Vector2(((clientX - rect.left) / rect.width) * 2 - 1, -((clientY - rect.top) / rect.height) * 2 + 1);
  this.raycaster.setFromCamera(pointer, this.camera);
  var hits = this.raycaster.intersectObject(this.activeRoot(), true).filter(function (hit) { return hit.object.visible && hit.face; });
  return hits.length > 0 ? hits[0] : null;
};

Viewer.prototype.hitNormal = function (hit) {
  return hit.face.normal.clone().transformDirection(hit.object.matrixWorld);
};

Viewer.prototype.visibleHits = function () {
  return this.raycaster.intersectObject(this.activeRoot(), true).filter(function (each) { return each.object.visible && each.face; });
};

Viewer.prototype.makePickMaterial = function (fragment) {
  return new THREE.ShaderMaterial({ vertexShader: PICK_VERTEX, fragmentShader: fragment, uniforms: { uFar: { value: this.camera.far } }, side: THREE.DoubleSide });
};

Viewer.prototype.renderPick = function (camera, withNormal) {
  var renderer = this.renderer;
  var scene = this.scene;
  var shownReticle = this.reticle.visible;
  var shownMarker = this.marker.visible;
  var background = scene.background;
  var clear = renderer.getClearColor(new THREE.Color());
  var clearAlpha = renderer.getClearAlpha();
  var target = this.pickTarget;
  var read = function (material) {
    var bytes = new Uint8Array(4);
    scene.overrideMaterial = material;
    renderer.setRenderTarget(target);
    renderer.render(scene, camera);
    renderer.readRenderTargetPixels(target, 0, 0, 1, 1, bytes);
    return bytes;
  };
  var shownCap = this.ceilingCap ? this.ceilingCap.visible : false;
  if (this.ceilingCap) {
    this.ceilingCap.visible = false;
  }
  this.reticle.visible = false;
  this.marker.visible = false;
  scene.background = null;
  renderer.setClearColor(0xffffff, 1);
  var side = this.layer === 'plan' ? THREE.DoubleSide : THREE.FrontSide;
  this.pickDepth.side = side;
  this.pickNormal.side = side;
  this.pickDepth.uniforms.uFar.value = camera.far;
  var depthBytes = read(this.pickDepth);
  var normalBytes = withNormal ? read(this.pickNormal) : null;
  scene.overrideMaterial = null;
  renderer.setRenderTarget(null);
  renderer.setClearColor(clear, clearAlpha);
  scene.background = background;
  this.reticle.visible = shownReticle;
  this.marker.visible = shownMarker;
  if (this.ceilingCap) {
    this.ceilingCap.visible = shownCap;
  }
  var value = depthBytes[0] / 255 + depthBytes[1] / 65025 + depthBytes[2] / 16581375 + depthBytes[3] / 4228250625;
  if (value >= 0.985) {
    return null;
  }
  var normal = null;
  if (normalBytes) {
    normal = new THREE.Vector3(normalBytes[0] / 255 * 2 - 1, normalBytes[1] / 255 * 2 - 1, normalBytes[2] / 255 * 2 - 1).normalize();
    normal.transformDirection(camera.matrixWorld);
  }
  return { distance: value * camera.far, normal: normal };
};

Viewer.prototype.gpuPick = function (clientX, clientY) {
  var rect = this.renderer.domElement.getBoundingClientRect();
  var px = clientX - rect.left;
  var py = clientY - rect.top;
  if (px < 0 || py < 0 || px >= rect.width || py >= rect.height) {
    return null;
  }
  this.raycaster.setFromCamera(new THREE.Vector2((px / rect.width) * 2 - 1, -(py / rect.height) * 2 + 1), this.camera);
  var origin = this.raycaster.ray.origin.clone();
  var direction = this.raycaster.ray.direction.clone();
  this.camera.setViewOffset(rect.width, rect.height, Math.floor(px), Math.floor(py), 1, 1);
  var result = this.renderPick(this.camera, true);
  this.camera.clearViewOffset();
  if (!result) {
    return null;
  }
  return { point: origin.addScaledVector(direction, result.distance), normal: result.normal, distance: result.distance };
};

Viewer.prototype.gpuRay = function (origin, direction, far, withNormal) {
  if (!this.rayCamera) {
    this.rayCamera = new THREE.PerspectiveCamera(0.5, 1, 0.02, this.camera.far);
  }
  var camera = this.rayCamera;
  camera.position.copy(origin);
  camera.up.set(0, 1, 0);
  if (Math.abs(direction.y) > 0.99) {
    camera.up.set(0, 0, -1);
  }
  camera.lookAt(origin.clone().add(direction));
  camera.updateMatrixWorld(true);
  var result = this.renderPick(camera, withNormal);
  if (!result || result.distance > far) {
    return null;
  }
  return { point: origin.clone().addScaledVector(direction, result.distance), normal: result.normal, distance: result.distance };
};

Viewer.prototype.surfaceAt = function (clientX, clientY, withStand) {
  var hit = this.gpuPick(clientX, clientY);
  if (!hit || hit.distance > WALK_REACH_M * 2) {
    return null;
  }
  var stand = null;
  if (withStand) {
    var level = hit.normal.y >= FLOOR_NORMAL_Y && Math.abs(hit.point.y - this.stand.y) <= STAND_STEP_M;
    stand = level ? hit.point.clone() : this.floorNear(hit.point);
  }
  return { point: hit.point, normal: hit.normal, stand: stand };
};

Viewer.prototype.floorNear = function (point) {
  var toward = this.camera.position.clone().sub(point);
  toward.y = 0;
  if (toward.lengthSq() > 1e-6) {
    toward.normalize();
  }
  var origin = point.clone().addScaledVector(toward, 0.7);
  origin.y = point.y + 0.3;
  var hit = this.gpuRay(origin, new THREE.Vector3(0, -1, 0), 4, true);
  return hit && hit.normal.y >= FLOOR_NORMAL_Y ? hit.point : null;
};

Viewer.prototype.clearance = function (floorPoint) {
  var pos = new THREE.Vector3(floorPoint.x, floorPoint.y + WALK_EYE_M, floorPoint.z);
  var dir = new THREE.Vector3();
  for (var pass = 0; pass < 2; pass++) {
    var moved = false;
    for (var i = 0; i < 8; i++) {
      var angle = i * Math.PI / 4;
      dir.set(Math.cos(angle), 0, Math.sin(angle));
      var hit = this.gpuRay(pos, dir, WALK_GAP_M, false);
      if (hit && hit.distance < WALK_GAP_M) {
        pos.addScaledVector(dir, -(WALK_GAP_M - hit.distance));
        moved = true;
      }
    }
    if (!moved) {
      break;
    }
  }
  return new THREE.Vector3(pos.x, floorPoint.y, pos.z);
};

Viewer.prototype.defaultStand = function (center, box) {
  var probes = [[0, 0], [0.5, 0], [-0.5, 0], [0, 0.5], [0, -0.5]];
  var size = box.getSize(new THREE.Vector3());
  for (var i = 0; i < probes.length; i++) {
    var origin = new THREE.Vector3(center.x + probes[i][0] * size.x * 0.3, box.max.y + 1, center.z + probes[i][1] * size.z * 0.3);
    var hit = this.gpuRay(origin, new THREE.Vector3(0, -1, 0), this.camera.far, true);
    if (hit && hit.normal.y >= FLOOR_NORMAL_Y) {
      return hit.point;
    }
  }
  return new THREE.Vector3(center.x, box.min.y, center.z);
};

Viewer.prototype.makeReticle = function () {
  var group = new THREE.Group();
  var inner = new THREE.Mesh(new THREE.RingGeometry(0.15, 0.2, 48), new THREE.MeshBasicMaterial({ color: 0xffffff, transparent: true, opacity: 0.95, depthTest: false, side: THREE.DoubleSide }));
  var outer = new THREE.Mesh(new THREE.RingGeometry(0.2, 0.235, 48), new THREE.MeshBasicMaterial({ color: 0x1b1b2b, transparent: true, opacity: 0.55, depthTest: false, side: THREE.DoubleSide }));
  var dot = new THREE.Mesh(new THREE.CircleGeometry(0.04, 20), new THREE.MeshBasicMaterial({ color: 0xffffff, depthTest: false, side: THREE.DoubleSide }));
  [inner, outer, dot].forEach(function (mesh) {
    mesh.rotation.x = -Math.PI / 2;
    mesh.renderOrder = 11;
    group.add(mesh);
  });
  group.visible = false;
  return group;
};

Viewer.prototype.makeMarker = function () {
  var group = new THREE.Group();
  var material = new THREE.MeshBasicMaterial({ color: 0x6b5bff, depthTest: false, transparent: true, opacity: 0.95 });
  var ring = new THREE.Mesh(new THREE.RingGeometry(0.18, 0.26, 40), material);
  ring.rotation.x = -Math.PI / 2;
  ring.position.y = 0.02;
  var post = new THREE.Mesh(new THREE.CylinderGeometry(0.015, 0.015, WALK_EYE_M, 8), material);
  post.position.y = WALK_EYE_M / 2;
  var head = new THREE.Mesh(new THREE.SphereGeometry(0.1, 16, 12), material);
  head.position.y = WALK_EYE_M;
  var cone = new THREE.Mesh(new THREE.ConeGeometry(0.08, 0.3, 14), material);
  cone.rotation.x = -Math.PI / 2;
  cone.position.set(0, WALK_EYE_M, -0.26);
  [ring, post, head, cone].forEach(function (mesh) {
    mesh.renderOrder = 12;
    group.add(mesh);
  });
  group.visible = false;
  return group;
};

Viewer.prototype.setupWalk = function (canvas, center, box) {
  var self = this;
  this.nav = 'orbit';
  this.stand = new THREE.Vector3();
  this.hasStand = false;
  this.yaw = 0;
  this.pitch = 0;
  this.fov = WALK_FOV_DEFAULT;
  this.glide = null;
  this.pointers = new Map();
  this.pinchDistance = 0;
  this.reticle = this.makeReticle();
  this.marker = this.makeMarker();
  this.scene.add(this.reticle);
  this.scene.add(this.marker);
  this.reticleHideAt = 0;
  this.hoverAt = null;
  this.pickTarget = new THREE.WebGLRenderTarget(1, 1);
  this.pickDepth = this.makePickMaterial(PICK_DEPTH_FRAGMENT);
  this.pickNormal = this.makePickMaterial(PICK_NORMAL_FRAGMENT);
  this.standSeed = { center: center, box: box };
  var down = function (event) {
    if (self.nav !== 'walk') {
      return;
    }
    canvas.setPointerCapture(event.pointerId);
    self.pointers.set(event.pointerId, { x: event.clientX, y: event.clientY, sx: event.clientX, sy: event.clientY, at: performance.now(), moved: false });
    if (self.pointers.size === 2) {
      self.pinchDistance = self.pointerSpan();
    }
  };
  var move = function (event) {
    if (self.nav !== 'walk') {
      return;
    }
    var pointer = self.pointers.get(event.pointerId);
    if (!pointer) {
      if (event.pointerType === 'mouse') {
        self.hoverAt = { x: event.clientX, y: event.clientY };
      }
      return;
    }
    var dx = event.clientX - pointer.x;
    var dy = event.clientY - pointer.y;
    pointer.x = event.clientX;
    pointer.y = event.clientY;
    if (Math.hypot(pointer.x - pointer.sx, pointer.y - pointer.sy) > WALK_TAP_PX) {
      pointer.moved = true;
    }
    if (self.pointers.size >= 2) {
      var span = self.pointerSpan();
      if (self.pinchDistance > 0 && span > 0) {
        self.setFov(self.fov * Math.pow(self.pinchDistance / span, ZOOM_SPEED));
      }
      self.pinchDistance = span;
      self.reticle.visible = false;
      return;
    }
    if (pointer.moved) {
      var scale = (self.fov * Math.PI / 180) / Math.max(canvas.clientHeight, 1);
      self.yaw += dx * scale * WALK_YAW_GAIN;
      self.pitch = Math.max(-1.45, Math.min(1.45, self.pitch + dy * scale * WALK_PITCH_GAIN));
      self.reticle.visible = false;
      self.save();
    }
  };
  var up = function (event) {
    var pointer = self.pointers.get(event.pointerId);
    if (!pointer) {
      return;
    }
    var alone = self.pointers.size === 1;
    self.pointers.delete(event.pointerId);
    self.pinchDistance = 0;
    if (alone && !pointer.moved && performance.now() - pointer.at < WALK_TAP_MS && event.type === 'pointerup') {
      var surface = self.surfaceAt(event.clientX, event.clientY, true);
      if (surface) {
        self.showReticle(surface, 700);
        if (surface.stand) {
          self.teleport(surface.stand);
        }
      }
    }
  };
  var wheel = function (event) {
    if (self.nav !== 'walk') {
      return;
    }
    event.preventDefault();
    self.setFov(self.fov * Math.exp(event.deltaY * 0.0015 * ZOOM_SPEED));
  };
  var leave = function () {
    self.hoverAt = null;
    self.reticle.visible = false;
  };
  canvas.addEventListener('pointerdown', down);
  canvas.addEventListener('pointermove', move);
  canvas.addEventListener('pointerup', up);
  canvas.addEventListener('pointercancel', up);
  canvas.addEventListener('pointerleave', leave);
  canvas.addEventListener('wheel', wheel, { passive: false });
  this.walkListeners = { down: down, move: move, up: up, wheel: wheel, leave: leave };
};

Viewer.prototype.buildWalkButton = function () {
  var self = this;
  var icon =window.TourStands && window.TourStands.icons ? window.TourStands.icons.walk : '';
  var btn = document.createElement('button');
  btn.type = 'button';
  btn.className = 'tour-stand-tool is-round tour-model-walk';
  btn.innerHTML = icon;
  btn.setAttribute('aria-label', t('model_nav_walk'));
  btn.setAttribute('data-tip', t('model_nav_walk'));
  btn.setAttribute('data-model-nav', 'walk');
  btn.addEventListener('click', function () { self.setNav(self.nav === 'walk' ? 'orbit' : 'walk'); });
  this.stage.appendChild(btn);
  this.walkButton = btn;
  this.syncWalkButton();
};

Viewer.prototype.syncWalkButton = function () {
  if (!this.walkButton) {
    return;
  }
  var walking = this.nav === 'walk';
  this.walkButton.classList.toggle('is-active', walking);
  this.walkButton.setAttribute('aria-pressed', walking ? 'true' : 'false');
  this.walkButton.setAttribute('aria-label', t(walking ? 'model_nav_orbit' : 'model_nav_walk'));
  this.walkButton.setAttribute('data-tip', t(walking ? 'model_nav_orbit' : 'model_nav_walk'));
};

Viewer.prototype.pointerSpan = function () {
  var list = Array.from(this.pointers.values());
  return list.length < 2 ? 0 : Math.hypot(list[0].x - list[1].x, list[0].y - list[1].y);
};

Viewer.prototype.setFov = function (value) {
  this.fov = Math.max(WALK_FOV_MIN, Math.min(WALK_FOV_MAX, value));
  this.save();
};

Viewer.prototype.showReticle = function (surface, holdMs) {
  if (!surface) {
    this.reticle.visible = false;
    return;
  }
  var distance = this.camera.position.distanceTo(surface.point);
  var scale = Math.max(0.7, Math.min(2.6, distance * 0.22));
  this.reticle.position.copy(surface.point).addScaledVector(surface.normal, 0.012);
  this.reticle.quaternion.setFromUnitVectors(new THREE.Vector3(0, 1, 0), surface.normal);
  this.reticle.scale.set(scale, scale, scale);
  this.reticle.visible = true;
  this.reticleHideAt = holdMs > 0 ? performance.now() + holdMs : 0;
};

Viewer.prototype.teleport = function (point) {
  this.glide = { from: this.stand.clone(), to: this.clearance(point), start: performance.now() };
};

Viewer.prototype.save = function () {
  if (!this.hasStand) {
    return;
  }
  shared = { stand: [this.stand.x, this.stand.y, this.stand.z], yaw: this.yaw, pitch: this.pitch, fov: this.fov, nav: this.nav };
};

Viewer.prototype.setNav = function (nav) {
  if (nav === 'walk' && !this.hasStand) {
    var seed = this.standSeed;
    this.stand.copy(this.clearance(this.defaultStand(seed.center, seed.box)));
    var forward = this.controls.target.clone().sub(this.camera.position);
    this.yaw = Math.atan2(-forward.x, -forward.z);
    this.pitch = -0.1;
    this.hasStand = true;
  }
  this.nav = nav;
  this.showCeiling = nav === 'walk';
  this.apply();
  this.syncWalkButton();
  this.glide = null;
  this.reticle.visible = false;
  if (nav === 'walk') {
    this.controls.enabled = false;
    this.marker.visible = false;
    this.camera.fov = this.fov;
    this.camera.updateProjectionMatrix();
    this.applyWalkPose();
  } else {
    this.controls.enabled = true;
    this.camera.fov = 50;
    this.camera.updateProjectionMatrix();
    if (this.hasStand) {
      this.marker.visible = true;
      this.marker.position.copy(this.stand);
      this.marker.rotation.y = this.yaw;
      var target = this.stand.clone();
      target.y += 1;
      var back = new THREE.Vector3(Math.sin(this.yaw), 0, Math.cos(this.yaw));
      this.atHome = false;
      this.controls.target.copy(target);
      this.camera.position.copy(target).addScaledVector(back, ORBIT_BACK_M);
      this.camera.position.y += ORBIT_UP_M;
      this.controls.update();
    }
  }
  this.save();
};

Viewer.prototype.enterRoom = function (roomIndex, matched, roomCount) {
  var mark = null;
  for (var i = 0; i < matched.length; i++) {
    if (matched[i].room === roomIndex) {
      mark = matched[i].center;
      break;
    }
  }
  if (!mark && roomCount !== 1) {
    return;
  }
  var seed = this.standSeed;
  var center = mark ? new THREE.Vector3(mark[0], mark[1], mark[2]) : seed.center;
  this.stand.copy(this.clearance(this.defaultStand(center, seed.box)));
  var eye = new THREE.Vector3(this.stand.x, this.stand.y + WALK_EYE_M, this.stand.z);
  var dir = new THREE.Vector3();
  var bestYaw = 0;
  var bestRoom = -1;
  for (var k = 0; k < ENTER_LOOK_STEPS; k++) {
    var yaw = k * Math.PI * 2 / ENTER_LOOK_STEPS;
    dir.set(-Math.sin(yaw), 0, -Math.cos(yaw));
    var hit = this.gpuRay(eye, dir, this.camera.far, false);
    var room = hit ? hit.distance : this.camera.far;
    if (room > bestRoom) {
      bestRoom = room;
      bestYaw = yaw;
    }
  }
  this.yaw = bestYaw;
  this.pitch = -0.1;
  this.hasStand = true;
  this.setNav('walk');
};

Viewer.prototype.applyWalkPose = function () {
  this.camera.position.set(this.stand.x, this.stand.y + WALK_EYE_M, this.stand.z);
  this.camera.rotation.set(this.pitch, this.yaw, 0, 'YXZ');
};

Viewer.prototype.updateWalk = function () {
  if (this.hoverAt && this.nav === 'walk' && this.pointers.size === 0) {
    var spot = this.hoverAt;
    this.hoverAt = null;
    this.showReticle(this.surfaceAt(spot.x, spot.y, false), 0);
  }
  if (this.reticle.visible && this.reticleHideAt > 0 && performance.now() > this.reticleHideAt) {
    this.reticle.visible = false;
  }
  if (this.reticle.visible) {
    var pulse = 1 + Math.sin(performance.now() / 260) * 0.05;
    this.reticle.children.forEach(function (mesh) { mesh.scale.set(pulse, pulse, pulse); });
  }
  if (this.nav !== 'walk') {
    return;
  }
  if (this.glide) {
    var k = Math.min(1, (performance.now() - this.glide.start) / WALK_GLIDE_MS);
    var eased = k < 0.5 ? 2 * k * k : 1 - Math.pow(-2 * k + 2, 2) / 2;
    this.stand.copy(this.glide.from).lerp(this.glide.to, eased);
    if (k >= 1) {
      this.glide = null;
      this.save();
    }
  }
  if (Math.abs(this.camera.fov - this.fov) > 0.01) {
    this.camera.fov = this.fov;
    this.camera.updateProjectionMatrix();
  }
  this.applyWalkPose();
};

Viewer.prototype.resetView = function () {
  if (this.nav === 'walk') {
    this.setNav('orbit');
  }
  this.atHome = true;
  this.camera.position.copy(this.home.position);
  this.controls.target.copy(this.home.target);
  this.controls.update();
};

Viewer.prototype.resize = function () {
  var width = Math.max(this.stage.clientWidth, 1);
  var height = Math.max(this.stage.clientHeight, 1);
  this.renderer.setSize(width, height, false);
  this.camera.aspect = width / height;
  this.camera.updateProjectionMatrix();
  var scale = this.homeFollowsAspect ? Math.min(PORTRAIT_MAX_PULL_BACK, Math.max(1, 1 / this.camera.aspect)) : 1;
  this.home.position.copy(this.home.target).add(this.homeOffset.clone().multiplyScalar(scale));
  if (this.atHome) {
    this.camera.position.copy(this.home.position);
    this.controls.target.copy(this.home.target);
    this.controls.update();
  }
};

Viewer.prototype.dispose = function () {
  this.disposed = true;
  if (!this.hasStand && !this.atHome) {
    shared = { orbit: { position: this.camera.position.toArray(), target: this.controls.target.toArray() } };
  }
  var canvasNode = this.renderer.domElement;
  var listeners = this.walkListeners;
  canvasNode.removeEventListener('pointerdown', listeners.down);
  canvasNode.removeEventListener('pointermove', listeners.move);
  canvasNode.removeEventListener('pointerup', listeners.up);
  canvasNode.removeEventListener('pointercancel', listeners.up);
  canvasNode.removeEventListener('pointerleave', listeners.leave);
  canvasNode.removeEventListener('wheel', listeners.wheel);
  cancelAnimationFrame(this.frameId);
  window.removeEventListener('resize', this.onResize);
  this.renderer.domElement.removeEventListener('dblclick', this.onDoubleClick);
  this.renderer.domElement.removeEventListener('touchend', this.onTouchEnd);
  this.controls.removeEventListener('start', this.onControlStart);
  this.controls.dispose();
  this.root.traverse(function (object) {
    if (object.isMesh) {
      object.geometry.dispose();
    }
  });
  this.parts.forEach(function (part) {
    if (part.photo.map) {
      part.photo.map.dispose();
    }
    part.photo.dispose();
  });
  if (this.planRoot) {
    this.planRoot.traverse(function (object) {
      if (!object.isMesh) {
        return;
      }
      object.geometry.dispose();
      if (object.material.map) {
        object.material.map.dispose();
      }
      object.material.dispose();
    });
  }
  this.clay.dispose();
  this.wire.dispose();
  this.renderer.dispose();
};

function caption(model) {
  if (!model) {
    return '';
  }
  var parts = [];
  if (typeof model.triangles === 'number') {
    parts.push(t('model_triangles', { count: model.triangles.toLocaleString() }));
  }
  if (typeof model.photos === 'number' && model.photos > 0) {
    parts.push(t(model.photos === 1 ? 'model_photo_one' : 'model_photos', { count: model.photos }));
  }
  return parts.join(' · ');
}

function render(viewport, model, buildUrl, rooms, options) {
  stop();
  if (!model || !model.url) {
    status(viewport, t('model_unavailable'), false);
    return;
  }
  var loading = status(viewport, t('loading_3d'), false);
  var token = {};
  active = { dispose: function () { token.cancelled = true; } };
  var ktx2 = typeof model.ktx2_url === 'string' && isPhone() ? compressedLoader() : null;
  var load = function (url, loader) {
    return download(url, loading, token).then(function (buffer) {
      return new Promise(function (resolve, reject) {
        var gltfLoader = new GLTFLoader();
        var timer = null;
        if (loader) {
          gltfLoader.setKTX2Loader(loader);
          timer = setTimeout(function () { reject(new Error('compressed photos took too long')); }, KTX2_PARSE_TIMEOUT_MS);
        }
        gltfLoader.parse(buffer, '', function (gltf) {
          clearTimeout(timer);
          resolve(gltf);
        }, function (err) {
          clearTimeout(timer);
          reject(err);
        });
      });
    });
  };
  var loaded = ktx2
    ? load(buildUrl(model.ktx2_url), ktx2).then(function (gltf) {
      ktx2.dispose();
      return gltf;
    }, function () {
      ktx2.dispose();
      return token.cancelled ? Promise.reject(new Error('cancelled')) : load(buildUrl(model.url), null);
    })
    : load(buildUrl(model.url), null);
  loaded
    .then(function (gltf) {
      if (token.cancelled) {
        return;
      }
      fitTextures(gltf.scene, textureBudget());
      var planLoader = typeof model.plan_url === 'string' ? function () { return load(buildUrl(model.plan_url), null); } : null;
      active = new Viewer(viewport, gltf, caption(model), rooms, planLoader, false, options);
    })
    .catch(function (err) {
      if (token.cancelled) {
        return;
      }
      status(viewport, t('model_load_failed', { reason: err && err.message ? err.message : 'unknown error' }), true);
    });
}

function renderPlan(viewport, planUrl, buildUrl, rooms) {
  stop();
  if (typeof planUrl !== 'string' || !planUrl) {
    status(viewport, t('model_unavailable'), false);
    return;
  }
  var loading = status(viewport, t('model_plan_loading'), false);
  var token = {};
  active = { dispose: function () { token.cancelled = true; } };
  download(buildUrl(planUrl), loading, token)
    .then(function (buffer) {
      return new Promise(function (resolve, reject) {
        new GLTFLoader().parse(buffer, '', resolve, reject);
      });
    })
    .then(function (gltf) {
      if (token.cancelled) {
        return;
      }
      active = new Viewer(viewport, gltf, '', rooms, null, true);
    })
    .catch(function (err) {
      if (token.cancelled) {
        return;
      }
      status(viewport, t('model_plan_failed', { reason: err && err.message ? err.message : 'unknown error' }), true);
    });
}

function download(url, loading, token) {
  return fetch(url, { credentials: 'omit' })
    .then(function (res) {
      if (!res.ok) {
        throw new Error('HTTP ' + res.status);
      }
      var total = Number(res.headers.get('Content-Length')) || 0;
      if (!res.body || !total) {
        return res.arrayBuffer();
      }
      var reader = res.body.getReader();
      var chunks = [];
      var received = 0;
      var pump = function () {
        return reader.read().then(function (step) {
          if (step.done) {
            var out = new Uint8Array(received);
            var at = 0;
            chunks.forEach(function (chunk) { out.set(chunk, at); at += chunk.length; });
            return out.buffer;
          }
          chunks.push(step.value);
          received += step.value.length;
          if (!token.cancelled) {
            loading.textContent = t('model_loading_percent', { percent: Math.min(100, Math.round(received * 100 / total)) });
          }
          return pump();
        });
      };
      return pump();
    });
}

window.TourModel = { render: render, renderPlan: renderPlan, stop: stop };
window.dispatchEvent(new Event('tourmodelready'));
