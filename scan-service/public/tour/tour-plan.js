(function () {
  'use strict';

  var NS = 'http://www.w3.org/2000/svg';
  var GAP_M = 0.4;
  var MIN_VIEWPORT = 240;
  var MARKER_RADIUS_PX = 7;
  var CLUSTER_RADIUS_PX = 11;
  var CLUSTER_DISTANCE_PX = 26;
  var HIT_RADIUS_PX = 22;
  var STAND_RADIUS_PX = 12;
  var selectedFloor = null;
  var ROTATE_GAIN = 1.2;
  var MIN_DIMENSION_SPAN_PX = 10;
  var COLLINEAR_DEG = 4;
  var DIM_GUTTER_PX = 70;
  var TITLE_PX = 66;
  var TOP_RESERVE_PX = 84;
  var TOP_RESERVE_FLOORS_PX = 96;
  var BOTTOM_RESERVE_PX = 52;
  var SIDE_RESERVE_PX = 8;
  var SEAM_OVERLAP_M = 0.015;
  var TOTAL_ROW_PX = 22;
  var LABEL_GRID = 24;
  var LABEL_CLEAR_M = 1.2;
  var LABEL_DOOR_CLEAR_M = 1.3;
  var GRID_PX = 20;
  var EXTERIOR_WALL_M = 0.2;
  var INTERIOR_WALL_M = 0.1;
  var SHARED_WALL_GAP_M = 0.35;
  var SHARED_MIN_OVERLAP_M = 0.2;
  var SHARED_MIN_SHARE = 0.5;
  var OPENING_WALL_DISTANCE_M = 0.6;
  var OPENING_SAME_M = 0.4;
  var DOOR_LEAF_M = 0.8;
  var WINDOW_WIDTH_M = 1.0;
  var OPENING_WIDTH_M = 0.7;
  var DIMENSION_AXIS_DEG = 8;
  var DIMENSION_MERGE_M = 0.25;
  var DIMENSION_SAME_CORNER_M = 0.005;
  var DIMENSION_MIN_SPAN_M = 0.3;
  var DIMENSION_OFFSET_PX = 14;
  var FILLS = { living: '#f2d3a8', bed: '#f7c98f', wet: '#c8dcef', circ: '#fbe3c7', utility: '#cfcfcf' };
  var UNTYPED_FILLS = ['#fbe3c7', '#dcd6cc', '#e6dcef', '#dfe8d2'];
  var TYPE_GROUPS = {
    living_room: 'living', dining_room: 'living', office: 'living',
    bedroom: 'bed', guest_room: 'bed',
    kitchen: 'wet', bathroom: 'wet', laundry_room: 'wet',
    hallway: 'circ', walk_in_closet: 'circ',
    garage: 'utility', storage_room: 'utility', basement: 'utility', attic: 'utility', balcony: 'utility'
  };

  function planPose(room) {
    var pose = room && room.plan_pose;
    if (!pose || !Array.isArray(pose.origin_m) || pose.origin_m.length < 2) {
      return null;
    }
    var ox = Number(pose.origin_m[0]);
    var oz = Number(pose.origin_m[1]);
    var rotation = Number(pose.rotation_rad);
    if (!isFinite(ox) || !isFinite(oz) || !isFinite(rotation)) {
      return null;
    }
    return { ox: ox, oz: oz, cos: Math.cos(rotation), sin: Math.sin(rotation) };
  }

  function placedRooms(rooms, gapM) {
    var placed = [];
    var cursorX = 0;
    var allHaveOrigin = rooms.every(function (room) {
      var outline = Array.isArray(room.outline_m) ? room.outline_m : [];
      if (outline.length < 3) {
        return true;
      }
      var origin = room.structure_origin_m;
      return Array.isArray(origin)
        && origin.length === 2
        && isFinite(Number(origin[0]))
        && isFinite(Number(origin[1]));
    });
    for (var i = 0; i < rooms.length; i++) {
      var room = rooms[i];
      var outline = Array.isArray(room.outline_m) ? room.outline_m : [];
      if (outline.length < 3) {
        continue;
      }
      var xs = outline.map(function (p) { return Number(p[0]) || 0; });
      var minLocalX = Math.min.apply(null, xs);
      var width = Math.max.apply(null, xs) - minLocalX;
      var ox, oz;
      var lined = false;
      var pose = planPose(room);
      var origin = room.structure_origin_m;
      var hasOrigin = Array.isArray(origin) && origin.length === 2 && isFinite(Number(origin[0])) && isFinite(Number(origin[1]));
      if (pose) {
        ox = pose.ox;
        oz = pose.oz;
      } else if (hasOrigin && (allHaveOrigin || typeof room.plan_group === 'string')) {
        ox = Number(room.structure_origin_m[0]) || 0;
        oz = Number(room.structure_origin_m[1]) || 0;
      } else {
        ox = cursorX;
        oz = 0;
        lined = true;
        cursorX += width + (gapM > GAP_M ? gapM : GAP_M);
      }
      var place = pose
        ? (function (pose) {
          return function (p) {
            var x = Number(p[0]);
            var z = Number(p[1]);
            return [x * pose.cos - z * pose.sin + pose.ox, x * pose.sin + z * pose.cos + pose.oz];
          };
        })(pose)
        : (function (ox, oz) {
          return function (p) {
            return [Number(p[0]) + ox, Number(p[1]) + oz];
          };
        })(ox, oz);
      var points = outline.map(place);
      placed.push({ index: i, room: room, points: points, ox: ox, oz: oz, place: place, lined: lined });
    }
    return straightened(placed);
  }

  function wallSkew(placed) {
    var sumX = 0;
    var sumY = 0;
    var total = 0;
    placed.forEach(function (item) {
      var n = item.points.length;
      for (var k = 0; k < n; k++) {
        var a = item.points[k];
        var b = item.points[(k + 1) % n];
        var length = Math.hypot(b[0] - a[0], b[1] - a[1]);
        if (!(length >= 0.3)) {
          continue;
        }
        var angle = Math.atan2(b[1] - a[1], b[0] - a[0]);
        sumX += length * Math.cos(4 * angle);
        sumY += length * Math.sin(4 * angle);
        total += length;
      }
    });
    if (total <= 0 || Math.hypot(sumX, sumY) < 0.3 * total) {
      return 0;
    }
    return Math.atan2(sumY, sumX) / 4;
  }

  function longestEdgeAngle(points) {
    var longest = 0;
    var angle = 0;
    for (var k = 0; k < points.length; k++) {
      var a = points[k];
      var b = points[(k + 1) % points.length];
      var length = Math.hypot(b[0] - a[0], b[1] - a[1]);
      if (length > longest) {
        longest = length;
        angle = Math.atan2(b[1] - a[1], b[0] - a[0]);
      }
    }
    return angle;
  }

  function turnFor(placed) {
    if (placed.length === 1) {
      return -longestEdgeAngle(placed[0].points);
    }
    var turn = -wallSkew(placed);
    var cos = Math.cos(turn);
    var sin = Math.sin(turn);
    var minX = Infinity;
    var minZ = Infinity;
    var maxX = -Infinity;
    var maxZ = -Infinity;
    placed.forEach(function (item) {
      item.points.forEach(function (p) {
        var x = p[0] * cos - p[1] * sin;
        var z = p[0] * sin + p[1] * cos;
        minX = Math.min(minX, x);
        maxX = Math.max(maxX, x);
        minZ = Math.min(minZ, z);
        maxZ = Math.max(maxZ, z);
      });
    });
    return maxX - minX >= maxZ - minZ ? turn : turn - Math.PI / 2;
  }

  function straightened(placed) {
    var angle = turnFor(placed);
    if (Math.abs(angle) <= 0.005) {
      return placed;
    }
    var cos = Math.cos(angle);
    var sin = Math.sin(angle);
    var turn = function (p) {
      return [p[0] * cos - p[1] * sin, p[0] * sin + p[1] * cos];
    };
    return placed.map(function (item) {
      var place = function (p) {
        return turn(item.place(p));
      };
      return { index: item.index, room: item.room, points: item.points.map(turn), ox: item.ox, oz: item.oz, place: place, lined: item.lined };
    });
  }

  function boundsOf(placed) {
    var minX = Infinity;
    var minZ = Infinity;
    var maxX = -Infinity;
    var maxZ = -Infinity;
    placed.forEach(function (item) {
      item.points.forEach(function (p) {
        if (p[0] < minX) minX = p[0];
        if (p[0] > maxX) maxX = p[0];
        if (p[1] < minZ) minZ = p[1];
        if (p[1] > maxZ) maxZ = p[1];
      });
    });
    return { minX: minX, minZ: minZ, maxX: maxX, maxZ: maxZ };
  }

  function hasPlan(rooms) {
    return placedRooms(rooms).length > 0;
  }

  function totalText(placed, floors) {
    var floorM2 = placed.reduce(function (sum, item) { return sum + roomAreaM2(item); }, 0);
    if (floors.length <= 1) {
      return floorM2 > 0 ? window.TourStrings.t('plan_total') + ' ' + formatArea(floorM2) : '';
    }
    var propertyM2 = floors.reduce(function (sum, group) { return sum + group.areaM2; }, 0);
    if (propertyM2 <= 0) {
      return '';
    }
    var name = selectedFloorLabel(floors);
    return window.TourStrings.t('plan_total_floor').replace('{floor}', name) + ' ' + formatArea(floorM2)
      + ' · ' + window.TourStrings.t('plan_total_property') + ' ' + formatArea(propertyM2);
  }

  function renderPlan(viewport, rooms, onRoomTap, onPhotoTap, onStandTap) {
    var placed = placedRooms(rooms);
    if (placed.length === 0) {
      return false;
    }

    var floors = floorGroups(placed);
    var floorRow = null;
    if (floors.length > 1) {
      var keys = floors.map(function (group) { return group.key; });
      if (keys.indexOf(selectedFloor) === -1) {
        selectedFloor = defaultFloorKey(floors);
      }
      placed = placed.filter(function (item) { return floorKey(item.room) === selectedFloor; });
    }

    var svg = document.createElementNS(NS, 'svg');
    svg.classList.add('tour-plan-svg');
    svg.setAttribute('role', 'group');
    svg.setAttribute('aria-label', window.TourStrings.t('plan_aria'));
    viewport.appendChild(svg);

    if (floors.length > 1) {
      floorRow = buildFloorRow(floors, function (key) {
        selectedFloor = key;
        if (svg.parentNode) svg.parentNode.removeChild(svg);
        if (floorRow.parentNode) floorRow.parentNode.removeChild(floorRow);
        renderPlan(viewport, rooms, onRoomTap, onPhotoTap, onStandTap);
      });
      viewport.appendChild(floorRow);
    }

    var canvasW = Math.max(MIN_VIEWPORT, viewport.clientWidth || viewport.getBoundingClientRect().width);
    var canvasH = Math.max(MIN_VIEWPORT, viewport.clientHeight || viewport.getBoundingClientRect().height);
    var topReserve = floorRow ? TOP_RESERVE_FLOORS_PX : TOP_RESERVE_PX;
    var edge = DIM_GUTTER_PX;
    var areaW = canvasW - SIDE_RESERVE_PX * 2;
    var areaH = canvasH - topReserve - BOTTOM_RESERVE_PX - TITLE_PX;

    var align = alignmentAngle(placed);
    var alignCos = Math.cos(align);
    var alignSin = Math.sin(align);
    function aligned(point) {
      return [point[0] * alignCos + point[1] * alignSin, -point[0] * alignSin + point[1] * alignCos];
    }
    var bounds = boundsOf(placed.map(function (item) {
      return { points: item.points.map(aligned) };
    }));
    var planW = Math.max(bounds.maxX - bounds.minX, 0.1);
    var planH = Math.max(bounds.maxZ - bounds.minZ, 0.1);
    var fit = fitPlan(planW, planH, Math.max(areaW - edge * 2, 60), Math.max(areaH - edge * 2, 60));
    var scale = fit.scale;
    var tileGapM = GAP_M;
    var linedCount = placed.filter(function (item) { return item.lined; }).length;
    var maxGapPx = 0.4 * Math.max(areaW, areaH) / Math.max(1, linedCount - 1);
    for (var pass = 0; pass < 4 && linedCount > 1; pass++) {
      var neededM = Math.min(tileGapPx(scale), maxGapPx) / scale;
      if (neededM <= tileGapM + 0.01) {
        break;
      }
      tileGapM = neededM;
      placed = placedRooms(rooms, tileGapM);
      if (floors.length > 1) {
        placed = placed.filter(function (item) { return floorKey(item.room) === selectedFloor; });
      }
      bounds = boundsOf(placed.map(function (item) {
        return { points: item.points.map(aligned) };
      }));
      planW = Math.max(bounds.maxX - bounds.minX, 0.1);
      planH = Math.max(bounds.maxZ - bounds.minZ, 0.1);
      fit = fitPlan(planW, planH, Math.max(areaW - edge * 2, 60), Math.max(areaH - edge * 2, 60));
      scale = fit.scale;
    }
    var drawW = (fit.rotated ? planH : planW) * scale;
    var drawH = (fit.rotated ? planW : planH) * scale;
    var offsetX = (canvasW - drawW) / 2;
    var offsetY = topReserve + edge + Math.max(0, (areaH - edge * 2 - drawH) / 2);

    svg.setAttribute('width', canvasW.toFixed(0));
    svg.setAttribute('height', canvasH.toFixed(0));
    svg.setAttribute('viewBox', '0 0 ' + canvasW.toFixed(1) + ' ' + canvasH.toFixed(1));

    function alignedToPx(point) {
      if (fit.rotated) {
        return [
          (bounds.maxZ - point[1]) * scale + offsetX,
          (point[0] - bounds.minX) * scale + offsetY
        ];
      }
      return [
        (point[0] - bounds.minX) * scale + offsetX,
        (point[1] - bounds.minZ) * scale + offsetY
      ];
    }
    function toPx(raw) {
      return alignedToPx(aligned(raw));
    }
    function pointsAttr(list) {
      return list.map(function (p) {
        var q = toPx(p);
        return q[0].toFixed(1) + ',' + q[1].toFixed(1);
      }).join(' ');
    }

    svg.appendChild(planDefs());
    var paper = svgNode('rect', { x: 0, y: 0, width: canvasW.toFixed(1), height: canvasH.toFixed(1), fill: 'url(#tour-plan-grid)' });
    paper.classList.add('tour-plan-paper');
    svg.appendChild(paper);

    var shared = sharedEdges(placed);
    var fills = svgNode('g', {});
    var walls = svgNode('g', { filter: 'url(#tour-plan-wall-shadow)' });
    walls.classList.add('tour-plan-walls');
    var openEdges = svgNode('g', {});
    var openingsGroup = svgNode('g', {});
    openingsGroup.classList.add('tour-plan-openings');
    var labels = svgNode('g', {});
    labels.classList.add('tour-plan-labels');

    placed.forEach(function (item) {
      var poly = svgNode('polygon', { points: pointsAttr(item.points), fill: roomFill(item.room) });
      poly.classList.add('tour-plan-room');
      if (item.room.overlap === true) {
        poly.classList.add('tour-plan-room-overlap');
      }
      poly.setAttribute('tabindex', '0');
      poly.setAttribute('role', 'button');
      poly.setAttribute('aria-label', item.room.label || '');
      (function (roomIndex) {
        poly.addEventListener('click', function () {
          onRoomTap(roomIndex);
        });
        poly.addEventListener('keydown', function (event) {
          if (event.key === 'Enter' || event.key === ' ') {
            event.preventDefault();
            onRoomTap(roomIndex);
          }
        });
      })(item.index);
      fills.appendChild(poly);

      drawRoomWalls(walls, openEdges, item, shared, toPx, scale);

      var centre = labelPoint(item);
      var at = toPx(centre);
      var area = roomAreaM2(item);
      var factor = Math.max(0.7, Math.min(1.2, scale / 50));
      var nameSize = (area > 0 && area < 4 ? 11 : 16) * factor;
      var areaSize = (area > 0 && area < 4 ? 10 : 12) * factor;
      var roomXs = item.points.map(function (p) { return toPx(p)[0]; });
      var roomYs = item.points.map(function (p) { return toPx(p)[1]; });
      var roomHeight = (Math.max.apply(null, roomYs) - Math.min.apply(null, roomYs)) * 0.85;
      var maxLines = roomHeight >= 2 * nameSize * 1.15 + (area > 0 ? areaSize + 3 : 0) ? 2 : 1;
      var spanY = maxLines * nameSize * 0.6;
      var clearPx = clearWidthAt(item.points.map(toPx), at, [at[1] - spanY, at[1], at[1] + spanY]) - EXTERIOR_WALL_M * scale - 8;
      var fit = fitRoomLabel(item.room.label || '', Math.min((Math.max.apply(null, roomXs) - Math.min.apply(null, roomXs)) * 0.85, Math.max(clearPx, nameSize * 3)), nameSize, maxLines);
      nameSize = fit.size;
      var lineHeight = nameSize * 1.15;
      var extraLines = fit.lines.length - 1;
      var firstY = at[1] + nameSize * 0.35 - (area > 0 ? areaSize / 2 : 0) - extraLines * lineHeight / 2;
      fit.lines.forEach(function (line, lineIndex) {
        var name = svgNode('text', { x: at[0].toFixed(1), y: (firstY + lineIndex * lineHeight).toFixed(1), 'text-anchor': 'middle', 'font-size': nameSize.toFixed(1) });
        name.classList.add('tour-plan-label');
        name.textContent = line;
        labels.appendChild(name);
      });
      var shift = extraLines * lineHeight / 2;
      if (area > 0) {
        var areaText = svgNode('text', { x: at[0].toFixed(1), y: (at[1] + shift + nameSize * 0.35 + areaSize / 2 + 3).toFixed(1), 'text-anchor': 'middle', 'font-size': areaSize.toFixed(1) });
        areaText.classList.add('tour-plan-area');
        areaText.textContent = formatArea(area);
        labels.appendChild(areaText);
        var headroom = Number(item.room.headroom_area_m2);
        if (item.room.headroom_area_m2 !== null && item.room.headroom_area_m2 !== undefined && isFinite(headroom) && headroom >= 0) {
          var headroomText = svgNode('text', { x: at[0].toFixed(1), y: (at[1] + shift + nameSize * 0.35 + areaSize * 1.5 + 6).toFixed(1), 'text-anchor': 'middle', 'font-size': (areaSize * 0.85).toFixed(1) });
          headroomText.classList.add('tour-plan-area');
          headroomText.textContent = window.TourStrings.t('plan_headroom').replace('{area}', formatArea(headroom));
          labels.appendChild(headroomText);
        }
      }
    });

    var drawnOpenings = [];
    placed.forEach(function (item) {
      var openings = Array.isArray(item.room.openings) ? item.room.openings : [];
      openings.forEach(function (opening) {
        var placedOpening = placeOpening(item, opening, shared, drawnOpenings);
        if (placedOpening) {
          drawOpening(openingsGroup, placedOpening, toPx, pointsAttr, scale);
        }
      });
    });

    svg.appendChild(fills);
    svg.appendChild(walls);
    svg.appendChild(openEdges);
    svg.appendChild(openingsGroup);
    svg.appendChild(labels);
    svg.appendChild(dimensionChains(placed, shared, aligned, alignedToPx, bounds, scale));

    var titleTop = offsetY + drawH + edge;
    var heading = floors.length > 1 ? selectedFloorLabel(floors) : floorName(placed[0].room);
    var subtitleY = titleTop + (heading ? 40 : 22);
    if (heading) {
      var title = svgNode('text', { x: (canvasW / 2).toFixed(1), y: (titleTop + 22).toFixed(1), 'text-anchor': 'middle' });
      title.classList.add('tour-plan-title');
      title.textContent = heading;
      svg.appendChild(title);
    }
    var total = totalText(placed, floors);
    if (total) {
      var subtitle = svgNode('text', { x: (canvasW / 2).toFixed(1), y: subtitleY.toFixed(1), 'text-anchor': 'middle' });
      subtitle.classList.add('tour-plan-total');
      subtitle.textContent = total;
      subtitle.setAttribute('font-size', fittedFont(12, canvasW, total.length, 0.55).toFixed(1));
      svg.appendChild(subtitle);
    }
    var footer = svgNode('text', { x: (canvasW / 2).toFixed(1), y: (titleTop + TITLE_PX - 6).toFixed(1), 'text-anchor': 'middle' });
    footer.classList.add('tour-plan-footer');
    footer.textContent = window.TourStrings.t('plan_footer');
    footer.setAttribute('font-size', fittedFont(9, canvasW, footer.textContent.length, 0.5).toFixed(1));
    svg.appendChild(footer);

    var standPhotoIds = {};
    if (typeof onStandTap === 'function') {
      standPhotoIds = renderStandMarkers(svg, placed, toPx, onStandTap);
    }
    if (typeof onPhotoTap === 'function') {
      renderPhotoMarkers(svg, placed, toPx, onPhotoTap, standPhotoIds);
    }

    return true;
  }

  function clearWidthAt(points, at, ys) {
    var half = Infinity;
    ys.forEach(function (y) {
      var left = -Infinity;
      var right = Infinity;
      for (var i = 0; i < points.length; i++) {
        var a = points[i];
        var b = points[(i + 1) % points.length];
        if ((a[1] > y) === (b[1] > y)) {
          continue;
        }
        var x = a[0] + (y - a[1]) / (b[1] - a[1]) * (b[0] - a[0]);
        if (x <= at[0]) {
          left = Math.max(left, x);
        } else {
          right = Math.min(right, x);
        }
      }
      if (isFinite(left) && isFinite(right)) {
        half = Math.min(half, at[0] - left, right - at[0]);
      }
    });
    return isFinite(half) ? half * 2 : Infinity;
  }

  function fitRoomLabel(text, maxWidth, size, maxLines) {
    var words = String(text).trim().split(/\s+/).filter(Boolean);
    var width = Math.max(60, isFinite(maxWidth) ? maxWidth : 60);
    var minSize = size * 0.6;
    function wrap(fontSize) {
      var perLine = Math.max(1, Math.floor(width / (fontSize * 0.6)));
      var lines = [];
      var current = '';
      words.forEach(function (word) {
        while (word.length > perLine) {
          if (current) { lines.push(current); current = ''; }
          lines.push(word.slice(0, perLine));
          word = word.slice(perLine);
        }
        if (!current) {
          current = word;
        } else if (current.length + 1 + word.length <= perLine) {
          current += ' ' + word;
        } else {
          lines.push(current);
          current = word;
        }
      });
      if (current) { lines.push(current); }
      for (var i = 0; i < lines.length - 1; i++) {
        if (lines[i] !== '+' && / \+$/.test(lines[i])) {
          lines[i] = lines[i].slice(0, -2).replace(/\s+$/, '');
          lines[i + 1] = '+ ' + lines[i + 1];
        }
      }
      return { lines: lines.length ? lines : [''], perLine: perLine };
    }
    for (var fontSize = size; fontSize >= minSize; fontSize -= size * 0.1) {
      var tried = wrap(fontSize);
      if (tried.lines.length <= maxLines) {
        return { size: fontSize, lines: tried.lines };
      }
    }
    var last = wrap(minSize);
    var kept = last.lines.slice(0, maxLines);
    kept[maxLines - 1] = kept[maxLines - 1].slice(0, Math.max(1, last.perLine - 1)).replace(/\s+$/, '') + '…';
    return { size: minSize, lines: kept };
  }

  function fittedFont(size, width, characters, glyphRatio) {
    return Math.max(5, Math.min(size, (width - 16) / Math.max(1, characters * glyphRatio)));
  }

  function svgNode(name, attributes) {
    var node = document.createElementNS(NS, name);
    Object.keys(attributes).forEach(function (key) {
      node.setAttribute(key, String(attributes[key]));
    });
    return node;
  }

  function planDefs() {
    var defs = svgNode('defs', {});
    var pattern = svgNode('pattern', { id: 'tour-plan-grid', width: GRID_PX, height: GRID_PX, patternUnits: 'userSpaceOnUse' });
    pattern.appendChild(svgNode('rect', { x: 0, y: 0, width: GRID_PX, height: GRID_PX, fill: '#ffffff' }));
    pattern.appendChild(svgNode('path', { d: 'M ' + GRID_PX + ' 0 L 0 0 0 ' + GRID_PX, fill: 'none', stroke: '#e4e4e4', 'stroke-width': 0.6 }));
    defs.appendChild(pattern);
    var filter = svgNode('filter', { id: 'tour-plan-wall-shadow', x: '-5%', y: '-5%', width: '115%', height: '115%' });
    filter.appendChild(svgNode('feDropShadow', { dx: 1, dy: 2, stdDeviation: 1.5, 'flood-color': '#000000', 'flood-opacity': 0.25 }));
    defs.appendChild(filter);
    [['tour-plan-arrow-start', 'M 7 0.5 L 0.5 3.5 L 7 6.5'], ['tour-plan-arrow-end', 'M 0 0.5 L 6.5 3.5 L 0 6.5']].forEach(function (marker, index) {
      var node = svgNode('marker', { id: marker[0], markerWidth: 7, markerHeight: 7, refX: index === 0 ? 0.5 : 6.5, refY: 3.5, orient: 'auto', markerUnits: 'userSpaceOnUse' });
      node.appendChild(svgNode('path', { d: marker[1], fill: 'none', stroke: '#111111', 'stroke-width': 0.9 }));
      defs.appendChild(node);
    });
    return defs;
  }

  function roomFill(room) {
    var type = typeof room.room_type === 'string' ? room.room_type : '';
    var group = TYPE_GROUPS[type];
    if (group) {
      return FILLS[group];
    }
    var key = String(room.room_id || room.label || '');
    if (key === '') {
      return FILLS.circ;
    }
    var hash = 0;
    for (var i = 0; i < key.length; i++) {
      hash = (hash * 31 + key.charCodeAt(i)) >>> 0;
    }
    return UNTYPED_FILLS[hash % UNTYPED_FILLS.length];
  }

  function openEdgeSet(room, count) {
    var set = {};
    (Array.isArray(room.open_edges) ? room.open_edges : []).forEach(function (index) {
      if (typeof index === 'number' && index >= 0 && index < count) {
        set[index] = true;
      }
    });
    return set;
  }

  function edgesOf(points) {
    var list = [];
    for (var i = 0; i < points.length; i++) {
      var a = points[i];
      var b = points[(i + 1) % points.length];
      var length = Math.hypot(b[0] - a[0], b[1] - a[1]);
      if (length < 1e-4) {
        continue;
      }
      list.push({ index: i, a: a, b: b, length: length, u: [(b[0] - a[0]) / length, (b[1] - a[1]) / length] });
    }
    return list;
  }

  function signedArea(points) {
    var sum = 0;
    for (var i = 0; i < points.length; i++) {
      var a = points[i];
      var b = points[(i + 1) % points.length];
      sum += a[0] * b[1] - b[0] * a[1];
    }
    return sum / 2;
  }

  function labelPoint(item) {
    var points = item.points;
    var centroid = areaCentroid(points);
    if (points.length < 3) {
      return centroid;
    }
    var avoid = (Array.isArray(item.room.openings) ? item.room.openings : []).filter(function (opening) {
      return opening && Array.isArray(opening.position_m) && opening.position_m.length >= 2 && isFinite(opening.position_m[0]) && isFinite(opening.position_m[1]);
    }).map(function (opening) {
      return item.place([Number(opening.position_m[0]), Number(opening.position_m[1])]);
    });
    function scoreAt(p) {
      var score = Math.min(edgeDistance(p, points), LABEL_CLEAR_M);
      avoid.forEach(function (q) {
        var d = Math.hypot(p[0] - q[0], p[1] - q[1]);
        if (d < LABEL_DOOR_CLEAR_M) {
          score -= LABEL_DOOR_CLEAR_M - d;
        }
      });
      return score - Math.hypot(p[0] - centroid[0], p[1] - centroid[1]) * 0.05;
    }
    var best = insidePolygon(centroid, points) ? centroid : null;
    var bestScore = best ? scoreAt(centroid) : -Infinity;
    var box = boundsOf([{ points: points }]);
    for (var i = 0; i <= LABEL_GRID; i++) {
      for (var j = 0; j <= LABEL_GRID; j++) {
        var p = [box.minX + (box.maxX - box.minX) * i / LABEL_GRID, box.minZ + (box.maxZ - box.minZ) * j / LABEL_GRID];
        if (!insidePolygon(p, points)) {
          continue;
        }
        var score = scoreAt(p);
        if (score > bestScore) {
          bestScore = score;
          best = p;
        }
      }
    }
    return best || centroid;
  }

  function insidePolygon(p, points) {
    var inside = false;
    for (var i = 0, j = points.length - 1; i < points.length; j = i++) {
      var a = points[i];
      var b = points[j];
      if ((a[1] > p[1]) !== (b[1] > p[1]) && p[0] < (b[0] - a[0]) * (p[1] - a[1]) / (b[1] - a[1]) + a[0]) {
        inside = !inside;
      }
    }
    return inside;
  }

  function edgeDistance(p, points) {
    var best = Infinity;
    for (var i = 0; i < points.length; i++) {
      var a = points[i];
      var b = points[(i + 1) % points.length];
      var dx = b[0] - a[0];
      var dz = b[1] - a[1];
      var len = dx * dx + dz * dz;
      var t = len > 0 ? Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dz) / len)) : 0;
      best = Math.min(best, Math.hypot(p[0] - a[0] - t * dx, p[1] - a[1] - t * dz));
    }
    return best;
  }

  function areaCentroid(points) {
    var area = signedArea(points);
    if (Math.abs(area) < 1e-6) {
      var sx = 0;
      var sz = 0;
      points.forEach(function (p) { sx += p[0]; sz += p[1]; });
      return [sx / points.length, sz / points.length];
    }
    var cx = 0;
    var cz = 0;
    for (var i = 0; i < points.length; i++) {
      var a = points[i];
      var b = points[(i + 1) % points.length];
      var cross = a[0] * b[1] - b[0] * a[1];
      cx += (a[0] + b[0]) * cross;
      cz += (a[1] + b[1]) * cross;
    }
    return [cx / (6 * area), cz / (6 * area)];
  }

  function sharedEdges(placed) {
    var shared = {};
    var parallel = Math.sin(COLLINEAR_DEG * Math.PI / 180);
    var edgeLists = placed.map(function (item) { return edgesOf(item.points); });
    placed.forEach(function (item, i) {
      edgeLists[i].forEach(function (wall) {
        for (var j = 0; j < placed.length; j++) {
          if (j === i) continue;
          for (var k = 0; k < edgeLists[j].length; k++) {
            var other = edgeLists[j][k];
            if (Math.abs(wall.u[0] * other.u[1] - wall.u[1] * other.u[0]) > parallel) continue;
            var n = [-wall.u[1], wall.u[0]];
            var da = (other.a[0] - wall.a[0]) * n[0] + (other.a[1] - wall.a[1]) * n[1];
            var db = (other.b[0] - wall.a[0]) * n[0] + (other.b[1] - wall.a[1]) * n[1];
            if (Math.abs(da) > SHARED_WALL_GAP_M || Math.abs(db) > SHARED_WALL_GAP_M) continue;
            var ta = (other.a[0] - wall.a[0]) * wall.u[0] + (other.a[1] - wall.a[1]) * wall.u[1];
            var tb = (other.b[0] - wall.a[0]) * wall.u[0] + (other.b[1] - wall.a[1]) * wall.u[1];
            var overlap = Math.min(wall.length, Math.max(ta, tb)) - Math.max(0, Math.min(ta, tb));
            if (overlap >= Math.max(SHARED_MIN_OVERLAP_M, wall.length * SHARED_MIN_SHARE)) {
              shared[item.index + ':' + wall.index] = Math.max(Math.abs(da), Math.abs(db));
              return;
            }
          }
        }
      });
    });
    return shared;
  }

  function wallThicknessM(shared, roomIndex, edgeIndex) {
    return isShared(shared, roomIndex, edgeIndex) ? INTERIOR_WALL_M : EXTERIOR_WALL_M;
  }

  function isShared(shared, roomIndex, edgeIndex) {
    return Object.prototype.hasOwnProperty.call(shared, roomIndex + ':' + edgeIndex);
  }

  function seamOuterM(shared, roomIndex, edgeIndex) {
    var gap = isShared(shared, roomIndex, edgeIndex) ? Number(shared[roomIndex + ':' + edgeIndex]) : 0;
    var half = wallThicknessM(shared, roomIndex, edgeIndex) / 2;
    return gap > 0 ? Math.max(half, gap / 2 + SEAM_OVERLAP_M) : half;
  }

  function edgeRuns(edges, test) {
    var runs = [];
    var current = null;
    edges.forEach(function (edge, k) {
      if (!test(edge)) {
        current = null;
        return;
      }
      if (current && k > 0 && test(edges[k - 1])) {
        current.points.push(edge.b);
        return;
      }
      current = { points: [edge.a, edge.b], closed: false };
      runs.push(current);
    });
    if (runs.length > 0 && edges.length > 0 && edges.every(test)) {
      runs[0].points.pop();
      runs[0].closed = true;
      return runs;
    }
    if (runs.length > 1 && test(edges[0]) && test(edges[edges.length - 1])) {
      var last = runs.pop();
      runs[0].points = last.points.concat(runs[0].points.slice(1));
    }
    return runs;
  }

  function drawRoomWalls(walls, openEdges, item, shared, toPx, scale) {
    var open = openEdgeSet(item.room, item.points.length);
    var edges = edgesOf(item.points);
    var inwardSign = signedArea(item.points) >= 0 ? 1 : -1;
    function pathAttr(points) {
      return points.map(function (p) {
        var q = toPx(p);
        return q[0].toFixed(1) + ',' + q[1].toFixed(1);
      }).join(' ');
    }
    function stroke(runs, widthM, cap) {
      runs.forEach(function (run) {
        var node = svgNode(run.closed ? 'polygon' : 'polyline', { points: pathAttr(run.points), 'stroke-width': (widthM * scale).toFixed(2), 'stroke-linecap': cap });
        node.classList.add('tour-plan-wall-line');
        walls.appendChild(node);
      });
    }
    edges.forEach(function (edge) {
      if (open[edge.index]) {
        var a = toPx(edge.a);
        var b = toPx(edge.b);
        var dashed = svgNode('line', { x1: a[0].toFixed(1), y1: a[1].toFixed(1), x2: b[0].toFixed(1), y2: b[1].toFixed(1) });
        dashed.classList.add('tour-plan-open-edge');
        openEdges.appendChild(dashed);
        return;
      }
      var outer = seamOuterM(shared, item.index, edge.index);
      if (isShared(shared, item.index, edge.index) && outer > INTERIOR_WALL_M / 2) {
        var out = [edge.u[1] * inwardSign, -edge.u[0] * inwardSign];
        var seam = svgNode('polygon', { points: pathAttr([
          edge.a,
          edge.b,
          [edge.b[0] + out[0] * outer, edge.b[1] + out[1] * outer],
          [edge.a[0] + out[0] * outer, edge.a[1] + out[1] * outer]
        ]) });
        seam.classList.add('tour-plan-wall-fill');
        walls.appendChild(seam);
      }
    });
    stroke(edgeRuns(edges, function (edge) { return !open[edge.index]; }), INTERIOR_WALL_M, 'butt');
    stroke(edgeRuns(edges, function (edge) { return !open[edge.index] && !isShared(shared, item.index, edge.index); }), EXTERIOR_WALL_M, 'square');
  }

  function placeOpening(item, opening, shared, drawn) {
    var category = opening && opening.category;
    var pos = opening && Array.isArray(opening.position_m) ? opening.position_m : null;
    if (['door', 'window', 'opening'].indexOf(category) === -1 || !pos || pos.length < 2) {
      return null;
    }
    var at = item.place(pos);
    var px = at[0];
    var pz = at[1];
    if (!isFinite(px) || !isFinite(pz)) {
      return null;
    }
    var best = null;
    edgesOf(item.points).forEach(function (wall) {
      var t = Math.max(0, Math.min(wall.length, (px - wall.a[0]) * wall.u[0] + (pz - wall.a[1]) * wall.u[1]));
      var qx = wall.a[0] + wall.u[0] * t;
      var qz = wall.a[1] + wall.u[1] * t;
      var distance = Math.hypot(px - qx, pz - qz);
      if (!best || distance < best.distance) {
        best = { wall: wall, t: t, distance: distance, mid: [qx, qz] };
      }
    });
    if (!best || best.distance > OPENING_WALL_DISTANCE_M) {
      return null;
    }
    for (var i = 0; i < drawn.length; i++) {
      if (drawn[i].category === category && Math.hypot(drawn[i].mid[0] - best.mid[0], drawn[i].mid[1] - best.mid[1]) < OPENING_SAME_M) {
        return null;
      }
    }
    var measured = Number(opening.width_m);
    var width = isFinite(measured) && measured > 0
      ? (category === 'door' ? Math.max(0.6, Math.min(1.2, measured)) : measured)
      : (category === 'door' ? DOOR_LEAF_M : (category === 'window' ? WINDOW_WIDTH_M : OPENING_WIDTH_M));
    width = Math.min(width, best.wall.length);
    var inwardSign = signedArea(item.points) >= 0 ? 1 : -1;
    var u = best.wall.u;
    var result = {
      category: category,
      mid: best.mid,
      u: u,
      inward: [-u[1] * inwardSign, u[0] * inwardSign],
      width: width,
      wallHalf: wallThicknessM(shared, item.index, best.wall.index) / 2,
      outerHalf: seamOuterM(shared, item.index, best.wall.index)
    };
    drawn.push(result);
    return result;
  }

  function drawOpening(group, opening, toPx, pointsAttr, scale) {
    var m = opening.mid;
    var u = opening.u;
    var n = opening.inward;
    var half = opening.width / 2;
    var inside = opening.wallHalf + 0.02;
    var outside = Math.max(opening.wallHalf, opening.outerHalf) + 0.02;
    function at(along, side) {
      return [m[0] + u[0] * along + n[0] * side, m[1] + u[1] * along + n[1] * side];
    }
    var punch = svgNode('polygon', { points: pointsAttr([at(-half, -outside), at(half, -outside), at(half, inside), at(-half, inside)]) });
    punch.classList.add('tour-plan-opening-punch');
    group.appendChild(punch);
    if (opening.category === 'door') {
      var hinge = toPx(at(-half, 0));
      var tip = toPx(at(half, 0));
      var swing = toPx([m[0] - u[0] * half + n[0] * opening.width, m[1] - u[1] * half + n[1] * opening.width]);
      var radius = opening.width * scale;
      var cross = (tip[0] - hinge[0]) * (swing[1] - hinge[1]) - (tip[1] - hinge[1]) * (swing[0] - hinge[0]);
      var leaf = svgNode('line', { x1: hinge[0].toFixed(1), y1: hinge[1].toFixed(1), x2: swing[0].toFixed(1), y2: swing[1].toFixed(1) });
      leaf.classList.add('tour-plan-door');
      group.appendChild(leaf);
      var arc = svgNode('path', { d: 'M ' + tip[0].toFixed(1) + ' ' + tip[1].toFixed(1) + ' A ' + radius.toFixed(1) + ' ' + radius.toFixed(1) + ' 0 0 ' + (cross > 0 ? 1 : 0) + ' ' + swing[0].toFixed(1) + ' ' + swing[1].toFixed(1) });
      arc.classList.add('tour-plan-door');
      group.appendChild(arc);
      drawJambs(group, [at(-half, 0), at(half, 0)], toPx);
      return;
    }
    if (opening.category === 'window') {
      [-opening.wallHalf / 2, opening.wallHalf / 2].forEach(function (side) {
        var a = toPx(at(-half, side));
        var b = toPx(at(half, side));
        var pane = svgNode('line', { x1: a[0].toFixed(1), y1: a[1].toFixed(1), x2: b[0].toFixed(1), y2: b[1].toFixed(1) });
        pane.classList.add('tour-plan-window');
        group.appendChild(pane);
      });
      drawJambs(group, [at(-half, 0), at(half, 0)], toPx);
      return;
    }
    drawJambs(group, [at(-half, 0), at(half, 0)], toPx);
  }

  function drawJambs(group, points, toPx) {
    points.forEach(function (point) {
      var p = toPx(point);
      var jamb = svgNode('rect', { x: (p[0] - 1.5).toFixed(1), y: (p[1] - 1.5).toFixed(1), width: 3, height: 3 });
      jamb.classList.add('tour-plan-jamb');
      group.appendChild(jamb);
    });
  }

  function dimensionChains(placed, shared, aligned, alignedToPx, bounds, scale) {
    var group = svgNode('g', {});
    group.classList.add('tour-plan-dims');
    var together = placed.filter(function (item) { return !item.lined; });
    var clusters = placed.filter(function (item) { return item.lined; }).map(function (item) { return [item]; });
    if (together.length > 0) {
      clusters.unshift(together);
    }
    clusters.forEach(function (items) {
      var clusterBounds = boundsOf(items.map(function (item) { return { points: item.points.map(aligned) }; }));
      group.appendChild(sideDimensions(items, shared, aligned, alignedToPx, clusterBounds, scale));
    });
    return group;
  }

  function tileGapPx(scale) {
    var fontPx = 10 * Math.max(0.85, Math.min(1.3, scale / 60));
    return 2 * (EXTERIOR_WALL_M / 2 * scale + DIMENSION_OFFSET_PX + TOTAL_ROW_PX + fontPx * 1.5) + 8;
  }

  function sideDimensions(placed, shared, aligned, alignedToPx, bounds, scale) {
    var offsetPx = EXTERIOR_WALL_M / 2 * scale + DIMENSION_OFFSET_PX;
    var fontPx = 10 * Math.max(0.85, Math.min(1.3, scale / 60));
    var group = svgNode('g', {});
    group.classList.add('tour-plan-dims');
    var sides = { minZ: [], maxZ: [], minX: [], maxX: [] };
    var diagonals = [];
    var axisTolerance = Math.tan(DIMENSION_AXIS_DEG * Math.PI / 180);
    placed.forEach(function (item) {
      var points = item.points.map(aligned);
      var inwardSign = signedArea(points) >= 0 ? 1 : -1;
      var open = openEdgeSet(item.room, item.points.length);
      edgesOf(points).forEach(function (wall) {
        if (open[wall.index] || isShared(shared, item.index, wall.index)) {
          return;
        }
        var outward = [wall.u[1] * inwardSign, -wall.u[0] * inwardSign];
        if (Math.abs(wall.u[1]) <= axisTolerance * Math.abs(wall.u[0])) {
          sides[outward[1] < 0 ? 'minZ' : 'maxZ'].push([wall.a[0], wall.b[0]]);
        } else if (Math.abs(wall.u[0]) <= axisTolerance * Math.abs(wall.u[1])) {
          sides[outward[0] < 0 ? 'minX' : 'maxX'].push([wall.a[1], wall.b[1]]);
        } else {
          diagonals.push({ a: wall.a, b: wall.b, length: wall.length, outward: outward });
        }
      });
    });

    function draw(a, b, normal, distance, meters, totalLabel, place) {
      var a1 = [a[0] + normal[0] * distance, a[1] + normal[1] * distance];
      var b1 = [b[0] + normal[0] * distance, b[1] + normal[1] * distance];
      var length = Math.hypot(b1[0] - a1[0], b1[1] - a1[1]);
      if (length < MIN_DIMENSION_SPAN_PX) {
        return false;
      }
      var line = svgNode('line', { x1: a1[0].toFixed(1), y1: a1[1].toFixed(1), x2: b1[0].toFixed(1), y2: b1[1].toFixed(1), 'marker-start': 'url(#tour-plan-arrow-start)', 'marker-end': 'url(#tour-plan-arrow-end)' });
      line.classList.add('tour-plan-dim-line');
      group.appendChild(line);
      var value = formatMeters(meters);
      var shift = 0;
      var away = fontPx * 0.9;
      var textWidth = value.length * fontPx * 0.55;
      if (!totalLabel && textWidth > length) {
        if (place === 'middle') {
          away = -Math.min(fontPx * 0.6 + 2, DIMENSION_OFFSET_PX - fontPx * 0.4);
        } else {
          shift = ((length + textWidth) / 2 + 6) * (place === 'first' ? -1 : 1);
        }
      }
      var x = (a1[0] + b1[0]) / 2 + normal[0] * away + (b1[0] - a1[0]) / length * shift;
      var y = (a1[1] + b1[1]) / 2 + normal[1] * away + (b1[1] - a1[1]) / length * shift;
      var deg = Math.atan2(b1[1] - a1[1], b1[0] - a1[0]) * 180 / Math.PI;
      if (deg > 90) deg -= 180;
      if (deg <= -90) deg += 180;
      var text = svgNode('text', { x: x.toFixed(1), y: y.toFixed(1), 'font-size': fontPx.toFixed(1), 'text-anchor': 'middle', 'dominant-baseline': 'middle', transform: 'rotate(' + deg.toFixed(1) + ' ' + x.toFixed(1) + ' ' + y.toFixed(1) + ')' });
      text.classList.add('tour-plan-dim');
      if (totalLabel) {
        var named = window.TourStrings.t(Math.abs(b1[0] - a1[0]) >= Math.abs(b1[1] - a1[1]) ? 'plan_total_width' : 'plan_total_depth') + ' ' + value;
        if (named.length * fontPx * 0.6 + 16 <= Math.hypot(b1[0] - a1[0], b1[1] - a1[1])) {
          value = named;
        }
        text.classList.add('tour-plan-dim-total');
      }
      text.textContent = value;
      group.appendChild(text);
      return true;
    }

    function pxNormal(from, direction) {
      var base = alignedToPx(from);
      var ahead = alignedToPx([from[0] + direction[0], from[1] + direction[1]]);
      var length = Math.hypot(ahead[0] - base[0], ahead[1] - base[1]) || 1;
      return [(ahead[0] - base[0]) / length, (ahead[1] - base[1]) / length];
    }

    var specs = [
      { key: 'minZ', point: function (v) { return [v, bounds.minZ]; }, out: [0, -1] },
      { key: 'maxZ', point: function (v) { return [v, bounds.maxZ]; }, out: [0, 1] },
      { key: 'minX', point: function (v) { return [bounds.minX, v]; }, out: [-1, 0] },
      { key: 'maxX', point: function (v) { return [bounds.maxX, v]; }, out: [1, 0] }
    ];
    specs.forEach(function (spec) {
      var spans = sides[spec.key];
      var breakpoints = mergeBreakpoints([].concat.apply([], spans));
      if (breakpoints.length < 2) {
        return;
      }
      var normal = pxNormal(spec.point(breakpoints[0]), spec.out);
      var parts = [];
      for (var i = 0; i < breakpoints.length - 1; i++) {
        var span = breakpoints[i + 1] - breakpoints[i];
        var middle = (breakpoints[i] + breakpoints[i + 1]) / 2;
        if (span < DIMENSION_MIN_SPAN_M || !spans.some(function (pair) { return middle > Math.min(pair[0], pair[1]) && middle < Math.max(pair[0], pair[1]); })) {
          continue;
        }
        parts.push([breakpoints[i], breakpoints[i + 1]]);
      }
      var drawn = [];
      parts.forEach(function (part, index) {
        var place = parts.length === 1 ? 'only' : (index === 0 ? 'first' : (index === parts.length - 1 ? 'last' : 'middle'));
        if (draw(alignedToPx(spec.point(part[0])), alignedToPx(spec.point(part[1])), normal, offsetPx, part[1] - part[0], false, place)) {
          drawn.push(part[0], part[1]);
        }
      });
      var all = [].concat.apply([], spans);
      var start = Math.min.apply(null, all);
      var end = Math.max.apply(null, all);
      if (drawn.length < 4 && (drawn.length === 0 || Math.abs((end - start) - (drawn[1] - drawn[0])) < DIMENSION_MERGE_M)) {
        return;
      }
      draw(alignedToPx(spec.point(start)), alignedToPx(spec.point(end)), normal, offsetPx + TOTAL_ROW_PX, end - start, true);
    });

    diagonals.forEach(function (wall) {
      if (wall.length < DIMENSION_MIN_SPAN_M) {
        return;
      }
      draw(alignedToPx(wall.a), alignedToPx(wall.b), pxNormal(wall.a, wall.outward), offsetPx, wall.length);
    });
    return group;
  }

  function mergeBreakpoints(values) {
    var sorted = values.filter(function (v) { return isFinite(v); }).sort(function (a, b) { return a - b; });
    var merged = [];
    sorted.forEach(function (v) {
      if (merged.length === 0 || v - merged[merged.length - 1] > DIMENSION_SAME_CORNER_M) {
        merged.push(v);
      }
    });
    return merged;
  }

  function alignmentAngle(placed) {
    var best = 0;
    var angle = 0;
    placed.forEach(function (item) {
      var pts = item.points;
      for (var i = 0; i < pts.length; i++) {
        var a = pts[i];
        var b = pts[(i + 1) % pts.length];
        var length = Math.hypot(b[0] - a[0], b[1] - a[1]);
        if (length > best) {
          best = length;
          angle = Math.atan2(b[1] - a[1], b[0] - a[0]);
        }
      }
    });
    var quarter = Math.PI / 2;
    var offset = angle - Math.round(angle / quarter) * quarter;
    return Math.abs(offset) < 0.5 * Math.PI / 180 ? 0 : offset;
  }

  function floorName(room) {
    return typeof room.floor === 'string' ? room.floor.trim() : '';
  }

  function floorKey(room) {
    if (typeof room.plan_group === 'string' && room.plan_group !== '') {
      return room.plan_group;
    }
    return floorName(room);
  }

  function selectedFloorLabel(floors) {
    var group = floors.filter(function (g) { return g.key === selectedFloor; })[0];
    return group ? floorLabel(group) : window.TourStrings.t('plan_floor_other');
  }

  function floorLabel(group) {
    var name = group.name === '' ? window.TourStrings.t('plan_floor_other') : group.name;
    return group.repeat > 1 ? name + ' (' + group.repeat + ')' : name;
  }

  function floorRank(name) {
    var n = name.toLowerCase();
    if (n === '') return 1000;
    if (/attic|zolder|roof|dak|loft/.test(n)) return 100;
    if (/basement|kelder|cellar|souterrain/.test(n)) return -10;
    if (/ground|begane|gelijkvloers/.test(n) || n === 'bg') return 0;
    var digits = n.match(/\d+/);
    if (digits) return parseInt(digits[0], 10);
    var ordinals = [['first', 1], ['eerste', 1], ['second', 2], ['tweede', 2], ['third', 3], ['derde', 3], ['fourth', 4], ['vierde', 4]];
    for (var i = 0; i < ordinals.length; i++) {
      if (n.indexOf(ordinals[i][0]) !== -1) return ordinals[i][1];
    }
    return 5;
  }

  function floorGroups(placed) {
    var groups = [];
    placed.forEach(function (item, order) {
      var key = floorKey(item.room);
      var existing = groups.filter(function (g) { return g.key === key; })[0];
      if (existing) {
        existing.rooms += 1;
        existing.areaM2 += roomAreaM2(item);
        return;
      }
      var name = floorName(item.room);
      groups.push({ key: key, name: name, rank: floorRank(name), order: order, rooms: 1, areaM2: roomAreaM2(item) });
    });
    var seen = {};
    groups.forEach(function (group) {
      var nameKey = group.name.toLowerCase();
      seen[nameKey] = (seen[nameKey] || 0) + 1;
      group.repeat = seen[nameKey];
    });
    groups.sort(function (a, b) {
      return a.rank - b.rank || a.order - b.order;
    });
    return groups;
  }

  function defaultFloorKey(floors) {
    var best = floors[0];
    floors.forEach(function (group) {
      if (group.rank >= 0 && group.rank < 1000 && (best.rank < 0 || best.rank >= 1000 || group.rank < best.rank)) {
        best = group;
      }
    });
    return best.key;
  }

  function buildFloorRow(floors, onPick) {
    var row = document.createElement('div');
    row.className = 'tour-plan-floors';
    row.setAttribute('role', 'tablist');
    row.setAttribute('aria-label', window.TourStrings.t('plan_floors_aria'));
    floors.forEach(function (group) {
      var chip = document.createElement('button');
      chip.type = 'button';
      chip.className = 'tour-plan-floor-chip' + (group.key === selectedFloor ? ' is-active' : '');
      chip.setAttribute('role', 'tab');
      chip.setAttribute('aria-selected', group.key === selectedFloor ? 'true' : 'false');
      chip.textContent = floorLabel(group);
      chip.addEventListener('click', function () {
        if (group.key !== selectedFloor) onPick(group.key);
      });
      row.appendChild(chip);
    });
    return row;
  }

  function fitPlan(planW, planH, innerW, innerH) {
    var straight = Math.min(innerW / planW, innerH / planH);
    var turned = Math.min(innerW / planH, innerH / planW);
    if (turned > straight * ROTATE_GAIN) {
      return { scale: turned, rotated: true };
    }
    return { scale: straight, rotated: false };
  }

  function polygonArea(points) {
    var sum = 0;
    for (var i = 0; i < points.length; i++) {
      var a = points[i];
      var b = points[(i + 1) % points.length];
      sum += a[0] * b[1] - b[0] * a[1];
    }
    return Math.abs(sum) / 2;
  }

  function roomAreaM2(item) {
    var stored = Number(item.room && item.room.floor_area_m2);
    if (isFinite(stored) && stored > 0) {
      return stored;
    }
    return item.points.length >= 3 ? polygonArea(item.points) : 0;
  }

  function formatArea(value) {
    var text = value.toFixed(1);
    if (window.TourStrings.lang === 'nl') {
      text = text.replace('.', ',');
    }
    return text + ' m\u00b2';
  }

  function formatMeters(value) {
    var text = value.toFixed(2);
    if (window.TourStrings.lang === 'nl') {
      text = text.replace('.', ',');
    }
    return text + ' m';
  }

  function wallRuns(pointsPx, pointsM) {
    var n = pointsPx.length;
    var runs = [];
    for (var i = 0; i < n; i++) {
      var a = pointsPx[i];
      var b = pointsPx[(i + 1) % n];
      var am = pointsM[i];
      var bm = pointsM[(i + 1) % n];
      var lengthM = Math.hypot(bm[0] - am[0], bm[1] - am[1]);
      if (lengthM < 1e-3) {
        continue;
      }
      var angle = Math.atan2(b[1] - a[1], b[0] - a[0]);
      var last = runs[runs.length - 1];
      if (last && Math.abs(angleDelta(last.angle, angle)) < COLLINEAR_DEG * Math.PI / 180) {
        last.b = b;
        last.lengthM += lengthM;
        continue;
      }
      runs.push({ a: a, b: b, angle: angle, lengthM: lengthM });
    }
    if (runs.length > 1) {
      var first = runs[0];
      var tail = runs[runs.length - 1];
      if (tail.b === first.a && Math.abs(angleDelta(tail.angle, first.angle)) < COLLINEAR_DEG * Math.PI / 180) {
        first.a = tail.a;
        first.lengthM += tail.lengthM;
        runs.pop();
      }
    }
    return runs;
  }

  function angleDelta(a, b) {
    var d = b - a;
    while (d > Math.PI) d -= 2 * Math.PI;
    while (d < -Math.PI) d += 2 * Math.PI;
    return d;
  }

  function clusterMarkers(markers) {
    var clusters = [];
    markers.forEach(function (marker) {
      var target = null;
      for (var i = 0; i < clusters.length; i++) {
        var c = clusters[i];
        if (c.roomIndex === marker.roomIndex && Math.hypot(c.seedX - marker.x, c.seedY - marker.y) <= CLUSTER_DISTANCE_PX) {
          target = c;
          break;
        }
      }
      if (!target) {
        clusters.push({ roomIndex: marker.roomIndex, label: marker.label, seedX: marker.x, seedY: marker.y, x: marker.x, y: marker.y, sumX: marker.x, sumY: marker.y, photoIndexes: [marker.photoIndex] });
        return;
      }
      target.photoIndexes.push(marker.photoIndex);
      target.sumX += marker.x;
      target.sumY += marker.y;
      target.x = target.sumX / target.photoIndexes.length;
      target.y = target.sumY / target.photoIndexes.length;
    });
    return clusters;
  }

  function renderMinimap(container, rooms, activeRoomId, activePhotoIndex) {
    while (container.firstChild) {
      container.removeChild(container.firstChild);
    }
    var placed = placedRooms(rooms);
    if (placed.length === 0) {
      return false;
    }
    var svg = document.createElementNS(NS, 'svg');
    svg.setAttribute('role', 'img');
    svg.setAttribute('aria-label', window.TourStrings.t('minimap_aria'));
    var rect = container.getBoundingClientRect();
    var w = Math.max(rect.width || 130, 60);
    var h = Math.max(rect.height || 96, 60);
    var bounds = boundsOf(placed);
    var planW = Math.max(bounds.maxX - bounds.minX, 0.1);
    var planH = Math.max(bounds.maxZ - bounds.minZ, 0.1);
    var scale = Math.min((w - 8) / planW, (h - 8) / planH);
    function toPx(point) {
      return [
        (point[0] - bounds.minX) * scale + 4,
        (point[1] - bounds.minZ) * scale + 4
      ];
    }
    svg.setAttribute('viewBox', '0 0 ' + w + ' ' + h);
    placed.forEach(function (item) {
      var pts = item.points.map(function (p) {
        var q = toPx(p);
        return q[0].toFixed(1) + ',' + q[1].toFixed(1);
      }).join(' ');
      var poly = document.createElementNS(NS, 'polygon');
      poly.setAttribute('points', pts);
      poly.classList.add('tour-minimap-room');
      if (item.room.room_id === activeRoomId) {
        poly.classList.add('is-active');
      }
      svg.appendChild(poly);
    });
    var active = placed.filter(function (item) {
      return item.room.room_id === activeRoomId;
    })[0];
    if (active) {
      var cx = 0, cz = 0;
      active.points.forEach(function (p) { cx += p[0]; cz += p[1]; });
      cx /= active.points.length;
      cz /= active.points.length;
      var activePhotos = Array.isArray(active.room.photos) ? active.room.photos : [];
      var activePhoto = activePhotos[activePhotoIndex];
      var activePos = activePhoto && Array.isArray(activePhoto.position_m) ? activePhoto.position_m : null;
      if (activePos && activePos.length >= 2) {
        var activeAt = active.place(activePos);
        var px = activeAt[0];
        var pz = activeAt[1];
        if (isFinite(px) && isFinite(pz)) {
          cx = px;
          cz = pz;
        }
      }
      var dot = toPx([cx, cz]);
      var circle = document.createElementNS(NS, 'circle');
      circle.setAttribute('cx', dot[0].toFixed(1));
      circle.setAttribute('cy', dot[1].toFixed(1));
      circle.setAttribute('r', '2.5');
      circle.classList.add('tour-minimap-dot');
      svg.appendChild(circle);
    }
    container.appendChild(svg);
    return true;
  }

  function farOutside(point, room) {
    var m = window.TourDollhouseMath;
    return !!(m && m.distanceOutside && m.distanceOutside(point, room.outline_m) > m.OUTSIDE_TOLERANCE_M);
  }

  function capturedStands(room) {
    var photos = Array.isArray(room.photos) ? room.photos : [];
    var stands = Array.isArray(room.stands) ? room.stands : [];
    var ids = {};
    photos.forEach(function (photo) {
      if (typeof photo.stand_id === 'string' && photo.stand_id !== '') ids[photo.stand_id] = true;
    });
    return stands.filter(function (stand) {
      return stand && ids[stand.stand_id] === true && Array.isArray(stand.center_m) && stand.center_m.length >= 2
        && isFinite(Number(stand.center_m[0])) && isFinite(Number(stand.center_m[1]))
        && !farOutside(stand.center_m, room);
    });
  }

  function renderStandMarkers(svg, placed, toPx, onStandTap) {
    var covered = {};
    var group = document.createElementNS(NS, 'g');
    group.classList.add('tour-plan-photo-markers');
    placed.forEach(function (item) {
      capturedStands(item.room).forEach(function (stand, standIndex) {
        (stand.photo_ids || []).forEach(function (id) { covered[id] = true; });
        var px = toPx(item.place(stand.center_m));
        var label = window.TourStrings.t('plan_stand_spot', { number: standIndex + 1 });
        var node = document.createElementNS(NS, 'g');
        node.classList.add('tour-plan-stand');
        node.setAttribute('tabindex', '0');
        node.setAttribute('role', 'button');
        node.setAttribute('aria-label', (item.room.label ? item.room.label + ' ' : '') + label);
        node.setAttribute('data-room-index', String(item.index));
        node.setAttribute('data-stand-id', String(stand.stand_id));
        var title = document.createElementNS(NS, 'title');
        title.textContent = label;
        node.appendChild(title);
        var hit = document.createElementNS(NS, 'circle');
        hit.setAttribute('cx', px[0].toFixed(1));
        hit.setAttribute('cy', px[1].toFixed(1));
        hit.setAttribute('r', String(HIT_RADIUS_PX));
        hit.classList.add('tour-plan-photo-hit');
        node.appendChild(hit);
        var ring = document.createElementNS(NS, 'circle');
        ring.setAttribute('cx', px[0].toFixed(1));
        ring.setAttribute('cy', px[1].toFixed(1));
        ring.setAttribute('r', String(STAND_RADIUS_PX));
        ring.classList.add('tour-plan-stand-ring');
        node.appendChild(ring);
        var text = document.createElementNS(NS, 'text');
        text.setAttribute('x', px[0].toFixed(1));
        text.setAttribute('y', px[1].toFixed(1));
        text.setAttribute('text-anchor', 'middle');
        text.setAttribute('dominant-baseline', 'central');
        text.classList.add('tour-plan-stand-number');
        text.textContent = String(standIndex + 1);
        node.appendChild(text);
        (function (roomIndex, standId) {
          node.addEventListener('click', function (event) {
            event.stopPropagation();
            onStandTap(roomIndex, standId);
          });
          node.addEventListener('keydown', function (event) {
            if (event.key === 'Enter' || event.key === ' ') {
              event.preventDefault();
              event.stopPropagation();
              onStandTap(roomIndex, standId);
            }
          });
        })(item.index, stand.stand_id);
        group.appendChild(node);
      });
    });
    if (group.firstChild) svg.appendChild(group);
    return covered;
  }

  function renderPhotoMarkers(svg, placed, toPx, onPhotoTap, skipIds) {
    var group = document.createElementNS(NS, 'g');
    group.classList.add('tour-plan-photo-markers');
    var markers = [];
    placed.forEach(function (item) {
      var photos = Array.isArray(item.room.photos) ? item.room.photos : [];
      photos.forEach(function (photo, photoIndex) {
        if (skipIds && skipIds[photo.photo_id] === true) {
          return;
        }
        var pos = Array.isArray(photo.position_m) ? photo.position_m : null;
        if (!pos || pos.length < 2) {
          return;
        }
        var world = item.place(pos);
        var wx = world[0];
        var wz = world[1];
        if (!isFinite(wx) || !isFinite(wz) || farOutside(pos, item.room)) {
          return;
        }
        var px = toPx([wx, wz]);
        markers.push({ roomIndex: item.index, label: item.room.label || '', photoIndex: photoIndex, x: px[0], y: px[1] });
      });
    });
    if (markers.length === 0) {
      return;
    }
    clusterMarkers(markers).forEach(function (cluster) {
      var count = cluster.photoIndexes.length;
      var firstPhoto = Math.min.apply(null, cluster.photoIndexes);
      var node = document.createElementNS(NS, 'g');
      node.classList.add('tour-plan-photo-cluster');
      node.setAttribute('tabindex', '0');
      node.setAttribute('role', 'button');
      node.setAttribute('aria-label', count > 1
        ? cluster.label + ' ' + window.TourStrings.t('plan_photo_cluster', { count: count })
        : cluster.label + ' photo ' + (firstPhoto + 1));
      node.setAttribute('data-room-index', String(cluster.roomIndex));
      node.setAttribute('data-photo-index', String(firstPhoto));
      node.setAttribute('data-photo-count', String(count));
      var hit = document.createElementNS(NS, 'circle');
      hit.setAttribute('cx', cluster.x.toFixed(1));
      hit.setAttribute('cy', cluster.y.toFixed(1));
      hit.setAttribute('r', String(HIT_RADIUS_PX));
      hit.classList.add('tour-plan-photo-hit');
      node.appendChild(hit);
      var marker = document.createElementNS(NS, 'circle');
      marker.setAttribute('cx', cluster.x.toFixed(1));
      marker.setAttribute('cy', cluster.y.toFixed(1));
      marker.setAttribute('r', String(count > 1 ? CLUSTER_RADIUS_PX : MARKER_RADIUS_PX));
      marker.classList.add('tour-plan-photo-marker');
      node.appendChild(marker);
      if (count > 1) {
        var badge = document.createElementNS(NS, 'text');
        badge.setAttribute('x', cluster.x.toFixed(1));
        badge.setAttribute('y', cluster.y.toFixed(1));
        badge.setAttribute('text-anchor', 'middle');
        badge.setAttribute('dominant-baseline', 'central');
        badge.classList.add('tour-plan-photo-count');
        badge.textContent = String(count);
        node.appendChild(badge);
      }
      (function (roomIndex, photoIdx) {
        node.addEventListener('click', function (event) {
          event.stopPropagation();
          onPhotoTap(roomIndex, photoIdx);
        });
        node.addEventListener('keydown', function (event) {
          if (event.key === 'Enter' || event.key === ' ') {
            event.preventDefault();
            event.stopPropagation();
            onPhotoTap(roomIndex, photoIdx);
          }
        });
      })(cluster.roomIndex, firstPhoto);
      group.appendChild(node);
    });
    svg.appendChild(group);
  }

  window.TourPlan = {
    renderPlan: renderPlan,
    hasPlan: hasPlan,
    totalText: totalText,
    placedRooms: placedRooms,
    boundsOf: boundsOf,
    fitPlan: fitPlan,
    floorGroups: floorGroups,
    alignmentAngle: alignmentAngle,
    wallRuns: wallRuns,
    clusterMarkers: clusterMarkers,
    capturedStands: capturedStands,
    renderMinimap: renderMinimap
  };
})();
