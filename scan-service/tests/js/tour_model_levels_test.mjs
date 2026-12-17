import { storeyLevels, levelBounds, levelOf, levelNames } from '../../public/tour/tour-model-levels.js';

var failures = [];
function check(label, pass, detail) {
  console.log((pass ? '  [PASS] ' : '  [FAIL] ') + label + (pass || !detail ? '' : ': ' + detail));
  if (!pass) {
    failures.push(label);
  }
}

function floorAt(y, area, x, z, spread) {
  var out = [];
  for (var i = 0; i < 200; i++) {
    out.push({ y: y + (spread || 0) * Math.sin(i * 1.7), weight: area / 200, x: x + (i % 20) * 0.2, z: z + Math.floor(i / 20) * 0.2 });
  }
  return out;
}

function stairs(from, to, steps) {
  var out = [];
  for (var i = 1; i < steps; i++) {
    out.push({ y: from + (to - from) * i / steps, weight: 0.25, x: 0, z: i * 0.25 });
  }
  return out;
}

var single = storeyLevels(floorAt(0, 40, 0, 0, 0.02));
check('one floor gives no floor picker', single.length === 0, JSON.stringify(single));

var split = storeyLevels(floorAt(0, 40, 0, 0, 0.02).concat(floorAt(0.6, 15, 8, 0, 0.02)));
check('a sunken living room 0.6 m lower is the same floor', split.length === 0, JSON.stringify(split));

var house = floorAt(0, 45, 0, 0, 0.02).concat(floorAt(2.9, 38, 0, 0, 0.02), stairs(0, 2.9, 16));
var two = storeyLevels(house);
check('two storeys with stairs give two floors', two.length === 2, JSON.stringify(two));
check('the floors sit at the floor heights', two.length === 2 && Math.abs(two[0].y) < 0.05 && Math.abs(two[1].y - 2.9) < 0.05, JSON.stringify(two));
check('stair steps do not become floors', two.length === 2);

var attic = storeyLevels(floorAt(0, 60, 0, 0, 0.02).concat(floorAt(2.8, 4, 0, 0, 0.05)));
check('a small attic room of 6% of the floor is its own floor', attic.length === 2, JSON.stringify(attic));

var tiny = storeyLevels(floorAt(0, 60, 0, 0, 0.02).concat(floorAt(2.8, 1, 0, 0, 0.02)));
check('a scrap of floor upstairs under 5% is not a floor', tiny.length === 0, JSON.stringify(tiny));

var three = storeyLevels(floorAt(-2.7, 30, 0, 0, 0.02).concat(floorAt(0, 45, 0, 0, 0.02), floorAt(2.9, 38, 0, 0, 0.02)));
check('basement, ground and first floor give three floors', three.length === 3, JSON.stringify(three));

var lower = levelBounds(two, 0);
var upper = levelBounds(two, 1);
check('the lower floor is cut below the upper floor slab', lower.bottom === -Infinity && Math.abs(lower.top - 2.4) < 0.06, JSON.stringify(lower));
check('the upper floor keeps everything above it', upper.top === Infinity && Math.abs(upper.bottom - 2.6) < 0.06, JSON.stringify(upper));
check('a point on the stairs halfway belongs to the lower floor', levelOf(two, 1.4) === 0);
check('a label on the upper floor belongs to the upper floor', levelOf(two, 2.92) === 1);

var names = levelNames(two, [{ y: 0.01, floor: 'Ground floor' }, { y: 0.02, floor: 'Ground floor' }, { y: 2.9, floor: 'First floor' }]);
check('floor names come from the rooms on each floor', names[0] === 'Ground floor' && names[1] === 'First floor', JSON.stringify(names));
var mixed = levelNames(two, [{ y: 0.01, floor: 'Ground floor' }, { y: 0.02, floor: 'Other' }, { y: 2.9, floor: '' }]);
check('mixed or empty names fall back to a number', mixed[0] === null && mixed[1] === null, JSON.stringify(mixed));
var same = levelNames(two, [{ y: 0.01, floor: 'Ground floor' }, { y: 2.9, floor: 'Ground floor' }]);
check('the same name on two floors falls back to numbers', same[0] === null && same[1] === null, JSON.stringify(same));

var marks = [{ y: 0.01, weight: 14, x: 0, z: 0 }, { y: -0.02, weight: 11, x: 4, z: 0 }, { y: 2.93, weight: 2.5, x: 1, z: 1 }];
check('room marks: a 2.5 m2 bathroom upstairs is its own floor', storeyLevels(marks, 0).length === 2, JSON.stringify(storeyLevels(marks, 0)));
check('room marks: one room gives no floor picker', storeyLevels([marks[0]], 0).length === 0);
check('room marks: two rooms on one floor give no floor picker', storeyLevels(marks.slice(0, 2), 0).length === 0);

var mezzanine = storeyLevels([{ y: 0, weight: 20, x: 0, z: 0 }, { y: 1.5, weight: 30, x: 0, z: 0 }, { y: 3.0, weight: 20, x: 0, z: 0 }], 0);
check('a big mezzanine halfway does not swallow the floor above it', mezzanine.length === 2 && Math.abs(mezzanine[1].y - 3.0) < 0.05, JSON.stringify(mezzanine));

console.log('\n' + failures.length + ' failure(s).');
process.exit(failures.length === 0 ? 0 : 1);
