var ROOM_AREA_SLACK_M2 = 0.15;
var ROOM_AREA_SLACK_SHARE = 0.03;
var ROOM_POCKET_SHARE = 0.1;
var ROOM_WALL_SNAP_SHARE = 0.1;
var SWAP_SCORE_SLACK = 0.05;
var SWAP_MIN_GAIN_M = 0.5;
var SWAP_ROUNDS = 8;

function finiteTriple(value) {
  return Array.isArray(value) && value.length === 3 && value.every(function (v) { return typeof v === 'number' && isFinite(v); });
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

function pairScore(mark, room) {
  if (!mark || !finiteTriple(mark.center) || !(mark.area_m2 > 0)) {
    return null;
  }
  var area = Number(room && room.floor_area_m2);
  if (!room || !room.label || !(area > 0)) {
    return null;
  }
  var slack = Math.max(ROOM_AREA_SLACK_M2, mark.area_m2 * ROOM_AREA_SLACK_SHARE);
  if (area > mark.area_m2 * (1 + ROOM_WALL_SNAP_SHARE) + slack || area < mark.area_m2 * (1 - ROOM_POCKET_SHARE - ROOM_WALL_SNAP_SHARE) - slack) {
    return null;
  }
  var score = Math.abs(area - mark.area_m2) / mark.area_m2;
  var extent = outlineExtent(room.outline_m);
  if (extent && mark.width_m > 0 && mark.length_m > 0) {
    var straight = Math.abs(extent[0] - mark.width_m) + Math.abs(extent[1] - mark.length_m);
    var turned = Math.abs(extent[0] - mark.length_m) + Math.abs(extent[1] - mark.width_m);
    score += Math.min(straight, turned) / (mark.width_m + mark.length_m);
  }
  return score;
}

function roomPlace(room) {
  var origin = room && room.structure_origin_m;
  var outline = room && room.outline_m;
  var group = room && room.plan_group;
  if (typeof group !== 'string' || group === '' || !Array.isArray(origin) || origin.length < 2 || !Array.isArray(outline) || outline.length < 3) {
    return null;
  }
  var ox = Number(origin[0]);
  var oz = Number(origin[1]);
  var twice = 0;
  var sx = 0;
  var sz = 0;
  for (var i = 0; i < outline.length; i++) {
    var a = outline[i];
    var b = outline[(i + 1) % outline.length];
    var cross = Number(a[0]) * Number(b[1]) - Number(b[0]) * Number(a[1]);
    twice += cross;
    sx += (Number(a[0]) + Number(b[0])) * cross;
    sz += (Number(a[1]) + Number(b[1])) * cross;
  }
  if (!isFinite(ox) || !isFinite(oz) || !isFinite(twice) || Math.abs(twice) < 1e-9) {
    return null;
  }
  return {
    group: group,
    x: ox + sx / (3 * twice),
    z: oz + sz / (3 * twice)
  };
}

function layoutCost(pairs, index, markIndex, places, marks) {
  var own = places[pairs[index].room];
  if (!own) {
    return 0;
  }
  var mark = marks[markIndex].center;
  var cost = 0;
  for (var k = 0; k < pairs.length; k++) {
    if (k === index) {
      continue;
    }
    var other = places[pairs[k].room];
    if (!other || other.group !== own.group) {
      continue;
    }
    var otherMark = marks[pairs[k].mark].center;
    var roomDistance = Math.hypot(own.x - other.x, own.z - other.z);
    var markDistance = Math.hypot(mark[0] - otherMark[0], mark[2] - otherMark[2]);
    cost += Math.abs(roomDistance - markDistance);
  }
  return cost;
}

function untangle(pairs, marks, rooms, scores) {
  var places = rooms.map(roomPlace);
  for (var round = 0; round < SWAP_ROUNDS; round++) {
    var swapped = false;
    for (var i = 0; i < pairs.length; i++) {
      for (var j = i + 1; j < pairs.length; j++) {
        var a = pairs[i];
        var b = pairs[j];
        var placeA = places[a.room];
        var placeB = places[b.room];
        if (!placeA || !placeB || placeA.group !== placeB.group) {
          continue;
        }
        var crossA = scores[b.mark + '|' + a.room];
        var crossB = scores[a.mark + '|' + b.room];
        if (crossA === undefined || crossB === undefined) {
          continue;
        }
        if (crossA + crossB > scores[a.mark + '|' + a.room] + scores[b.mark + '|' + b.room] + SWAP_SCORE_SLACK) {
          continue;
        }
        var before = layoutCost(pairs, i, a.mark, places, marks) + layoutCost(pairs, j, b.mark, places, marks);
        var aMark = a.mark;
        a.mark = b.mark;
        b.mark = aMark;
        var after = layoutCost(pairs, i, a.mark, places, marks) + layoutCost(pairs, j, b.mark, places, marks);
        if (after + SWAP_MIN_GAIN_M < before) {
          swapped = true;
        } else {
          b.mark = a.mark;
          a.mark = aMark;
        }
      }
    }
    if (!swapped) {
      break;
    }
  }
  return pairs;
}

function matchRoomMarks(marks, rooms) {
  if (!Array.isArray(marks) || !Array.isArray(rooms)) {
    return [];
  }
  var candidates = [];
  var scores = {};
  marks.forEach(function (mark, markIndex) {
    rooms.forEach(function (room, roomIndex) {
      var score = pairScore(mark, room);
      if (score === null) {
        return;
      }
      scores[markIndex + '|' + roomIndex] = score;
      candidates.push({ mark: markIndex, room: roomIndex, score: score });
    });
  });
  candidates.sort(function (a, b) { return a.score - b.score; });
  var usedMarks = {};
  var usedRooms = {};
  var pairs = [];
  candidates.forEach(function (pair) {
    if (usedMarks[pair.mark] || usedRooms[pair.room]) {
      return;
    }
    usedMarks[pair.mark] = true;
    usedRooms[pair.room] = true;
    pairs.push({ mark: pair.mark, room: pair.room });
  });
  return untangle(pairs, marks, rooms, scores);
}

export { matchRoomMarks };
