import { matchRoomMarks } from '../../public/tour/tour-room-labels.js';

var failures = [];
function check(label, pass, detail) {
  console.log((pass ? '  [PASS] ' : '  [FAIL] ') + label + (pass || !detail ? '' : ': ' + detail));
  if (!pass) {
    failures.push(label);
  }
}

function square(w, d) {
  return [[0, 0], [w, 0], [w, d], [0, d]];
}

function room(label, w, d, origin, group) {
  return { label: label, floor_area_m2: w * d, outline_m: square(w, d), structure_origin_m: origin, plan_group: group === undefined ? '|group:g1' : group };
}

function markAt(x, z, w, d, turn, shift) {
  var c = Math.cos(turn);
  var s = Math.sin(turn);
  return { center: [x * c - z * s + shift[0], 0.02, x * s + z * c + shift[1]], area_m2: w * d, width_m: w, length_m: d };
}

function labelsOf(pairs, rooms) {
  var out = {};
  pairs.forEach(function (pair) { out[pair.mark] = rooms[pair.room].label; });
  return out;
}

var rooms = [room('Bedroom 1', 3, 3, [0, 0]), room('Bedroom 2', 3, 3, [10, 0]), room('Living room', 4, 5, [0, 5])];
var turn = Math.PI / 2;
var shift = [7, -3];
var marks = [markAt(11.5, 1.5, 3, 3, turn, shift), markAt(1.5, 1.5, 3, 3, turn, shift), markAt(2, 7.5, 4, 5, turn, shift)];
var labels = labelsOf(matchRoomMarks(marks, rooms), rooms);
check('two rooms of the same size get the name of the room at their place', labels[0] === 'Bedroom 2' && labels[1] === 'Bedroom 1', JSON.stringify(labels));
check('the room with its own size keeps its name', labels[2] === 'Living room', JSON.stringify(labels));
check('this holds when the 3D frame is turned and moved against the plan frame', Math.abs(marks[0].center[0] - 11.5) > 1, JSON.stringify(marks[0].center));

var plain = labelsOf(matchRoomMarks([markAt(1.5, 1.5, 3, 3, 0, [0, 0]), markAt(11.5, 1.5, 3, 3, 0, [0, 0]), markAt(2, 7.5, 4, 5, 0, [0, 0])], rooms), rooms);
check('marks already in the right order stay as they are', plain[0] === 'Bedroom 1' && plain[1] === 'Bedroom 2' && plain[2] === 'Living room', JSON.stringify(plain));

var two = [room('Bedroom 1', 3, 3, [0, 0]), room('Bedroom 2', 3, 3, [10, 0])];
var twoPairs = matchRoomMarks([markAt(11.5, 1.5, 3, 3, 0, [0, 0]), markAt(1.5, 1.5, 3, 3, 0, [0, 0])], two);
check('two same rooms with nothing else to compare still both get a name', twoPairs.length === 2, JSON.stringify(twoPairs));

var noOrigin = rooms.map(function (r) { var copy = Object.assign({}, r); delete copy.structure_origin_m; return copy; });
var noOriginLabels = labelsOf(matchRoomMarks(marks, noOrigin), noOrigin);
check('rooms without a saved place keep the size match', noOriginLabels[2] === 'Living room' && Object.keys(noOriginLabels).length === 3, JSON.stringify(noOriginLabels));

var groups = [room('Bedroom 1', 3, 3, [0, 0], '|group:a'), room('Bedroom 2', 3, 3, [10, 0], '|group:b'), room('Living room', 4, 5, [0, 5], '|group:a')];
var groupLabels = labelsOf(matchRoomMarks(marks, groups), groups);
check('rooms from different scans are not compared by distance', groupLabels[0] === 'Bedroom 1' && groupLabels[1] === 'Bedroom 2', JSON.stringify(groupLabels));

var sizes = [room('Bedroom 1', 3, 3, [0, 0]), room('Study', 2.4, 3, [10, 0]), room('Living room', 4, 5, [0, 5])];
var sizeMarks = [markAt(1.5, 1.5, 3, 3, turn, shift), markAt(11.2, 1.5, 2.4, 3, turn, shift), markAt(2, 7.5, 4, 5, turn, shift)];
var sizeLabels = labelsOf(matchRoomMarks(sizeMarks, sizes), sizes);
check('rooms of a clearly different size keep the size match', sizeLabels[0] === 'Bedroom 1' && sizeLabels[1] === 'Study', JSON.stringify(sizeLabels));

var pocket = [{ label: 'Hall', floor_area_m2: 9.2, outline_m: square(3, 3.07), structure_origin_m: [0, 0] }];
var pocketPairs = matchRoomMarks([{ center: [1, 0, 1], area_m2: 10, width_m: 3, length_m: 3.33 }], pocket);
check('a room whose pocket was closed on the server still matches its mark', pocketPairs.length === 1, JSON.stringify(pocketPairs));

var snappedSmaller = [{ label: 'Bedroom', floor_area_m2: 8.3, outline_m: square(2.8, 2.96), structure_origin_m: [0, 0] }];
check('a room whose floor moved in onto its walls after a pocket was closed still matches its mark', matchRoomMarks([{ center: [1, 0, 1], area_m2: 10, width_m: 3, length_m: 3.33 }], snappedSmaller).length === 1);
var snappedLarger = [{ label: 'Bedroom', floor_area_m2: 10.8, outline_m: square(3.1, 3.48), structure_origin_m: [0, 0] }];
check('a room whose floor moved out onto its walls still matches its mark', matchRoomMarks([{ center: [1, 0, 1], area_m2: 10, width_m: 3, length_m: 3.33 }], snappedLarger).length === 1);
var otherRoom = [{ label: 'Living room', floor_area_m2: 12, outline_m: square(3, 4), structure_origin_m: [0, 0] }, { label: 'Toilet', floor_area_m2: 7, outline_m: square(2.5, 2.8), structure_origin_m: [0, 0] }];
check('rooms 20% larger or 30% smaller than the mark still do not take its name', matchRoomMarks([{ center: [1, 0, 1], area_m2: 10, width_m: 3, length_m: 3.33 }], otherRoom).length === 0);

var noGroup = [room('Bedroom 1', 3, 3, [0, 0], ''), room('Bedroom 2', 3, 3, [10, 0], ''), room('Living room', 4, 5, [0, 5], '')];
var noGroupLabels = labelsOf(matchRoomMarks(marks, noGroup), noGroup);
check('rooms without a plan group are not compared by distance', noGroupLabels[0] === 'Bedroom 1' && noGroupLabels[1] === 'Bedroom 2', JSON.stringify(noGroupLabels));

check('missing input gives no names', matchRoomMarks(null, rooms).length === 0 && matchRoomMarks(marks, undefined).length === 0);

console.log('\n' + failures.length + ' failure(s).');
if (failures.length) {
  console.log('TEST VERDICT: RED');
  process.exit(1);
}
console.log('TEST VERDICT: GREEN');
