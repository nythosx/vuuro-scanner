function walkFreeDistance(row, sideAngle, far, gap) {
  var free = far;
  var side = Math.cos(sideAngle);
  for (var i = 0; i < row.length; i++) {
    if (row[i] === null || row[i] === undefined) {
      continue;
    }
    var ahead = i === (row.length - 1) / 2 ? 1 : side;
    free = Math.min(free, row[i] * ahead - gap);
  }
  return Math.max(0, free);
}

function fanAngle(column, columns, wide) {
  var ndc = (2 * (column + 0.5)) / columns - 1;
  return Math.atan(wide * ndc);
}

function nearestRow(a, b) {
  return a.map(function (value, i) {
    var other = b[i];
    if (value === null || value === undefined) {
      return other === null || other === undefined ? null : other;
    }
    return other === null || other === undefined ? value : Math.min(value, other);
  });
}

function walkFloorY(photoY, planY, standY, step) {
  if (photoY !== null && photoY !== undefined) {
    return Math.abs(photoY - standY) <= step ? photoY : null;
  }
  if (planY !== null && planY !== undefined && Math.abs(planY - standY) <= step) {
    return planY;
  }
  return null;
}

function clearancePush(want, behind, margin) {
  if (behind === null || behind === undefined) {
    return want;
  }
  return Math.min(want, Math.max(0, behind - margin));
}

var PORTRAIT_FOV_MAX = 100;

function walkViewFov(fov, aspect) {
  if (!(aspect > 0) || aspect >= 1) {
    return fov;
  }
  var wide = 2 * Math.atan(Math.tan(fov * Math.PI / 360) / aspect) * 180 / Math.PI;
  return Math.min(Math.max(fov, wide), Math.max(fov, PORTRAIT_FOV_MAX));
}

export { walkFreeDistance, fanAngle, nearestRow, walkFloorY, clearancePush, walkViewFov };
