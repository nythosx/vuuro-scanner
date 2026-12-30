import * as THREE from './vendor/three/three.module.min.js';
import { GLTFLoader } from './vendor/three/GLTFLoader.js';
import { KTX2Loader } from './vendor/three/KTX2Loader.js';
import { OrbitControls } from './vendor/three/OrbitControls.js';
import * as LiveRoute from './tour-live-route.js';
import { walkFreeDistance, nearestRow, walkFloorY, clearancePush, walkViewFov } from './tour-walk-fan.js';
import { matchRoomMarks } from './tour-room-labels.js';
import { storeyLevels, levelBounds, levelOf, levelNames } from './tour-model-levels.js';

var CEILING_CLASS = 3;
var CEILING_TINT = 0xa8a59f;
var WALL_CLASS = 1;
var FLOOR_CLASS = 2;
var ROOF_FLAT_NORMAL_Y = 0.94;
var ROOF_UPRIGHT_NORMAL_Y = 0.3;
var ROOF_KEEP_BELOW_M = 2.2;
var ROOF_KEEP_MIN_M = 1.0;
var ROOF_KEEP_SHARE_OF_CEILING = 0.8;
var ROOF_FLOOR_SAMPLES = 2000;
var ROOF_CELL_M = 1;
var ROOF_FLOOR_GAP_M = 0.2;
var ROOF_FLOOR_BAND_M = 0.3;
var CAP_CELL_M = 0.2;
var CAP_CLOSE_CELLS = 2;
var CAP_BEHIND_M = 0.03;
var CAP_MAX_CELLS = 400000;
var CEIL_HIDE_M = 0.5;
var CEIL_FLOOR_GUARD_M = 0.5;
var CEIL_NONE_M = 1000000;
var CEIL_BEYOND_M = 0.02;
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
var HIDE_OUTSIDE_M = 1.0;
var HIDE_DEPTH_M = 0.5;
var HIDE_HEIGHT_M = 0.6;
var HIDE_NEAR_M = 0.15;
var HIDE_INSIDE_M = 0.3;
var HIDE_UPRIGHT_Y = 0.3;
var HIDE_PARALLEL = 0.9;
var WINDOW_CLASS = 6;
var DOOR_CLASS = 7;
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
var WALK_SPEED_MS = 1.5;
var WALK_RUN_FACTOR = 2;
var WALK_TURN_RAD_S = 1.6;
var WALK_PROBE_MS = 70;
var WALK_SIDE_ANGLE = 0.55;
var WALK_SLIDE_ANGLE = 1.2;
var WALK_LOOKAHEAD_M = 0.5;
var WALK_FAN_RAYS = 3;
var WALK_FAN_EDGE = 1.5;
var WALK_HINT_MS = 6000;
var WALK_KNEE_M = 0.5;
var WALK_BACK_MARGIN_M = 0.05;
var SHARP_RETRIES = 1;
var SHARP_RETRY_MS = 3000;
var FULL_RETRIES = 2;
var FULL_RETRY_MS = 2500;
var SHARP_NOTE_MS = 6000;
var FLIGHT_BASE_MS = 1500;
var FLIGHT_MS_PER_M = 220;
var FLIGHT_MAX_MS = 3600;
var FLIGHT_LIFT_RATIO = 0.3;
var FLIGHT_LIFT_MAX_M = 6;
var LIVE_LOOK_MS = 9000;
var LIVE_SWEEP_RAD = Math.PI * 1.5;
var WALK_PITCH_START = -0.1;
var LIVE_END_MS = 3500;
var LIVE_INSET_M = 0.9;
var LIVE_AHEAD_M = 2.5;
var LIVE_SPEED_MS = 1.4;
var LIVE_RAMP_S = 1.5;
var LIVE_TURN_RATE = 3;
var LIVE_MAX_TURN_RAD_S = 70 * Math.PI / 180;
var ORBIT_BACK_M = 3.5;
var ORBIT_UP_M = 3.2;
var PICK_VERTEX = ['varying vec3 vP;', 'varying vec3 vHideWorld;', 'void main() {', '  vec4 mv = modelViewMatrix * vec4(position, 1.0);', '  vP = mv.xyz;', '  vHideWorld = (modelMatrix * vec4(position, 1.0)).xyz;', '  gl_Position = projectionMatrix * mv;', '}'].join(String.fromCharCode(10));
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

function loadingStatus(viewport, text) {
  var p = status(viewport, text, false);
  var stage = p.parentNode;
  stage.classList.add('has-reel', 'is-loading');
  var controls = document.createElement('div');
  controls.className = 'tour-model-controls';
  [[REEL_ICON, 'model_reel_hide', 'reel'], [PLAY_ICON, 'model_reel_play', 'play'], [PHOTOS_ICON, 'model_reel_photos_none', 'photos']].forEach(function (entry) {
    var btn = controlButton(entry[0], t(entry[1]), entry[2], function () {});
    btn.disabled = true;
    controls.appendChild(btn);
  });
  var more = controlButton(MORE_ICON, t('model_more'), 'more', function () {});
  more.classList.add('tour-model-more');
  more.disabled = true;
  var reel = document.createElement('div');
  reel.className = 'tour-model-reel';
  var strip = document.createElement('div');
  strip.className = 'tour-model-reel-strip';
  for (var i = 0; i < 2; i++) {
    var slot = document.createElement('span');
    slot.className = 'tour-model-reel-item is-placeholder';
    strip.appendChild(slot);
  }
  reel.appendChild(strip);
  stage.appendChild(controls);
  stage.appendChild(more);
  stage.appendChild(reel);
  return p;
}

function showDrawing() {
  return !!(active && typeof active.showDrawing === 'function' && active.showDrawing());
}

function openRoom(roomIndex, photoIndex) {
  if (active && typeof active.openRoomFromDrawing === 'function') {
    active.openRoomFromDrawing(roomIndex, photoIndex);
  }
}

function overview() {
  if (active && typeof active.resetView === 'function') {
    active.resetView();
    return true;
  }
  return false;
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

var CEIL_DECLARE = ['uniform sampler2D uCeilTex;', 'uniform vec4 uCeilGrid;', 'uniform float uCeilOn;'].join('\n');
var CEIL_TEST = [
  'if (uCeilOn > 0.5) {',
  '  ivec2 ceilCell = ivec2(int(floor(vHideWorld.x / ' + CAP_CELL_M.toFixed(3) + ')) - int(uCeilGrid.x), int(floor(vHideWorld.z / ' + CAP_CELL_M.toFixed(3) + ')) - int(uCeilGrid.y));',
  '  if (ceilCell.x >= 0 && ceilCell.y >= 0 && ceilCell.x < int(uCeilGrid.z) && ceilCell.y < int(uCeilGrid.w)) {',
  '    vec2 ceilLevel = texelFetch(uCeilTex, ceilCell, 0).rg;',
  '    vec3 ceilNormal = normalize(cross(dFdx(vHideWorld), dFdy(vHideWorld)));',
  '    float ceilLimit = abs(ceilNormal.y) >= 0.5 ? ceilLevel.r - ' + CEIL_HIDE_M.toFixed(3) + ' : ceilLevel.r + ' + CEIL_BEYOND_M.toFixed(3) + ';',
  '    if (vHideWorld.y > ceilLimit && vHideWorld.y > ceilLevel.g + ' + CEIL_FLOOR_GUARD_M.toFixed(3) + ') { discard; }',
  '  }',
  '}'
].join('\n');
var HIDE_DECLARE = ['uniform vec4 uHideA[' + HIDE_SLOTS + '];', 'uniform vec4 uHideB[' + HIDE_SLOTS + '];', 'uniform vec3 uHideC[' + HIDE_SLOTS + '];', 'uniform float uHideWall;', 'varying vec3 vHideWorld;'].join('\n');
var HIDE_TEST = [
  'vec3 hideNormal = normalize(cross(dFdx(vHideWorld), dFdy(vHideWorld)));',
  'for (int i = 0; i < ' + HIDE_SLOTS + '; i++) {',
  '  if (uHideC[i].x > 0.5) {',
  '    float u = dot(vHideWorld.xz, uHideA[i].xy);',
  '    float n = dot(vHideWorld.xz, uHideB[i].xy);',
  '    if (u > uHideA[i].z && u < uHideA[i].w && n > uHideB[i].z && n < uHideB[i].w && vHideWorld.y > uHideC[i].y && vHideWorld.y < uHideC[i].z) {',
  '      if (uHideWall > 0.5) { discard; }',
  '      float wallLow = uHideB[i].z + ' + (HIDE_OUTSIDE_M - HIDE_NEAR_M).toFixed(3) + ';',
  '      float wallHigh = uHideB[i].w - ' + (HIDE_DEPTH_M - HIDE_INSIDE_M).toFixed(3) + ';',
  '      if (n > wallLow && n < wallHigh && abs(hideNormal.y) < ' + HIDE_UPRIGHT_Y.toFixed(3) + ' && abs(dot(hideNormal.xz, uHideB[i].xy)) >= ' + HIDE_PARALLEL.toFixed(3) + ') { discard; }',
  '    }',
  '  }',
  '}'
].join('\n');

function isWallPart(classId) {
  return classId === WALL_CLASS || classId === WINDOW_CLASS || classId === DOOR_CLASS;
}

function patchHide(material, uniforms) {
  if (!material || !material.userData || material.userData.hidePatched) {
    return;
  }
  material.userData.hidePatched = true;
  var wallPart = { value: isWallPart(classOf(material)) ? 1 : 0 };
  material.onBeforeCompile = function (shader) {
    shader.uniforms.uHideWall = wallPart;
    shader.uniforms.uHideA = uniforms.uHideA;
    shader.uniforms.uHideB = uniforms.uHideB;
    shader.uniforms.uHideC = uniforms.uHideC;
    shader.uniforms.uCeilTex = uniforms.uCeilTex;
    shader.uniforms.uCeilGrid = uniforms.uCeilGrid;
    shader.uniforms.uCeilOn = uniforms.uCeilOn;
    shader.vertexShader = shader.vertexShader
      .replace('#include <common>', '#include <common>\nvarying vec3 vHideWorld;')
      .replace('#include <begin_vertex>', '#include <begin_vertex>\nvHideWorld = (modelMatrix * vec4(transformed, 1.0)).xyz;');
    shader.fragmentShader = shader.fragmentShader
      .replace('#include <common>', '#include <common>\n' + HIDE_DECLARE + '\n' + CEIL_DECLARE)
      .replace('#include <clipping_planes_fragment>', '#include <clipping_planes_fragment>\n' + HIDE_TEST + '\n' + CEIL_TEST);
  };
  material.customProgramCacheKey = function () { return 'wallhide' + HIDE_SLOTS + 'ceil'; };
  material.needsUpdate = true;
}

function buildCeilingCap(parts) {
  var floorCells = {};
  var floorLow = {};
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
        floorLow[key] = Math.min(floorLow[key] === undefined ? Infinity : floorLow[key], cy);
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
  var field = new Float32Array(w * h * 2);
  for (var f = 0; f < w * h; f++) {
    field[f * 2] = inside[f] && isFinite(height[f]) ? height[f] : CEIL_NONE_M;
    field[f * 2 + 1] = -CEIL_NONE_M;
  }
  Object.keys(floorLow).forEach(function (key) {
    var ij = key.split(',');
    field[((Number(ij[1]) - j0) * w + (Number(ij[0]) - i0)) * 2 + 1] = floorLow[key];
  });
  var fieldTexture = new THREE.DataTexture(field, w, h, THREE.RGFormat, THREE.FloatType);
  fieldTexture.minFilter = THREE.NearestFilter;
  fieldTexture.magFilter = THREE.NearestFilter;
  fieldTexture.needsUpdate = true;

  var vertexHeight = function (vi, vj) {
    var top = -Infinity;
    for (var dj = -1; dj <= 0; dj++) {
      for (var di = -1; di <= 0; di++) {
        var ci = vi + di;
        var cj = vj + dj;
        if (ci >= 0 && cj >= 0 && ci < w && cj < h && inside[cj * w + ci] && isFinite(height[cj * w + ci])) {
          top = Math.max(top, height[cj * w + ci]);
        }
      }
    }
    return isFinite(top) ? top + CAP_BEHIND_M : NaN;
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
  cap.userData.field = { texture: fieldTexture, grid: new THREE.Vector4(i0, j0, w, h) };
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

function prepare(root, marks) {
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
  return parts.concat(splitLowRoof(parts, marks));
}

function eachTriangle(mesh, visit, every) {
  mesh.updateWorldMatrix(true, false);
  var position = mesh.geometry.getAttribute('position');
  var index = mesh.geometry.index;
  var count = index ? index.count : position.count;
  var a = new THREE.Vector3();
  var b = new THREE.Vector3();
  var c = new THREE.Vector3();
  var step = every || 1;
  for (var k = 0; k + 2 < count; k += 3 * step) {
    var ia = index ? index.getX(k) : k;
    var ib = index ? index.getX(k + 1) : k + 1;
    var ic = index ? index.getX(k + 2) : k + 2;
    a.fromBufferAttribute(position, ia).applyMatrix4(mesh.matrixWorld);
    b.fromBufferAttribute(position, ib).applyMatrix4(mesh.matrixWorld);
    c.fromBufferAttribute(position, ic).applyMatrix4(mesh.matrixWorld);
    visit(a, b, c, ia, ib, ic);
  }
}

function roofCell(x, z) {
  return Math.floor(x / ROOF_CELL_M) + ':' + Math.floor(z / ROOF_CELL_M);
}

function floorLevels(parts) {
  var heights = [];
  var cells = {};
  parts.forEach(function (part) {
    if (part.classId !== FLOOR_CLASS) {
      return;
    }
    var geometry = part.mesh.geometry;
    var triangles = (geometry.index ? geometry.index.count : geometry.getAttribute('position').count) / 3;
    eachTriangle(part.mesh, function (a, b, c) {
      var x = (a.x + b.x + c.x) / 3;
      var y = (a.y + b.y + c.y) / 3;
      var z = (a.z + b.z + c.z) / 3;
      if (!isFinite(x) || !isFinite(y) || !isFinite(z)) {
        return;
      }
      heights.push(y);
      var key = roofCell(x, z);
      (cells[key] = cells[key] || []).push(y);
    }, Math.max(1, Math.floor(triangles / ROOF_FLOOR_SAMPLES)));
  });
  if (heights.length < 20) {
    return null;
  }
  heights.sort(function (x, y) { return x - y; });
  var fallback = heights[Math.floor(heights.length / 2)];
  return function below(x, y, z) {
    var cx = Math.floor(x / ROOF_CELL_M);
    var cz = Math.floor(z / ROOF_CELL_M);
    var candidates = [];
    for (var dx = -1; dx <= 1; dx++) {
      for (var dz = -1; dz <= 1; dz++) {
        (cells[(cx + dx) + ':' + (cz + dz)] || []).forEach(function (h) {
          if (h < y - ROOF_FLOOR_GAP_M) {
            candidates.push(h);
          }
        });
      }
    }
    if (!candidates.length) {
      return fallback;
    }
    var top = Math.max.apply(null, candidates);
    var band = candidates.filter(function (h) { return h >= top - ROOF_FLOOR_BAND_M; }).sort(function (p, q) { return p - q; });
    return band[Math.floor(band.length / 2)];
  };
}

var LEVEL_SAMPLES = 20000;
var LEVEL_STAND_FROM_M = 1.6;
var LEVEL_STAND_NEAR_M = 1.0;

function floorSamples(parts) {
  var samples = [];
  var edge1 = new THREE.Vector3();
  var edge2 = new THREE.Vector3();
  parts.forEach(function (part) {
    if (part.classId !== FLOOR_CLASS) {
      return;
    }
    var geometry = part.mesh.geometry;
    var triangles = (geometry.index ? geometry.index.count : geometry.getAttribute('position').count) / 3;
    var every = Math.max(1, Math.floor(triangles / LEVEL_SAMPLES));
    eachTriangle(part.mesh, function (a, b, c) {
      edge1.subVectors(b, a);
      edge2.subVectors(c, a);
      var area = edge1.cross(edge2).length() / 2;
      samples.push({ x: (a.x + b.x + c.x) / 3, y: (a.y + b.y + c.y) / 3, z: (a.z + b.z + c.z) / 3, weight: area * every });
    }, every);
  });
  return samples;
}

function modelLevels(marks, parts) {
  var rooms = (Array.isArray(marks) ? marks : []).filter(function (mark) {
    return mark && finiteTriple(mark.center) && typeof mark.area_m2 === 'number' && mark.area_m2 > 0;
  }).map(function (mark) {
    return { x: mark.center[0], y: mark.center[1], z: mark.center[2], weight: mark.area_m2 };
  });
  return rooms.length > 0 ? storeyLevels(rooms, 0) : storeyLevels(floorSamples(parts));
}

function marksFloor(marks) {
  var heights = (Array.isArray(marks) ? marks : []).filter(function (mark) {
    return mark && finiteTriple(mark.center);
  }).map(function (mark) { return mark.center[1]; }).sort(function (a, b) { return a - b; });
  if (heights.length === 0) {
    return null;
  }
  return function below(x, y) {
    var under = heights.filter(function (h) { return h < y - ROOF_FLOOR_GAP_M; });
    return under.length ? under[under.length - 1] : heights[0];
  };
}

function splitLowRoof(parts, marks) {
  var floorBelow = floorLevels(parts) || marksFloor(marks);
  var ceilingTop = null;
  parts.forEach(function (part) {
    if (part.classId !== CEILING_CLASS || floorBelow === null) {
      return;
    }
    var geometry = part.mesh.geometry;
    var triangles = (geometry.index ? geometry.index.count : geometry.getAttribute('position').count) / 3;
    eachTriangle(part.mesh, function (a, b, c) {
      var cy = (a.y + b.y + c.y) / 3;
      var height = cy - floorBelow((a.x + b.x + c.x) / 3, cy, (a.z + b.z + c.z) / 3);
      if (isFinite(height) && (ceilingTop === null || height > ceilingTop)) {
        ceilingTop = height;
      }
    }, Math.max(1, Math.floor(triangles / ROOF_FLOOR_SAMPLES)));
  });
  var keepBelow = ceilingTop === null ? ROOF_KEEP_BELOW_M : Math.min(ROOF_KEEP_BELOW_M, Math.max(ROOF_KEEP_MIN_M, ceilingTop * ROOF_KEEP_SHARE_OF_CEILING));
  var roofs = [];
  var edge1 = new THREE.Vector3();
  var edge2 = new THREE.Vector3();
  var normal = new THREE.Vector3();
  parts.forEach(function (part) {
    var geometry = part.mesh.geometry;
    if (part.classId !== CEILING_CLASS || Array.isArray(part.mesh.material) || (geometry.groups && geometry.groups.length > 1)) {
      return;
    }
    var keep = [];
    var roof = [];
    eachTriangle(part.mesh, function (a, b, c, ia, ib, ic) {
      edge1.subVectors(b, a);
      edge2.subVectors(c, a);
      normal.crossVectors(edge1, edge2);
      var length = normal.length();
      var cx = (a.x + b.x + c.x) / 3;
      var cy = (a.y + b.y + c.y) / 3;
      var cz = (a.z + b.z + c.z) / 3;
      var low = floorBelow !== null && cy - floorBelow(cx, cy, cz) < keepBelow;
      var slope = length > 1e-12 ? Math.abs(normal.y / length) : 1;
      var upright = slope < ROOF_UPRIGHT_NORMAL_Y;
      ((slope < ROOF_FLAT_NORMAL_Y && low) || upright ? roof : keep).push(ia, ib, ic);
    });
    if (!roof.length) {
      return;
    }
    var roofGeometry = new THREE.BufferGeometry();
    Object.keys(geometry.attributes).forEach(function (name) {
      roofGeometry.setAttribute(name, geometry.getAttribute(name));
    });
    roofGeometry.setIndex(roof);
    geometry.setIndex(keep);
    var material = part.mesh.material.clone();
    material.userData = Object.assign({}, part.mesh.material.userData, { class: WALL_CLASS, roof: true });
    var mesh = new THREE.Mesh(roofGeometry, material);
    mesh.position.copy(part.mesh.position);
    mesh.quaternion.copy(part.mesh.quaternion);
    mesh.scale.copy(part.mesh.scale);
    part.mesh.parent.add(mesh);
    roofs.push({ mesh: mesh, photo: material, classId: WALL_CLASS });
  });
  return roofs;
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
    context.imageSmoothingEnabled = true;
    context.imageSmoothingQuality = 'high';
    context.drawImage(image, 0, 0, canvas.width, canvas.height);
    if (typeof image.close === 'function') {
      image.close();
    }
    map.image = canvas;
    map.needsUpdate = true;
  });
  return scale;
}

var MAX_ANISOTROPY = 8;

function sharpenTextures(root, renderer) {
  var level = Math.min(MAX_ANISOTROPY, renderer.capabilities.getMaxAnisotropy());
  if (!(level > 1)) {
    return;
  }
  root.traverse(function (object) {
    if (!object.isMesh) {
      return;
    }
    [].concat(object.material || []).forEach(function (material) {
      var map = material && material.map;
      if (map && map.anisotropy !== level) {
        map.anisotropy = level;
        map.needsUpdate = true;
      }
    });
  });
}

var PORTRAIT_MAX_PULL_BACK = 3;
var LABEL_LIFT_M = 0.1;

function finiteTriple(value) {
  return Array.isArray(value) && value.length === 3 && value.every(function (v) { return typeof v === 'number' && isFinite(v); });
}

function ceilingColourOf(extras) {
  var rgb = extras && extras.ceiling_colour;
  if (!Array.isArray(rgb) || rgb.length !== 3 || !rgb.every(function (v) { return typeof v === 'number' && isFinite(v) && v >= 0 && v <= 1; })) {
    return null;
  }
  return new THREE.Color().setStyle('rgb(' + rgb.map(function (v) { return Math.round(v * 255); }).join(',') + ')');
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

function matchRoomLabels(marks, rooms) {
  return matchRoomMarks(marks, rooms).map(function (pair) {
    var center = marks[pair.mark].center;
    return { room: pair.room, center: center, floor: rooms[pair.room].floor, text: String(rooms[pair.room].label), position: new THREE.Vector3(center[0], center[1] + LABEL_LIFT_M, center[2]) };
  });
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
  this.onView = options && typeof options.onView === 'function' ? options.onView : null;
  this.renderDrawing = options && typeof options.renderDrawing === 'function' ? options.renderDrawing : null;
  this.view = 'model';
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
  sharpenTextures(gltf.scene, this.renderer);
  this.contextLost = false;
  this.onContextLost = function () {
    self.contextLost = true;
    self.showLiveBadge('model_context_lost', 0);
  };
  this.onContextRestored = function () {
    self.contextLost = false;
    if (self.live) {
      self.showLiveBadge('live_on', 0);
    } else {
      self.hideLiveBadge();
    }
    self.resize();
  };
  canvas.addEventListener('webglcontextlost', this.onContextLost);
  canvas.addEventListener('webglcontextrestored', this.onContextRestored);
  this.scene = new THREE.Scene();
  this.hemi = new THREE.HemisphereLight(0xffffff, 0x8a8a8a, SCAN_HEMI);
  this.scene.add(this.hemi);
  this.sun = new THREE.DirectionalLight(0xffffff, SCAN_SUN);
  this.sun.position.set(3, 8, 5);
  this.scene.add(this.sun);
  this.root = gltf.scene;
  this.scene.add(this.root);
  this.parts = prepare(this.root, (gltf.scene.userData || {}).rooms);
  this.ceilingCap = planOnly ? null : buildCeilingCap(this.parts);
  if (this.ceilingCap) {
    this.ceilingCap.visible = false;
    this.scene.add(this.ceilingCap);
    var capColour = ceilingColourOf(gltf.scene.userData);
    if (capColour) {
      this.ceilingCap.userData.tint = new THREE.MeshBasicMaterial({ color: capColour, side: THREE.DoubleSide });
      this.ceilingCap.material = this.ceilingCap.userData.tint;
    }
  }
  this.clay = new THREE.MeshLambertMaterial({ color: 0xd1d1d1, side: THREE.DoubleSide });
  this.wire = new THREE.MeshBasicMaterial({ color: 0x7373ff, wireframe: true });
  this.hideSlabs = [];
  var emptyField = new THREE.DataTexture(new Float32Array([CEIL_NONE_M, -CEIL_NONE_M]), 1, 1, THREE.RGFormat, THREE.FloatType);
  emptyField.needsUpdate = true;
  var capField = this.ceilingCap && this.ceilingCap.userData.field ? this.ceilingCap.userData.field : null;
  this.ceilingFieldTextures = capField ? [capField.texture, emptyField] : [emptyField];
  this.hideUniforms = {
    uHideA: { value: [] },
    uHideB: { value: [] },
    uHideC: { value: [] },
    uCeilTex: { value: capField ? capField.texture : emptyField },
    uCeilGrid: { value: capField ? capField.grid : new THREE.Vector4(0, 0, 1, 1) },
    uCeilOn: { value: 0 }
  };
  for (var slot = 0; slot < HIDE_SLOTS; slot++) {
    this.hideUniforms.uHideA.value.push(new THREE.Vector4());
    this.hideUniforms.uHideB.value.push(new THREE.Vector4());
    this.hideUniforms.uHideC.value.push(new THREE.Vector3());
  }
  this.parts.forEach(function (part) {
    patchHide(part.photo, self.hideUniforms);
    if (part.classId === CEILING_CLASS && part.photo.color && !part.photo.map) {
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
  this.levels = planOnly ? [] : modelLevels(extras.rooms, this.parts);
  this.levelNames = levelNames(this.levels, matched.map(function (label) { return { y: label.center[1], floor: label.floor }; }));
  this.level = null;
  this.levelPlanes = [new THREE.Plane(new THREE.Vector3(0, -1, 0), 0), new THREE.Plane(new THREE.Vector3(0, 1, 0), 0)];
  this.floorBar = null;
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
  this.buildFloorBar();
  this.buildWalkButton();
  this.buildWalkPad();
  this.buildReel(matched, rooms, options);
  if (options && typeof options.enterRoom === 'number') {
    var entering = options.enterRoom;
    window.requestAnimationFrame(function () {
      if (!self.disposed && !self.flyIntoRoom(entering)) {
        self.enterRoom(entering, matched, Array.isArray(rooms) ? rooms.length : 0);
      }
    });
  }
  if (!planOnly && this.loadPlan) {
    this.planLoad = this.loadPlan();
    this.planLoad.then(function (gltf) { self.setupHide(gltf); self.syncPhotosButton(); }, function () { self.planLoad = null; });
  }
  var loop = function () {
    self.frameId = requestAnimationFrame(loop);
    if (!self.updateFlight()) {
      self.controls.update();
    }
    self.updateLive();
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

Viewer.prototype.reportView = function (view) {
  if (this.view === view) {
    return;
  }
  this.view = view;
  if (this.onView) {
    this.onView(view);
  }
};

Viewer.prototype.showDrawing = function () {
  if (!this.renderDrawing) {
    return false;
  }
  this.stopReelPlay();
  this.closeReelPhoto();
  this.setMoreOpen(false);
  if (!this.drawing) {
    this.drawing = document.createElement('div');
    this.drawing.className = 'tour-model-drawing';
    this.stage.appendChild(this.drawing);
  }
  clearNode(this.drawing);
  this.drawing.hidden = false;
  if (!this.renderDrawing(this.drawing)) {
    this.drawing.hidden = true;
    return false;
  }
  this.reportView('plan');
  return true;
};

Viewer.prototype.closeDrawing = function () {
  if (this.drawing && !this.drawing.hidden) {
    clearNode(this.drawing);
    this.drawing.hidden = true;
  }
  this.reportView('model');
};

Viewer.prototype.openRoomFromDrawing = function (roomIndex, photoIndex) {
  var items = this.reelItems || [];
  for (var i = 0; i < items.length; i++) {
    if (items[i].kind === 'room' && items[i].room === roomIndex) {
      this.goToReel(i);
      break;
    }
  }
  this.closeDrawing();
  if (typeof photoIndex === 'number' && this.roomPhotos(roomIndex).length > 0) {
    this.openReelPhoto(roomIndex, photoIndex);
  }
};

Viewer.prototype.applyLayer = function () {
  var plan = this.layer === 'plan';
  this.root.visible = !plan;
  if (this.planRoot) {
    this.planRoot.visible = plan;
  }
  this.hemi.intensity = plan ? PLAN_HEMI : SCAN_HEMI;
  this.sun.intensity = plan ? PLAN_SUN : SCAN_SUN;
  this.apply();
};

Viewer.prototype.setupPlan = function () {
  var self = this;
  this.planWalls = [];
  this.liveLoopData = null;
  this.planRoot.traverse(function (object) {
    var data = object.userData || {};
    if (object.isMesh && data.wall && data.inward && data.mid) {
      object.material = object.material.clone();
      self.planWalls.push({ mesh: object, mid: data.mid, inward: data.inward, fade: 1 });
    }
  });
};

Viewer.prototype.setupHide = function (gltf) {
  var slabs = [];
  this.planScene = gltf.scene;
  this.liveLoopData = null;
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
  var walking = this.nav === 'walk';
  this.planWalls.forEach(function (wall) {
    var outside = !walking && (camera.x - wall.mid[0]) * wall.inward[0] + (camera.z - wall.mid[1]) * wall.inward[1] < -0.05;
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
  this.hideUniforms.uCeilOn.value = this.ceilingCap && this.renderer.capabilities.isWebGL2 && !this.showCeiling && this.mode !== 'mesh' ? 1 : 0;
  if (this.ceilingCap) {
    this.ceilingCap.visible = this.showCeiling && this.mode !== 'mesh';
    this.ceilingCap.material = this.mode === 'clay' ? this.clay : this.ceilingCap.userData.tint;
  }
  this.applyLevel();
};

Viewer.prototype.levelClipOn = function () {
  return this.level !== null && this.layer === 'scan' && this.nav !== 'walk';
};

Viewer.prototype.applyLevel = function () {
  if (!this.renderer || !this.levels) {
    return;
  }
  var bounds = this.levelClipOn() ? levelBounds(this.levels, this.level) : null;
  if (!bounds) {
    this.renderer.clippingPlanes = [];
  } else {
    var planes = [];
    if (isFinite(bounds.top)) {
      this.levelPlanes[0].constant = bounds.top;
      planes.push(this.levelPlanes[0]);
    }
    if (isFinite(bounds.bottom)) {
      this.levelPlanes[1].constant = -bounds.bottom;
      planes.push(this.levelPlanes[1]);
    }
    this.renderer.clippingPlanes = planes;
  }
  if (this.floorBar) {
    this.floorBar.hidden = this.layer !== 'scan' || this.nav === 'walk';
  }
};

Viewer.prototype.inLevel = function (point) {
  if (!this.levelClipOn() || !point) {
    return true;
  }
  var bounds = levelBounds(this.levels, this.level);
  return point.y >= bounds.bottom && point.y <= bounds.top;
};

Viewer.prototype.levelName = function (index) {
  return this.levelNames[index] || t('model_floor_n', { n: index + 1 });
};

Viewer.prototype.buildFloorBar = function () {
  var self = this;
  if (this.levels.length < 2) {
    return;
  }
  if (!this.floorBar) {
    this.floorBar = document.createElement('div');
    this.floorBar.className = 'tour-model-floors';
    this.floorBar.setAttribute('role', 'group');
    this.floorBar.setAttribute('aria-label', t('model_floors_aria'));
    this.stage.appendChild(this.floorBar);
  }
  clearNode(this.floorBar);
  var choices = [null];
  for (var i = this.levels.length - 1; i >= 0; i--) {
    choices.push(i);
  }
  choices.forEach(function (index) {
    var btn = document.createElement('button');
    btn.type = 'button';
    var on = self.level === index;
    btn.className = 'tour-model-btn' + (on ? ' is-active' : '');
    btn.textContent = index === null ? t('model_floor_all') : self.levelName(index);
    btn.setAttribute('aria-pressed', on ? 'true' : 'false');
    btn.setAttribute('data-model-floor', index === null ? 'all' : String(index));
    btn.addEventListener('click', function () { self.setLevel(index); });
    self.floorBar.appendChild(btn);
  });
  this.floorBar.hidden = this.layer !== 'scan' || this.nav === 'walk';
};

Viewer.prototype.followLevel = function (y) {
  if (this.level === null) {
    return;
  }
  var at = levelOf(this.levels, y);
  if (at !== null && at !== this.level) {
    this.level = at;
    this.applyLevel();
    this.buildFloorBar();
  }
};

Viewer.prototype.setLevel = function (index) {
  this.stopReelPlay();
  this.cancelFlight(true);
  if (this.nav === 'walk') {
    this.setNav('orbit');
  }
  this.level = index === null || !this.levels[index] ? null : index;
  if (this.level !== null && this.hasStand && levelOf(this.levels, this.stand.y) !== this.level) {
    this.hasStand = false;
    this.marker.visible = false;
  }
  this.closeDrawing();
  this.apply();
  this.buildFloorBar();
  this.cameraKey = '';
  if (this.level === null) {
    this.resetView();
    return;
  }
  var level = this.levels[this.level];
  var target = level.center ? new THREE.Vector3(level.center[0], level.y, level.center[2]) : new THREE.Vector3(this.home.target.x, level.y, this.home.target.z);
  var offset = this.camera.position.clone().sub(this.controls.target);
  if (offset.lengthSq() < 1e-6) {
    offset.copy(this.homeOffset);
  }
  this.atHome = false;
  this.controls.target.copy(target);
  this.camera.position.copy(target).add(offset);
  this.controls.update();
};

Viewer.prototype.focusAt = function (clientX, clientY) {
  if (this.nav === 'walk') {
    return;
  }
  var rect = this.renderer.domElement.getBoundingClientRect();
  var pointer = new THREE.Vector2(((clientX - rect.left) / rect.width) * 2 - 1, -((clientY - rect.top) / rect.height) * 2 + 1);
  this.raycaster.setFromCamera(pointer, this.camera);
  var self = this;
  var hits = this.raycaster.intersectObject(this.layer === 'plan' && this.planRoot ? this.planRoot : this.root, true).filter(function (hit) { return hit.object.visible && self.inLevel(hit.point); });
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
  var key = this.camera.position.toArray().concat(this.controls.target.toArray()).map(function (v) { return v.toFixed(3); }).join(',') + this.mode + this.showCeiling + this.layer + this.level + this.nav;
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
  var self = this;
  label.behind = this.occlusionRay.intersectObjects(occluders, false).some(function (hit) { return self.inLevel(hit.point); });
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
    var visible = self.projected.z > -1 && self.projected.z < 1 && Math.abs(self.projected.x) <= 1 && Math.abs(self.projected.y) <= 1 && self.inLevel(label.position);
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
  var self = this;
  var hits = this.raycaster.intersectObject(this.activeRoot(), true).filter(function (hit) { return hit.object.visible && hit.face && self.inLevel(hit.point); });
  return hits.length > 0 ? hits[0] : null;
};

Viewer.prototype.hitNormal = function (hit) {
  return hit.face.normal.clone().transformDirection(hit.object.matrixWorld);
};

Viewer.prototype.visibleHits = function () {
  var self = this;
  return this.raycaster.intersectObject(this.activeRoot(), true).filter(function (each) { return each.object.visible && each.face && self.inLevel(each.point); });
};

Viewer.prototype.makePickMaterial = function (fragment) {
  var withCeiling = !!(this.renderer && this.renderer.capabilities.isWebGL2);
  var nl = String.fromCharCode(10);
  var clipped = fragment
    .replace('varying vec3 vP;', 'varying vec3 vP;' + nl + 'uniform float uPickClip;' + nl + HIDE_DECLARE + (withCeiling ? nl + CEIL_DECLARE : ''))
    .replace('void main() {', 'void main() {' + nl + 'if (uPickClip > 0.5) {' + nl + HIDE_TEST + (withCeiling ? nl + CEIL_TEST : '') + nl + '}');
  var uniforms = {
    uFar: { value: this.camera.far },
    uPickClip: { value: 0 },
    uHideA: { value: [] },
    uHideB: { value: [] },
    uHideC: { value: [] }
  };
  for (var slot = 0; slot < HIDE_SLOTS; slot++) {
    uniforms.uHideA.value.push(new THREE.Vector4());
    uniforms.uHideB.value.push(new THREE.Vector4());
    uniforms.uHideC.value.push(new THREE.Vector3());
  }
  if (withCeiling) {
    uniforms.uCeilTex = { value: null };
    uniforms.uCeilGrid = { value: new THREE.Vector4(0, 0, 1, 1) };
    uniforms.uCeilOn = { value: 0 };
  }
  return new THREE.ShaderMaterial({ vertexShader: PICK_VERTEX, fragmentShader: clipped, uniforms: uniforms, side: THREE.DoubleSide });
};

Viewer.prototype.syncPickClip = function (material, clip) {
  var source = this.hideUniforms;
  var uniforms = material.uniforms;
  uniforms.uPickClip.value = clip && source && this.mode !== 'mesh' ? 1 : 0;
  if (!source) {
    return;
  }
  ['uHideA', 'uHideB', 'uHideC', 'uCeilTex', 'uCeilGrid', 'uCeilOn'].forEach(function (name) {
    if (uniforms[name] && source[name]) {
      uniforms[name].value = source[name].value;
    }
  });
};

Viewer.prototype.renderPick = function (camera, withNormal, width, clip) {
  var renderer = this.renderer;
  var scene = this.scene;
  var shownReticle = this.reticle.visible;
  var shownMarker = this.marker.visible;
  var background = scene.background;
  var clear = renderer.getClearColor(new THREE.Color());
  var clearAlpha = renderer.getClearAlpha();
  var columns = width || 1;
  if (columns > 1 && (!this.pickRowTarget || this.pickRowTarget.width !== columns)) {
    if (this.pickRowTarget) {
      this.pickRowTarget.dispose();
    }
    this.pickRowTarget = new THREE.WebGLRenderTarget(columns, 1);
  }
  var target = columns > 1 ? this.pickRowTarget : this.pickTarget;
  var read = function (material) {
    var bytes = new Uint8Array(4 * columns);
    scene.overrideMaterial = material;
    renderer.setRenderTarget(target);
    renderer.render(scene, camera);
    renderer.readRenderTargetPixels(target, 0, 0, columns, 1, bytes);
    return bytes;
  };
  var shownCap = this.ceilingCap ? this.ceilingCap.visible : false;
  if (this.ceilingCap) {
    this.ceilingCap.visible = false;
  }
  this.reticle.visible = false;
  this.marker.visible = false;
  var wallShown = this.layer === 'plan' && this.planWalls ? this.planWalls.map(function (wall) { return wall.mesh.visible; }) : null;
  if (wallShown) {
    this.planWalls.forEach(function (wall) { wall.mesh.visible = true; });
  }
  scene.background = null;
  renderer.setClearColor(0xffffff, 1);
  var side = this.layer === 'plan' ? THREE.DoubleSide : THREE.FrontSide;
  this.pickDepth.side = side;
  this.pickNormal.side = side;
  this.pickDepth.uniforms.uFar.value = camera.far;
  this.syncPickClip(this.pickDepth, clip);
  this.syncPickClip(this.pickNormal, clip);
  var depthBytes = read(this.pickDepth);
  var normalBytes = withNormal ? read(this.pickNormal) : null;
  scene.overrideMaterial = null;
  renderer.setRenderTarget(null);
  renderer.setClearColor(clear, clearAlpha);
  if (wallShown) {
    this.planWalls.forEach(function (wall, index) { wall.mesh.visible = wallShown[index]; });
  }
  scene.background = background;
  this.reticle.visible = shownReticle;
  this.marker.visible = shownMarker;
  if (this.ceilingCap) {
    this.ceilingCap.visible = shownCap;
  }
  var decode = function (at) {
    var depth = depthBytes[at] / 255 + depthBytes[at + 1] / 65025 + depthBytes[at + 2] / 16581375 + depthBytes[at + 3] / 4228250625;
    return depth >= 0.985 ? null : depth * camera.far;
  };
  if (columns > 1) {
    var row = [];
    for (var column = 0; column < columns; column++) {
      row.push(decode(column * 4));
    }
    return row;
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
  var result = this.renderPick(this.camera, true, 1, true);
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

Viewer.prototype.gpuFan = function (origin, direction, halfAngle, far) {
  var wide = Math.tan(halfAngle) * WALK_FAN_EDGE;
  if (!this.fanCamera) {
    this.fanCamera = new THREE.PerspectiveCamera(0.5, 1, 0.02, this.camera.far);
  }
  var camera = this.fanCamera;
  camera.aspect = wide / Math.tan(camera.fov * Math.PI / 360);
  camera.far = this.camera.far;
  camera.updateProjectionMatrix();
  camera.position.copy(origin);
  camera.up.set(0, 1, 0);
  camera.lookAt(origin.clone().add(direction));
  camera.updateMatrixWorld(true);
  var row = this.renderPick(camera, false, WALK_FAN_RAYS);
  return row.map(function (distance) { return distance !== null && distance <= far ? distance : null; });
};

Viewer.prototype.surfaceAt = function (clientX, clientY, withStand) {
  var hit = this.hitboxPick(clientX, clientY) || this.gpuPick(clientX, clientY);
  if (!hit || hit.distance > WALK_REACH_M * 2) {
    return null;
  }
  var stand = null;
  if (withStand) {
    var level = !hit.furniture && hit.normal.y >= FLOOR_NORMAL_Y && Math.abs(hit.point.y - this.stand.y) <= STAND_STEP_M;
    stand = level ? hit.point.clone() : this.floorNear(hit.point);
  }
  return { point: hit.point, normal: hit.normal, stand: stand };
};

function hitboxIsFurniture(object) {
  for (var node = object; node; node = node.parent) {
    if (/^furniture/i.test(node.name || '')) {
      return true;
    }
  }
  return false;
}

Viewer.prototype.hitboxPick = function (clientX, clientY) {
  if (!this.planScene || this.layer !== 'scan') {
    return null;
  }
  var rect = this.renderer.domElement.getBoundingClientRect();
  var px = clientX - rect.left;
  var py = clientY - rect.top;
  if (px < 0 || py < 0 || px >= rect.width || py >= rect.height) {
    return null;
  }
  if (!this.hitboxRay) {
    this.hitboxRay = new THREE.Raycaster();
  }
  this.hitboxRay.setFromCamera(new THREE.Vector2((px / rect.width) * 2 - 1, -(py / rect.height) * 2 + 1), this.camera);
  var camera = this.camera.position;
  var hits = this.hitboxRay.intersectObject(this.planScene, true);
  for (var i = 0; i < hits.length; i++) {
    var box = hits[i];
    var data = box.object.userData || {};
    if (!box.face) {
      continue;
    }
    if (data.wall && data.inward && data.mid && (camera.x - data.mid[0]) * data.inward[0] + (camera.z - data.mid[1]) * data.inward[1] < -0.05) {
      continue;
    }
    var normal = box.face.normal.clone().transformDirection(box.object.matrixWorld);
    if (normal.dot(this.hitboxRay.ray.direction) > 0) {
      normal.negate();
    }
    return { point: box.point.clone(), normal: normal, distance: box.distance, furniture: hitboxIsFurniture(box.object) };
  }
  return null;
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

Viewer.prototype.nearestWall = function (pos, dir, far) {
  var hit = this.gpuRay(pos, dir, far, false);
  var wall = this.planRay(pos, dir, far, false);
  if (wall && (!hit || wall.distance < hit.distance)) {
    hit = wall;
  }
  return hit ? hit.distance : null;
};

Viewer.prototype.floorUnder = function (eye, standY) {
  var down = new THREE.Vector3(0, -1, 0);
  var far = WALK_EYE_M + STAND_STEP_M;
  if (this.planScene && this.layer === 'scan') {
    var plan = this.planRay(eye, down, far, true);
    return !!plan && Math.abs(plan.point.y - standY) <= STAND_STEP_M;
  }
  var hit = this.gpuRay(eye, down, far, true);
  return !!hit && hit.normal && hit.normal.y >= FLOOR_NORMAL_Y && Math.abs(hit.point.y - standY) <= STAND_STEP_M;
};

Viewer.prototype.clearance = function (floorPoint) {
  var pos = new THREE.Vector3(floorPoint.x, floorPoint.y + WALK_EYE_M, floorPoint.z);
  var dir = new THREE.Vector3();
  var back = new THREE.Vector3();
  var next = new THREE.Vector3();
  for (var pass = 0; pass < 2; pass++) {
    var moved = false;
    for (var i = 0; i < 8; i++) {
      var angle = i * Math.PI / 4;
      dir.set(Math.cos(angle), 0, Math.sin(angle));
      var gap = this.nearestWall(pos, dir, WALK_GAP_M);
      if (gap === null || gap >= WALK_GAP_M) {
        continue;
      }
      back.copy(dir).negate();
      var push = clearancePush(WALK_GAP_M - gap, this.nearestWall(pos, back, WALK_GAP_M + WALK_BACK_MARGIN_M), WALK_BACK_MARGIN_M);
      if (push <= 1e-4) {
        continue;
      }
      next.copy(pos).addScaledVector(dir, -push);
      if (!this.floorUnder(next, floorPoint.y)) {
        continue;
      }
      pos.copy(next);
      moved = true;
    }
    if (!moved) {
      break;
    }
  }
  return new THREE.Vector3(pos.x, floorPoint.y, pos.z);
};

Viewer.prototype.defaultStand = function (center, box, level) {
  var probes = [[0, 0], [0.5, 0], [-0.5, 0], [0, 0.5], [0, -0.5]];
  var size = box.getSize(new THREE.Vector3());
  var from = box.max.y + 1;
  var onLevel = typeof level === 'number' && this.levels[level] ? this.levels[level] : null;
  if (onLevel) {
    from = Math.min(levelBounds(this.levels, level).top, onLevel.y + LEVEL_STAND_FROM_M);
    if (onLevel.center && center === this.standSeed.center) {
      center = new THREE.Vector3(onLevel.center[0], onLevel.y, onLevel.center[2]);
    }
  }
  for (var i = 0; i < probes.length; i++) {
    var origin = new THREE.Vector3(center.x + probes[i][0] * size.x * 0.3, from, center.z + probes[i][1] * size.z * 0.3);
    var hit = this.gpuRay(origin, new THREE.Vector3(0, -1, 0), this.camera.far, true);
    if (hit && hit.normal.y >= FLOOR_NORMAL_Y && (!onLevel || Math.abs(hit.point.y - onLevel.y) <= LEVEL_STAND_NEAR_M)) {
      return hit.point;
    }
  }
  return new THREE.Vector3(center.x, onLevel ? onLevel.y : box.min.y, center.z);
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
      var scale = (self.viewFov() * Math.PI / 180) / Math.max(canvas.clientHeight, 1);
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
  this.setupWalkKeys();
};

Viewer.prototype.setupWalkKeys = function () {
  var self = this;
  this.walkKeys = {};
  this.walkProbe = null;
  this.walkClock = performance.now();
  var codes = { KeyW: 'f', ArrowUp: 'f', KeyS: 'b', ArrowDown: 'b', KeyA: 'l', KeyD: 'r', ArrowLeft: 'tl', ArrowRight: 'tr', ShiftLeft: 'run', ShiftRight: 'run' };
  var typing = function (event) {
    var node = event.target;
    return node && node.tagName && (/^(INPUT|TEXTAREA|SELECT)$/.test(node.tagName) || node.isContentEditable === true);
  };
  var keydown = function (event) {
    if (self.nav !== 'walk' || self.disposed || typing(event) || event.ctrlKey || event.metaKey || event.altKey) {
      return;
    }
    var key = codes[event.code];
    if (!key) {
      return;
    }
    event.preventDefault();
    self.stopReelPlay();
    self.walkKeys[key] = true;
    self.glide = null;
    self.hideWalkHint();
  };
  var keyup = function (event) {
    var key = codes[event.code];
    if (key) {
      delete self.walkKeys[key];
    }
  };
  var clear = function () {
    self.walkKeys = {};
  };
  document.addEventListener('keydown', keydown);
  document.addEventListener('keyup', keyup);
  window.addEventListener('blur', clear);
  this.walkKeyListeners = { keydown: keydown, keyup: keyup, blur: clear };
};

Viewer.prototype.buildWalkPad = function () {
  var self = this;
  var pad = document.createElement('div');
  pad.className = 'tour-model-pad';
  pad.hidden = true;
  var layout = [
    ['f', 'walk_forward', '▲', 'is-forward'],
    ['l', 'walk_left', '◀', 'is-left'],
    ['b', 'walk_back', '▼', 'is-back'],
    ['r', 'walk_right', '▶', 'is-right']
  ];
  layout.forEach(function (item) {
    var button = document.createElement('button');
    button.type = 'button';
    button.className = 'tour-model-pad-key ' + item[3];
    button.textContent = item[2];
    button.setAttribute('aria-label', t(item[1]));
    var release = function () {
      delete self.walkKeys[item[0]];
      button.classList.remove('is-held');
    };
    button.addEventListener('pointerdown', function (event) {
      event.preventDefault();
      event.stopPropagation();
      self.stopReelPlay();
      button.setPointerCapture(event.pointerId);
      self.walkKeys[item[0]] = true;
      self.glide = null;
      self.hideWalkHint();
      button.classList.add('is-held');
    });
    button.addEventListener('pointerup', release);
    button.addEventListener('pointercancel', release);
    button.addEventListener('lostpointercapture', release);
    pad.appendChild(button);
  });
  this.stage.appendChild(pad);
  this.walkPad = pad;
  var hint = document.createElement('div');
  hint.className = 'tour-model-walk-hint';
  hint.hidden = true;
  hint.textContent = t('walk_hint');
  this.stage.appendChild(hint);
  this.walkHint = hint;
  var badge = document.createElement('div');
  badge.className = 'tour-model-live-badge';
  badge.hidden = true;
  badge.setAttribute('role', 'status');
  this.stage.appendChild(badge);
  this.liveBadge = badge;
};

Viewer.prototype.showLiveBadge = function (key, ms) {
  var badge = this.liveBadge;
  if (!badge) {
    return;
  }
  window.clearTimeout(this.liveBadgeTimer);
  this.liveBadgeKey = key;
  badge.textContent = t(key);
  badge.classList.toggle('is-live', key === 'live_on');
  badge.hidden = false;
  if (ms) {
    var self = this;
    this.liveBadgeTimer = window.setTimeout(function () {
      if (self.live) {
        self.showLiveBadge('live_on', 0);
      } else {
        self.hideLiveBadge();
      }
    }, ms);
  }
};

Viewer.prototype.clearLiveBadge = function (key) {
  if (!this.liveBadge || this.liveBadge.hidden || this.liveBadgeKey !== key) {
    return;
  }
  if (this.live) {
    this.showLiveBadge('live_on', 0);
  } else {
    this.hideLiveBadge();
  }
};

Viewer.prototype.hideLiveBadge = function () {
  window.clearTimeout(this.liveBadgeTimer);
  if (this.liveBadge) {
    this.liveBadge.hidden = true;
  }
};

Viewer.prototype.showWalkHint = function () {
  if (!this.walkHint || this.walkHintShown || this.live) {
    return;
  }
  this.walkHintShown = true;
  var self = this;
  this.walkHint.hidden = false;
  window.clearTimeout(this.walkHintTimer);
  this.walkHintTimer = window.setTimeout(function () { self.hideWalkHint(); }, WALK_HINT_MS);
};

Viewer.prototype.hideWalkHint = function () {
  if (this.walkHint) {
    this.walkHint.hidden = true;
  }
  window.clearTimeout(this.walkHintTimer);
};

Viewer.prototype.freeDistance = function (dir, eye) {
  var far = WALK_GAP_M + WALK_LOOKAHEAD_M;
  var row = this.gpuFan(eye, dir, WALK_SIDE_ANGLE, far);
  var plan = this.planFan(eye, dir, far);
  return walkFreeDistance(plan ? nearestRow(row, plan) : row, WALK_SIDE_ANGLE, far, WALK_GAP_M);
};

Viewer.prototype.planRay = function (origin, direction, far, wantFloor) {
  if (!this.planScene || this.layer !== 'scan') {
    return null;
  }
  if (!this.planWalkRay) {
    this.planWalkRay = new THREE.Raycaster();
  }
  var ray = this.planWalkRay;
  ray.set(origin, direction);
  ray.near = 0;
  ray.far = far;
  var hits = ray.intersectObject(this.planScene, true);
  for (var i = 0; i < hits.length; i++) {
    var hit = hits[i];
    if (!hit.face || hitboxIsFurniture(hit.object)) {
      continue;
    }
    var normal = hit.face.normal.clone().transformDirection(hit.object.matrixWorld);
    var floor = Math.abs(normal.y) >= FLOOR_NORMAL_Y;
    if (floor === !!wantFloor) {
      return hit;
    }
  }
  return null;
};

Viewer.prototype.planFan = function (eye, dir, far) {
  if (!this.planScene || this.layer !== 'scan') {
    return null;
  }
  var self = this;
  var knee = eye.clone();
  knee.y = eye.y - WALK_EYE_M + WALK_KNEE_M;
  return [-WALK_SIDE_ANGLE, 0, WALK_SIDE_ANGLE].map(function (angle) {
    var c = Math.cos(angle);
    var s = Math.sin(angle);
    var side = new THREE.Vector3(dir.x * c - dir.z * s, 0, dir.x * s + dir.z * c);
    var best = null;
    [eye, knee].forEach(function (origin) {
      var hit = self.planRay(origin, side, far, false);
      if (hit && (best === null || hit.distance < best)) {
        best = hit.distance;
      }
    });
    return best;
  });
};

Viewer.prototype.floorAhead = function (dir, ahead) {
  var spot = new THREE.Vector3(this.stand.x + dir.x * ahead, this.stand.y + WALK_EYE_M, this.stand.z + dir.z * ahead);
  var down = new THREE.Vector3(0, -1, 0);
  var far = WALK_EYE_M + STAND_STEP_M;
  var hit = this.gpuRay(spot, down, far, false);
  var plan = hit ? null : this.planRay(spot, down, far, true);
  return walkFloorY(hit ? hit.point.y : null, plan ? plan.point.y : null, this.stand.y, STAND_STEP_M);
};

Viewer.prototype.probeWalk = function (dir) {
  var eye = new THREE.Vector3(this.stand.x, this.stand.y + WALK_EYE_M, this.stand.z);
  var free = this.freeDistance(dir, eye);
  var useDir = dir;
  var scale = 1;
  if (free < 0.04) {
    var best = 0;
    var turn = [WALK_SLIDE_ANGLE, -WALK_SLIDE_ANGLE];
    for (var i = 0; i < turn.length; i++) {
      var c = Math.cos(turn[i]);
      var s = Math.sin(turn[i]);
      var side = new THREE.Vector3(dir.x * c - dir.z * s, 0, dir.x * s + dir.z * c);
      var room = this.freeDistance(side, eye);
      if (room > best) {
        best = room;
        useDir = side;
      }
    }
    free = best;
    scale = 0.5;
  }
  var floorY = free > 0.02 ? this.floorAhead(useDir, Math.min(free, WALK_LOOKAHEAD_M)) : null;
  if (floorY === null) {
    free = 0;
  }
  this.walkProbe = { dir: useDir, want: dir.clone(), free: free, floorY: floorY === null ? this.stand.y : floorY, scale: scale, at: performance.now() };
};

Viewer.prototype.stepWalk = function (dt) {
  var keys = this.walkKeys;
  var forward = (keys.f ? 1 : 0) - (keys.b ? 1 : 0);
  var strafe = (keys.r ? 1 : 0) - (keys.l ? 1 : 0);
  var turn = (keys.tr ? 1 : 0) - (keys.tl ? 1 : 0);
  if (turn !== 0) {
    this.yaw -= turn * WALK_TURN_RAD_S * dt;
    this.save();
  }
  if (forward === 0 && strafe === 0) {
    this.walkProbe = null;
    return;
  }
  var dir = new THREE.Vector3(-Math.sin(this.yaw) * forward + Math.cos(this.yaw) * strafe, 0, -Math.cos(this.yaw) * forward - Math.sin(this.yaw) * strafe).normalize();
  var probe = this.walkProbe;
  if (!probe || performance.now() - probe.at > WALK_PROBE_MS || probe.want.dot(dir) < 0.98) {
    this.probeWalk(dir);
    probe = this.walkProbe;
  }
  var step = Math.min(WALK_SPEED_MS * (keys.run ? WALK_RUN_FACTOR : 1) * probe.scale * dt, probe.free);
  if (step <= 0) {
    return;
  }
  probe.free -= step;
  this.stand.x += probe.dir.x * step;
  this.stand.z += probe.dir.z * step;
  this.stand.y += (probe.floorY - this.stand.y) * Math.min(1, dt * 8);
  this.save();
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
  btn.addEventListener('click', function () { self.toggleWalk(); });
  this.stage.appendChild(btn);
  this.walkButton = btn;
  this.syncWalkButton();
};

Viewer.prototype.syncWalkButton = function () {
  if (!this.walkButton) {
    return;
  }
  var walking = this.nav === 'walk' && !this.live;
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

Viewer.prototype.viewFov = function () {
  return walkViewFov(this.fov, this.camera.aspect);
};

Viewer.prototype.teleport = function (point) {
  if (this.planScene && this.layer === 'scan' && !this.floorUnder(new THREE.Vector3(point.x, point.y + WALK_EYE_M, point.z), point.y)) {
    return;
  }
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
    this.stand.copy(this.clearance(this.defaultStand(seed.center, seed.box, this.level)));
    var forward = this.controls.target.clone().sub(this.camera.position);
    this.yaw = Math.atan2(-forward.x, -forward.z);
    this.pitch = -0.1;
    this.hasStand = true;
  }
  this.nav = nav;
  this.walkKeys = {};
  this.walkProbe = null;
  if (this.walkPad) {
    this.walkPad.hidden = nav !== 'walk' || !!this.live;
  }
  if (nav === 'walk') {
    this.closeDrawing();
    this.showWalkHint();
  } else {
    this.hideWalkHint();
  }
  this.showCeiling = nav === 'walk';
  this.apply();
  this.syncWalkButton();
  this.glide = null;
  this.reticle.visible = false;
  if (nav === 'walk') {
    this.controls.enabled = false;
    this.marker.visible = false;
    this.camera.fov = this.viewFov();
    this.camera.updateProjectionMatrix();
    this.applyWalkPose();
  } else {
    this.controls.enabled = true;
    this.camera.fov = 50;
    this.camera.updateProjectionMatrix();
    if (this.hasStand) {
      this.followLevel(this.stand.y);
      this.marker.visible = true;
      this.marker.position.copy(this.stand);
      this.marker.rotation.y = this.yaw;
      var orbit = this.orbitPose();
      this.atHome = false;
      this.controls.target.copy(orbit.target);
      this.camera.position.copy(orbit.pos);
      this.controls.update();
    }
  }
  this.save();
};

Viewer.prototype.roomEntryPose = function (roomIndex, matched, roomCount) {
  var mark = null;
  for (var i = 0; i < matched.length; i++) {
    if (matched[i].room === roomIndex) {
      mark = matched[i].center;
      break;
    }
  }
  if (!mark && roomCount !== 1) {
    return null;
  }
  var seed = this.standSeed;
  var center = mark ? new THREE.Vector3(mark[0], mark[1], mark[2]) : seed.center;
  var stand = this.clearance(this.defaultStand(center, seed.box, mark ? levelOf(this.levels, mark[1]) : this.level));
  var eye = new THREE.Vector3(stand.x, stand.y + WALK_EYE_M, stand.z);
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
  return { stand: stand, yaw: bestYaw };
};

Viewer.prototype.enterRoom = function (roomIndex, matched, roomCount) {
  var pose = this.roomEntryPose(roomIndex, matched, roomCount);
  if (!pose) {
    return;
  }
  this.stand.copy(pose.stand);
  this.yaw = pose.yaw;
  this.pitch = WALK_PITCH_START;
  this.hasStand = true;
  this.setNav('walk');
};

Viewer.prototype.orbitPose = function () {
  var target = this.stand.clone();
  target.y += 1;
  var back = new THREE.Vector3(Math.sin(this.yaw), 0, Math.cos(this.yaw));
  var pos = target.clone().addScaledVector(back, ORBIT_BACK_M);
  pos.y += ORBIT_UP_M;
  return { pos: pos, target: target };
};

Viewer.prototype.lookQuaternion = function (position, target) {
  var probe = new THREE.PerspectiveCamera();
  probe.position.copy(position);
  probe.up.set(0, 1, 0);
  probe.lookAt(target);
  return probe.quaternion.clone();
};

Viewer.prototype.cancelFlight = function (snap) {
  var flight = this.flight;
  if (!flight) {
    return;
  }
  this.flight = null;
  if (snap) {
    flight.commit();
  }
};

Viewer.prototype.flyTo = function (pose, commit, done) {
  this.cancelFlight(true);
  var camera = this.camera;
  var distance = camera.position.distanceTo(pose.pos);
  var fromInside = this.nav === 'walk';
  if (fromInside) {
    this.nav = 'orbit';
    this.walkKeys = {};
    this.walkProbe = null;
    this.showCeiling = false;
    this.apply();
    this.syncWalkButton();
    if (this.walkPad) {
      this.walkPad.hidden = true;
    }
  }
  this.hideWalkHint();
  this.glide = null;
  this.reticle.visible = false;
  this.marker.visible = false;
  this.controls.enabled = false;
  this.flight = {
    fromPos: camera.position.clone(),
    fromQuat: camera.quaternion.clone(),
    fromFov: camera.fov,
    pose: pose,
    lift: pose.lift && fromInside ? Math.min(FLIGHT_LIFT_MAX_M, distance * FLIGHT_LIFT_RATIO) : 0,
    start: performance.now(),
    ms: Math.min(FLIGHT_MAX_MS, FLIGHT_BASE_MS + distance * FLIGHT_MS_PER_M),
    commit: commit,
    done: done || null
  };
};

Viewer.prototype.updateFlight = function () {
  var flight = this.flight;
  if (!flight) {
    return false;
  }
  var k = Math.min(1, (performance.now() - flight.start) / flight.ms);
  var eased = k < 0.5 ? 4 * k * k * k : 1 - Math.pow(-2 * k + 2, 3) / 2;
  var camera = this.camera;
  camera.position.lerpVectors(flight.fromPos, flight.pose.pos, eased);
  camera.position.y += flight.lift * Math.sin(Math.PI * eased);
  camera.quaternion.copy(flight.fromQuat).slerp(flight.pose.quat, eased);
  camera.fov = flight.fromFov + (flight.pose.fov - flight.fromFov) * eased;
  camera.updateProjectionMatrix();
  if (k >= 1) {
    this.flight = null;
    flight.commit();
    if (flight.done) {
      flight.done();
    }
  }
  return true;
};

Viewer.prototype.flyToStand = function (stand, yaw, done) {
  var self = this;
  var landing = stand.clone();
  if (this.nav === 'walk' && !this.flight) {
    this.followLevel(landing.y);
    this.stand.copy(landing);
    this.yaw = yaw;
    this.pitch = WALK_PITCH_START;
    this.hasStand = true;
    this.hideWalkHint();
    this.setNav('walk');
    if (done) {
      done();
    }
    return;
  }
  this.followLevel(landing.y);
  this.flyTo({
    pos: new THREE.Vector3(landing.x, landing.y + WALK_EYE_M, landing.z),
    quat: new THREE.Quaternion().setFromEuler(new THREE.Euler(WALK_PITCH_START, yaw, 0, 'YXZ')),
    fov: this.viewFov(),
    lift: true
  }, function () {
    self.stand.copy(landing);
    self.yaw = yaw;
    self.pitch = WALK_PITCH_START;
    self.hasStand = true;
    self.setNav('walk');
  }, done);
};

Viewer.prototype.flyIntoRoom = function (roomIndex, done) {
  var pose = this.roomEntryPose(roomIndex, this.reelMatched || [], this.reelRooms ? this.reelRooms.length : 0);
  if (!pose) {
    return false;
  }
  this.flyToStand(pose.stand, pose.yaw, done);
  return true;
};

Viewer.prototype.flyHome = function (done) {
  var self = this;
  var home = this.home;
  this.flyTo({
    pos: home.position.clone(),
    quat: this.lookQuaternion(home.position, home.target),
    fov: 50,
    lift: false
  }, function () {
    self.setNav('orbit');
    self.atHome = true;
    self.camera.position.copy(self.home.position);
    self.controls.target.copy(self.home.target);
    self.controls.update();
  }, done);
};

Viewer.prototype.stayHere = function () {
  var flying = !!this.flight;
  this.live = null;
  this.hideLiveBadge();
  this.flight = null;
  if (flying) {
    var euler = new THREE.Euler().setFromQuaternion(this.camera.quaternion, 'YXZ');
    this.stand.set(this.camera.position.x, this.camera.position.y - WALK_EYE_M, this.camera.position.z);
    this.yaw = euler.y;
    this.pitch = Math.max(-1.3, Math.min(1.3, euler.x));
    this.hasStand = true;
    this.setNav('walk');
  }
  if (this.reelPlay) {
    this.reelPlay.classList.remove('is-active');
    this.reelPlay.innerHTML = PLAY_ICON;
    setControlLabel(this.reelPlay, t('model_reel_play'));
  }
  if (this.walkPad) {
    this.walkPad.hidden = this.nav !== 'walk';
  }
  this.syncWalkButton();
};

Viewer.prototype.toggleWalk = function () {
  if (this.live) {
    this.stayHere();
    return;
  }
  this.stopReelPlay();
  this.cancelFlight(true);
  if (this.nav === 'walk') {
    var self = this;
    var orbit = this.orbitPose();
    this.flyTo({
      pos: orbit.pos,
      quat: this.lookQuaternion(orbit.pos, orbit.target),
      fov: 50,
      lift: false
    }, function () { self.setNav('orbit'); });
    return;
  }
  if (this.hasStand) {
    this.flyToStand(this.stand, this.yaw);
    return;
  }
  var seed = this.standSeed;
  var forward = this.controls.target.clone().sub(this.camera.position);
  this.flyToStand(this.clearance(this.defaultStand(seed.center, seed.box, this.level)), Math.atan2(-forward.x, -forward.z));
};

Viewer.prototype.startLive = function () {
  var queue = [];
  (this.reelItems || []).forEach(function (item, index) {
    if (item.kind === 'room' && item.reachable) {
      queue.push({ room: item.room, index: index });
    }
  });
  if (queue.length === 0) {
    return false;
  }
  this.live = { queue: queue, at: -1, phase: 'fly', start: 0, yaw: 0 };
  this.hideWalkHint();
  this.showLiveBadge('live_on', 0);
  this.syncWalkButton();
  if (this.walkPad) {
    this.walkPad.hidden = true;
  }
  this.liveNext();
  return true;
};

Viewer.prototype.liveNext = function () {
  var self = this;
  var live = this.live;
  if (!live) {
    return;
  }
  live.at += 1;
  live.phase = 'fly';
  if (live.at >= live.queue.length) {
    this.stopReelPlay();
    this.showLiveBadge('live_end', LIVE_END_MS);
    return;
  }
  var entry = live.queue[live.at];
  this.markReel(entry.index);
  var target = this.liveEntry(entry.room);
  if (!target) {
    this.liveNext();
    return;
  }
  this.flyToStand(target.stand, target.yaw, function () {
    if (self.live !== live) {
      return;
    }
    live.phase = target.route ? 'route' : 'look';
    live.start = performance.now();
    live.last = live.start;
    live.yaw = self.yaw;
    live.travelled = 0;
    live.target = target;
  });
};

Viewer.prototype.liveLoops = function () {
  if (this.liveLoopData) {
    return this.liveLoopData;
  }
  var walls = [];
  var root = this.planRoot || this.planScene;
  if (root) {
    root.updateMatrixWorld(true);
    var corner = new THREE.Vector3();
    root.traverse(function (mesh) {
      var data = mesh.userData || {};
      if (!mesh.isMesh || !data.wall || !data.inward || !data.mid) {
        return;
      }
      var position = mesh.geometry.getAttribute('position');
      if (!position) {
        return;
      }
      var along = [-data.inward[1], data.inward[0]];
      var low = Infinity;
      var high = -Infinity;
      var base = Infinity;
      for (var i = 0; i < position.count; i++) {
        corner.fromBufferAttribute(position, i).applyMatrix4(mesh.matrixWorld);
        var t = (corner.x - data.mid[0]) * along[0] + (corner.z - data.mid[1]) * along[1];
        low = Math.min(low, t);
        high = Math.max(high, t);
        base = Math.min(base, corner.y);
      }
      if (isFinite(low) && isFinite(high)) {
        walls.push({
          mid: data.mid,
          inward: data.inward,
          y: base,
          a: [data.mid[0] + along[0] * low, data.mid[1] + along[1] * low],
          b: [data.mid[0] + along[0] * high, data.mid[1] + along[1] * high]
        });
      }
    });
  }
  var levels = this.levels || [];
  var loops = [];
  if (levels.length > 1) {
    var groups = new Map();
    walls.forEach(function (wall) {
      var at = levelOf(levels, wall.y);
      if (!groups.has(at)) {
        groups.set(at, []);
      }
      groups.get(at).push(wall);
    });
    groups.forEach(function (group, at) {
      LiveRoute.chainLoops(group).forEach(function (loop) {
        loop.level = at;
        loop.walls = group;
        loops.push(loop);
      });
    });
  } else {
    loops = LiveRoute.chainLoops(walls);
  }
  var data = { walls: walls, loops: loops };
  if (walls.length > 0) {
    this.liveLoopData = data;
  }
  return data;
};

Viewer.prototype.loopsAt = function (data, y) {
  var levels = this.levels || [];
  if (levels.length < 2) {
    return data.loops;
  }
  var at = levelOf(levels, y);
  return data.loops.filter(function (loop) { return loop.level === at; });
};

Viewer.prototype.sameLevel = function (a, b) {
  var levels = this.levels || [];
  return levels.length < 2 || levelOf(levels, a) === levelOf(levels, b);
};

Viewer.prototype.liveEntry = function (roomIndex) {
  var pose = this.roomEntryPose(roomIndex, this.reelMatched || [], this.reelRooms ? this.reelRooms.length : 0);
  if (!pose) {
    return null;
  }
  var data = this.liveLoops();
  var loop = LiveRoute.pickLoop(this.loopsAt(data, pose.stand.y), [pose.stand.x, pose.stand.z]);
  var route = loop ? LiveRoute.buildRoute(loop, loop.walls || data.walls, LIVE_INSET_M) : null;
  if (!route) {
    return { stand: pose.stand, yaw: pose.yaw, route: null };
  }
  var s0 = LiveRoute.nearestS(route, [pose.stand.x, pose.stand.z]);
  var start = LiveRoute.pointAt(route, s0);
  return {
    stand: new THREE.Vector3(start[0], pose.stand.y, start[1]),
    yaw: LiveRoute.headingAt(route, s0, LIVE_AHEAD_M),
    route: route,
    s0: s0
  };
};

Viewer.prototype.updateLive = function () {
  var live = this.live;
  if (!live || this.nav !== 'walk' || this.flight) {
    return;
  }
  var now = performance.now();
  if (live.phase === 'look') {
    var k = Math.min(1, (now - live.start) / LIVE_LOOK_MS);
    this.yaw = live.yaw - k * LIVE_SWEEP_RAD;
    if (k >= 1) {
      this.liveNext();
    }
    return;
  }
  if (live.phase !== 'route') {
    return;
  }
  var dt = Math.min(0.1, Math.max(0, (now - live.last) / 1000));
  live.last = now;
  var ramp = Math.min(1, (now - live.start) / 1000 / LIVE_RAMP_S);
  live.travelled += LIVE_SPEED_MS * ramp * dt;
  var route = live.target.route;
  var s = live.target.s0 + live.travelled;
  var point = LiveRoute.pointAt(route, s);
  this.stand.set(point[0], live.target.stand.y, point[1]);
  this.yaw = LiveRoute.turnToward(this.yaw, LiveRoute.headingAt(route, s, LIVE_AHEAD_M), dt * LIVE_TURN_RATE, dt * LIVE_MAX_TURN_RAD_S);
  if (live.travelled >= route.length) {
    this.liveNext();
  }
};

Viewer.prototype.applyWalkPose = function () {
  this.camera.position.set(this.stand.x, this.stand.y + WALK_EYE_M, this.stand.z);
  this.camera.rotation.set(this.pitch, this.yaw, 0, 'YXZ');
};

Viewer.prototype.updateWalk = function () {
  var now = performance.now();
  var dt = Math.min(0.1, Math.max(0, (now - this.walkClock) / 1000));
  this.walkClock = now;  if (this.hoverAt && this.nav === 'walk' && this.pointers.size === 0) {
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
  this.stepWalk(dt);
  if (this.glide) {
    var k = Math.min(1, (performance.now() - this.glide.start) / WALK_GLIDE_MS);
    var eased = k < 0.5 ? 2 * k * k : 1 - Math.pow(-2 * k + 2, 2) / 2;
    this.stand.copy(this.glide.from).lerp(this.glide.to, eased);
    if (k >= 1) {
      this.glide = null;
      this.save();
    }
  }
  if (Math.abs(this.camera.fov - this.viewFov()) > 0.01) {
    this.camera.fov = this.viewFov();
    this.camera.updateProjectionMatrix();
  }
  this.applyWalkPose();
};

Viewer.prototype.resetView = function () {
  if (this.nav === 'walk') {
    this.setNav('orbit');
  }
  this.closeDrawing();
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

Viewer.prototype.swapPhotos = function (fromGltf, toGltf) {
  var self = this;
  return Promise.all([fromGltf.parser.getDependencies('texture'), toGltf.parser.getDependencies('texture')]).then(function (lists) {
    var from = lists[0];
    var to = lists[1];
    if (self.disposed || from.length !== to.length) {
      disposeGltf(toGltf);
      return false;
    }
    sharpenTextures(toGltf.scene, self.renderer);
    var swaps = new Map();
    from.forEach(function (texture, index) {
      if (texture && to[index]) {
        swaps.set(texture, to[index]);
      }
    });
    var materials = new Set();
    self.parts.forEach(function (part) {
      materials.add(part.photo);
    });
    self.root.traverse(function (object) {
      if (object.isMesh) {
        [].concat(object.material || []).forEach(function (material) { materials.add(material); });
      }
    });
    materials.forEach(function (material) {
      var next = material && material.map ? swaps.get(material.map) : null;
      if (next) {
        material.map = next;
        material.needsUpdate = true;
      }
    });
    var used = new Set();
    swaps.forEach(function (next, old) {
      used.add(next);
      old.dispose();
    });
    to.forEach(function (texture) {
      if (texture && !used.has(texture)) {
        texture.dispose();
      }
    });
    toGltf.scene.traverse(function (object) {
      if (object.isMesh) {
        object.geometry.dispose();
        [].concat(object.material || []).forEach(function (material) {
          if (!materials.has(material)) {
            material.dispose();
          }
        });
      }
    });
    return true;
  });
};

Viewer.prototype.dispose = function () {
  this.disposed = true;
  this.live = null;
  this.flight = null;
  if (this.onReelInterrupt) {
    this.renderer.domElement.removeEventListener('pointerdown', this.onReelInterrupt);
  }
  if (!this.hasStand && !this.atHome) {
    shared = { orbit: { position: this.camera.position.toArray(), target: this.controls.target.toArray() } };
  }
  var canvasNode = this.renderer.domElement;
  canvasNode.removeEventListener('webglcontextlost', this.onContextLost);
  canvasNode.removeEventListener('webglcontextrestored', this.onContextRestored);
  var listeners = this.walkListeners;
  canvasNode.removeEventListener('pointerdown', listeners.down);
  canvasNode.removeEventListener('pointermove', listeners.move);
  canvasNode.removeEventListener('pointerup', listeners.up);
  canvasNode.removeEventListener('pointercancel', listeners.up);
  canvasNode.removeEventListener('pointerleave', listeners.leave);
  canvasNode.removeEventListener('wheel', listeners.wheel);
  document.removeEventListener('keydown', this.walkKeyListeners.keydown);
  document.removeEventListener('keyup', this.walkKeyListeners.keyup);
  window.removeEventListener('blur', this.walkKeyListeners.blur);
  window.clearTimeout(this.walkHintTimer);
  window.clearTimeout(this.liveBadgeTimer);
  if (this.ceilingFieldTextures) {
    this.ceilingFieldTextures.forEach(function (texture) { texture.dispose(); });
  }
  if (this.pickTarget) {
    this.pickTarget.dispose();
  }
  if (this.pickRowTarget) {
    this.pickRowTarget.dispose();
  }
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

var REEL_ICON = '<svg viewBox="0 0 24 24" aria-hidden="true"><rect x="3" y="14" width="5" height="6" rx="1"></rect><rect x="9.5" y="14" width="5" height="6" rx="1"></rect><rect x="16" y="14" width="5" height="6" rx="1"></rect><path d="M4 10h16M4 6h16"></path></svg>';
var PLAY_ICON = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M8 5l11 7-11 7z"></path></svg>';
var PAUSE_ICON = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M8 5v14M16 5v14"></path></svg>';
var PHOTOS_ICON = '<svg viewBox="0 0 24 24" aria-hidden="true"><rect x="3" y="6" width="18" height="14" rx="2"></rect><circle cx="12" cy="13" r="3.5"></circle><path d="M8 6l1.5-2h5L16 6"></path></svg>';
var MORE_ICON = '<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="5" r="1.2"></circle><circle cx="12" cy="12" r="1.2"></circle><circle cx="12" cy="19" r="1.2"></circle></svg>';
var HIGHLIGHTS_PER_ROOM = 8;
var REEL_THUMB_W = 160;
var REEL_THUMB_H = 100;

function reelItems(matched, rooms) {
  var items = [{ kind: 'overview', label: t('model_reel_overview') }];
  var list = Array.isArray(rooms) ? rooms : [];
  list.forEach(function (room, roomIndex) {
    var reachable = list.length === 1 || matched.some(function (each) { return each.room === roomIndex; });
    var photos = room && Array.isArray(room.photos) ? room.photos : [];
    if (reachable || photos.length > 0) {
      items.push({ kind: 'room', room: roomIndex, reachable: reachable, photos: photos.length, label: String(room && room.label ? room.label : t('model_reel_room', { n: roomIndex + 1 })), photo: photos[0] || null });
    }
  });
  return items;
}

Viewer.prototype.snapshot = function () {
  var source = this.renderer.domElement;
  this.renderer.render(this.scene, this.camera);
  var canvas = document.createElement('canvas');
  canvas.width = REEL_THUMB_W;
  canvas.height = REEL_THUMB_H;
  var ctx = canvas.getContext('2d');
  if (!ctx || !source.width || !source.height) {
    return '';
  }
  var scale = Math.max(REEL_THUMB_W / source.width, REEL_THUMB_H / source.height);
  var w = source.width * scale;
  var h = source.height * scale;
  ctx.drawImage(source, (REEL_THUMB_W - w) / 2, (REEL_THUMB_H - h) / 2, w, h);
  return canvas.toDataURL('image/jpeg', 0.75);
};

Viewer.prototype.buildReel = function (matched, rooms, options) {
  var self = this;
  var items = reelItems(matched, rooms);
  if (items.length < 2) {
    return;
  }
  this.reelItems = items;
  this.reelIndex = 0;
  this.reelMatched = matched;
  this.reelRooms = Array.isArray(rooms) ? rooms : [];
  this.highlights = options && Array.isArray(options.highlights) ? options.highlights.filter(function (item) {
    return item && typeof item.url === 'string' && Array.isArray(item.position_m) && item.position_m.length === 3;
  }) : [];
  this.highlightsByRoom = {};
  this.reelBuildUrl = options && typeof options.buildUrl === 'function' ? options.buildUrl : function (u) { return u; };
  var reel = document.createElement('div');
  reel.className = 'tour-model-reel';
  var controls = document.createElement('div');
  controls.className = 'tour-model-controls';
  var reelToggle = controlButton(REEL_ICON, t('model_reel_hide'), 'reel', function () { self.setReelOpen(!self.reelOpen); });
  var play = controlButton(PLAY_ICON, t('model_reel_play'), 'play', function () { self.toggleReelPlay(); });
  var photosBtn = controlButton(PHOTOS_ICON, t('model_reel_photos_none'), 'photos', function () { self.openRoomPhotos(); });
  var photosCount = document.createElement('span');
  photosCount.className = 'tour-model-control-count';
  photosBtn.appendChild(photosCount);
  controls.appendChild(reelToggle);
  controls.appendChild(play);
  controls.appendChild(photosBtn);
  var more = controlButton(MORE_ICON, t('model_more'), 'more', function () { self.setMoreOpen(!self.moreOpen); });
  more.classList.add('tour-model-more');
  this.reelOpen = true;
  this.moreOpen = false;
  this.reelToggle = reelToggle;
  this.reelPhotosButton = photosBtn;
  this.reelPhotosCount = photosCount;
  this.reelMore = more;
  this.reelControls = controls;
  var strip = document.createElement('div');
  strip.className = 'tour-model-reel-strip';
  reel.appendChild(strip);
  this.reelButtons = items.map(function (item, index) {
    var btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'tour-model-reel-item';
    btn.setAttribute('aria-label', item.label);
    btn.setAttribute('data-reel-kind', item.kind);
    var img = document.createElement('img');
    img.alt = '';
    img.draggable = false;
    img.decoding = 'async';
    btn.appendChild(img);
    var name = document.createElement('span');
    name.className = 'tour-model-reel-name';
    name.textContent = item.label;
    btn.appendChild(name);
    btn.addEventListener('click', function () {
      self.stopReelPlay();
      self.goToReel(index);
    });
    strip.appendChild(btn);
    return { button: btn, image: img };
  });
  this.reel = reel;
  this.reelStrip = strip;
  this.reelPlay = play;
  reel.appendChild(strip);
  this.stage.appendChild(reel);
  this.stage.appendChild(controls);
  this.stage.appendChild(more);
  this.stage.classList.add('has-reel');
  this.bar.classList.add('is-menu');
  this.onReelInterrupt = function () {
    self.stopReelPlay();
    self.setMoreOpen(false);
  };
  this.renderer.domElement.addEventListener('pointerdown', this.onReelInterrupt);
  window.requestAnimationFrame(function () {
    if (!self.disposed) {
      self.fillReelShots();
    }
  });
  this.markReel(0);
};

function controlButton(icon, label, name, onClick) {
  var btn = document.createElement('button');
  btn.type = 'button';
  btn.className = 'tour-stand-tool is-round tour-model-control';
  btn.innerHTML = icon;
  btn.setAttribute('aria-label', label);
  btn.setAttribute('data-tip', label);
  btn.setAttribute('data-model-control', name);
  btn.addEventListener('click', onClick);
  return btn;
}

function setControlLabel(btn, label) {
  btn.setAttribute('aria-label', label);
  btn.setAttribute('data-tip', label);
}

Viewer.prototype.fillReelShots = function () {
  var self = this;
  var before = {
    nav: this.nav,
    hasStand: this.hasStand,
    stand: this.stand.clone(),
    yaw: this.yaw,
    pitch: this.pitch,
    fov: this.fov,
    shared: shared,
    position: this.camera.position.clone(),
    target: this.controls.target.clone(),
    atHome: this.atHome,
    marker: this.marker.visible
  };
  if (this.nav === 'walk') {
    this.setNav('orbit');
  }
  this.camera.position.copy(this.home.position);
  this.controls.target.copy(this.home.target);
  this.controls.update();
  var overview = this.snapshot();
  if (overview) {
    this.reelButtons[0].image.src = overview;
  }
  this.reelItems.forEach(function (item, index) {
    if (item.kind !== 'room' || !item.reachable) {
      return;
    }
    self.enterRoom(item.room, self.reelMatched, self.reelRooms.length);
    var shot = self.snapshot();
    if (shot) {
      self.reelButtons[index].image.src = shot;
    }
  });
  this.stand.copy(before.stand);
  this.yaw = before.yaw;
  this.pitch = before.pitch;
  this.fov = before.fov;
  this.hasStand = before.hasStand;
  this.setNav(before.nav);
  if (before.nav !== 'walk') {
    this.camera.position.copy(before.position);
    this.controls.target.copy(before.target);
    this.controls.update();
    this.marker.visible = before.marker;
  }
  this.atHome = before.atHome;
  shared = before.shared;
  this.renderer.render(this.scene, this.camera);
};

function bestHighlights(list) {
  var ranked = list.slice().sort(function (a, b) {
    return (Number(a.rank) || 0) - (Number(b.rank) || 0);
  }).slice(0, HIGHLIGHTS_PER_ROOM);
  return ranked.sort(function (a, b) {
    return (Number(a.frame) || 0) - (Number(b.frame) || 0);
  });
}

Viewer.prototype.roomPhotos = function (roomIndex) {
  var room = this.reelRooms ? this.reelRooms[roomIndex] : null;
  if (!room) {
    return [];
  }
  if (Array.isArray(room.photos) && room.photos.length > 0) {
    return room.photos;
  }
  if (this.highlights.length === 0) {
    return [];
  }
  if (this.reelRooms.length === 1) {
    return bestHighlights(this.highlights);
  }
  if (this.highlightsByRoom[roomIndex]) {
    return this.highlightsByRoom[roomIndex];
  }
  var data = this.liveLoops();
  var pose = this.roomEntryPose(roomIndex, this.reelMatched || [], this.reelRooms.length);
  if (!pose || data.loops.length === 0) {
    return [];
  }
  var self = this;
  var loop = LiveRoute.pickLoop(this.loopsAt(data, pose.stand.y), [pose.stand.x, pose.stand.z]);
  var shape = loop ? LiveRoute.polygon(loop) : null;
  var list = shape ? bestHighlights(this.highlights.filter(function (item) {
    return LiveRoute.contains(shape, [item.position_m[0], item.position_m[2]]) && self.sameLevel(item.position_m[1], pose.stand.y);
  })) : [];
  this.highlightsByRoom[roomIndex] = list;
  return list;
};

Viewer.prototype.currentReelRoom = function () {
  var item = this.reelItems[this.reelIndex];
  if (item && item.kind === 'room') {
    return item.room;
  }
  var self = this;
  var withPhotos = this.reelItems.filter(function (each) { return each.kind === 'room' && self.roomPhotos(each.room).length > 0; });
  return withPhotos.length > 0 ? withPhotos[0].room : -1;
};

Viewer.prototype.syncPhotosButton = function () {
  var roomIndex = this.currentReelRoom();
  var room = roomIndex >= 0 ? this.reelRooms[roomIndex] : null;
  var count = roomIndex >= 0 ? this.roomPhotos(roomIndex).length : 0;
  this.reelPhotosButton.disabled = count === 0;
  this.reelPhotosCount.textContent = count > 0 ? String(count) : '';
  setControlLabel(this.reelPhotosButton, count > 0
    ? t('model_reel_photos', { room: String(room.label || t('model_reel_room', { n: roomIndex + 1 })), count: count })
    : t('model_reel_photos_none'));
};

Viewer.prototype.openRoomPhotos = function () {
  var roomIndex = this.currentReelRoom();
  if (roomIndex < 0) {
    return;
  }
  this.stopReelPlay();
  this.setMoreOpen(false);
  if (this.reelPhoto && !this.reelPhoto.hidden) {
    this.closeReelPhoto();
    return;
  }
  this.openReelPhoto(roomIndex, 0);
};

Viewer.prototype.setReelOpen = function (open) {
  this.reelOpen = open;
  this.reel.hidden = !open;
  this.stage.classList.toggle('reel-closed', !open);
  this.reelToggle.classList.toggle('is-active', open);
  setControlLabel(this.reelToggle, t(open ? 'model_reel_hide' : 'model_reel_show'));
};

Viewer.prototype.setMoreOpen = function (open) {
  if (!this.reelMore) {
    return;
  }
  this.moreOpen = open;
  this.bar.classList.toggle('is-open', open);
  this.reelMore.classList.toggle('is-active', open);
};

Viewer.prototype.markReel = function (index) {
  this.reelIndex = index;
  this.reelButtons.forEach(function (entry, i) {
    entry.button.classList.toggle('is-active', i === index);
    if (i === index) {
      entry.button.setAttribute('aria-current', 'true');
    } else {
      entry.button.removeAttribute('aria-current');
    }
  });
  var active = this.reelButtons[index].button;
  var strip = this.reelStrip;
  strip.scrollLeft = Math.max(0, active.offsetLeft - (strip.clientWidth - active.offsetWidth) / 2);
  this.syncPhotosButton();
};

Viewer.prototype.goToReel = function (index) {
  var item = this.reelItems[index];
  if (!item) {
    return;
  }
  this.closeReelPhoto();
  this.closeDrawing();
  this.setMoreOpen(false);
  this.markReel(index);
  if (item.kind === 'overview') {
    this.flyHome();
    return;
  }
  if (!item.reachable) {
    this.openReelPhoto(item.room, 0);
    return;
  }
  if (!this.flyIntoRoom(item.room)) {
    this.enterRoom(item.room, this.reelMatched, this.reelRooms.length);
  }
};

Viewer.prototype.openReelPhoto = function (roomIndex, photoIndex) {
  var self = this;
  var room = this.reelRooms[roomIndex];
  if (!room || !window.TourPhoto) {
    return;
  }
  this.closeDrawing();
  if (!this.reelPhoto) {
    this.reelPhoto = document.createElement('div');
    this.reelPhoto.className = 'tour-model-photo';
    this.stage.appendChild(this.reelPhoto);
  }
  var photos = this.roomPhotos(roomIndex);
  var shown = Object.assign({}, room, { photos: photos });
  var show = function (index) {
    var wrapped = (index + photos.length) % photos.length;
    clearNode(self.reelPhoto);
    window.TourPhoto.render(self.reelPhoto, shown, wrapped, {
      buildPhotoUrl: self.reelBuildUrl,
      onPrev: function () { self.stepReelPhoto(roomIndex, wrapped - 1); },
      onNext: function () { self.stepReelPhoto(roomIndex, wrapped + 1); },
      onSelect: function (i) { self.stepReelPhoto(roomIndex, i); },
      onClose: function () { self.stopReelPlay(); self.closeReelPhoto(); },
      onBackToPlan: function () { self.closeReelPhoto(); }
    });
    self.appendPhotoRooms(roomIndex);
  };
  this.reelPhoto.hidden = false;
  show(photoIndex);
};

Viewer.prototype.appendPhotoRooms = function (activeRoom) {
  var self = this;
  var entries = [];
  this.reelRooms.forEach(function (room, index) {
    var count = self.roomPhotos(index).length;
    if (count > 0) {
      entries.push({ index: index, count: count, label: String(room && room.label ? room.label : t('model_reel_room', { n: index + 1 })) });
    }
  });
  if (entries.length < 2) {
    return;
  }
  var bar = document.createElement('div');
  bar.className = 'tour-model-photo-rooms';
  entries.forEach(function (entry) {
    var chip = document.createElement('button');
    chip.type = 'button';
    chip.className = 'tour-model-photo-room' + (entry.index === activeRoom ? ' is-active' : '');
    chip.setAttribute('aria-pressed', entry.index === activeRoom ? 'true' : 'false');
    chip.textContent = entry.label + ' (' + entry.count + ')';
    chip.addEventListener('click', function () {
      if (entry.index !== activeRoom) {
        self.stopReelPlay();
        self.openReelPhoto(entry.index, 0);
      }
    });
    bar.appendChild(chip);
  });
  this.reelPhoto.appendChild(bar);
  var active = bar.querySelector('.is-active');
  if (active && active.scrollIntoView) {
    active.scrollIntoView({ block: 'nearest', inline: 'center' });
  }
};

Viewer.prototype.stepReelPhoto = function (roomIndex, photoIndex) {
  this.stopReelPlay();
  var count = this.roomPhotos(roomIndex).length;
  if (count === 0) {
    return;
  }
  this.openReelPhoto(roomIndex, (photoIndex + count) % count);
};

Viewer.prototype.closeReelPhoto = function () {
  if (this.reelPhoto && !this.reelPhoto.hidden) {
    clearNode(this.reelPhoto);
    this.reelPhoto.hidden = true;
  }
};

Viewer.prototype.toggleReelPlay = function () {
  if (this.live) {
    this.stopReelPlay();
    return;
  }
  this.closeReelPhoto();
  this.closeDrawing();
  this.cancelFlight(true);
  if (!this.startLive()) {
    return;
  }
  this.reelPlay.classList.add('is-active');
  this.reelPlay.innerHTML = PAUSE_ICON;
  setControlLabel(this.reelPlay, t('model_reel_pause'));
};

Viewer.prototype.stopReelPlay = function () {
  if (!this.live && !this.flight) {
    return;
  }
  this.live = null;
  this.hideLiveBadge();
  this.cancelFlight(true);
  this.syncWalkButton();
  if (this.reelPlay) {
    this.reelPlay.classList.remove('is-active');
    this.reelPlay.innerHTML = PLAY_ICON;
    setControlLabel(this.reelPlay, t('model_reel_play'));
  }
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
  var loading = loadingStatus(viewport, t('loading_3d'));
  var token = { controller: typeof AbortController === 'function' ? new AbortController() : null };
  var cancel = function () {
    token.cancelled = true;
    if (token.controller) {
      token.controller.abort();
    }
  };
  active = { dispose: cancel };
  var ktx2 = typeof model.ktx2_url === 'string' && isPhone() ? compressedLoader() : null;
  var load = function (url, loader, progress) {
    return download(url, progress || loading, token).then(function (buffer) {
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
  var loadFull = function (progress) {
    return ktx2
      ? load(buildUrl(model.ktx2_url), ktx2, progress).then(function (gltf) {
        ktx2.dispose();
        return gltf;
      }, function () {
        ktx2.dispose();
        return token.cancelled ? Promise.reject(new Error('cancelled')) : load(buildUrl(model.url), null, progress);
      })
      : load(buildUrl(model.url), null, progress);
  };
  var planLoader = typeof model.plan_url === 'string' ? function () { return load(buildUrl(model.plan_url), null); } : null;
  var show = function (gltf) {
    fitTextures(gltf.scene, textureBudget());
    active = new Viewer(viewport, gltf, caption(model), rooms, planLoader, false, Object.assign({}, options || {}, { buildUrl: buildUrl }));
    return active;
  };
  var fullFirst = function (attempt) {
    attempt = attempt || 0;
    loadFull(null)
      .then(function (gltf) {
        if (token.cancelled) {
          return;
        }
        show(gltf);
      })
      .catch(function (err) {
        if (token.cancelled) {
          return;
        }
        if (attempt < FULL_RETRIES && retryableDownload(err)) {
          window.setTimeout(function () {
            if (!token.cancelled) {
              fullFirst(attempt + 1);
            }
          }, FULL_RETRY_MS);
          return;
        }
        var failed = status(viewport, t('model_load_failed', { reason: err && err.message ? err.message : 'unknown error' }), true);
        if (retryableDownload(err)) {
          var again = document.createElement('button');
          again.type = 'button';
          again.className = 'tour-status-retry';
          again.textContent = t('try_again');
          again.addEventListener('click', function () {
            render(viewport, model, buildUrl, rooms, options);
          });
          failed.parentNode.appendChild(again);
        }
      });
  };
  if (typeof model.lite_url !== 'string') {
    fullFirst();
    return;
  }
  load(buildUrl(model.lite_url), null)
    .then(function (liteGltf) {
      if (token.cancelled) {
        return;
      }
      var viewer = show(liteGltf);
      var closeViewer = viewer.dispose;
      viewer.dispose = function () {
        cancel();
        closeViewer.call(viewer);
      };
      var stillShown = function () {
        return !token.cancelled && active === viewer && !viewer.disposed;
      };
      var sharpen = function (attempt) {
        var loading = attempt === 0 ? loadFull({ textContent: '' }) : load(buildUrl(model.url), null, { textContent: '' });
        loading
          .then(function (fullGltf) {
            if (!stillShown()) {
              disposeGltf(fullGltf);
              return;
            }
            fitTextures(fullGltf.scene, textureBudget());
            return viewer.swapPhotos(liteGltf, fullGltf).then(function (swapped) {
              if (swapped === false && stillShown()) {
                console.warn('The sharp photos of the 3D scan do not match the light model, the light photos stay.');
                viewer.showLiveBadge('model_sharp_failed', SHARP_NOTE_MS);
              } else {
                viewer.clearLiveBadge('model_sharp_loading');
              }
            });
          })
          .catch(function (err) {
            if (!stillShown()) {
              return;
            }
            if (attempt < SHARP_RETRIES) {
              window.setTimeout(function () {
                if (stillShown()) {
                  sharpen(attempt + 1);
                }
              }, SHARP_RETRY_MS);
              return;
            }
            console.warn('The sharp photos of the 3D scan did not load, the light photos stay:', err && err.message ? err.message : err);
            viewer.showLiveBadge('model_sharp_failed', SHARP_NOTE_MS);
          });
      };
      if (!viewer.live) {
        viewer.showLiveBadge('model_sharp_loading', 0);
      }
      sharpen(0);
    }, function () {
      if (token.cancelled) {
        return;
      }
      fullFirst();
    })
    .catch(function (err) {
      if (token.cancelled) {
        return;
      }
      if (active instanceof Viewer) {
        console.warn('The 3D scan view stopped after it opened:', err && err.message ? err.message : err);
        return;
      }
      fullFirst();
    });
}

function retryableDownload(err) {
  if (!err) {
    return false;
  }
  if (err.retryable === true || err.name === 'TypeError') {
    return true;
  }
  return /^HTTP (429|5\d\d)$/.test(String(err.message || ''));
}

function disposeGltf(gltf) {
  gltf.scene.traverse(function (object) {
    if (!object.isMesh) {
      return;
    }
    object.geometry.dispose();
    [].concat(object.material || []).forEach(function (material) {
      if (material.map) {
        material.map.dispose();
      }
      material.dispose();
    });
  });
}

function renderPlan(viewport, planUrl, buildUrl, rooms, options) {
  stop();
  if (typeof planUrl !== 'string' || !planUrl) {
    status(viewport, t('model_unavailable'), false);
    return;
  }
  var loading = loadingStatus(viewport, t('model_plan_loading'));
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
      active = new Viewer(viewport, gltf, '', rooms, null, true, Object.assign({}, options || {}, { buildUrl: buildUrl }));
    })
    .catch(function (err) {
      if (token.cancelled) {
        return;
      }
      status(viewport, t('model_plan_failed', { reason: err && err.message ? err.message : 'unknown error' }), true);
    });
}

function download(url, loading, token) {
  return fetch(url, { credentials: 'omit', signal: token.controller ? token.controller.signal : undefined })
    .then(function (res) {
      if (!res.ok) {
        throw new Error('HTTP ' + res.status);
      }
      var total = Number(res.headers.get('X-Model-Bytes')) || (res.headers.get('Content-Encoding') ? 0 : Number(res.headers.get('Content-Length'))) || 0;
      if (!res.body || !total) {
        return res.arrayBuffer();
      }
      var reader = res.body.getReader();
      var out = new Uint8Array(total);
      var received = 0;
      var pump = function () {
        return reader.read().then(function (step) {
          if (step.done) {
            if (received < total) {
              var short = new Error('the download stopped at ' + Math.round(received * 100 / total) + '%');
              short.retryable = true;
              throw short;
            }
            return received === out.length ? out.buffer : out.slice(0, received).buffer;
          }
          if (received + step.value.length > out.length) {
            var grown = new Uint8Array(Math.max(out.length * 2, received + step.value.length));
            grown.set(out.subarray(0, received));
            out = grown;
          }
          out.set(step.value, received);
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

window.TourModel = { render: render, renderPlan: renderPlan, stop: stop, showDrawing: showDrawing, openRoom: openRoom, overview: overview };
window.dispatchEvent(new Event('tourmodelready'));
