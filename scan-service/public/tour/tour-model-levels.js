var LEVEL_BIN_M = 0.1;
var LEVEL_WINDOW_BINS = 2;
var LEVEL_MIN_SHARE = 0.05;
var LEVEL_GAP_M = 2.0;
var LEVEL_BAND_M = 0.3;
var LEVEL_BELOW_M = 0.3;
var LEVEL_SLAB_M = 0.5;

function storeyLevels(samples, minShare) {
  var share = typeof minShare === 'number' && isFinite(minShare) && minShare >= 0 ? minShare : LEVEL_MIN_SHARE;
  var clean = (Array.isArray(samples) ? samples : []).filter(function (s) {
    return s && typeof s.y === 'number' && isFinite(s.y) && typeof s.weight === 'number' && isFinite(s.weight) && s.weight > 0;
  });
  if (clean.length === 0) {
    return [];
  }
  var total = 0;
  var low = Infinity;
  var high = -Infinity;
  clean.forEach(function (s) {
    total += s.weight;
    low = Math.min(low, s.y);
    high = Math.max(high, s.y);
  });
  var count = Math.floor((high - low) / LEVEL_BIN_M) + 1;
  if (count > 100000) {
    return [];
  }
  var bins = new Float64Array(count);
  clean.forEach(function (s) {
    bins[Math.min(count - 1, Math.floor((s.y - low) / LEVEL_BIN_M))] += s.weight;
  });
  var windowed = new Float64Array(count);
  for (var i = 0; i < count; i++) {
    for (var d = -LEVEL_WINDOW_BINS; d <= LEVEL_WINDOW_BINS; d++) {
      if (i + d >= 0 && i + d < count) {
        windowed[i] += bins[i + d];
      }
    }
  }
  var peaks = [];
  for (var p = 0; p < count; p++) {
    var left = p > 0 ? windowed[p - 1] : -1;
    var right = p + 1 < count ? windowed[p + 1] : -1;
    if (windowed[p] > 0 && windowed[p] >= total * share && windowed[p] >= left && windowed[p] > right) {
      peaks.push({ y: low + (p + 0.5) * LEVEL_BIN_M, weight: windowed[p] });
    }
  }
  var kept = [];
  var groupStart = -Infinity;
  peaks.forEach(function (peak) {
    var last = kept[kept.length - 1];
    if (last && peak.y - groupStart < LEVEL_GAP_M) {
      if (peak.weight > last.weight) {
        kept[kept.length - 1] = peak;
      }
      return;
    }
    groupStart = peak.y;
    kept.push(peak);
  });
  if (kept.length < 2) {
    return [];
  }
  return kept.map(function (peak) {
    var band = clean.filter(function (s) { return Math.abs(s.y - peak.y) <= LEVEL_BAND_M; }).sort(function (a, b) { return a.y - b.y; });
    var bandTotal = band.reduce(function (sum, s) { return sum + s.weight; }, 0);
    var passed = 0;
    var y = peak.y;
    for (var k = 0; k < band.length; k++) {
      passed += band[k].weight;
      if (passed >= bandTotal / 2) {
        y = band[k].y;
        break;
      }
    }
    var sx = 0;
    var sz = 0;
    var sw = 0;
    band.forEach(function (s) {
      if (typeof s.x === 'number' && isFinite(s.x) && typeof s.z === 'number' && isFinite(s.z)) {
        sx += s.x * s.weight;
        sz += s.z * s.weight;
        sw += s.weight;
      }
    });
    return { y: y, share: peak.weight / total, center: sw > 0 ? [sx / sw, y, sz / sw] : null };
  });
}

function levelBounds(levels, index) {
  var level = levels[index];
  if (!level) {
    return null;
  }
  var next = levels[index + 1];
  return {
    bottom: index === 0 ? -Infinity : level.y - LEVEL_BELOW_M,
    top: next ? next.y - LEVEL_SLAB_M : Infinity
  };
}

function levelOf(levels, y) {
  if (!Array.isArray(levels) || levels.length === 0 || typeof y !== 'number' || !isFinite(y)) {
    return null;
  }
  for (var i = levels.length - 1; i >= 0; i--) {
    var bounds = levelBounds(levels, i);
    if (y >= bounds.bottom && y <= bounds.top) {
      return i;
    }
  }
  return null;
}

function levelNames(levels, labelled) {
  var names = levels.map(function () { return {}; });
  (Array.isArray(labelled) ? labelled : []).forEach(function (item) {
    var at = item ? levelOf(levels, item.y) : null;
    var name = item && typeof item.floor === 'string' ? item.floor.trim() : '';
    if (at !== null) {
      names[at][name] = true;
    }
  });
  var picked = names.map(function (set) {
    var keys = Object.keys(set);
    return keys.length === 1 && keys[0] !== '' ? keys[0] : null;
  });
  return picked.map(function (name, i) {
    var twice = name !== null && picked.some(function (other, j) { return j !== i && other === name; });
    return twice ? null : name;
  });
}

export { storeyLevels, levelBounds, levelOf, levelNames };
