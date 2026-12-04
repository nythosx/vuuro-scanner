(function () {
  'use strict';

  var SWIPE_MIN_PX = 48;
  var SWIPE_AXIS_RATIO = 1.4;

  function render(viewport, room, photoIndex, opts) {
    var options = opts || {};
    var photos = Array.isArray(room.photos) ? room.photos : [];
    if (photos.length === 0) {
      renderEmpty(viewport, options.onBackToPlan);
      return;
    }
    var idx = photoIndex;
    if (idx < 0 || idx >= photos.length) {
      idx = 0;
    }
    var build = options.buildPhotoUrl || function (u) { return u; };

    var stage = document.createElement('div');
    stage.className = 'tour-photo-stage';

    var img = document.createElement('img');
    img.className = 'tour-photo-image';
    img.alt = room.label || 'Tour photo';
    img.src = build(photos[idx].url);
    img.draggable = false;
    stage.appendChild(img);

    stage.appendChild(circleButton('tour-photo-close', '×', window.TourStrings.t('close_photo'), options.onClose));

    if (photos.length > 1) {
      stage.appendChild(circleButton('tour-photo-prev', '‹', window.TourStrings.t('prev_photo'), options.onPrev));
      stage.appendChild(circleButton('tour-photo-next', '›', window.TourStrings.t('next_photo'), options.onNext));

      var counter = document.createElement('div');
      counter.className = 'tour-photo-counter';
      counter.textContent = window.TourStrings.t('photo_counter', { n: idx + 1, total: photos.length });
      stage.appendChild(counter);

      stage.appendChild(thumbStrip(photos, idx, build, options.onSelect));
      attachSwipe(stage, options.onPrev, options.onNext);
      preload(photos, idx, build);
    }

    viewport.appendChild(stage);
  }

  function thumbStrip(photos, activeIdx, build, onSelect) {
    var strip = document.createElement('div');
    strip.className = 'tour-photo-thumbs';
    var activeBtn = null;
    photos.forEach(function (photo, i) {
      var btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'tour-photo-thumb' + (i === activeIdx ? ' is-active' : '');
      btn.setAttribute('aria-label', window.TourStrings.t('photo_thumb_aria', { n: i + 1 }));
      if (i === activeIdx) {
        btn.setAttribute('aria-current', 'true');
        activeBtn = btn;
      }
      var thumb = document.createElement('img');
      thumb.src = build(photo.url);
      thumb.alt = '';
      thumb.loading = 'lazy';
      thumb.decoding = 'async';
      thumb.draggable = false;
      btn.appendChild(thumb);
      btn.addEventListener('click', function () {
        if (typeof onSelect === 'function') {
          onSelect(i);
        }
      });
      strip.appendChild(btn);
    });
    if (activeBtn) {
      window.requestAnimationFrame(function () {
        var target = activeBtn.offsetLeft - (strip.clientWidth - activeBtn.offsetWidth) / 2;
        strip.scrollLeft = Math.max(0, target);
      });
    }
    return strip;
  }

  function attachSwipe(el, onPrev, onNext) {
    var startX = 0;
    var startY = 0;
    var tracking = false;
    el.addEventListener('touchstart', function (ev) {
      if (ev.touches.length !== 1 || ev.target.closest('.tour-photo-thumbs')) {
        tracking = false;
        return;
      }
      tracking = true;
      startX = ev.touches[0].clientX;
      startY = ev.touches[0].clientY;
    }, { passive: true });
    el.addEventListener('touchend', function (ev) {
      if (!tracking || ev.changedTouches.length === 0) {
        return;
      }
      tracking = false;
      var dx = ev.changedTouches[0].clientX - startX;
      var dy = ev.changedTouches[0].clientY - startY;
      if (Math.abs(dx) < SWIPE_MIN_PX || Math.abs(dx) < Math.abs(dy) * SWIPE_AXIS_RATIO) {
        return;
      }
      if (dx < 0 && typeof onNext === 'function') {
        onNext();
      } else if (dx > 0 && typeof onPrev === 'function') {
        onPrev();
      }
    }, { passive: true });
    el.addEventListener('touchcancel', function () { tracking = false; }, { passive: true });
  }

  function preload(photos, idx, build) {
    [idx - 1, idx + 1].forEach(function (i) {
      var j = (i + photos.length) % photos.length;
      if (j !== idx) {
        var pre = new Image();
        pre.src = build(photos[j].url);
      }
    });
  }

  function renderEmpty(viewport, onBackToPlan) {
    var wrap = document.createElement('div');
    wrap.className = 'tour-empty-block';

    var p = document.createElement('p');
    p.textContent = window.TourStrings.t('no_photos');
    wrap.appendChild(p);

    var back = document.createElement('button');
    back.type = 'button';
    back.className = 'tour-btn tour-btn-primary';
    back.textContent = window.TourStrings.t('back_to_plan');
    back.addEventListener('click', onBackToPlan);
    wrap.appendChild(back);

    viewport.appendChild(wrap);
  }

  function circleButton(className, glyph, ariaLabel, onClick) {
    var btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'tour-circle ' + className;
    btn.textContent = glyph;
    btn.setAttribute('aria-label', ariaLabel);
    btn.addEventListener('click', onClick);
    return btn;
  }

  window.TourPhoto = { render: render };
})();
