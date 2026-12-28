import { walkFreeDistance, fanAngle, nearestRow, walkFloorY, clearancePush, walkViewFov } from '../../public/tour/tour-walk-fan.js';

var failures = [];
function check(label, pass, detail) {
  console.log((pass ? '  [PASS] ' : '  [FAIL] ') + label + (pass || !detail ? '' : ': ' + detail));
  if (!pass) {
    failures.push(label);
  }
}

var side = 0.55;
var wide = Math.tan(side) * 1.5;
check('the left column looks along the left ray', Math.abs(fanAngle(0, 3, wide) + side) < 1e-9, String(fanAngle(0, 3, wide)));
check('the middle column looks straight ahead', Math.abs(fanAngle(1, 3, wide)) < 1e-9, String(fanAngle(1, 3, wide)));
check('the right column looks along the right ray', Math.abs(fanAngle(2, 3, wide) - side) < 1e-9, String(fanAngle(2, 3, wide)));

var far = 1.3;
var gap = 0.8;
check('nothing in reach leaves the whole lookahead free', Math.abs(walkFreeDistance([null, null, null], side, far, gap) - far) < 1e-9);
check('a wall straight ahead stops at the gap', Math.abs(walkFreeDistance([null, 1.0, null], side, far, gap) - 0.2) < 1e-9);
var sideFree = 1.2 * Math.cos(side) - gap;
check('a side hit counts only its forward part', Math.abs(walkFreeDistance([1.2, null, null], side, far, gap) - sideFree) < 1e-9, String(walkFreeDistance([1.2, null, null], side, far, gap)));
check('the closest of the three wins', Math.abs(walkFreeDistance([1.2, 1.25, 1.1], side, far, gap) - (1.1 * Math.cos(side) - gap)) < 1e-9);
check('free space never goes below zero', walkFreeDistance([0.3, 0.2, 0.3], side, far, gap) === 0);

check('the plan wall counts where the photo model has a hole', JSON.stringify(nearestRow([null, 1.1, null], [0.9, null, null])) === JSON.stringify([0.9, 1.1, null]));
check('the nearer of the photo model and the plan wins', JSON.stringify(nearestRow([0.7, 1.2, null], [0.9, 1.0, null])) === JSON.stringify([0.7, 1.0, null]));
check('a floor of the photo model within a step is used', walkFloorY(0.1, 0, 0, 0.35) === 0.1);
check('a photo model surface out of step stops the walk, even with a plan floor', walkFloorY(0.75, 0, 0, 0.35) === null);
check('a hole in the photo floor walks on the plan floor', walkFloorY(null, 0.02, 0, 0.35) === 0.02);
check('the gap push is kept when nothing is behind', clearancePush(0.5, null, 0.05) === 0.5);
check('the gap push stops short of a wall behind', Math.abs(clearancePush(0.5, 0.3, 0.05) - 0.25) < 1e-9);
check('a wall right behind gives no push', clearancePush(0.5, 0.02, 0.05) === 0);
check('no floor at all stops the walk', walkFloorY(null, null, 0, 0.35) === null);
check('a plan floor out of step stops the walk', walkFloorY(null, -1.2, 0, 0.35) === null);

var old = function (hits) {
  var free = far;
  var offsets = [0, side, -side];
  for (var i = 0; i < 3; i++) {
    if (hits[i] !== null) {
      free = Math.min(free, hits[i] * Math.cos(offsets[i]) - gap);
    }
  }
  return Math.max(0, free);
};
var same = true;
for (var n = 0; n < 500; n++) {
  var pick = function () { return Math.random() < 0.3 ? null : Math.random() * far; };
  var centre = pick();
  var left = pick();
  var right = pick();
  if (Math.abs(old([centre, left, right]) - walkFreeDistance([left, centre, right], side, far, gap)) > 1e-9) {
    same = false;
  }
}
check('one pass gives the same free distance as the three separate rays', same);

check('the walk view keeps its angle in landscape', walkViewFov(65, 16 / 9) === 65);
var tall = walkViewFov(65, 9 / 19.5);
var across = 2 * Math.atan(Math.tan(tall * Math.PI / 360) * 9 / 19.5) * 180 / Math.PI;
check('the walk view is wider across in portrait', tall === 100 && across > 55);
check('a zoomed in walk view stays zoomed in portrait', walkViewFov(22, 9 / 19.5) < 50);

console.log('\n' + failures.length + ' failure(s).');
process.exit(failures.length === 0 ? 0 : 1);
