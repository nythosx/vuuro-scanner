import * as THREE from './vendor/three/three.module.min.js';
import { GLTFLoader } from './vendor/three/GLTFLoader.js';
import { KTX2Loader } from './vendor/three/KTX2Loader.js';
import { OrbitControls } from './vendor/three/OrbitControls.js';

var CEILING_CLASS = 3;
var WALL_CLASS = 1;
var OCCLUSION_IDLE_MS = 250;
var OCCLUSION_SLOW_MS = 60;
var OCCLUSION_GAP_M = 0.15;
var MODES = ['photo', 'clay', 'mesh'];
var SCAN_HEMI = 1.6;
var SCAN_SUN = 1.4;
var PLAN_HEMI = 3.0;
var PLAN_SUN = 1.4;
var PLAN_BACKGROUND = 0xf4f2ee;
var active = null;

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
    labels.push({ text: String(rooms[pair.room].label), position: new THREE.Vector3(center[0], center[1] + LABEL_LIFT_M, center[2]) });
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

function Viewer(viewport, gltf, info, rooms, loadPlan) {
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
  this.planLoading = false;
  this.planError = null;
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
  this.clay = new THREE.MeshLambertMaterial({ color: 0xd1d1d1, side: THREE.DoubleSide });
  this.wire = new THREE.MeshBasicMaterial({ color: 0x7373ff, wireframe: true });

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
  this.labels = matchRoomLabels(extras.rooms, rooms).map(function (label) {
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
  this.onResize = function () { self.resize(); };
  window.addEventListener('resize', this.onResize);

  this.buildBar();
  this.apply();
  this.resize();
  var loop = function () {
    self.frameId = requestAnimationFrame(loop);
    self.controls.update();
    self.updatePlanWalls();
    self.renderer.render(self.scene, self.camera);
    self.placeLabels();
  };
  loop();
}

Viewer.prototype.buildBar = function () {
  var self = this;
  clearNode(this.bar);
  if (this.loadPlan) {
    ['scan', 'plan'].forEach(function (layer) {
      var btn = document.createElement('button');
      btn.type = 'button';
      var shown = self.layer === layer;
      btn.className = 'tour-model-btn' + (shown ? ' is-active' : '');
      btn.textContent = layer === 'plan' && self.planLoading ? t('model_plan_loading') : t('model_layer_' + layer);
      btn.disabled = layer === 'plan' && self.planLoading;
      btn.setAttribute('aria-pressed', shown ? 'true' : 'false');
      btn.setAttribute('data-model-layer', layer);
      btn.addEventListener('click', function () { self.setLayer(layer); });
      self.bar.appendChild(btn);
    });
    if (this.planError) {
      var failed = document.createElement('span');
      failed.className = 'tour-model-note';
      failed.textContent = t('model_plan_failed', { reason: this.planError });
      this.bar.appendChild(failed);
    }
  }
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
  if (this.layer === 'scan' && this.parts.some(function (part) { return part.classId === CEILING_CLASS; })) {
    var ceiling = document.createElement('button');
    ceiling.type = 'button';
    ceiling.className = 'tour-model-btn' + (this.showCeiling ? ' is-active' : '');
    ceiling.textContent = t('model_ceiling');
    ceiling.setAttribute('aria-pressed', this.showCeiling ? 'true' : 'false');
    ceiling.setAttribute('data-model-mode', 'ceiling');
    ceiling.addEventListener('click', function () {
      self.showCeiling = !self.showCeiling;
      self.apply();
      self.buildBar();
    });
    this.bar.appendChild(ceiling);
  }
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

Viewer.prototype.setLayer = function (layer) {
  var self = this;
  if (layer === this.layer || this.planLoading) {
    return;
  }
  if (layer === 'plan' && !this.planRoot) {
    this.planLoading = true;
    this.planError = null;
    this.buildBar();
    this.loadPlan().then(function (gltf) {
      self.planLoading = false;
      if (self.disposed) {
        return;
      }
      self.planRoot = gltf.scene;
      self.scene.add(self.planRoot);
      self.setupPlan();
      self.layer = 'plan';
      self.applyLayer();
      self.buildBar();
    }, function (err) {
      self.planLoading = false;
      if (self.disposed) {
        return;
      }
      self.planError = err && err.message ? err.message : 'unknown error';
      self.buildBar();
    });
    return;
  }
  this.layer = layer;
  this.applyLayer();
  this.buildBar();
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
  this.parts.forEach(function (part) {
    part.mesh.material = self.mode === 'photo' ? part.photo : self.mode === 'clay' ? self.clay : self.wire;
    part.mesh.visible = part.classId !== CEILING_CLASS || self.showCeiling || self.mode === 'mesh';
  });
};

Viewer.prototype.focusAt = function (clientX, clientY) {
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

Viewer.prototype.resetView = function () {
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

function render(viewport, model, buildUrl, rooms) {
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
      active = new Viewer(viewport, gltf, caption(model), rooms, planLoader);
    })
    .catch(function (err) {
      if (token.cancelled) {
        return;
      }
      status(viewport, t('model_load_failed', { reason: err && err.message ? err.message : 'unknown error' }), true);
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

window.TourModel = { render: render, stop: stop };
window.dispatchEvent(new Event('tourmodelready'));
