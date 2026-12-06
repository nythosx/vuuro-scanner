var JOIN_M = 0.45;
var MID_WALL_FACTOR = 2.5;
var MERGE_FACTOR = 0.7;
var SAMPLE_M = 0.2;
var CUT_PASSES = 4;
var HAIRPIN_RAD = 110 * Math.PI / 180;
var RELAX_PASSES = 12;
var RELAX_STEP = 0.5;
var MITER_LIMIT = 2.2;
var KEEP_CLEAR = 0.7;
var MIN_ROUTE_SHARE = 0.45;
var INSET_STEPS = [1, 0.67, 0.45];

function distance(a, b) {
  return Math.hypot(a[0] - b[0], a[1] - b[1]);
}

function chainLoops(walls) {
  var used = walls.map(function () { return false; });
  var loops = [];
  for (var first = 0; first < walls.length; first++) {
    if (used[first]) {
      continue;
    }
    used[first] = true;
    var items = [{ index: first, from: walls[first].a, to: walls[first].b }];
    var cursor = walls[first].b;
    for (;;) {
      var best = -1;
      var bestFlip = false;
      var bestGap = JOIN_M;
      for (var i = 0; i < walls.length; i++) {
        if (used[i]) {
          continue;
        }
        var gapA = distance(cursor, walls[i].a);
        var gapB = distance(cursor, walls[i].b);
        if (gapA < bestGap) {
          best = i;
          bestFlip = false;
          bestGap = gapA;
        }
        if (gapB < bestGap) {
          best = i;
          bestFlip = true;
          bestGap = gapB;
        }
      }
      if (best < 0) {
        break;
      }
      used[best] = true;
      var from = bestFlip ? walls[best].b : walls[best].a;
      var to = bestFlip ? walls[best].a : walls[best].b;
      items.push({ index: best, from: from, to: to });
      cursor = to;
    }
    var closed = distance(cursor, items[0].from) < JOIN_M;
    if (items.length >= 3 && closed) {
      loops.push(items);
    }
  }
  return loops;
}

function polygon(loop) {
  return loop.map(function (item) { return item.from; });
}

function contains(points, p) {
  var inside = false;
  for (var i = 0, j = points.length - 1; i < points.length; j = i++) {
    var xi = points[i][0];
    var zi = points[i][1];
    var xj = points[j][0];
    var zj = points[j][1];
    if ((zi > p[1]) !== (zj > p[1]) && p[0] < (xj - xi) * (p[1] - zi) / (zj - zi) + xi) {
      inside = !inside;
    }
  }
  return inside;
}

function centroid(points) {
  var x = 0;
  var z = 0;
  points.forEach(function (p) {
    x += p[0];
    z += p[1];
  });
  return [x / points.length, z / points.length];
}

function pickLoop(loops, point) {
  var best = null;
  var bestArea = Infinity;
  loops.forEach(function (loop) {
    var shape = polygon(loop);
    if (!contains(shape, point)) {
      return;
    }
    var area = 0;
    for (var i = 0, j = shape.length - 1; i < shape.length; j = i++) {
      area += shape[j][0] * shape[i][1] - shape[i][0] * shape[j][1];
    }
    area = Math.abs(area) / 2;
    if (area < bestArea) {
      bestArea = area;
      best = loop;
    }
  });
  return best;
}

function edgeDistance(points, p) {
  var best = Infinity;
  for (var i = 0; i < points.length; i++) {
    var a = points[i];
    var b = points[(i + 1) % points.length];
    var dx = b[0] - a[0];
    var dz = b[1] - a[1];
    var span = dx * dx + dz * dz;
    var t = span > 0 ? Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dz) / span)) : 0;
    best = Math.min(best, Math.hypot(p[0] - (a[0] + t * dx), p[1] - (a[1] + t * dz)));
  }
  return best;
}

function dropHairpins(points) {
  var list = points.slice();
  var changed = true;
  while (changed && list.length > 3) {
    changed = false;
    for (var i = 0; i < list.length; i++) {
      var before = list[(i - 1 + list.length) % list.length];
      var after = list[(i + 1) % list.length];
      var inX = list[i][0] - before[0];
      var inZ = list[i][1] - before[1];
      var outX = after[0] - list[i][0];
      var outZ = after[1] - list[i][1];
      var turn = Math.abs(Math.atan2(inX * outZ - inZ * outX, inX * outX + inZ * outZ));
      if (turn > HAIRPIN_RAD) {
        list.splice(i, 1);
        changed = true;
        break;
      }
    }
  }
  return list;
}

function waypoints(loop, walls, inset) {
  var shape = polygon(loop);
  var out = [];
  loop.forEach(function (item, index) {
    var wall = walls[item.index];
    var before = walls[loop[(index - 1 + loop.length) % loop.length].index];
    var dot = before.inward[0] * wall.inward[0] + before.inward[1] * wall.inward[1];
    var scale = inset / Math.max(1 + dot, 0.45);
    var miter = [(before.inward[0] + wall.inward[0]) * scale, (before.inward[1] + wall.inward[1]) * scale];
    var reach = Math.hypot(miter[0], miter[1]);
    if (reach > inset * MITER_LIMIT) {
      miter = [miter[0] * inset * MITER_LIMIT / reach, miter[1] * inset * MITER_LIMIT / reach];
    }
    out.push([item.from[0] + miter[0], item.from[1] + miter[1]]);
    if (distance(wall.a, wall.b) >= inset * MID_WALL_FACTOR) {
      out.push([wall.mid[0] + wall.inward[0] * inset, wall.mid[1] + wall.inward[1] * inset]);
    }
  });
  var kept = [];
  out.forEach(function (p) {
    if (!contains(shape, p) || edgeDistance(shape, p) < inset * KEEP_CLEAR) {
      return;
    }
    if (kept.length > 0 && distance(kept[kept.length - 1], p) < inset * MERGE_FACTOR) {
      return;
    }
    kept.push(p);
  });
  if (kept.length > 1 && distance(kept[0], kept[kept.length - 1]) < inset * MERGE_FACTOR) {
    kept.pop();
  }
  return dropHairpins(kept);
}

function cutCorners(points) {
  var out = [];
  for (var i = 0; i < points.length; i++) {
    var a = points[i];
    var b = points[(i + 1) % points.length];
    out.push([a[0] * 0.75 + b[0] * 0.25, a[1] * 0.75 + b[1] * 0.25]);
    out.push([a[0] * 0.25 + b[0] * 0.75, a[1] * 0.25 + b[1] * 0.75]);
  }
  return out;
}

function resample(dense, spacing) {
  var edges = [];
  var total = 0;
  for (var i = 0; i < dense.length; i++) {
    total += distance(dense[i], dense[(i + 1) % dense.length]);
    edges.push(total);
  }
  var count = Math.max(8, Math.round(total / spacing));
  var samples = [];
  var cumulative = [];
  var edge = 0;
  for (var k = 0; k < count; k++) {
    var at = total * k / count;
    while (edges[edge] < at) {
      edge += 1;
    }
    var from = dense[edge];
    var to = dense[(edge + 1) % dense.length];
    var start = edge === 0 ? 0 : edges[edge - 1];
    var span = edges[edge] - start;
    var f = span > 0 ? (at - start) / span : 0;
    samples.push([from[0] + (to[0] - from[0]) * f, from[1] + (to[1] - from[1]) * f]);
    cumulative.push(at);
  }
  return { points: samples, cumulative: cumulative, length: total };
}

function relax(points, shape, clear) {
  var current = points.map(function (p) { return p.slice(); });
  var n = current.length;
  for (var pass = 0; pass < RELAX_PASSES; pass++) {
    for (var i = 0; i < n; i++) {
      var before = current[(i - 1 + n) % n];
      var after = current[(i + 1) % n];
      var candidate = [
        current[i][0] + ((before[0] + after[0]) / 2 - current[i][0]) * RELAX_STEP,
        current[i][1] + ((before[1] + after[1]) / 2 - current[i][1]) * RELAX_STEP
      ];
      if (contains(shape, candidate) && edgeDistance(shape, candidate) >= clear) {
        current[i] = candidate;
      }
    }
  }
  return current;
}

function smooth(points, shape, clear) {
  var dense = points;
  for (var pass = 0; pass < CUT_PASSES; pass++) {
    dense = cutCorners(dense);
  }
  var even = resample(dense, SAMPLE_M).points;
  return resample(relax(even, shape, clear), SAMPLE_M);
}

function perimeter(shape) {
  var total = 0;
  for (var i = 0; i < shape.length; i++) {
    total += distance(shape[i], shape[(i + 1) % shape.length]);
  }
  return total;
}

function buildRouteAt(loop, walls, inset) {
  var way = waypoints(loop, walls, inset);
  if (way.length < 3) {
    return null;
  }
  var shape = polygon(loop);
  var route = smooth(way, shape, inset * KEEP_CLEAR);
  route.shape = shape;
  return route;
}

function buildRoute(loop, walls, inset) {
  var shape = polygon(loop);
  var needed = perimeter(shape) * MIN_ROUTE_SHARE;
  for (var i = 0; i < INSET_STEPS.length; i++) {
    var route = buildRouteAt(loop, walls, inset * INSET_STEPS[i]);
    if (route && route.length >= needed) {
      return route;
    }
  }
  return null;
}

function pointAt(route, s) {
  var length = route.length;
  var wrapped = ((s % length) + length) % length;
  var lo = 0;
  var hi = route.cumulative.length - 1;
  while (lo < hi) {
    var mid = (lo + hi + 1) >> 1;
    if (route.cumulative[mid] <= wrapped) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  var a = route.points[lo];
  var b = route.points[(lo + 1) % route.points.length];
  var span = lo + 1 < route.cumulative.length ? route.cumulative[lo + 1] - route.cumulative[lo] : length - route.cumulative[lo];
  var k = span > 0 ? (wrapped - route.cumulative[lo]) / span : 0;
  return [a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k];
}

function nearestS(route, p) {
  var best = 0;
  var bestDistance = Infinity;
  for (var i = 0; i < route.points.length; i++) {
    var d = distance(route.points[i], p);
    if (d < bestDistance) {
      bestDistance = d;
      best = i;
    }
  }
  return route.cumulative[best];
}

function headingAt(route, s, ahead) {
  var a = pointAt(route, s);
  var b = pointAt(route, s + ahead);
  return Math.atan2(-(b[0] - a[0]), -(b[1] - a[1]));
}

function turnToward(current, target, rate, maxStep) {
  var delta = Math.atan2(Math.sin(target - current), Math.cos(target - current));
  var step = delta * Math.min(1, rate);
  if (typeof maxStep === 'number' && Math.abs(step) > maxStep) {
    step = step < 0 ? -maxStep : maxStep;
  }
  return current + step;
}

export { chainLoops, polygon, contains, edgeDistance, centroid, pickLoop, waypoints, buildRoute, pointAt, nearestS, headingAt, turnToward };
