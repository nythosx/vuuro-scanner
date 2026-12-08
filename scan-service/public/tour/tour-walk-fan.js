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

export { walkFreeDistance, fanAngle };
