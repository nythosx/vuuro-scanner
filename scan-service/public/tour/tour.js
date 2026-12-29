(function () {
  'use strict';

  var state = {
    sessionId: '',
    token: '',
    data: null,
    mode: 'plan',
    roomIndex: 0,
    photoIndex: 0,
    hasPhotos: false,
    hasDollhouse: false,
    hasModel: false,
    hasPlan: false,
    roomsWithPhotos: [],
    roomSequenceIndex: 0,
    isEmbed: false,
    modelStarted: false,
    features: null,
    walkthroughMode: 'photos',
    standId: null,
    standPhotoIndex: 0,
    guidedTourActive: false,
    guidedTourTimer: null,
    guidedTourQueue: [],
    guidedTourIndex: 0,
    showPlanImage: false
  };

  var els = {};

  function setupBackLink() {
    var link = document.getElementById('tour-back');
    if (!link) return;
    var fromHome = false;
    try {
      fromHome = window.self === window.top && window.sessionStorage.getItem('vuuroFromHome') === '1';
    } catch (err) {
      fromHome = false;
    }
    if (!fromHome) return;
    link.textContent = '← ' + window.TourStrings.t('back_home');
    link.hidden = false;
  }

  function boot() {
    els.viewport = document.getElementById('tour-viewport');
    setupBackLink();
    els.toolbar = document.getElementById('tour-toolbar');
    els.minimap = document.getElementById('tour-minimap');
    els.info = document.getElementById('tour-info');
    els.infoRoom = document.getElementById('tour-info-room');
    els.infoCounter = document.getElementById('tour-info-counter');
    els.roomNav = document.getElementById('tour-room-nav');
    els.roomSequence = document.getElementById('tour-room-sequence');
    els.roomPrev = document.getElementById('tour-room-prev');
    els.roomNext = document.getElementById('tour-room-next');
    els.hint = document.getElementById('tour-hint');

    if (els.roomPrev) {
      els.roomPrev.addEventListener('click', function () { stepRoom(-1); });
    }
    if (els.roomNext) {
      els.roomNext.addEventListener('click', function () { stepRoom(1); });
    }

    state.isEmbed = readEmbed();
    if (state.isEmbed) {
      installEmbedChrome();
    }

    state.sessionId = readSessionId();
    state.token = readToken();

    if (!state.sessionId) {
      setStatus(window.TourStrings.t('invalid_url'), true);
      return;
    }
    if (!state.token) {
      setStatus(window.TourStrings.t('missing_token'), true);
      return;
    }
    els.toolbar.setAttribute('aria-label', window.TourStrings.t('tour_mode_aria'));
    var prevRoom = document.getElementById('tour-room-prev');
    var nextRoom = document.getElementById('tour-room-next');
    if (prevRoom) prevRoom.setAttribute('aria-label', window.TourStrings.t('prev_room_aria'));
    if (nextRoom) nextRoom.setAttribute('aria-label', window.TourStrings.t('next_room_aria'));

    window.TourRoute.onPop(function (parsed) {
      if (!state.data) {
        return;
      }
      stopGuidedTour();
      applyParsedUrl(parsed);
      render();
    });

    setStatus(window.TourStrings.t('loading_tour'), false);
    fetchTour(0);
  }

  function readSessionId() {
    var m = window.location.pathname.match(/^\/tour\/([^/?#]+)/);
    return m ? decodeURIComponent(m[1]) : '';
  }

  function readToken() {
    return new URLSearchParams(window.location.search).get('token') || '';
  }

  function readEmbed() {
    return new URLSearchParams(window.location.search).get('embed') === '1';
  }

  function readStartView() {
    var view = new URLSearchParams(window.location.search).get('view');
    return view === 'plan' || view === 'photos' || view === 'walkthrough' || view === 'dollhouse' || view === 'model' ? view : 'all';
  }

  function applyStartView() {
    var view = readStartView();
    var needsStand = view === 'walkthrough' || (view === 'all' && state.isEmbed);
    var target = needsStand ? firstStandFromCurrent() : null;
    var flags = {
      walkthrough: state.features && state.features.walkthrough === true,
      hasStand: target !== null,
      hasDollhouse: state.hasDollhouse,
      hasPhotos: state.hasPhotos,
      hasModel: state.hasModel
    };
    var chosen = window.TourStartView.pick(view, state.isEmbed, flags);
    if (chosen === 'model') {
      state.mode = 'model';
      return;
    }
    if (chosen === 'dollhouse') {
      state.mode = 'dollhouse';
      return;
    }
    if (chosen === 'walkthrough') {
      if (target) {
        state.mode = 'stand';
        state.walkthroughMode = 'stand';
        state.roomIndex = target.roomIndex;
        state.standId = target.standId;
      }
      return;
    }
    if (chosen === 'photos') {
      state.mode = 'photos';
      state.walkthroughMode = 'photos';
      state.roomIndex = state.roomsWithPhotos[0];
      state.roomSequenceIndex = 0;
      state.photoIndex = 0;
    }
  }

  function installEmbedChrome() {
    var brand = document.querySelector('.tour-brand');
    if (!brand || !brand.parentNode) return;
    var url = new URL(window.location.href);
    url.searchParams.delete('embed');
    var link = document.createElement('a');
    link.className = 'tour-popout';
    link.href = url.toString();
    link.target = '_blank';
    link.rel = 'noopener';
    link.setAttribute('aria-label', window.TourStrings.t('popout_full_tour'));
    link.textContent = window.TourStrings.t('popout_full_tour') + ' \u2197';
    brand.parentNode.replaceChild(link, brand);
  }

  function withToken(url) {
    var join = url.indexOf('?') === -1 ? '?' : '&';
    return url + join + 'token=' + encodeURIComponent(state.token);
  }

  function setStatus(text, isError) {
    clearNode(els.viewport);
    var p = document.createElement('p');
    p.className = 'tour-status' + (isError ? ' is-error' : '');
    p.textContent = text;
    els.viewport.appendChild(p);
  }

  function clearNode(node) {
    while (node.firstChild) {
      node.removeChild(node.firstChild);
    }
  }

  var TOUR_RETRY_DELAYS_MS = [1500, 4000];

  function TourLoadError(message, retryable) {
    this.message = message;
    this.retryable = retryable;
  }

  function showLoadFailure(message) {
    clearNode(els.viewport);
    var box = document.createElement('div');
    box.className = 'tour-status-box';
    var text = document.createElement('p');
    text.className = 'tour-status is-error';
    text.textContent = message;
    box.appendChild(text);
    var again = document.createElement('button');
    again.type = 'button';
    again.className = 'tour-status-retry';
    again.textContent = window.TourStrings.t('try_again');
    again.addEventListener('click', function () {
      window.removeEventListener('online', retryWhenOnline);
      setStatus(window.TourStrings.t('loading_tour'), false);
      fetchTour(0);
    });
    box.appendChild(again);
    els.viewport.appendChild(box);
  }

  function retryWhenOnline() {
    window.removeEventListener('online', retryWhenOnline);
    if (state.data) return;
    setStatus(window.TourStrings.t('loading_tour'), false);
    fetchTour(0);
  }

  function fetchTour(attempt) {
    attempt = attempt || 0;
    fetch('/scan-sessions/' + encodeURIComponent(state.sessionId) + '/tour.json?lang=' + encodeURIComponent(window.TourStrings.lang), {
      headers: { 'X-Scan-Access-Token': state.token }
    })
      .then(function (response) {
        if (response.status === 401) {
          throw new TourLoadError(window.TourStrings.t('link_expired'), false);
        }
        if (!response.ok) {
          throw new TourLoadError(window.TourStrings.t('server_http', { status: response.status }), response.status === 429 || response.status >= 500);
        }
        return response.json().catch(function () {
          throw new TourLoadError(window.TourStrings.t('load_failed'), true);
        });
      }, function () {
        throw new TourLoadError(window.TourStrings.t(navigator.onLine === false ? 'load_offline' : 'load_failed'), true);
      })
      .then(onLoaded)
      .catch(function (err) {
        var known = err instanceof TourLoadError;
        if (known && err.retryable && attempt < TOUR_RETRY_DELAYS_MS.length) {
          setTimeout(function () { fetchTour(attempt + 1); }, TOUR_RETRY_DELAYS_MS[attempt]);
          return;
        }
        if (!known || !err.retryable) {
          if (!known && window.console) console.error(err);
          setStatus(err && err.message ? err.message : window.TourStrings.t('load_failed'), true);
          return;
        }
        window.removeEventListener('online', retryWhenOnline);
        window.addEventListener('online', retryWhenOnline);
        showLoadFailure(err.message);
      });
  }

  function onLoaded(data) {
    var rawRooms = Array.isArray(data.rooms) ? data.rooms : [];
    state.data = {
      rooms: rawRooms,
      dollhouse_glb_url: data.dollhouse_glb_url || null,
      plan_image_url: typeof data.plan_image_url === 'string' && data.plan_image_url ? data.plan_image_url : null,
      lidar_model: data.lidar_model && typeof data.lidar_model.url === 'string' ? data.lidar_model : null,
      lidar_highlights: Array.isArray(data.lidar_highlights) ? data.lidar_highlights : []
    };
    state.features = data.features && typeof data.features === 'object' ? data.features : null;
    state.walkthroughMode = readWalkthroughMode();
    state.roomsWithPhotos = computeRoomsWithPhotos(rawRooms);
    state.hasPhotos = state.roomsWithPhotos.length > 0;
    state.hasModel = !!state.data.lidar_model;
    state.hasPlan = !!(state.data.lidar_model && typeof state.data.lidar_model.plan_url === 'string');
    state.hasDollhouse = state.hasPlan;
    state.mode = 'plan';
    state.roomIndex = 0;
    state.photoIndex = 0;
    state.roomSequenceIndex = 0;
    state.standPhotoIndex = 0;
    var parsedStart = window.TourRoute.parse(window.location.hash);
    applyParsedUrl(parsedStart);
    var startHash = window.location.hash;
    if (parsedStart.mode === window.TourRoute.MODES.PLAN && (startHash === '' || startHash === '#' || startHash === '#/')) {
      applyStartView();
    }
    window.TourRoute.replace(currentUrlState());
    render();
  }

  function readWalkthroughMode() {
    if (!(state.features && state.features.walkthrough === true)) {
      return 'photos';
    }
    try {
      var stored = localStorage.getItem('tour.walkthrough');
      if (stored === '0') return 'photos';
      if (stored === '1') return 'stand';
    } catch (err) {}
    return 'stand';
  }

  function persistWalkthroughMode(mode) {
    try {
      localStorage.setItem('tour.walkthrough', mode === 'stand' ? '1' : '0');
    } catch (err) {}
  }

  function computeRoomsWithPhotos(rooms) {
    var out = [];
    for (var i = 0; i < rooms.length; i++) {
      if (Array.isArray(rooms[i].photos) && rooms[i].photos.length > 0) {
        out.push(i);
      }
    }
    return out;
  }

  function applyParsedUrl(parsed) {
    if (parsed.mode === window.TourRoute.MODES.STAND && state.hasPhotos) {
      if (!(state.features && state.features.walkthrough === true)) {
        state.mode = 'plan';
        return;
      }
      for (var i = 0; i < state.data.rooms.length; i++) {
        var stands = state.data.rooms[i].stands || [];
        for (var j = 0; j < stands.length; j++) {
          if (stands[j].stand_id === parsed.standId) {
            state.mode = 'stand';
            state.roomIndex = i;
            state.standId = parsed.standId;
            state.walkthroughMode = 'stand';
            state.standPhotoIndex = parsed.photoIndex || 0;
            return;
          }
        }
      }
      state.mode = 'plan';
      return;
    }
    if (parsed.mode === window.TourRoute.MODES.PHOTOS && state.hasPhotos) {
      var roomIdx = parsed.roomIndex;
      if (state.roomsWithPhotos.indexOf(roomIdx) === -1) {
        roomIdx = state.roomsWithPhotos[0];
      }
      state.mode = 'photos';
      state.roomIndex = roomIdx;
      state.photoIndex = clampPhotoIndex(roomIdx, parsed.photoIndex);
      state.roomSequenceIndex = Math.max(0, state.roomsWithPhotos.indexOf(roomIdx));
      return;
    }
    if (parsed.mode === window.TourRoute.MODES.DOLLHOUSE && state.hasDollhouse) {
      state.mode = 'dollhouse';
      return;
    }
    if (parsed.mode === window.TourRoute.MODES.MODEL && state.hasModel) {
      state.mode = 'model';
      return;
    }
    state.mode = 'plan';
  }

  function clampPhotoIndex(roomIdx, idx) {
    var room = state.data.rooms[roomIdx];
    var len = room && Array.isArray(room.photos) ? room.photos.length : 0;
    if (len === 0) {
      return 0;
    }
    if (idx < 0) {
      return 0;
    }
    if (idx >= len) {
      return len - 1;
    }
    return idx;
  }

  function currentUrlState() {
    if (state.mode === 'photos') {
      return { mode: 'photos', roomIndex: state.roomIndex, photoIndex: state.photoIndex };
    }
    if (state.mode === 'stand') {
      return { mode: 'stand', standId: state.standId, photoIndex: state.standPhotoIndex || 0 };
    }
    if (state.mode === 'dollhouse') {
      return { mode: 'dollhouse' };
    }
    if (state.mode === 'model') {
      return { mode: 'model' };
    }
    return { mode: 'plan' };
  }

  function syncUrl(replace) {
    var s = currentUrlState();
    if (replace) {
      window.TourRoute.replace(s);
    } else {
      window.TourRoute.push(s);
    }
  }

  function render() {
    if (!state.data) {
      return;
    }
    renderMenu();
    renderViewport();
    renderChrome();
  }

  var GUIDED_TOUR_STEP_MS = 6000;
  var MODEL_SCRIPT_WAIT_MS = 45000;

  function guidedTourPlaySvg() {
    return '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M8 5v14l11-7z" fill="currentColor"/></svg>';
  }

  function guidedTourStopSvg() {
    return '<svg viewBox="0 0 24 24" aria-hidden="true"><rect x="6" y="6" width="12" height="12" rx="1" fill="currentColor"/></svg>';
  }

  function svgToolbarButton(svgHtml, label, active, onClick) {
    var btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'tour-stand-tool' + (active ? ' is-active' : '');
    btn.innerHTML = svgHtml;
    btn.setAttribute('aria-label', label);
    btn.setAttribute('aria-pressed', active ? 'true' : 'false');
    btn.setAttribute('data-tip', label);
    btn.addEventListener('click', onClick);
    return btn;
  }

  function guidedTourOrder() {
    var out = [];
    if (!state.data) {
      return out;
    }
    for (var i = 0; i < state.data.rooms.length; i++) {
      var stands = state.data.rooms[i].stands || [];
      for (var j = 0; j < stands.length; j++) {
        if ((stands[j].photo_ids || []).length < 2) {
          continue;
        }
        out.push({ roomIndex: i, standId: stands[j].stand_id });
      }
    }
    return out;
  }

  function guidedTourIndexOf(standId) {
    for (var i = 0; i < state.guidedTourQueue.length; i++) {
      if (state.guidedTourQueue[i].standId === standId) {
        return i;
      }
    }
    return -1;
  }

  function scheduleNextGuidedStep() {
    if (state.guidedTourTimer) {
      clearTimeout(state.guidedTourTimer);
      state.guidedTourTimer = null;
    }
    state.guidedTourTimer = setTimeout(function () {
      state.guidedTourTimer = null;
      if (!state.guidedTourActive) {
        return;
      }
      state.guidedTourIndex += 1;
      if (state.guidedTourIndex >= state.guidedTourQueue.length) {
        stopGuidedTour();
        render();
        return;
      }
      var next = state.guidedTourQueue[state.guidedTourIndex];
      state.roomIndex = next.roomIndex;
      state.standId = next.standId;
      state.standPhotoIndex = 0;
      state.mode = 'stand';
      state.walkthroughMode = 'stand';
      syncUrl(false);
      render();
      scheduleNextGuidedStep();
    }, GUIDED_TOUR_STEP_MS);
  }

  function startGuidedTour() {
    var order = guidedTourOrder();
    if (order.length < 2) {
      return;
    }
    state.guidedTourActive = true;
    state.guidedTourQueue = order;
    var currentIndex = guidedTourIndexOf(state.standId);
    if (currentIndex < 0) {
      state.guidedTourIndex = 0;
      var first = order[0];
      state.roomIndex = first.roomIndex;
      state.standId = first.standId;
      state.standPhotoIndex = 0;
      state.mode = 'stand';
      state.walkthroughMode = 'stand';
      syncUrl(false);
      render();
      scheduleNextGuidedStep();
      return;
    }
    state.guidedTourIndex = currentIndex;
    scheduleNextGuidedStep();
    render();
  }

  function stopGuidedTour() {
    if (!state.guidedTourActive && !state.guidedTourTimer) {
      return;
    }
    state.guidedTourActive = false;
    if (state.guidedTourTimer) {
      clearTimeout(state.guidedTourTimer);
      state.guidedTourTimer = null;
    }
  }

  function toggleGuidedTour() {
    if (state.guidedTourActive) {
      stopGuidedTour();
      render();
      return;
    }
    startGuidedTour();
  }

  function renderMenu() {
    var toolbar = els.toolbar;
    clearNode(toolbar);
    toolbar.hidden = false;
    var walkthrough = state.hasPhotos && state.features && state.features.walkthrough === true;
    if (state.hasPhotos) {
      var single = document.createElement('div');
      single.className = 'tour-stand-pill';
      single.appendChild(toolbarButton('photos', window.TourStrings.t('menu_photos'), state.mode === 'photos', function () {
        if (walkthrough) {
          enterWalkthroughMode('photos');
        } else {
          switchMode('photos');
        }
      }));
      toolbar.appendChild(single);
    }
    var modes = document.createElement('div');
    modes.className = 'tour-stand-pill';
    if (state.hasModel) {
      modes.appendChild(toolbarButton('model', window.TourStrings.t('menu_model'), state.mode === 'model', function () { switchMode('model'); }));
    }
    if (state.hasDollhouse) {
      modes.appendChild(toolbarButton('dollhouse', window.TourStrings.t('menu_dollhouse'), state.mode === 'dollhouse', function () { switchMode('dollhouse'); }));
    }
    modes.appendChild(toolbarButton('plan', window.TourStrings.t('menu_plan'), state.mode === 'plan', function () {
      if (inViewer() && window.TourModel.showDrawing()) {
        return;
      }
      switchMode('plan');
    }));
    if (inViewer()) {
      var current = modes.querySelector('[data-mode="' + state.mode + '"]');
      if (current) {
        current.addEventListener('click', function () {
          window.TourModel.overview();
        });
      }
    }
    if (walkthrough) {
      modes.appendChild(toolbarButton('walk', window.TourStandStrings.t('toggle_walkthrough'), state.mode === 'stand', function () { enterWalkthroughMode('stand'); }));
      var tourLabel = state.guidedTourActive ? window.TourStandStrings.t('tour_stop_label') : window.TourStandStrings.t('tour_play_label');
      var tourSvg = state.guidedTourActive ? guidedTourStopSvg() : guidedTourPlaySvg();
      modes.appendChild(svgToolbarButton(tourSvg, tourLabel, state.guidedTourActive, toggleGuidedTour));
    }
    toolbar.appendChild(modes);
  }

  function toolbarButton(icon, label, active, onClick) {
    var btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'tour-stand-tool' + (active ? ' is-active' : '');
    btn.innerHTML = window.TourStands.icons[icon];
    btn.setAttribute('aria-label', label);
    btn.setAttribute('aria-pressed', active ? 'true' : 'false');
    btn.setAttribute('data-mode', icon);
    btn.setAttribute('data-tip', label);
    if (!active) btn.addEventListener('click', onClick);
    return btn;
  }

  function enterWalkthroughMode(mode) {
    stopGuidedTour();
    state.walkthroughMode = mode;
    persistWalkthroughMode(mode);
    if (mode === 'stand') {
      var target = firstStandFromCurrent();
      if (target) {
        state.mode = 'stand';
        state.roomIndex = target.roomIndex;
        state.standId = target.standId;
        syncUrl(false);
        render();
        return;
      }
      state.mode = 'plan';
      syncUrl(false);
      render();
      return;
    }
    if (state.roomsWithPhotos.length > 0) {
      state.mode = 'photos';
      state.roomIndex = state.roomsWithPhotos[0];
      state.roomSequenceIndex = 0;
      state.photoIndex = 0;
      syncUrl(false);
      render();
    }
  }

  function firstStandFromCurrent() {
    if (!state.data) return null;
    var fallback = null;
    var multi = null;
    for (var i = 0; i < state.roomsWithPhotos.length; i++) {
      var roomIndex = state.roomsWithPhotos[i];
      var room = state.data.rooms[roomIndex];
      var stands = room.stands || [];
      var posed = {};
      (room.photos || []).forEach(function (photo) {
        if (Array.isArray(photo.camera_transform) && photo.camera_transform.length === 16) posed[photo.photo_id] = true;
      });
      for (var j = 0; j < stands.length; j++) {
        var ids = stands[j].photo_ids || [];
        var candidate = { roomIndex: roomIndex, standId: stands[j].stand_id };
        if (ids.length > 1 && ids.some(function (id) { return posed[id]; })) {
          return candidate;
        }
        if (ids.length > 1 && !multi) {
          multi = candidate;
        }
        if (!fallback) {
          fallback = candidate;
        }
      }
    }
    return multi || fallback;
  }

  function switchMode(mode) {
    if (mode === 'photos' && state.mode !== 'photos') {
      if (!state.hasPhotos) {
        return;
      }
      state.roomIndex = state.roomsWithPhotos[0];
      state.roomSequenceIndex = 0;
      state.photoIndex = 0;
    }
    if (mode === 'stand') {
      enterWalkthroughMode('stand');
      return;
    }
    if (mode === 'dollhouse' && !state.hasDollhouse) {
      return;
    }
    if (mode === 'model' && !state.hasModel) {
      return;
    }
    stopGuidedTour();
    state.mode = mode;
    syncUrl(false);
    render();
  }

  function renderViewport() {
    if (window.TourDollhouse && typeof window.TourDollhouse.stop === 'function') {
      window.TourDollhouse.stop();
    }
    if (window.TourStands && typeof window.TourStands.destroy === 'function') {
      window.TourStands.destroy();
    }
    if (window.TourModel) {
      window.TourModel.stop();
    }
    clearNode(els.viewport);
    if (state.mode === 'plan') {
      renderPlan();
    } else if (state.mode === 'photos') {
      renderPhotoTour();
    } else if (state.mode === 'stand') {
      renderStandView();
    } else if (state.mode === 'dollhouse') {
      renderDollhouse();
    } else if (state.mode === 'model') {
      renderModel();
    }
  }

  function renderModelStart() {
    var card = document.createElement('div');
    card.className = 'tour-model-start';
    var button = document.createElement('button');
    button.type = 'button';
    button.className = 'tour-model-start-button';
    button.textContent = window.TourStrings.t('model_start');
    button.addEventListener('click', function () {
      state.modelStarted = true;
      renderViewport();
    });
    var note = document.createElement('p');
    note.className = 'tour-model-start-note';
    note.textContent = window.TourStrings.t('model_start_note');
    card.appendChild(button);
    card.appendChild(note);
    els.viewport.appendChild(card);
  }

  function renderPlanModel() {
    var planUrl = state.data.lidar_model.plan_url;
    if (window.TourModel) {
      window.TourModel.renderPlan(els.viewport, planUrl, withToken, state.data.rooms, viewerOptions());
      return;
    }
    setStatus(window.TourStrings.t('loading_3d'), false);
    waitForModelScript('dollhouse', function () {
      window.TourModel.renderPlan(els.viewport, planUrl, withToken, state.data.rooms, viewerOptions());
    });
  }

  function waitForModelScript(mode, run) {
    var timer = window.setTimeout(function () {
      if (!window.TourModel && state.mode === mode) {
        setStatus(window.TourStrings.t('model_script_failed'), true);
      }
    }, MODEL_SCRIPT_WAIT_MS);
    window.addEventListener('tourmodelready', function () {
      window.clearTimeout(timer);
      if (state.mode === mode) {
        run();
      }
    }, { once: true });
  }

  function inViewer() {
    return (state.mode === 'model' || state.mode === 'dollhouse') && !!window.TourModel;
  }

  function viewerOptions() {
    return {
      highlights: state.data.lidar_highlights || [],
      onView: markModelView,
      renderDrawing: function (container) {
        return window.TourPlan.renderPlan(container, state.data.rooms, function (index) {
          window.TourModel.openRoom(index);
        }, function (roomIndex, photoIndex) {
          window.TourModel.openRoom(roomIndex, photoIndex);
        }, function (roomIndex) {
          window.TourModel.openRoom(roomIndex);
        });
      }
    };
  }

  function markModelView(view) {
    if (!inViewer() || !els.toolbar) {
      return;
    }
    [state.mode, 'plan'].forEach(function (name) {
      var btn = els.toolbar.querySelector('.tour-stand-pill [data-mode="' + name + '"]');
      if (!btn) {
        return;
      }
      var on = view === 'plan' ? name === 'plan' : name === state.mode;
      btn.classList.toggle('is-active', on);
      btn.setAttribute('aria-pressed', on ? 'true' : 'false');
    });
  }

  function renderModel() {
    if (state.isEmbed && !state.modelStarted) {
      renderModelStart();
      return;
    }
    var options = Object.assign(viewerOptions(), {
      enterRoom: typeof state.enterRoom === 'number' ? state.enterRoom : null
    });
    state.enterRoom = null;
    if (window.TourModel) {
      window.TourModel.render(els.viewport, state.data.lidar_model, withToken, state.data.rooms, options);
      return;
    }
    setStatus(window.TourStrings.t('loading_3d'), false);
    waitForModelScript('model', function () {
      window.TourModel.render(els.viewport, state.data.lidar_model, withToken, state.data.rooms, options);
    });
  }

  function renderStandView() {
    if (!window.TourStands || !state.data) {
      state.mode = 'plan';
      renderViewport();
      return;
    }
    var room = state.data.rooms[state.roomIndex];
    if (!room) {
      backToPlan();
      return;
    }
    var stands = room.stands || [];
    var currentStand = null;
    for (var i = 0; i < stands.length; i++) {
      if (stands[i].stand_id === state.standId) {
        currentStand = stands[i];
        break;
      }
    }
    if (!currentStand) {
      backToPlan();
      return;
    }
    var allStands = {};
    var allRooms = {};
    for (var k = 0; k < state.data.rooms.length; k++) {
      var r = state.data.rooms[k];
      allStands[r.room_id] = r.stands || [];
      allRooms[r.room_id] = r;
    }
    window.TourStands.render(els.viewport, currentStand, allStands, allRooms, {
      roomId: room.room_id,
      initialPhotoIndex: state.standPhotoIndex || 0,
      buildPhotoUrl: withToken,
      onDollhouse: state.hasDollhouse ? function () { switchMode('dollhouse'); } : null,
      onBackToPlan: backToPlan,
      onNavigate: function (nextStandId, nextRoomId) {
        state.standPhotoIndex = 0;
        stopGuidedTour();
        for (var m = 0; m < state.data.rooms.length; m++) {
          if (state.data.rooms[m].room_id === nextRoomId) {
            state.roomIndex = m;
            break;
          }
        }
        state.standId = nextStandId;
        state.mode = 'stand';
        syncUrl(false);
        render();
      }
    });
  }

  function walkthroughEnabled() {
    return state.hasPhotos && !!(state.features && state.features.walkthrough === true);
  }

  function standMaps() {
    var allStands = {};
    var allRooms = {};
    for (var k = 0; k < state.data.rooms.length; k++) {
      var r = state.data.rooms[k];
      allStands[r.room_id] = r.stands || [];
      allRooms[r.room_id] = r;
    }
    return { stands: allStands, rooms: allRooms };
  }

  function roomIndexById(roomId) {
    for (var m = 0; m < state.data.rooms.length; m++) {
      if (state.data.rooms[m].room_id === roomId) {
        return m;
      }
    }
    return -1;
  }

  function goToStand(standId, roomId) {
    stopGuidedTour();
    var index = roomIndexById(roomId);
    if (index < 0) {
      return;
    }
    state.roomIndex = index;
    state.standId = standId;
    state.standPhotoIndex = 0;
    state.mode = 'stand';
    state.walkthroughMode = 'stand';
    syncUrl(false);
    render();
  }

  function renderReel(app) {
    var old = document.getElementById('tour-reel');
    if (old && old.parentNode) {
      old.parentNode.removeChild(old);
    }
    var overview = state.mode === 'dollhouse' || state.mode === 'plan' || state.mode === 'model';
    if (!overview || state.isEmbed || !window.TourStands || typeof window.TourStands.buildReel !== 'function') {
      app.classList.remove('has-reel');
      return;
    }
    var maps = standMaps();
    var withStrip = state.mode !== 'model' && walkthroughEnabled() && window.TourStands.standCount(maps.stands) > 0;
    app.classList.toggle('has-reel', withStrip);
    var reel = document.createElement('div');
    reel.id = 'tour-reel';
    reel.className = 'tour-reel';
    var bar = document.createElement('div');
    bar.className = 'tour-stand-toolbar';
    var tools = document.createElement('div');
    tools.className = 'tour-stand-tools';
    window.TourStands.appendShareTools(tools);
    bar.appendChild(tools);
    reel.appendChild(bar);
    if (withStrip) {
      reel.appendChild(window.TourStands.buildReel({
        rooms: maps.rooms,
        stands: maps.stands,
        active: state.mode,
        buildPhotoUrl: withToken,
        onDollhouse: state.hasDollhouse ? function () { switchMode('dollhouse'); } : null,
        onPlan: function () { switchMode('plan'); },
        onNavigate: goToStand
      }));
    }
    app.appendChild(reel);
  }

  function showHint(text) {
    if (!els.hint) {
      return;
    }
    if (els.hint.textContent === text && !els.hint.hidden) {
      return;
    }
    els.hint.textContent = text;
    els.hint.hidden = false;
    els.hint.classList.remove('is-playing');
    void els.hint.offsetWidth;
    els.hint.classList.add('is-playing');
  }

  function renderChrome() {
    var app = document.getElementById('tour-app');
    if (app) {
      app.classList.toggle('is-stand', state.mode === 'stand');
      app.setAttribute('data-mode', state.mode);
      renderReel(app);
    }
    if (state.mode === 'stand') {
      showHint(window.TourStandStrings.t('hint_stand'));
    } else if (state.mode === 'plan' && walkthroughEnabled()) {
      showHint(window.TourStandStrings.t('hint_plan_walk'));
    } else {
      var hintKey = state.mode === 'photos' ? 'hint_photos' : state.mode === 'dollhouse' ? 'hint_model' : state.mode === 'model' ? 'hint_model_walk' : (state.hasModel && !state.hasPhotos ? 'hint_plan_enter' : 'hint_plan');
      showHint(window.TourStrings.t(hintKey));
    }
    els.minimap.hidden = state.mode !== 'photos';
    els.info.hidden = state.mode !== 'photos';
    var showRoomNav = state.mode === 'photos' && state.roomsWithPhotos.length > 1;
    if (els.roomNav) {
      els.roomNav.hidden = !showRoomNav;
    }
    if (state.mode === 'photos') {
      var activeRoom = state.data.rooms[state.roomIndex];
      if (activeRoom && els.minimap) {
        els.minimap.hidden = false;
        window.TourPlan.renderMinimap(els.minimap, state.data.rooms, activeRoom.room_id, state.photoIndex);
      }
    } else if (els.minimap && state.mode !== 'stand') {
      els.minimap.hidden = true;
    }
    if (state.mode !== 'photos') {
      return;
    }
    var room = state.data.rooms[state.roomIndex];
    if (!room) {
      return;
    }
    els.infoRoom.textContent = room.label || '';
    var photos = Array.isArray(room.photos) ? room.photos : [];
    els.infoCounter.textContent = photos.length === 0
      ? '0 / 0'
      : (state.photoIndex + 1) + ' / ' + photos.length;
    if (showRoomNav && els.roomSequence) {
      els.roomSequence.textContent = (state.roomSequenceIndex + 1) + ' / ' + state.roomsWithPhotos.length;
    }
  }

  function planViewButton(label, onTap) {
    var button = document.createElement('button');
    button.type = 'button';
    button.className = 'tour-plan-view-toggle';
    button.textContent = label;
    button.addEventListener('click', onTap);
    return button;
  }

  function renderPlanImage(onFailed) {
    clearNode(els.viewport);
    var frame = document.createElement('div');
    frame.className = 'tour-plan-image';
    var image = document.createElement('img');
    image.alt = window.TourStrings.t('plan_image_alt');
    image.decoding = 'async';
    image.addEventListener('error', onFailed);
    image.addEventListener('click', function () {
      frame.classList.toggle('is-zoomed');
    });
    image.src = withToken(state.data.plan_image_url);
    frame.appendChild(image);
    els.viewport.appendChild(frame);
  }

  function renderPlan() {
    if (state.showPlanImage && state.data.plan_image_url) {
      renderPlanImage(function () {
        state.showPlanImage = false;
        clearNode(els.viewport);
        renderDrawnPlan();
      });
      if (window.TourPlan.hasPlan(state.data.rooms)) {
        els.viewport.appendChild(planViewButton(window.TourStrings.t('plan_drawn_button'), function () {
          state.showPlanImage = false;
          clearNode(els.viewport);
          renderPlan();
        }));
      }
      return;
    }
    renderDrawnPlan();
  }

  function renderDrawnPlan() {
    var drew = window.TourPlan.renderPlan(els.viewport, state.data.rooms, openRoom, openPhoto, openStand);
    if (!drew) {
      if (state.data.plan_image_url) {
        renderPlanImage(function () {
          clearNode(els.viewport);
          setStatus(window.TourStrings.t('no_rooms'), false);
        });
        return;
      }
      setStatus(window.TourStrings.t('no_rooms'), false);
      return;
    }
    if (state.data.plan_image_url) {
      els.viewport.appendChild(planViewButton(window.TourStrings.t('plan_image_button'), function () {
        state.showPlanImage = true;
        clearNode(els.viewport);
        renderPlan();
      }));
    }
  }

  function openRoom(index) {
    var room = state.data.rooms[index];
    if (!room) {
      return;
    }
    if (!Array.isArray(room.photos) || room.photos.length === 0) {
      if (state.hasModel) {
        state.enterRoom = index;
        state.modelStarted = true;
        switchMode('model');
      }
      return;
    }
    if (state.walkthroughMode === 'stand' && state.features && state.features.walkthrough === true) {
      var stands = room.stands || [];
      if (stands.length > 0) {
        state.roomIndex = index;
        state.standId = stands[0].stand_id;
        state.standPhotoIndex = 0;
        state.mode = 'stand';
        syncUrl(false);
        render();
        return;
      }
    }
    state.roomIndex = index;
    state.roomSequenceIndex = Math.max(0, state.roomsWithPhotos.indexOf(index));
    state.photoIndex = 0;
    state.mode = 'photos';
    syncUrl(false);
    render();
  }

  function openStand(roomIndex, standId) {
    var room = state.data.rooms[roomIndex];
    if (!room) {
      return;
    }
    var stands = Array.isArray(room.stands) ? room.stands : [];
    var stand = null;
    for (var i = 0; i < stands.length; i++) {
      if (stands[i].stand_id === standId) {
        stand = stands[i];
        break;
      }
    }
    if (!stand) {
      return;
    }
    if (state.features && state.features.walkthrough === true && (stand.photo_ids || []).length > 1) {
      stopGuidedTour();
      state.walkthroughMode = 'stand';
      state.roomIndex = roomIndex;
      state.standId = standId;
      state.standPhotoIndex = 0;
      state.mode = 'stand';
      syncUrl(false);
      render();
      return;
    }
    var photos = Array.isArray(room.photos) ? room.photos : [];
    var first = (stand.photo_ids || [])[0];
    for (var p = 0; p < photos.length; p++) {
      if (photos[p].photo_id === first) {
        openPhoto(roomIndex, p);
        return;
      }
    }
  }

  function openPhoto(roomIndex, photoIndex) {
    var room = state.data.rooms[roomIndex];
    if (!room) {
      return;
    }
    var photos = Array.isArray(room.photos) ? room.photos : [];
    if (photos.length === 0) {
      return;
    }
    state.roomIndex = roomIndex;
    state.roomSequenceIndex = Math.max(0, state.roomsWithPhotos.indexOf(roomIndex));
    state.photoIndex = clampPhotoIndex(roomIndex, photoIndex);
    state.mode = 'photos';
    syncUrl(false);
    render();
  }

  function renderPhotoTour() {
    var room = state.data.rooms[state.roomIndex];
    if (!room) {
      backToPlan();
      return;
    }
    window.TourPhoto.render(els.viewport, room, state.photoIndex, {
      buildPhotoUrl: withToken,
      onPrev: function () { stepPhoto(-1); },
      onNext: function () { stepPhoto(1); },
      onSelect: function (index) { setPhoto(index); },
      onClose: backToPlan,
      onBackToPlan: backToPlan
    });
  }

  function stepPhoto(delta) {
    var room = state.data.rooms[state.roomIndex];
    if (!room) {
      return;
    }
    var photos = Array.isArray(room.photos) ? room.photos : [];
    if (photos.length === 0) {
      return;
    }
    state.photoIndex = (state.photoIndex + delta + photos.length) % photos.length;
    syncUrl(true);
    render();
  }

  function setPhoto(index) {
    var room = state.data.rooms[state.roomIndex];
    var photos = room && Array.isArray(room.photos) ? room.photos : [];
    if (index < 0 || index >= photos.length || index === state.photoIndex) {
      return;
    }
    state.photoIndex = index;
    syncUrl(true);
    render();
  }

  function stepRoom(delta) {
    if (state.roomsWithPhotos.length < 2) {
      return;
    }
    var len = state.roomsWithPhotos.length;
    var next = (state.roomSequenceIndex + delta + len) % len;
    state.roomSequenceIndex = next;
    state.roomIndex = state.roomsWithPhotos[next];
    state.photoIndex = 0;
    state.mode = 'photos';
    syncUrl(false);
    render();
  }

  function backToPlan() {
    stopGuidedTour();
    state.mode = 'plan';
    syncUrl(false);
    render();
  }

  function renderDollhouse() {
    if (!state.hasPlan) {
      backToPlan();
      return;
    }
    renderPlanModel();
  }

  document.addEventListener('keydown', function (event) {
    if (state.mode !== 'photos') {
      return;
    }
    if (event.key === 'ArrowLeft') {
      stepPhoto(-1);
    } else if (event.key === 'ArrowRight') {
      stepPhoto(1);
    } else if (event.key === 'ArrowUp') {
      stepRoom(-1);
    } else if (event.key === 'ArrowDown') {
      stepRoom(1);
    } else if (event.key === 'Escape') {
      backToPlan();
    }
  });

  window.addEventListener('resize', function () {
    if (state.mode === 'plan' && state.data) {
      renderViewport();
    } else if (state.mode === 'stand' && window.TourStands && window.TourStands.relayout) {
      window.TourStands.relayout();
    }
  });

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', boot);
  } else {
    boot();
  }
})();
