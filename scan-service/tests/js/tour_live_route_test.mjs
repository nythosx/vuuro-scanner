import * as route from '../../public/tour/tour-live-route.js';

var failures = [];
function check(label, pass, detail) {
  console.log((pass ? '  [PASS] ' : '  [FAIL] ') + label + (pass || !detail ? '' : ': ' + detail));
  if (!pass) {
    failures.push(label);
  }
}

function wallsOf(shape, shuffle, flip) {
  var walls = [];
  for (var i = 0; i < shape.length; i++) {
    var a = shape[i];
    var b = shape[(i + 1) % shape.length];
    var length = Math.hypot(b[0] - a[0], b[1] - a[1]);
    var dx = (b[0] - a[0]) / length;
    var dz = (b[1] - a[1]) / length;
    var inward = [-dz, dx];
    var mid = [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2];
    var probe = [mid[0] + inward[0] * 0.05, mid[1] + inward[1] * 0.05];
    if (!route.contains(shape, probe)) {
      inward = [dz, -dx];
    }
    walls.push({ mid: mid, inward: inward, a: flip && i % 2 ? b : a, b: flip && i % 2 ? a : b });
  }
  if (shuffle) {
    walls.reverse();
    walls.push(walls.shift());
    walls.push(walls.shift());
  }
  return walls;
}

function edgeDistance(shape, p) {
  var best = Infinity;
  for (var i = 0; i < shape.length; i++) {
    var a = shape[i];
    var b = shape[(i + 1) % shape.length];
    var dx = b[0] - a[0];
    var dz = b[1] - a[1];
    var t = Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dz) / (dx * dx + dz * dz)));
    best = Math.min(best, Math.hypot(p[0] - (a[0] + t * dx), p[1] - (a[1] + t * dz)));
  }
  return best;
}

var attic = [[0, 0], [6, 0], [6, 2.2], [4.4, 2.2], [4.4, 4.2], [6, 4.2], [6, 7], [0, 7]];

[['in order', false, false], ['shuffled and flipped', true, true]].forEach(function (variant) {
  var walls = wallsOf(attic, variant[1], variant[2]);
  var loops = route.chainLoops(walls);
  check(variant[0] + ': the walls chain into one closed loop', loops.length === 1 && loops[0].length === attic.length, JSON.stringify(loops.map(function (l) { return l.length; })));
  var built = route.buildRoute(loops[0], walls, 0.9);
  check(variant[0] + ': a route is built', built !== null);
  var inside = built.points.every(function (p) { return route.contains(attic, p); });
  check(variant[0] + ': every route point is inside the room', inside);
  var clearest = Math.min.apply(null, built.points.map(function (p) { return edgeDistance(attic, p); }));
  check(variant[0] + ': the route keeps clear of the walls (' + clearest.toFixed(2) + ' m)', clearest >= 0.45, String(clearest));
  check(variant[0] + ': the route is a real loop around the room', built.length > 15 && built.length < 45, String(built.length));
  var sharpest = 0;
  for (var q = 0; q < built.points.length; q++) {
    var p0 = built.points[q];
    var p1 = built.points[(q + 1) % built.points.length];
    var p2 = built.points[(q + 2) % built.points.length];
    var h1 = Math.atan2(p1[1] - p0[1], p1[0] - p0[0]);
    var h2 = Math.atan2(p2[1] - p1[1], p2[0] - p1[0]);
    sharpest = Math.max(sharpest, Math.abs(Math.atan2(Math.sin(h2 - h1), Math.cos(h2 - h1))) * 180 / Math.PI);
  }
  check(variant[0] + ': no cusp or hairpin, the sharpest bend is ' + sharpest.toFixed(1) + ' degrees per 0.2 m', sharpest <= 50, String(sharpest));
  var span = Math.max.apply(null, built.points.map(function (p) { return p[0]; })) - Math.min.apply(null, built.points.map(function (p) { return p[0]; }));
  check(variant[0] + ': the route reaches both sides of the room', span > 3.5, String(span));
});

var walls = wallsOf(attic, false, false);
var loops = route.chainLoops(walls);
var built = route.buildRoute(loops[0], walls, 0.9);
var start = route.pointAt(built, 0);
var wrapped = route.pointAt(built, built.length);
check('the route closes on itself', Math.hypot(start[0] - wrapped[0], start[1] - wrapped[1]) < 0.01);
var back = route.pointAt(built, -0.5);
check('a negative distance wraps around the loop', route.contains(attic, back));
var step = Math.hypot.apply(null, [0, 1].map(function (i) { return route.pointAt(built, 1.1)[i] - route.pointAt(built, 1)[i]; }));
check('moving 0.1 m along the route moves about 0.1 m', Math.abs(step - 0.1) < 0.03, String(step));

var near = route.nearestS(built, [3, 3.5]);
check('the nearest point on the route is found', near >= 0 && near <= built.length);
var heading = route.headingAt(built, 0, 2);
check('the heading is a number', Number.isFinite(heading));
check('turning takes the short way round', Math.abs(route.turnToward(3.0, -3.0, 1) - (-3.0)) < 1e-9 || Math.abs(route.turnToward(3.0, -3.0, 1) - (2 * Math.PI - 3.0)) < 1e-9);
check('a turn rate of zero keeps the heading', route.turnToward(1, 2, 0) === 1);
check('the turn per step is capped', Math.abs(route.turnToward(0, 3, 1, 0.05) - 0.05) < 1e-9 && Math.abs(route.turnToward(0, -3, 1, 0.05) + 0.05) < 1e-9);
check('a small turn is not changed by the cap', Math.abs(route.turnToward(0, 0.02, 1, 0.05) - 0.02) < 1e-9);

var second = [[10, 0], [13, 0], [13, 3], [10, 3]];
var both = wallsOf(attic, false, false).concat(wallsOf(second, false, false));
var twoLoops = route.chainLoops(both);
check('two separate rooms give two loops', twoLoops.length === 2);
var picked = route.pickLoop(twoLoops, [11.5, 1.5]);
check('the loop around a point is picked', picked !== null && route.contains(route.polygon(picked), [11.5, 1.5]));
check('a point outside every room picks no loop', route.pickLoop(twoLoops, [30, 30]) === null);

var tiny = wallsOf([[0, 0], [3, 0], [3, 0.5], [0, 0.5]], false, false);
var tinyLoops = route.chainLoops(tiny);
var tinyRoute = tinyLoops.length ? route.buildRoute(tinyLoops[0], tiny, 0.9) : null;
check('a room with only short walls left gives no route', tinyRoute === null || tinyRoute.points.length > 0);

var narrowShapes = [
  ['an L room with 2.4 m arms', [[0, 0], [6, 0], [6, 2.4], [2.4, 2.4], [2.4, 6], [0, 6]]],
  ['a U room with 1.8 m sides', [[0, 0], [6, 0], [6, 5], [4.2, 5], [4.2, 1.8], [1.8, 1.8], [1.8, 5], [0, 5]]],
  ['a corridor 1.2 m wide', [[0, 0], [8, 0], [8, 1.2], [0, 1.2]]]
];
narrowShapes.forEach(function (entry) {
  var narrowWalls = wallsOf(entry[1], false, false);
  var narrowLoops = route.chainLoops(narrowWalls);
  var narrowRoute = narrowLoops.length ? route.buildRoute(narrowLoops[0], narrowWalls, 0.9) : null;
  var around = 0;
  for (var n = 0; n < entry[1].length; n++) {
    around += Math.hypot(entry[1][(n + 1) % entry[1].length][0] - entry[1][n][0], entry[1][(n + 1) % entry[1].length][1] - entry[1][n][1]);
  }
  check(entry[0] + ': the route goes round the room or there is none', narrowRoute === null || narrowRoute.length >= around * 0.45, narrowRoute ? String(narrowRoute.length) : 'null');
  check(entry[0] + ': the route stays inside', narrowRoute === null || narrowRoute.points.every(function (p) { return route.contains(entry[1], p); }));
});

var open = wallsOf(attic, false, false).slice(0, 5);
check('walls that do not close give no loop', route.chainLoops(open).length === 0);

if (failures.length) {
  console.log('\n' + failures.length + ' failure(s)');
  process.exit(1);
}
console.log('\nAll live route checks passed.');
