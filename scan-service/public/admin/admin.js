'use strict';

const STORAGE_KEY = 'vuuro.scan.admin.key';

const state = {
  adminKey: '',
  currentSessionId: null,
  returnTo: null,
  planStyle: 'auto',
};

const PLAN_STYLES = [
  { value: 'auto', label: 'Automatic (per purpose)' },
  { value: 'funda', label: 'Listing plan' },
  { value: 'default', label: 'Full report' },
];

function planStyleQuery() {
  if (state.planStyle === 'funda') return '?style=funda';
  if (state.planStyle === 'auto') return '?style=auto';
  return '';
}

const VIEWS = ['loading', 'login', 'search', 'detail', 'imports', 'settings', 'storage'];

const RETENTION_PURPOSES = [
  { value: 'listing', label: 'Listing' },
  { value: 'check_in', label: 'Check-in' },
  { value: 'check_out', label: 'Check-out' },
  { value: 'renovation', label: 'Renovation' },
  { value: 'other', label: 'Other' },
];

const $ = (sel) => document.querySelector(sel);

const API_TIMEOUT_MS = 60000;
const activeBlobUrls = new Set();

function trackBlobUrl(url) {
  activeBlobUrls.add(url);
  return url;
}

function revokeBlobUrl(url) {
  if (url && activeBlobUrls.has(url)) {
    URL.revokeObjectURL(url);
    activeBlobUrls.delete(url);
  }
}

function revokeAllBlobUrls() {
  activeBlobUrls.forEach((url) => URL.revokeObjectURL(url));
  activeBlobUrls.clear();
}

function formatTimestamp(value) {
  if (!value) return '';
  const d = new Date(value);
  if (isNaN(d.getTime())) return String(value);
  return d.toLocaleString(undefined, {
    year: 'numeric',
    month: 'short',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
  });
}

function friendlyApiError(err) {
  const raw = err && err.message ? String(err.message) : 'Request failed.';
  const m = raw.match(/^HTTP (\d+):\s*([\s\S]*)$/);
  if (!m) return raw;
  const status = m[1];
  const body = m[2];
  try {
    const parsed = JSON.parse(body);
    if (parsed && typeof parsed.message === 'string' && parsed.message.length > 0) {
      return parsed.message;
    }
    if (parsed && typeof parsed.error === 'string' && parsed.error.length > 0) {
      return parsed.error.replace(/_/g, ' ');
    }
  } catch (e) {}
  return 'HTTP ' + status + ' - ' + (body || 'no details');
}

function escapeHtml(s) {
  if (s === null || s === undefined) return '';
  return String(s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

function networkError(err) {
  const error = new Error('Could not reach the Scan Service. Check that it is running and try again.');
  error.isNetwork = true;
  error.cause = err;
  return error;
}

function loadingHtml(text) {
  return '<div class="state"><span class="spinner" aria-hidden="true"></span><p>' + escapeHtml(text) + '</p></div>';
}

function emptyHtml(text) {
  return '<div class="state state-empty"><p>' + escapeHtml(text) + '</p></div>';
}

function renderError(container, message, retry) {
  if (!container) return;
  container.innerHTML = '<div class="state state-error" role="alert"><p>' + escapeHtml(message) + '</p>' +
    (retry ? '<button type="button" class="small retry-btn">Try again</button>' : '') + '</div>';
  if (retry) {
    container.querySelector('.retry-btn').addEventListener('click', retry);
  }
}

function wrapTable(html) {
  return '<div class="table-wrap">' + html + '</div>';
}

async function api(path, options) {
  const opts = options || {};
  const headers = Object.assign({}, opts.headers || {});
  headers['X-Admin-Api-Key'] = state.adminKey;

  const controller = new AbortController();
  const timeoutMs = opts.timeoutMs || API_TIMEOUT_MS;
  const timeoutId = setTimeout(() => controller.abort(), timeoutMs);

  let response;
  try {
    response = await fetch(path, Object.assign({}, opts, {
      headers,
      signal: controller.signal,
    }));
  } catch (err) {
    clearTimeout(timeoutId);
    if (err && err.name === 'AbortError') {
      const timeoutError = new Error(
        'Request timed out after ' + Math.round(timeoutMs / 1000) +
        ' seconds. The Scan Service may be busy or unreachable.'
      );
      timeoutError.isTimeout = true;
      throw timeoutError;
    }
    throw networkError(err);
  }
  clearTimeout(timeoutId);

  if (response.status === 401) {
    handleAuthFailure();
    throw new Error('Not authorized - admin key rejected');
  }
  if (!response.ok && !opts.allowNonOk) {
    const text = await response.text().catch(() => '');
    throw new Error('HTTP ' + response.status + ': ' + (text || response.statusText));
  }
  return response;
}

async function apiJson(path) {
  const response = await api(path);
  return response.json();
}

async function apiBlob(path) {
  const response = await api(path);
  return response.blob();
}

function handleAuthFailure() {
  sessionStorage.removeItem(STORAGE_KEY);
  state.adminKey = '';
  state.currentSessionId = null;
  recentIdentitiesLoaded = false;
  showLogin('Your admin key is no longer accepted. Please sign in again.');
}

function showView(name) {
  VIEWS.forEach((view) => {
    $('#view-' + view).classList.toggle('hidden', view !== name);
  });
  const signedIn = name !== 'login' && name !== 'loading';
  $('#topnav').classList.toggle('hidden', !signedIn);
  $('#signOutBtn').classList.toggle('hidden', !signedIn);
  if (signedIn) $('#keyStatus').textContent = 'Signed in';
  window.scrollTo(0, 0);
}

function showLogin(errorMessage) {
  showView('login');
  $('#keyStatus').textContent = 'Signed out';
  const errEl = $('#loginError');
  if (errorMessage) {
    errEl.textContent = errorMessage;
    errEl.classList.remove('hidden');
  } else {
    errEl.textContent = '';
    errEl.classList.add('hidden');
  }
}

function setTopnav(active) {
  document.querySelectorAll('.nav-btn').forEach((b) => {
    b.classList.toggle('active', b.getAttribute('data-nav') === active);
  });
}

function setUrl(query, push) {
  const url = '/admin' + (query ? '?' + query : '');
  if (location.pathname + location.search === url) return;
  if (push) history.pushState({}, '', url);
  else history.replaceState({}, '', url);
}

function showSearch(options) {
  const opts = options || {};
  showView('search');
  setTopnav('search');
  if (!opts.fromHistory) setUrl('', opts.push !== false);
  search();
}

let recentIdentitiesLoaded = false;

async function loadRecentIdentities() {
  if (recentIdentitiesLoaded) return;
  recentIdentitiesLoaded = true;
  try {
    const data = await apiJson('/admin/recent-identities');
    fillDatalist('recentPropertyIds', data.property_ids || []);
    fillDatalist('recentUnitIds', data.unit_ids || []);
    fillDatalist('recentOrganisationIds', data.organisation_ids || []);
  } catch (err) {
    recentIdentitiesLoaded = false;
  }
}

function fillDatalist(id, values) {
  const list = document.getElementById(id);
  if (!list) return;
  list.innerHTML = '';
  values.forEach((value) => {
    const opt = document.createElement('option');
    opt.value = value;
    list.appendChild(opt);
  });
}

function showDetail(returnTo) {
  state.returnTo = returnTo;
  showView('detail');
  setTopnav(returnTo);
  $('#backBtn').innerHTML = '&larr; ' + (returnTo === 'imports' ? 'Back to imports' : returnTo === 'storage' ? 'Back to storage' : 'Back to search');
}

function showImports(options) {
  const opts = options || {};
  showView('imports');
  setTopnav('imports');
  if (!opts.fromHistory) setUrl('view=imports', opts.push !== false);
  loadBuildConfig();
  loadImportsList();
}

function showSettings(options) {
  const opts = options || {};
  showView('settings');
  setTopnav('settings');
  if (!opts.fromHistory) setUrl('view=settings', opts.push !== false);
  loadSettings();
}

async function loadSettings() {
  const container = $('#settingsContent');
  container.innerHTML = loadingHtml('Loading settings…');
  try {
    renderSettings(await apiJson('/admin/settings'));
  } catch (err) {
    container.innerHTML = '<p class="error">Could not load settings: ' + escapeHtml(friendlyApiError(err)) + '</p>';
  }
}

let settingsLimits = { retention_days: { min: 1, max: 3650 }, tenant_grace_days: { min: 1, max: 90 }, area_change_m2: { min: 0.05, max: 20 }, area_change_percent: { min: 0.5, max: 100 } };

function settingsSourceNote(rule) {
  if (rule.source === 'env') return 'Set by the server config';
  if (rule.source === 'default') return 'Suggested default';
  return 'Set here';
}

let loadedSettings = null;

function renderSettings(data) {
  const container = $('#settingsContent');
  loadedSettings = data;
  if (data.limits) settingsLimits = data.limits;
  const dayLimits = settingsLimits.retention_days;
  const graceLimits = settingsLimits.tenant_grace_days;
  const comparison = data.comparison || { area_change_m2: 0.5, area_change_percent: 5 };
  const m2Limits = settingsLimits.area_change_m2 || { min: 0.05, max: 20 };
  const percentLimits = settingsLimits.area_change_percent || { min: 0.5, max: 100 };
  const rows = RETENTION_PURPOSES.map((p) => {
    const rule = data.retention[p.value];
    const reset = rule.source === 'admin'
      ? ' <button type="button" class="small ghost" data-retention-reset="' + p.value + '">' + (rule.server_config_days ? 'Use server config (' + escapeHtml(String(rule.server_config_days)) + ' days)' : 'Reset') + '</button>'
      : '';
    return '<tr>' +
      '<td>' + escapeHtml(p.label) + '</td>' +
      '<td><label class="switch"><input type="checkbox" data-retention-enabled="' + p.value + '"' + (rule.enabled ? ' checked' : '') + '> <span>' + (rule.enabled ? 'On' : 'Off') + '</span></label></td>' +
      '<td><input type="number" min="' + dayLimits.min + '" max="' + dayLimits.max + '" step="1" class="days-input" data-retention-days="' + p.value + '" value="' + escapeHtml(String(rule.days)) + '"> days</td>' +
      '<td class="muted">' + escapeHtml(settingsSourceNote(rule)) + reset + '</td>' +
    '</tr>';
  }).join('');
  const tenant = data.tenant_deletion;
  const planRows = RETENTION_PURPOSES.map((p) => {
    const current = (data.plan_style || {})[p.value] || 'listing';
    return '<tr>' +
      '<td>' + escapeHtml(p.label) + '</td>' +
      '<td><select data-plan-style="' + p.value + '">' +
        '<option value="listing"' + (current === 'listing' ? ' selected' : '') + '>Listing plan</option>' +
        '<option value="full"' + (current === 'full' ? ' selected' : '') + '>Full report</option>' +
      '</select></td>' +
    '</tr>';
  }).join('');
  container.innerHTML =
    '<h2>Default floor plan</h2>' +
    '<p class="muted">Used by every export set to Automatic: the app on Automatic, Automatic in this dashboard, and the .vuuroscan download. A change applies to the next export, also for existing scans. Listing plan is the clean Funda-style plan; Full report adds measurements, notes and missing items.</p>' +
    '<p class="muted">Plan settings changed on a phone (plan type, walk path, orientation, room colour, furniture) stay on that phone and never change these defaults or the plans shown here.</p>' +
    wrapTable('<table class="data-table settings-table"><thead><tr><th>Purpose</th><th>Plan</th></tr></thead><tbody>' + planRows + '</tbody></table>') +
    '<h2>Delete scans automatically</h2>' +
    '<p class="muted">When a purpose is on, scans of that purpose are deleted once they are older than the number of days set. Off means they are kept until the access link expires.</p>' +
    wrapTable('<table class="data-table settings-table"><thead><tr><th>Purpose</th><th>Auto-delete</th><th>After</th><th></th></tr></thead><tbody>' + rows + '</tbody></table>') +
    '<h2>Tenant deletion requests</h2>' +
    '<div class="settings-row"><label class="switch"><input type="checkbox" id="tenantDeletionEnabled"' + (tenant.enabled ? ' checked' : '') + '> <span>Tenants can ask for a scan to be deleted from the app</span></label></div>' +
    '<div class="settings-row"><label>Delete after <input type="number" min="' + graceLimits.min + '" max="' + graceLimits.max + '" step="1" class="days-input" id="tenantGraceDays" value="' + escapeHtml(String(tenant.grace_days)) + '"> days, unless the request is cancelled first</label></div>' +
    '<h2>Export language</h2>' +
    '<p class="muted">Used for PNG, SVG and PDF exports when the app does not say which language it uses, for example older app builds.</p>' +
    '<div class="settings-row"><label>Language <select id="exportLanguage">' +
      '<option value="en"' + ((data.export_language || 'en') === 'en' ? ' selected' : '') + '>English</option>' +
      '<option value="nl"' + (data.export_language === 'nl' ? ' selected' : '') + '>Nederlands</option>' +
    '</select></label></div>' +
    '<h2>Check-in vs check-out</h2>' +
    '<p class="muted">A room counts as changed when its indicative floor area differs by more than either value.</p>' +
    '<div class="settings-row"><label>More than <input type="number" min="' + m2Limits.min + '" max="' + m2Limits.max + '" step="0.05" class="days-input" id="areaChangeM2" value="' + escapeHtml(String(comparison.area_change_m2)) + '"> m&sup2;</label></div>' +
    '<div class="settings-row"><label>or more than <input type="number" min="' + percentLimits.min + '" max="' + percentLimits.max + '" step="0.5" class="days-input" id="areaChangePercent" value="' + escapeHtml(String(comparison.area_change_percent)) + '"> %</label></div>' +
    '<div class="actions">' +
      '<button id="saveSettingsBtn" class="primary" type="button">Save settings</button>' +
      '<button id="runRetentionBtn" class="ghost" type="button">Run clean-up now</button>' +
    '</div>' +
    '<p id="settingsMessage" class="hidden"></p>';

  container.querySelectorAll('input[type="checkbox"][data-retention-enabled]').forEach((box) => {
    box.addEventListener('change', () => {
      box.nextElementSibling.textContent = box.checked ? 'On' : 'Off';
    });
  });
  container.querySelectorAll('[data-retention-reset]').forEach((btn) => {
    btn.addEventListener('click', () => resetRetention(btn.getAttribute('data-retention-reset')));
  });
  $('#saveSettingsBtn').addEventListener('click', saveSettings);
  $('#runRetentionBtn').addEventListener('click', runRetentionNow);
}

function settingsMessage(text, isError) {
  const el = $('#settingsMessage');
  if (!el) return;
  el.textContent = text;
  el.className = isError ? 'error' : 'muted';
}

function readNumber(input, min, max, label) {
  const value = Number(input.value);
  if (input.value.trim() === '' || !Number.isFinite(value) || value < min || value > max) {
    input.focus();
    throw new Error(label + ' must be a number from ' + min + ' to ' + max + '.');
  }
  return value;
}

function readWholeNumber(input, min, max, label) {
  const value = Number(input.value);
  if (!Number.isInteger(value) || value < min || value > max) {
    input.focus();
    throw new Error(label + ' must be a whole number from ' + min + ' to ' + max + '.');
  }
  return value;
}

async function postSettings(payload) {
  const response = await api('/admin/settings', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(payload),
  });
  return response.json();
}

async function resetRetention(purpose) {
  const retention = {};
  retention[purpose] = null;
  try {
    renderSettings(await postSettings({ retention }));
    settingsMessage('Reset to the server config, or the suggested default if the server has none.', false);
  } catch (err) {
    settingsMessage('Could not reset: ' + friendlyApiError(err), true);
  }
}

async function saveSettings() {
  const btn = $('#saveSettingsBtn');
  const payload = {};
  try {
    const retention = {};
    const planStyle = {};
    RETENTION_PURPOSES.forEach((p) => {
      const rule = { enabled: document.querySelector('[data-retention-enabled="' + p.value + '"]').checked,
        days: readWholeNumber(document.querySelector('[data-retention-days="' + p.value + '"]'), settingsLimits.retention_days.min, settingsLimits.retention_days.max, p.label + ' days') };
      const before = loadedSettings.retention[p.value];
      if (rule.enabled !== before.enabled || rule.days !== before.days) retention[p.value] = rule;
      const style = document.querySelector('[data-plan-style="' + p.value + '"]').value;
      if (style !== loadedSettings.plan_style[p.value]) planStyle[p.value] = style;
    });
    const tenant = {
      enabled: $('#tenantDeletionEnabled').checked,
      grace_days: readWholeNumber($('#tenantGraceDays'), settingsLimits.tenant_grace_days.min, settingsLimits.tenant_grace_days.max, 'Tenant deletion days'),
    };
    if (Object.keys(retention).length) payload.retention = retention;
    if (Object.keys(planStyle).length) payload.plan_style = planStyle;
    if (tenant.enabled !== loadedSettings.tenant_deletion.enabled || tenant.grace_days !== loadedSettings.tenant_deletion.grace_days) payload.tenant_deletion = tenant;
    const loadedComparison = loadedSettings.comparison || {};
    const comparison = {
      area_change_m2: readNumber($('#areaChangeM2'), settingsLimits.area_change_m2.min, settingsLimits.area_change_m2.max, 'Changed room area (m2)'),
      area_change_percent: readNumber($('#areaChangePercent'), settingsLimits.area_change_percent.min, settingsLimits.area_change_percent.max, 'Changed room area (%)'),
    };
    if (comparison.area_change_m2 !== loadedComparison.area_change_m2 || comparison.area_change_percent !== loadedComparison.area_change_percent) payload.comparison = comparison;
    const exportLanguage = $('#exportLanguage').value;
    if (exportLanguage !== (loadedSettings.export_language || 'en')) payload.export_language = exportLanguage;
  } catch (err) {
    settingsMessage(err.message, true);
    return;
  }
  if (Object.keys(payload).length === 0) {
    settingsMessage('Nothing changed.', false);
    return;
  }
  btn.disabled = true;
  try {
    renderSettings(await postSettings(payload));
    settingsMessage('Settings saved.', false);
    showToast('Settings saved');
  } catch (err) {
    settingsMessage('Could not save settings: ' + friendlyApiError(err), true);
    btn.disabled = false;
  }
}

async function runRetentionNow() {
  if (!window.confirm('Delete every scan that is past its auto-delete date or tenant deletion date now? This cannot be undone.')) return;
  const btn = $('#runRetentionBtn');
  btn.disabled = true;
  try {
    const response = await api('/admin/run-retention', { method: 'POST' });
    const data = await response.json();
    settingsMessage('Clean-up finished: ' + data.purged + ' scan' + (data.purged === 1 ? '' : 's') + ' deleted.', false);
  } catch (err) {
    settingsMessage('Clean-up failed: ' + friendlyApiError(err), true);
  } finally {
    btn.disabled = false;
  }
}

function showLoading(message, retry) {
  showView('loading');
  const container = $('#loadingState');
  if (retry) {
    container.className = 'state state-error';
    container.setAttribute('role', 'alert');
    container.innerHTML = '<p>' + escapeHtml(message) + '</p><button type="button" class="small retry-btn">Try again</button>';
    container.querySelector('.retry-btn').addEventListener('click', retry);
  } else {
    container.className = 'state';
    container.removeAttribute('role');
    container.innerHTML = '<span class="spinner" aria-hidden="true"></span><p>' + escapeHtml(message) + '</p>';
  }
}

function routeFromUrl(fromHistory) {
  const params = new URLSearchParams(location.search);
  const sessionId = params.get('session');
  const importId = params.get('import');
  if (sessionId) openSession(sessionId, { fromHistory });
  else if (importId) openImport(importId, { fromHistory });
  else if (params.get('view') === 'imports') showImports({ fromHistory, push: false });
  else if (params.get('view') === 'settings') showSettings({ fromHistory, push: false });
  else if (params.get('view') === 'storage') showStorage({ fromHistory, push: false });
  else showSearch({ fromHistory, push: false });
}

async function testKey() {
  await api('/scan-sessions?property_id=___probe___');
}

async function login() {
  const input = $('#adminKeyInput');
  const button = $('#loginBtn');
  const key = input.value.trim();
  if (!key) {
    showLogin('Please enter the admin key.');
    input.focus();
    return;
  }
  state.adminKey = key;
  button.disabled = true;
  button.textContent = 'Signing in…';
  try {
    await testKey();
    sessionStorage.setItem(STORAGE_KEY, key);
    input.value = '';
    loadRecentIdentities();
    routeFromUrl(true);
  } catch (err) {
    state.adminKey = '';
    showLogin(err.isNetwork ? err.message : 'That admin key was not accepted.');
  } finally {
    button.disabled = false;
    button.textContent = 'Sign in';
  }
}

function signOut() {
  if (!confirm('Sign out of admin?')) return;
  sessionStorage.removeItem(STORAGE_KEY);
  state.adminKey = '';
  state.currentSessionId = null;
  recentIdentitiesLoaded = false;
  $('#searchResults').innerHTML = '';
  $('#detailContent').innerHTML = '';
  setUrl('', false);
  showLogin();
}

let searchQuery = '';
let searchLimit = 25;
const SEARCH_PAGE_SIZES = [25, 50, 100];

function pageList(current, last) {
  const pages = new Set([1, last, current - 1, current, current + 1]);
  const sorted = [...pages].filter((page) => page >= 1 && page <= last).sort((a, b) => a - b);
  const out = [];
  sorted.forEach((page, index) => {
    if (index > 0 && page - sorted[index - 1] > 1) out.push(null);
    out.push(page);
  });
  return out;
}

function sortHeader(label, sortValue) {
  const current = $('#filterSort').value;
  const isDate = sortValue === 'newest';
  const active = isDate ? (current === 'newest' || current === 'oldest') : current === sortValue;
  const arrow = !active ? '' : (isDate && current === 'oldest' ? ' ↑' : ' ↓');
  const ariaSort = !active ? 'none' : (isDate && current === 'oldest' ? 'ascending' : (isDate ? 'descending' : 'ascending'));
  return '<th aria-sort="' + ariaSort + '"><button type="button" class="th-sort' + (active ? ' is-active' : '') + '" data-sort="' + sortValue + '">' + escapeHtml(label) + arrow + '</button></th>';
}

function renderSearchResults(sessions, filtered, page) {
  const container = $('#searchResults');
  if (!sessions || sessions.length === 0) {
    container.innerHTML = emptyHtml(filtered
      ? 'No scans match these filters. Check the IDs for typos, or search with fewer fields.'
      : page.offset > 0 ? 'No scans on this page.' : 'No scans on this server yet.');
    return;
  }
  const rows = sessions.map((s) => {
    return '<tr data-session-id="' + escapeHtml(s.id) + '">' +
      '<td><code>' + escapeHtml(s.property_id) + '</code></td>' +
      '<td><code>' + escapeHtml(s.unit_id) + '</code></td>' +
      '<td><code>' + escapeHtml(s.organisation_id) + '</code></td>' +
      '<td>' + escapeHtml(s.purpose) + '</td>' +
      '<td>' + escapeHtml(s.status) + '</td>' +
      '<td>' + escapeHtml(formatTimestamp(s.created_at)) + '</td>' +
      '<td>' + (s.occupied ? 'Yes' : 'No') + '</td>' +
      '<td><button class="open-btn primary small">Open</button></td>' +
      '</tr>';
  }).join('');
  const total = typeof page.total === 'number' ? page.total : page.offset + sessions.length + (page.hasMore ? 1 : 0);
  const first = page.offset + 1;
  const last = page.offset + sessions.length;
  const pageCount = Math.max(1, Math.ceil(total / page.limit));
  const current = Math.floor(page.offset / page.limit) + 1;
  const pageButtons = pageList(current, pageCount).map((number) => number === null
    ? '<span class="pager-gap" aria-hidden="true">…</span>'
    : '<button type="button" class="pager-page' + (number === current ? ' is-current' : '') + '" data-page="' + number + '"' + (number === current ? ' aria-current="page"' : '') + '>' + number + '</button>').join('');
  const sizeOptions = SEARCH_PAGE_SIZES.map((size) => '<option value="' + size + '"' + (size === page.limit ? ' selected' : '') + '>' + size + '</option>').join('');
  container.innerHTML =
    '<p class="result-count">' + first + '–' + last + ' of ' + total + ' scan' + (total === 1 ? '' : 's') + (filtered ? ' matching the filters' : '') + '</p>' +
    wrapTable('<table class="data-table"><thead><tr>' +
    sortHeader('Property', 'property') + '<th>Unit</th><th>Organisation</th><th>Purpose</th>' +
    '<th>Status</th>' + sortHeader('Created', 'newest') + '<th>Occupied</th><th></th>' +
    '</tr></thead><tbody>' + rows + '</tbody></table>') +
    '<nav class="pager" aria-label="Scan pages">' +
      '<button type="button" class="pager-step" data-page="' + (current - 1) + '"' + (current <= 1 ? ' disabled' : '') + '>Previous</button>' +
      '<span class="pager-pages">' + pageButtons + '</span>' +
      '<button type="button" class="pager-step" data-page="' + (current + 1) + '"' + (current >= pageCount ? ' disabled' : '') + '>Next</button>' +
      '<label class="pager-size">Per page <select id="searchPageSize">' + sizeOptions + '</select></label>' +
    '</nav>';
  container.querySelectorAll('.pager [data-page]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const target = Number(btn.getAttribute('data-page'));
      if (target >= 1 && target <= pageCount && target !== current) loadSearchPage((target - 1) * page.limit);
    });
  });
  container.querySelector('#searchPageSize').addEventListener('change', (event) => {
    searchLimit = Number(event.target.value);
    loadSearchPage(0);
  });
  container.querySelectorAll('.th-sort').forEach((btn) => {
    btn.addEventListener('click', () => {
      const wanted = btn.getAttribute('data-sort');
      const sortSelect = $('#filterSort');
      sortSelect.value = wanted === 'newest' && sortSelect.value === 'newest' ? 'oldest' : wanted;
      search();
    });
  });
  container.querySelectorAll('.open-btn').forEach((btn) => {
    btn.addEventListener('click', () => {
      const id = btn.closest('tr').getAttribute('data-session-id');
      openSession(id);
    });
  });
}

const clientLists = {};

function clientList(key, items, options) {
  const list = clientLists[key] || { text: '', chips: new Set(), from: '', to: '', sort: options.sorts[0][0], page: 1, size: 25 };
  clientLists[key] = list;
  list.items = items;
  list.options = options;
  const toolbar = $(options.toolbar);
  if (!toolbar.dataset.ready) {
    toolbar.dataset.ready = '1';
    toolbar.innerHTML =
      '<input type="search" data-list-text placeholder="' + escapeHtml(options.placeholder) + '" aria-label="' + escapeHtml(options.placeholder) + '">' +
      '<div class="list-chips">' + options.chips.map(([value, label]) =>
        '<label class="chip"><input type="checkbox" value="' + escapeHtml(value) + '"> ' + escapeHtml(label) + '</label>').join('') + '</div>' +
      '<label class="list-sort">From <input type="date" data-list-from></label>' +
      '<label class="list-sort">To <input type="date" data-list-to></label>' +
      '<span class="muted list-utc">UTC</span>' +
      '<label class="list-sort">Sort <select data-list-sort>' + options.sorts.map(([value, label]) =>
        '<option value="' + escapeHtml(value) + '">' + escapeHtml(label) + '</option>').join('') + '</select></label>';
    toolbar.querySelector('[data-list-text]').addEventListener('input', (event) => {
      list.text = event.target.value.trim().toLowerCase();
      list.page = 1;
      clientListRender(key);
    });
    toolbar.querySelectorAll('.list-chips input').forEach((box) => box.addEventListener('change', () => {
      if (box.checked) list.chips.add(box.value); else list.chips.delete(box.value);
      list.page = 1;
      clientListRender(key);
    }));
    ['from', 'to'].forEach((edge) => toolbar.querySelector('[data-list-' + edge + ']').addEventListener('change', (event) => {
      list[edge] = event.target.value;
      list.page = 1;
      clientListRender(key);
    }));
    toolbar.querySelector('[data-list-sort]').addEventListener('change', (event) => {
      list.sort = event.target.value;
      list.page = 1;
      clientListRender(key);
    });
  }
  toolbar.hidden = items.length === 0;
  clientListRender(key);
}

function clientListRender(key) {
  const list = clientLists[key];
  const options = list.options;
  const container = $(options.container);
  if (list.items.length === 0) {
    options.render([], container);
    return;
  }
  const from = list.from && list.to && list.from > list.to ? list.to : list.from;
  const to = list.from && list.to && list.from > list.to ? list.from : list.to;
  const matches = list.items.filter((item) =>
    (list.text === '' || options.text(item).toLowerCase().includes(list.text)) &&
    clientListDayInRange(options.date(item), from, to) &&
    (list.chips.size === 0 || list.chips.has(options.chip(item))));
  const order = options.sorts.find(([value]) => value === list.sort) || options.sorts[0];
  matches.sort(order[2]);
  if (matches.length === 0) {
    container.innerHTML = emptyHtml('Nothing matches. Clear the search or the filters to see all ' + list.items.length + '.');
    return;
  }
  const pageCount = Math.max(1, Math.ceil(matches.length / list.size));
  list.page = Math.min(list.page, pageCount);
  const start = (list.page - 1) * list.size;
  const shown = matches.slice(start, start + list.size);
  options.render(shown, container);
  const pageButtons = pageList(list.page, pageCount).map((number) => number === null
    ? '<span class="pager-gap" aria-hidden="true">…</span>'
    : '<button type="button" class="pager-page' + (number === list.page ? ' is-current' : '') + '" data-page="' + number + '"' + (number === list.page ? ' aria-current="page"' : '') + '>' + number + '</button>').join('');
  const filtered = matches.length !== list.items.length;
  container.insertAdjacentHTML('afterbegin', '<p class="result-count">' + (start + 1) + '–' + (start + shown.length) + ' of ' + matches.length + (filtered ? ' (' + list.items.length + ' in all)' : '') + '</p>');
  if (pageCount > 1 || list.size !== 25) {
    container.insertAdjacentHTML('beforeend', '<nav class="pager" aria-label="Pages">' +
      '<button type="button" class="pager-step" data-page="' + (list.page - 1) + '"' + (list.page <= 1 ? ' disabled' : '') + '>Previous</button>' +
      '<span class="pager-pages">' + pageButtons + '</span>' +
      '<button type="button" class="pager-step" data-page="' + (list.page + 1) + '"' + (list.page >= pageCount ? ' disabled' : '') + '>Next</button>' +
      '<label class="pager-size">Per page <select data-list-size>' + SEARCH_PAGE_SIZES.map((size) =>
        '<option value="' + size + '"' + (size === list.size ? ' selected' : '') + '>' + size + '</option>').join('') + '</select></label>' +
      '</nav>');
    container.querySelectorAll('.pager [data-page]').forEach((btn) => btn.addEventListener('click', () => {
      const target = Number(btn.getAttribute('data-page'));
      if (target < 1 || target > pageCount || target === list.page) return;
      list.page = target;
      clientListRender(key);
      $(options.toolbar).scrollIntoView({ block: 'start', behavior: 'smooth' });
    }));
    container.querySelector('[data-list-size]').addEventListener('change', (event) => {
      list.size = Number(event.target.value);
      list.page = 1;
      clientListRender(key);
    });
  }
}

function clientListDayInRange(value, from, to) {
  if (!from && !to) return true;
  const time = Date.parse(value || '');
  if (Number.isNaN(time)) return false;
  const day = new Date(time).toISOString().slice(0, 10);
  return (!from || day >= from) && (!to || day <= to);
}

const byText = (field, desc) => (x, y) => (desc ? -1 : 1) * String(x[field] || '').localeCompare(String(y[field] || ''));

let searchRequest = 0;

function searchIsFiltered() {
  return [...new URLSearchParams(searchQuery).keys()].some((key) => key !== 'sort');
}

async function loadSearchPage(offset) {
  const request = ++searchRequest;
  const container = $('#searchResults');
  const filtered = searchIsFiltered();
  const button = $('#searchBtn');
  button.disabled = true;
  container.querySelectorAll('.pager button, .pager select').forEach((control) => { control.disabled = true; });
  if (!container.querySelector('.pager')) container.innerHTML = loadingHtml(filtered ? 'Searching…' : 'Loading scans…');
  const params = new URLSearchParams(searchQuery);
  if (offset > 0) params.set('offset', String(offset));
  if (searchLimit !== 100) params.set('limit', String(searchLimit));
  try {
    const data = await apiJson('/scan-sessions' + (params.toString() !== '' ? '?' + params.toString() : ''));
    if (request !== searchRequest) return;
    renderSearchResults(data.sessions || [], filtered, { offset, limit: searchLimit, total: data.total, hasMore: !!data.has_more });
    if (offset > 0) container.scrollIntoView({ block: 'start', behavior: 'smooth' });
  } catch (err) {
    if (request !== searchRequest) return;
    renderError(container, 'Search failed: ' + err.message, () => loadSearchPage(offset));
  } finally {
    if (request === searchRequest) button.disabled = false;
  }
}

function search(event) {
  if (event) event.preventDefault();
  const form = new FormData($('#searchForm'));
  const params = new URLSearchParams();
  const purposes = [];
  for (const pair of form.entries()) {
    const value = String(pair[1]).trim();
    if (!value) continue;
    if (pair[0] === 'purpose_option') {
      purposes.push(value);
    } else if (!(pair[0] === 'sort' && value === 'newest')) {
      params.set(pair[0], value);
    }
  }
  if (purposes.length > 0) params.set('purpose', purposes.join(','));
  const from = params.get('created_from');
  const to = params.get('created_to');
  if (from && to && from > to) {
    params.set('created_from', to);
    params.set('created_to', from);
    $('#filterFrom').value = to;
    $('#filterTo').value = from;
  }
  searchQuery = params.toString();
  $('#searchResults').innerHTML = '';
  return loadSearchPage(0);
}

async function openSession(sessionId, options) {
  const opts = options || {};
  revokeAllBlobUrls();
  state.currentSessionId = sessionId;
  showDetail(opts.returnTo || 'search');
  if (!opts.fromHistory) setUrl('session=' + encodeURIComponent(sessionId), true);
  const container = $('#detailContent');
  container.innerHTML = loadingHtml('Loading scan…');
  try {
    const data = await apiJson('/scan-sessions/' + encodeURIComponent(sessionId));
    if (state.currentSessionId !== sessionId) return;
    renderDetail(data, sessionId);
  } catch (err) {
    if (state.currentSessionId !== sessionId) return;
    const message = err.message.startsWith('HTTP 404')
      ? 'This scan no longer exists. It may have been deleted.'
      : 'Failed to load this scan: ' + err.message;
    renderError(container, message, () => openSession(sessionId, { fromHistory: true }));
  }
}

function renderDetail(data, sessionId) {
  const container = $('#detailContent');

  if (!data.rooms) {
    container.innerHTML = '<h1>Session ' + escapeHtml(sessionId) + '</h1>' +
      '<p class="muted">This session has no captured rooms yet (status: ' + escapeHtml(data.status || 'unknown') + ').</p>';
    return;
  }
  if (!Array.isArray(data.rooms)) {
    container.innerHTML = '<h1>Session ' + escapeHtml(sessionId) + '</h1>' +
      '<p class="error">This session\'s data looks malformed (rooms is not a list).</p>';
    return;
  }

  const rooms = data.rooms || [];
  const photos = data.photos || [];
  const notes = data.notes || [];
  const photos360 = data.photos_360 || [];
  const totalArea = rooms.reduce((sum, r) => sum + (Number(r.floor_area_m2) || 0), 0);

  const roomRows = rooms.map((r) => {
    const roomType = roomTypeLabel(r.room_type ? (r.room_type.confirmed || r.room_type.guess || '') : '');
    const height = r.height_m !== null && r.height_m !== undefined ? Number(r.height_m).toFixed(2) : '-';
    const coverage = r.coverage ? r.coverage.score : '';
    return '<tr>' +
      '<td>' + escapeHtml(r.label) + '</td>' +
      '<td>' + escapeHtml(roomType) + '</td>' +
      '<td>' + (Number(r.floor_area_m2) || 0).toFixed(2) + '</td>' +
      '<td>' + (Number(r.perimeter_m) || 0).toFixed(2) + '</td>' +
      '<td>' + height + '</td>' +
      '<td>' + escapeHtml(r.confidence) + '</td>' +
      '<td>' + escapeHtml(coverage) + '</td>' +
      '</tr>';
  }).join('');

  const noteItems = notes.map((n) => {
    const scope = n.room_id ? 'Room ' + escapeHtml(n.room_id) : 'Unit-level';
    return '<li><div class="note-text">' + escapeHtml(n.text) + '</div>' +
      '<div class="note-meta">' + scope + ' · ' + escapeHtml(n.created_at) + '</div></li>';
  }).join('');

  container.innerHTML =
    '<div class="detail-header">' +
      '<h1>' + escapeHtml(data.property_id) + ' — ' + escapeHtml(data.unit_id) + '</h1>' +
      '<p class="meta">' +
        '<span>Org: <code>' + escapeHtml(data.organisation_id) + '</code></span>' +
        '<span>Purpose: ' + escapeHtml(data.purpose) + '</span>' +
        '<span>Captured: ' + escapeHtml(formatTimestamp(data.captured_at)) + '</span>' +
      '</p>' +
      '<p class="meta">' +
        '<span>' + rooms.length + ' room' + (rooms.length === 1 ? '' : 's') + '</span>' +
        '<span>' + totalArea.toFixed(1) + ' m² total</span>' +
      '</p>' +
    '</div>' +

    '<div class="floor-plan">' +
      '<label class="plan-style">Plan style ' +
        '<select id="planStyleSelect">' +
          PLAN_STYLES.map((s) => '<option value="' + s.value + '"' + (s.value === state.planStyle ? ' selected' : '') + '>' + s.label + '</option>').join('') +
        '</select>' +
      '</label>' +
      '<p class="muted plan-style-note">Shows the style picked here. Plan settings made on a phone stay on that phone.</p>' +
      '<img id="floorPlanImage" alt="Floor plan">' +
      '<p id="floorPlanError" class="error hidden"></p>' +
    '</div>' +

    '<div class="actions">' +
      '<button data-export="png" class="primary">Download PNG</button>' +
      '<button data-export="pdf" class="primary">Download PDF</button>' +
      '<button data-export="svg" class="primary">Download SVG</button>' +
    '</div>' +
    '<div class="actions secondary">' +
      '<button id="btnShareUrl" class="ghost">Copy share URL</button>' +
      '<button id="btnApiUrl" class="ghost">Copy API URL</button>' +
      '<button id="btnExportJson" class="ghost">Export JSON</button>' +
      '<button id="btnExportVuuroscan" class="ghost">Download .vuuroscan</button>' +
      '<button id="btnPublish" class="ghost">Push to platform</button>' +
    '</div>' +
    '<div id="publishResult" class="hidden"></div>' +

    '<h2>Rooms</h2>' +
    wrapTable('<table class="data-table"><thead><tr>' +
      '<th>Room</th><th>Type</th><th>Area (m²)</th><th>Perimeter (m)</th>' +
      '<th>Height (m)</th><th>Confidence</th><th>Scan quality</th>' +
    '</tr></thead><tbody>' + roomRows + '</tbody></table>') +

    '<h2>Photos (' + photos.length + ')</h2>' +
    (photos.length === 0 ? emptyHtml('No photos attached.') : '<div id="photosGrid" class="photos-grid"></div>') +

    '<h2>Tour ready</h2>' +
    '<div id="tourReadiness">' + loadingHtml('Checking the tour…') + '</div>' +

    '<h2>3D scan from a PC</h2>' +
    '<div id="pcModel" class="pc-model">' + loadingHtml('Loading the 3D scan details…') + '</div>' +

    '<h2>Test renders</h2>' +
    '<div id="testRenders">' + loadingHtml('Loading the test renders…') + '</div>' +

    '<h2>Storage and delete</h2>' +
    '<div id="scanStorage">' + loadingHtml('Adding up the size of this scan…') + '</div>' +

    '<h2>Tour photos (' + photos360.length + ')</h2>' +
    (photos360.length === 0 ? emptyHtml('No tour photos captured.') : '<div id="photos360Grid" class="photos-grid"></div>') +

    '<h2>Notes (' + notes.length + ')</h2>' +
    (noteItems ? '<ul class="notes-list">' + noteItems + '</ul>' : emptyHtml('No notes attached.')) +

    '<h2>Photo step diagnostics</h2>' +
    '<div id="clientEvents">' + loadingHtml('Loading photo step diagnostics…') + '</div>' +

    '<h2>Access log</h2>' +
    '<div id="accessLog">' + loadingHtml('Loading access log…') + '</div>';

  loadFloorPlanImage(sessionId);
  const styleSelect = $('#planStyleSelect');
  if (styleSelect) {
    styleSelect.addEventListener('change', () => {
      state.planStyle = PLAN_STYLES.some((s) => s.value === styleSelect.value) ? styleSelect.value : 'auto';
      loadFloorPlanImage(sessionId);
    });
  }
  photos.forEach((p) => loadPhotoThumb(p));
  const roomLabels = new Map(rooms.map((r) => [r.room_id, r.label]));
  photos360.forEach((p) => loadTourPhotoThumb(p, roomLabels));
  loadAccessLog(sessionId);
  loadClientEvents(sessionId);
  loadTourReadiness(sessionId);
  setupPcModel(sessionId);
  setupScanStorage(sessionId);
  setupTestRenders(sessionId);

  container.querySelectorAll('[data-export]').forEach((btn) => {
    btn.addEventListener('click', () => downloadExport(sessionId, btn.getAttribute('data-export'), data));
  });

  const btnShare = container.querySelector('#btnShareUrl');
  if (btnShare) btnShare.addEventListener('click', () => copyShareUrl(sessionId));
  const btnApi = container.querySelector('#btnApiUrl');
  if (btnApi) btnApi.addEventListener('click', () => copyApiUrl(sessionId));
  const btnJson = container.querySelector('#btnExportJson');
  if (btnJson) btnJson.addEventListener('click', () => exportJson(sessionId, data));
  const btnPub = container.querySelector('#btnPublish');
  if (btnPub) btnPub.addEventListener('click', () => publishToPlatform(sessionId));
  const btnVuuroscan = container.querySelector('#btnExportVuuroscan');
  if (btnVuuroscan) btnVuuroscan.addEventListener('click', () => downloadVuuroscanFile(sessionId, data));
}

async function downloadVuuroscanFile(sessionId, fp) {
  const path = '/scan-sessions/' + encodeURIComponent(sessionId) + '/export/vuuroscan';
  const base = (fp && fp.property_id ? fp.property_id : sessionId);
  const unit = (fp && fp.unit_id ? fp.unit_id : '');
  const filename = 'scan-' + base + (unit ? '-' + unit : '') + '.vuuroscan';
  try {
    const data = await apiJson(path);
    const exportsBlock = (data && data.exports) || {};
    const omitted = [];
    if (exportsBlock.png_omitted_too_large === true) omitted.push('the plan image');
    if (exportsBlock.pdf_omitted_too_large === true) omitted.push('the PDF export');
    if (omitted.length > 0) {
      showToast('Downloaded, but ' + omitted.join(' and ') + ' was too large to include in this bundle.');
    }
    const blob = new Blob([JSON.stringify(data)], { type: 'application/json' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = filename;
    document.body.appendChild(a);
    a.click();
    document.body.removeChild(a);
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  } catch (err) {
    showToast('Download failed: ' + err.message);
  }
}

function copyShareUrl(sessionId) {
  const url = location.origin + '/admin?session=' + encodeURIComponent(sessionId);
  copyToClipboard(url, 'Share URL');
}

function copyApiUrl(sessionId) {
  const url = location.origin + '/scan-sessions/' + encodeURIComponent(sessionId);
  const hint = 'GET ' + url + '\nHeader: X-Admin-Api-Key: <your-admin-key>';
  copyToClipboard(hint, 'API endpoint');
}

function showToast(message) {
  let toast = document.getElementById('adminToast');
  if (!toast) {
    toast = document.createElement('div');
    toast.id = 'adminToast';
    toast.style.cssText = 'position:fixed;bottom:24px;left:50%;transform:translateX(-50%);' +
      'background:#222;color:#fff;padding:10px 16px;border-radius:6px;font-size:14px;' +
      'z-index:9999;opacity:0;transition:opacity 0.2s;pointer-events:none;max-width:80vw;' +
      'overflow:hidden;text-overflow:ellipsis;white-space:nowrap;';
    document.body.appendChild(toast);
  }
  toast.textContent = message;
  toast.style.opacity = '1';
  clearTimeout(toast._hideTimer);
  toast._hideTimer = setTimeout(() => { toast.style.opacity = '0'; }, 2000);
}

function openPhotoLightbox(src, caption) {
  let overlay = document.getElementById('photoLightbox');
  if (!overlay) {
    overlay = document.createElement('div');
    overlay.id = 'photoLightbox';
    overlay.className = 'photo-lightbox hidden';
    document.body.appendChild(overlay);
    overlay.addEventListener('click', (e) => {
      if (e.target === overlay) overlay.classList.add('hidden');
    });
    document.addEventListener('keydown', (e) => {
      if (e.key === 'Escape') overlay.classList.add('hidden');
    });
  }
  overlay.innerHTML = '';
  const close = document.createElement('button');
  close.type = 'button';
  close.className = 'photo-lightbox-close';
  close.setAttribute('aria-label', 'Close');
  close.textContent = '\u00D7';
  close.addEventListener('click', () => overlay.classList.add('hidden'));
  overlay.appendChild(close);
  const image = document.createElement('img');
  image.src = src;
  image.alt = caption || 'Tour photo';
  overlay.appendChild(image);
  if (caption) {
    const cap = document.createElement('div');
    cap.className = 'photo-lightbox-caption';
    cap.textContent = caption;
    overlay.appendChild(cap);
  }
  overlay.classList.remove('hidden');
}

function copyToClipboard(text, label) {
  const legacyFallback = () => {
    try {
      const ta = document.createElement('textarea');
      ta.value = text;
      ta.setAttribute('readonly', '');
      ta.style.position = 'fixed';
      ta.style.top = '-1000px';
      ta.style.opacity = '0';
      document.body.appendChild(ta);
      ta.select();
      ta.setSelectionRange(0, text.length);
      const ok = document.execCommand && document.execCommand('copy');
      document.body.removeChild(ta);
      if (ok) {
        showToast(label + ' copied to clipboard');
        return;
      }
    } catch (e) {}
    prompt(label, text);
  };

  if (navigator.clipboard && navigator.clipboard.writeText) {
    navigator.clipboard.writeText(text).then(() => {
      showToast(label + ' copied to clipboard');
    }).catch(legacyFallback);
  } else {
    legacyFallback();
  }
}

function exportJson(sessionId, data) {
  const blob = new Blob([JSON.stringify(data, null, 2)], { type: 'application/json' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = exportFileName(data, sessionId, 'scan', 'json');
  document.body.appendChild(a);
  a.click();
  document.body.removeChild(a);
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

async function publishToPlatform(sessionId) {
  if (!confirm('Push this scan to the platform?')) return;
  const resultEl = document.querySelector('#publishResult');
  if (!resultEl) return;
  resultEl.classList.remove('hidden');
  resultEl.className = 'publish-result';
  resultEl.textContent = 'Pushing to platform...';
  try {
    const response = await api('/scan-sessions/' + encodeURIComponent(sessionId) + '/publish-to-platform', {
      method: 'POST',
      allowNonOk: true,
    });
    let body = {};
    try { body = await response.json(); } catch (e) {}
    if (response.ok) {
      resultEl.className = 'publish-result ok';
      resultEl.textContent = 'Published. Platform returned HTTP ' + (body.platform_status || '') + '.';
    } else if (response.status === 503) {
      resultEl.className = 'publish-result warn';
      resultEl.textContent = 'Push is not configured on the server. Set SCAN_SERVICE_PLATFORM_WEBHOOK_URL and restart the server to enable it.';
    } else {
      resultEl.className = 'publish-result error';
      resultEl.textContent = 'Push failed: ' + (body.message || response.statusText);
    }
  } catch (err) {
    resultEl.className = 'publish-result error';
    resultEl.textContent = 'Push failed: ' + friendlyApiError(err);
  }
}

function serverHostedPath(url) {
  try {
    const u = new URL(url, location.href);
    if (u.protocol !== 'http:' && u.protocol !== 'https:') return null;
    if (!/^\/scan-sessions\/[^/]+\/photo-uploads\/[^/]+$/.test(u.pathname)) return null;
    return u.pathname;
  } catch (e) {
    return null;
  }
}

async function loadFloorPlanImage(sessionId) {
  const img = $('#floorPlanImage');
  const errEl = $('#floorPlanError');
  if (!img) return;
  const style = state.planStyle;
  try {
    const blob = await apiBlob('/scan-sessions/' + encodeURIComponent(sessionId) + '/export/floorplan.png' + planStyleQuery());
    if (state.currentSessionId !== sessionId || state.planStyle !== style) return;
    img.style.display = '';
    if (errEl) errEl.classList.add('hidden');
    if (img.dataset.blobUrl) revokeBlobUrl(img.dataset.blobUrl);
    const url = trackBlobUrl(URL.createObjectURL(blob));
    img.dataset.blobUrl = url;
    img.src = url;
  } catch (err) {
    if (state.currentSessionId !== sessionId || state.planStyle !== style) return;
    img.style.display = 'none';
    if (errEl) {
      errEl.textContent = 'Could not load floor plan: ' + friendlyApiError(err);
      errEl.classList.remove('hidden');
    }
  }
}

function loadPhotoThumb(photo) {
  const sessionId = state.currentSessionId;
  const grid = $('#photosGrid');
  if (!grid) return;
  const wrapper = document.createElement('div');
  wrapper.className = 'photo-thumb photo-loading';
  const img = document.createElement('img');
  img.alt = photo.caption || 'photo';
  wrapper.appendChild(img);
  if (photo.caption) {
    const caption = document.createElement('div');
    caption.className = 'photo-caption';
    caption.textContent = photo.caption;
    wrapper.appendChild(caption);
  }
  grid.appendChild(wrapper);

  const clearLoading = () => wrapper.classList.remove('photo-loading');

  const showPlaceholder = (text) => {
    wrapper.classList.add('photo-failed');
    if (img.parentNode) img.remove();
    const placeholder = document.createElement('div');
    placeholder.className = 'photo-thumb-placeholder';
    placeholder.textContent = text;
    wrapper.insertBefore(placeholder, wrapper.firstChild);
  };

  const hostedPath = serverHostedPath(photo.url);
  if (hostedPath) {
    apiBlob(hostedPath).then((blob) => {
      if (state.currentSessionId !== sessionId) return;
      const url = trackBlobUrl(URL.createObjectURL(blob));
      img.dataset.blobUrl = url;
      img.onload = clearLoading;
      img.onerror = () => {
        clearLoading();
        showPlaceholder('Failed to load');
      };
      img.src = url;
    }).catch(() => {
      clearLoading();
      showPlaceholder('Failed to load');
    });
  } else {
    clearLoading();
    showPlaceholder('External photo - not rendered');
  }
}

function loadTourPhotoThumb(photo, roomLabels) {
  if (!photo || !photo.url) return;
  const sessionId = state.currentSessionId;
  const grid = $('#photos360Grid');
  if (!grid) return;
  const wrapper = document.createElement('div');
  wrapper.className = 'photo-thumb photo-loading';
  const img = document.createElement('img');
  img.alt = 'Tour photo';
  wrapper.appendChild(img);
  const caption = document.createElement('div');
  caption.className = 'photo-caption';
  const roomLabel = (roomLabels && roomLabels.get(photo.room_id)) || photo.room_id || 'unknown room';
  const heading = typeof photo.heading_deg === 'number' ? Math.round(photo.heading_deg) + '\u00B0' : '';
  const pos = Array.isArray(photo.position_m) && photo.position_m.length >= 2
    ? `${Number(photo.position_m[0]).toFixed(1)}, ${Number(photo.position_m[1]).toFixed(1)} m`
    : '';
  const tilt = typeof photo.pitch_deg === 'number' && Math.round(photo.pitch_deg) !== 0
    ? 'tilt ' + Math.round(photo.pitch_deg) + '\u00B0'
    : '';
  caption.textContent = [roomLabel, heading, tilt, pos].filter(Boolean).join(' \u00B7 ');
  wrapper.appendChild(caption);
  grid.appendChild(wrapper);

  const clearLoading = () => wrapper.classList.remove('photo-loading');
  const showPlaceholder = (text) => {
    wrapper.classList.add('photo-failed');
    if (img.parentNode) img.remove();
    const placeholder = document.createElement('div');
    placeholder.className = 'photo-thumb-placeholder';
    placeholder.textContent = text;
    wrapper.insertBefore(placeholder, wrapper.firstChild);
  };

  const hostedPath = serverHostedPath(photo.url);
  if (!hostedPath) {
    clearLoading();
    showPlaceholder('External photo - not rendered');
    return;
  }
  apiBlob(hostedPath).then((blob) => {
    if (state.currentSessionId !== sessionId) return;
    const url = trackBlobUrl(URL.createObjectURL(blob));
    img.dataset.blobUrl = url;
    img.style.cursor = 'zoom-in';
    img.onload = clearLoading;
    img.onerror = () => { clearLoading(); showPlaceholder('Failed to load'); };
    img.addEventListener('click', () => {
      if (img.src) openPhotoLightbox(img.src, caption.textContent);
    });
    img.src = url;
  }).catch(() => {
    clearLoading();
    showPlaceholder('Failed to load');
  });
}

function percentText(value) {
  return typeof value === 'number' && isFinite(value) ? Math.round(value * 100) + '%' : '–';
}

function clientEventSummaryHtml(event) {
  const p = event.payload || {};
  const lines = [];
  lines.push('<strong>' + escapeHtml(formatTimestamp(event.occurred_at)) + '</strong>' +
    ' · ' + escapeHtml(p.trigger === 'manual_retry' ? 'Upload retried from the app' : 'After scan') +
    (p.build ? ' · build ' + escapeHtml(String(p.build)) : ''));
  lines.push('Photos on the phone: ' + escapeHtml(String(p.photos_taken ?? '–')) +
    ' · uploaded: ' + escapeHtml(String(p.photos_uploaded ?? '–')) +
    ' · failed: ' + escapeHtml(String(p.photos_failed ?? '–')));
  lines.push('Matched to rooms: ' + escapeHtml(String(p.pairing || '–')) +
    ' (' + escapeHtml(String(p.server_room_count ?? '–')) + ' room(s) on the server)' +
    (p.skip_reason ? ' · stopped: ' + escapeHtml(String(p.skip_reason)) : ''));
  (Array.isArray(p.rooms) ? p.rooms : []).forEach((room, i) => {
    const c = room.coverage;
    lines.push('Room ' + (i + 1) + ': ' + escapeHtml(String(room.photos ?? 0)) + ' photo(s)' +
      (c ? ' · coverage at Finish ' + percentText(c.overall) + ' (position ' + percentText(c.position) +
        ', walls ' + percentText(c.walls) + ' = ' + escapeHtml(String(c.walls_covered ?? '–')) + '/' +
        escapeHtml(String(c.walls_total ?? '–')) + ')' + (c.ready ? ' · ready' : ' · not ready') : ' · no coverage recorded'));
  });
  const failures = Array.isArray(p.failures) ? p.failures : [];
  failures.slice(0, 10).forEach((f) => {
    lines.push('Failed ' + escapeHtml(String(f.photo_id || '')) + ': ' + escapeHtml(String(f.reason || '')));
  });
  if (failures.length > 10) lines.push('…and ' + (failures.length - 10) + ' more failure(s)');
  return '<li>' + lines.join('<br>') + '</li>';
}

async function loadClientEvents(sessionId) {
  const container = $('#clientEvents');
  if (!container) return;
  try {
    const data = await apiJson('/scan-sessions/' + encodeURIComponent(sessionId) + '/client-events');
    if (state.currentSessionId !== sessionId) return;
    const events = data.client_events || [];
    if (events.length === 0) {
      container.innerHTML = emptyHtml('No photo step reports from the app yet.');
      return;
    }
    container.innerHTML = '<ul class="notes-list">' + events.slice().reverse().map(clientEventSummaryHtml).join('') + '</ul>';
  } catch (err) {
    if (state.currentSessionId !== sessionId) return;
    renderError(container, 'Failed to load photo step diagnostics: ' + friendlyApiError(err), () => {
      container.innerHTML = loadingHtml('Loading photo step diagnostics…');
      loadClientEvents(sessionId);
    });
  }
}

const READINESS_LABELS = {
  positions_inside: 'Positions inside the outline',
  photos_per_room: 'Photos per room',
  connected_spots: 'Connected 360 spots',
  door_per_room: 'Door per room'
};

const READINESS_STATUS = { pass: 'OK', fail: 'Fix', 'n/a': 'n/a' };

async function loadTourReadiness(sessionId) {
  const container = $('#tourReadiness');
  if (!container) return;
  try {
    const data = await apiJson('/scan-sessions/' + encodeURIComponent(sessionId) + '/tour-readiness');
    if (state.currentSessionId !== sessionId) return;
    renderTourReadiness(container, data);
  } catch (err) {
    if (state.currentSessionId !== sessionId) return;
    const message = err.message.startsWith('HTTP 404')
      ? 'No rooms to check yet.'
      : 'Could not check the tour: ' + err.message;
    renderError(container, message, () => loadTourReadiness(sessionId));
  }
}

function renderTourReadiness(container, data) {
  const checks = Array.isArray(data.checks) ? data.checks : [];
  const rooms = Array.isArray(data.rooms) ? data.rooms : [];
  const verdict = data.ready
    ? '<p class="readiness-verdict is-ready">Tour ready</p>'
    : '<p class="readiness-verdict is-not-ready">Not tour ready</p>';
  const checkItems = checks.map((c) => {
    const status = READINESS_STATUS[c.status] || c.status;
    return '<li class="readiness-check is-' + escapeHtml(String(c.status).replace('/', '')) + '">' +
      '<span class="readiness-status">' + escapeHtml(status) + '</span>' +
      '<span class="readiness-name">' + escapeHtml(READINESS_LABELS[c.key] || c.key) + '</span>' +
      '<span class="readiness-summary">' + escapeHtml(c.summary) + '</span>' +
      '</li>';
  }).join('');
  const roomRows = rooms.map((r) => '<tr>' +
    '<td>' + escapeHtml(r.label) + '</td>' +
    '<td>' + Number(r.photos) + '</td>' +
    '<td>' + Number(r.inside) + ' / ' + Number(r.positioned) + '</td>' +
    '<td>' + (Number(r.max_outside_m) > 0 ? Number(r.max_outside_m).toFixed(2) : '-') + '</td>' +
    '<td>' + Number(r.spots) + (Number(r.unconnected_spots) > 0 ? ' (' + Number(r.unconnected_spots) + ' not connected)' : '') + '</td>' +
    '<td>' + (r.door ? 'Yes' : 'No') + '</td>' +
    '</tr>').join('');
  container.innerHTML = verdict +
    '<ul class="readiness-list">' + checkItems + '</ul>' +
    wrapTable('<table class="data-table"><thead><tr>' +
      '<th>Room</th><th>Photos</th><th>Inside outline</th><th>Furthest out (m)</th><th>360 spots</th><th>Door</th>' +
    '</tr></thead><tbody>' + roomRows + '</tbody></table>') +
    '<p class="muted">A position counts as inside when it is within ' + Number(data.tolerance_m || 0).toFixed(1) + ' m of the outline.</p>';
}

async function loadAccessLog(sessionId) {
  const container = $('#accessLog');
  if (!container) return;
  try {
    const data = await apiJson('/scan-sessions/' + encodeURIComponent(sessionId) + '/access-log');
    if (state.currentSessionId !== sessionId) return;
    const entries = data.access_log || [];
    if (entries.length === 0) {
      container.innerHTML = emptyHtml('No access attempts recorded.');
      return;
    }
    const rows = entries.map((e) =>
      '<tr><td>' + escapeHtml(formatTimestamp(e.occurred_at)) + '</td>' +
      '<td>' + escapeHtml(e.action) + '</td>' +
      '<td>' + escapeHtml(e.outcome) + '</td></tr>'
    ).join('');
    container.innerHTML = wrapTable('<table class="data-table small"><thead><tr>' +
      '<th>Time</th><th>Action</th><th>Outcome</th>' +
      '</tr></thead><tbody>' + rows + '</tbody></table>');
  } catch (err) {
    if (state.currentSessionId !== sessionId) return;
    renderError(container, 'Failed to load the access log: ' + friendlyApiError(err), () => {
      container.innerHTML = loadingHtml('Loading access log…');
      loadAccessLog(sessionId);
    });
  }
}

function roomTypeLabel(value) {
  const text = String(value || '').replace(/_/g, ' ').trim();
  return text ? text.charAt(0).toUpperCase() + text.slice(1) : '';
}

function fileSlug(value) {
  const slug = String(value || '').replace(/[^A-Za-z0-9_-]+/g, '_').replace(/_+/g, '_').replace(/^_|_$/g, '');
  return slug || 'Untitled';
}

function exportFileName(fp, sessionId, suffix, kind) {
  const parts = [fileSlug(fp && fp.property_id ? fp.property_id : sessionId)];
  if (fp && fp.unit_id) parts.push(fileSlug(fp.unit_id));
  const captured = fp && typeof fp.captured_at === 'string' ? fp.captured_at.slice(0, 10) : '';
  if (/^\d{4}-\d{2}-\d{2}$/.test(captured)) parts.push(captured);
  parts.push(suffix);
  return parts.join('_') + '.' + kind;
}

async function downloadExport(sessionId, kind, fp) {
  const path = '/scan-sessions/' + encodeURIComponent(sessionId) + '/export/floorplan.' + kind + planStyleQuery();
  const filename = exportFileName(fp, sessionId, 'floorplan', kind);
  try {
    const blob = await apiBlob(path);
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = filename;
    document.body.appendChild(a);
    a.click();
    document.body.removeChild(a);
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  } catch (err) {
    showToast('Download failed: ' + err.message);
  }
}

function setupImportDropZone() {
  const zone = $('#importDropZone');
  const input = $('#importFileInput');
  if (!zone || !input) return;

  zone.addEventListener('click', () => input.click());

  zone.addEventListener('dragover', (e) => {
    e.preventDefault();
    zone.classList.add('dragover');
  });
  zone.addEventListener('dragleave', () => {
    zone.classList.remove('dragover');
  });
  zone.addEventListener('drop', (e) => {
    e.preventDefault();
    zone.classList.remove('dragover');
    const files = e.dataTransfer && e.dataTransfer.files;
    if (files && files.length > 0) {
      handleImportFile(files[0]);
    }
  });

  input.addEventListener('change', () => {
    if (input.files && input.files.length > 0) {
      handleImportFile(input.files[0]);
      input.value = '';
    }
  });
}

async function handleImportFile(file) {
  const resultEl = $('#importResult');
  if (!resultEl) return;
  resultEl.classList.remove('hidden');
  resultEl.className = 'warn';
  resultEl.textContent = 'Uploading ' + file.name + '…';

  const formData = new FormData();
  formData.append('file', file, file.name);

  try {
    const response = await fetch('/imported-scans', {
      method: 'POST',
      headers: { 'X-Admin-Api-Key': state.adminKey },
      body: formData,
    });
    let body = {};
    try { body = await response.json(); } catch (e) {}
    if (response.status === 201 && body.import_id) {
      const sig = body.signature_status || 'unsigned';
      resultEl.className = 'ok';
      resultEl.innerHTML =
        'Imported ' + escapeHtml(body.property_id) + ' / ' + escapeHtml(body.unit_id) +
        ' (' + escapeHtml(body.session_id) + '). ' +
        'Signature: <span class="badge badge-' + escapeHtml(sig) + '">' + escapeHtml(sig) + '</span>';
      loadImportsList();
    } else if (response.status === 401) {
      handleAuthFailure();
    } else {
      resultEl.className = 'error';
      resultEl.textContent = 'Import failed: ' + (body.message || response.statusText);
    }
  } catch (err) {
    resultEl.className = 'error';
    resultEl.textContent = 'Import failed: ' + err.message;
  }
}

async function loadImportsList() {
  const container = $('#importsList');
  if (!container) return;
  container.innerHTML = loadingHtml('Loading imported scans…');
  try {
    const data = await apiJson('/imported-scans');
    renderImportsList(data.imports || []);
  } catch (err) {
    renderError(container, 'Failed to load imported scans: ' + err.message, loadImportsList);
  }
}

function renderImportsList(imports) {
  if (!$('#importsList')) return;
  clientList('imports', imports, {
    toolbar: '#importsListTools',
    container: '#importsList',
    placeholder: 'Search property, unit or organisation',
    text: (item) => [item.property_id, item.unit_id, item.organisation_id, item.import_id].filter(Boolean).join(' '),
    chips: [['listing', 'Listing'], ['check_in', 'Check-in'], ['check_out', 'Check-out'], ['renovation', 'Renovation'], ['other', 'Other']],
    chip: (item) => item.purpose,
    date: (item) => item.imported_at,
    sorts: [
      ['newest', 'Newest import first', byText('imported_at', true)],
      ['oldest', 'Oldest import first', byText('imported_at', false)],
      ['property', 'Property A–Z', (x, y) => String(x.property_id || '').localeCompare(String(y.property_id || ''), undefined, { sensitivity: 'base' }) || String(x.unit_id || '').localeCompare(String(y.unit_id || ''), undefined, { sensitivity: 'base' })],
    ],
    render: renderImportRows,
  });
}

function renderImportRows(imports, container) {
  if (imports.length === 0) {
    container.innerHTML = emptyHtml('No imported scans yet. Upload a .vuuroscan file above to add one.');
    return;
  }
  const rows = imports.map((i) => {
    const sig = i.signature_status || 'unsigned';
    return '<tr data-import-id="' + escapeHtml(i.import_id) + '">' +
      '<td><code>' + escapeHtml(i.property_id) + '</code></td>' +
      '<td><code>' + escapeHtml(i.unit_id) + '</code></td>' +
      '<td><code>' + escapeHtml(i.organisation_id) + '</code></td>' +
      '<td>' + escapeHtml(i.purpose) + '</td>' +
      '<td><span class="badge badge-' + escapeHtml(sig) + '">' + escapeHtml(sig) + '</span></td>' +
      '<td>' + escapeHtml(formatTimestamp(i.imported_at)) + '</td>' +
      '<td><button class="open-import-btn primary small">Open</button></td>' +
      '</tr>';
  }).join('');
  container.innerHTML = wrapTable(
    '<table class="data-table"><thead><tr>' +
    '<th>Property</th><th>Unit</th><th>Organisation</th><th>Purpose</th>' +
    '<th>Signature</th><th>Imported</th><th></th>' +
    '</tr></thead><tbody>' + rows + '</tbody></table>');
  container.querySelectorAll('.open-import-btn').forEach((btn) => {
    btn.addEventListener('click', () => {
      const id = btn.closest('tr').getAttribute('data-import-id');
      openImport(id);
    });
  });
}

async function openImport(importId, options) {
  const opts = options || {};
  revokeAllBlobUrls();
  state.currentSessionId = null;
  showDetail('imports');
  if (!opts.fromHistory) setUrl('import=' + encodeURIComponent(importId), true);
  const container = $('#detailContent');
  container.innerHTML = loadingHtml('Loading imported scan…');
  try {
    const data = await apiJson('/imported-scans/' + encodeURIComponent(importId));
    renderImportDetail(data);
  } catch (err) {
    renderError(container, 'Failed to load the imported scan: ' + err.message, () => openImport(importId, { fromHistory: true }));
  }
}

function renderImportDetail(data) {
  const container = $('#detailContent');
  const payload = data.payload || {};
  const session = payload.session || {};
  const fp = payload.floor_plan || {};
  const exportsBlock = payload.exports || {};

  const rooms = fp.rooms || [];
  const notes = fp.notes || [];
  const photos = fp.photos || [];
  const totalArea = rooms.reduce((sum, r) => sum + (Number(r.floor_area_m2) || 0), 0);

  const roomRows = rooms.map((r) => {
    const roomType = roomTypeLabel(r.room_type ? (r.room_type.confirmed || r.room_type.guess || '') : '');
    const height = r.height_m !== null && r.height_m !== undefined ? Number(r.height_m).toFixed(2) : '-';
    const coverage = r.coverage ? r.coverage.score : '';
    return '<tr>' +
      '<td>' + escapeHtml(r.label) + '</td>' +
      '<td>' + escapeHtml(roomType) + '</td>' +
      '<td>' + (Number(r.floor_area_m2) || 0).toFixed(2) + '</td>' +
      '<td>' + (Number(r.perimeter_m) || 0).toFixed(2) + '</td>' +
      '<td>' + height + '</td>' +
      '<td>' + escapeHtml(r.confidence) + '</td>' +
      '<td>' + escapeHtml(coverage) + '</td>' +
      '</tr>';
  }).join('');

  const noteItems = notes.map((n) => {
    const scope = n.room_id ? 'Room ' + escapeHtml(n.room_id) : 'Unit-level';
    return '<li><div class="note-text">' + escapeHtml(n.text) + '</div>' +
      '<div class="note-meta">' + scope + ' · ' + escapeHtml(n.created_at) + '</div></li>';
  }).join('');

  const sig = data.signature_status || 'unsigned';
  const sigBadge = '<span class="badge badge-' + escapeHtml(sig) + '">' + escapeHtml(sig) + '</span>';
  const exportedFrom = data.scan_service_base_url || '(unknown origin)';

  const pngBase64 = exportsBlock.png_base64 || '';
  const pngOmittedTooLarge = exportsBlock.png_omitted_too_large === true;
  const pdfOmittedTooLarge = exportsBlock.pdf_omitted_too_large === true;
  const omissionNotes = [];
  if (pngOmittedTooLarge) omissionNotes.push('The plan image was too large to embed in this bundle.');
  if (pdfOmittedTooLarge) omissionNotes.push('The PDF export was too large to embed in this bundle.');
  const omissionHtml = omissionNotes.length > 0
    ? '<div class="publish-result warn">' + omissionNotes.map(escapeHtml).join(' ') + '</div>'
    : '';
  const pngHtml = pngBase64
    ? '<img id="importedFloorPlanImage" alt="Floor plan">'
    : '<p class="muted">No PNG drawing embedded in this bundle.</p>';

  container.innerHTML =
    '<div class="detail-header">' +
      '<h1>' + escapeHtml(data.property_id) + ' — ' + escapeHtml(data.unit_id) + '</h1>' +
      '<p class="meta">' +
        '<span>Org: <code>' + escapeHtml(data.organisation_id) + '</code></span>' +
        '<span>Purpose: ' + escapeHtml(data.purpose) + '</span>' +
        '<span>Exported: ' + escapeHtml(formatTimestamp(data.exported_at)) + '</span>' +
        '<span>Imported: ' + escapeHtml(formatTimestamp(data.imported_at)) + '</span>' +
      '</p>' +
      '<p class="meta">' +
        '<span>Origin: <code>' + escapeHtml(exportedFrom) + '</code></span>' +
        '<span>Origin session: <code>' + escapeHtml(data.session_id) + '</code></span>' +
        '<span>Signature: ' + sigBadge + '</span>' +
      '</p>' +
      '<p class="meta">' +
        '<span>' + rooms.length + ' room' + (rooms.length === 1 ? '' : 's') + '</span>' +
        '<span>' + totalArea.toFixed(1) + ' m² total</span>' +
      '</p>' +
    '</div>' +

    omissionHtml +
    '<div class="floor-plan">' + pngHtml + '</div>' +

    (pngBase64
      ? '<div class="actions"><button id="btnDownloadImportPng" class="primary">Download PNG</button>' +
        (exportsBlock.pdf_base64 ? '<button id="btnDownloadImportPdf" class="primary">Download PDF</button>' : '') +
        '</div>'
      : '') +

    '<h2>Rooms</h2>' +
    (rooms.length === 0
      ? '<p class="muted">No rooms in this imported scan.</p>'
      : wrapTable('<table class="data-table"><thead><tr>' +
        '<th>Room</th><th>Type</th><th>Area (m²)</th><th>Perimeter (m)</th>' +
        '<th>Height (m)</th><th>Confidence</th><th>Scan quality</th>' +
        '</tr></thead><tbody>' + roomRows + '</tbody></table>')) +

    '<h2>Photos (' + photos.length + ')</h2>' +
    (photos.length === 0
      ? '<p class="muted">None.</p>'
      : '<p class="muted">Photos are stored on the originating Scan Service and cannot be fetched from here.</p>') +

    '<h2>Notes (' + notes.length + ')</h2>' +
    '<ul class="notes-list">' + (noteItems || '<li class="muted">None.</li>') + '</ul>';

  if (pngBase64) {
    const img = document.getElementById('importedFloorPlanImage');
    if (img) img.src = 'data:image/png;base64,' + pngBase64;
  }

  const btnPng = document.getElementById('btnDownloadImportPng');
  if (btnPng) {
    btnPng.addEventListener('click', () => {
      downloadBase64Blob(pngBase64, 'image/png', 'floorplan-' + data.session_id + '.png');
    });
  }
  const btnPdf = document.getElementById('btnDownloadImportPdf');
  if (btnPdf && exportsBlock.pdf_base64) {
    btnPdf.addEventListener('click', () => {
      downloadBase64Blob(exportsBlock.pdf_base64, 'application/pdf', 'floorplan-' + data.session_id + '.pdf');
    });
  }
}

function downloadBase64Blob(base64, mime, filename) {
  const binary = atob(base64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  const blob = new Blob([bytes], { type: mime });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  document.body.removeChild(a);
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

const BUILD_STORAGE_KEY = 'vuuro.scan.admin.build';
const MODEL_CHUNK_BYTES = 6 * 1024 * 1024;
const buildState = { enabled: false, busy: false, chunkBytes: 4 * 1024 * 1024, maxBytes: 2 * 1024 * 1024 * 1024, pollTimer: null };

async function adminJson(method, path, body, headers) {
  const response = await api(path, { method, body, headers: headers || {}, allowNonOk: true, timeoutMs: 120000 });
  let data = {};
  try { data = await response.json(); } catch (e) { data = {}; }
  if (!response.ok) {
    const problem = new Error(data.message || data.error || ('HTTP ' + response.status));
    problem.status = response.status;
    problem.data = data;
    throw problem;
  }
  return data;
}

function buildTargetValue() {
  const checked = document.querySelector('input[name="buildTarget"]:checked');
  return checked ? checked.value : 'existing';
}

function updateBuildTarget() {
  const existing = buildTargetValue() === 'existing';
  $('#buildExisting').hidden = !existing;
  $('#buildNew').hidden = existing;
}

function showBuildError(text) {
  const el = $('#buildError');
  el.textContent = text;
  el.classList.remove('hidden');
  buildState.busy = false;
  $('#buildDropTitle').textContent = 'Drop the capture zip here';
  $('#buildDropSub').textContent = 'or click to choose a file';
}

const BUILD_STEP_WEIGHTS = { session: 3, photo: 72, plan: 17, upload: 8 };

function buildStepFraction(detail) {
  const text = String(detail || '');
  const count = text.match(/(\d+) of (\d+)/);
  if (count && Number(count[2]) > 0) return Math.min(1, Number(count[1]) / Number(count[2]));
  const percent = text.match(/(\d+)%/);
  if (percent) return Math.min(1, Number(percent[1]) / 100);
  return 0;
}

function renderBuildSteps(steps, detail) {
  const list = $('#buildSteps');
  list.textContent = '';
  steps.forEach((step) => {
    const item = document.createElement('li');
    item.className = 'is-' + step.state;
    item.textContent = step.label;
    list.appendChild(item);
  });
  if (steps.length === 0) return;
  const total = steps.reduce((sum, step) => sum + (BUILD_STEP_WEIGHTS[step.id] || 5), 0);
  let reached = 0;
  steps.forEach((step) => {
    const weight = BUILD_STEP_WEIGHTS[step.id] || 5;
    if (step.state === 'done') reached += weight;
    else if (step.state === 'running') reached += weight * 0.9 * buildStepFraction(detail);
  });
  const percent = Math.round(reached * 100 / total);
  buildState.barPercent = Math.max(buildState.barPercent || 0, percent);
  $('#buildBar').style.width = buildState.barPercent + '%';
}

function buildElapsedText(status) {
  const started = Number(status.started);
  if (!started) return '';
  const minutes = Math.floor((Date.now() / 1000 - started) / 60);
  return 'Building for ' + (minutes < 1 ? 'less than a minute' : minutes + ' min') + '. A full build usually takes 10 to 20 minutes, and the photo step is the longest.';
}

function rememberBuild(id) {
  try {
    if (id) localStorage.setItem(BUILD_STORAGE_KEY, id);
    else localStorage.removeItem(BUILD_STORAGE_KEY);
  } catch (e) {
    return;
  }
}

async function downloadBuildFile(buildId, name) {
  try {
    const blob = await apiBlob('/admin/api/builds/' + buildId + '/files/' + name);
    const url = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.href = url;
    link.download = name;
    document.body.appendChild(link);
    link.click();
    link.remove();
    setTimeout(() => URL.revokeObjectURL(url), 10000);
  } catch (err) {
    showToast('Download failed: ' + err.message);
  }
}

function renderBuildDone(buildId, status) {
  const done = $('#buildDone');
  const sessionId = status.session_id || '';
  const files = Array.isArray(status.files) ? status.files : [];
  done.innerHTML =
    '<strong>The Photo model and the 3D plan are on scan <code>' + escapeHtml(sessionId) + '</code>.</strong>' +
    (!status.tour_url && status.detail ? '<p>' + escapeHtml(status.detail) + '</p>' : '') +
    '<p>To put them on another Scan Service, for example scan.vuuro.com, download the two files and upload them on that scan\'s page in that admin, under 3D scan from a PC.</p>' +
    '<div class="actions">' +
      (tourLinkPath(status.tour_url) ? '<a class="button-link primary" href="' + escapeHtml(tourLinkPath(status.tour_url)) + '#/model" target="_blank" rel="noopener">View 3D scan</a>' : '') +
      (sessionId ? '<button type="button" id="buildOpenScan">Open the scan page</button>' : '') +
      files.map((name) => '<button type="button" data-build-file="' + escapeHtml(name) + '">Download ' + escapeHtml(name) + '</button>').join('') +
    '</div>';
  done.classList.remove('hidden');
  const openBtn = done.querySelector('#buildOpenScan');
  if (openBtn) openBtn.addEventListener('click', () => openSession(sessionId));
  done.querySelectorAll('[data-build-file]').forEach((btn) => {
    btn.addEventListener('click', () => downloadBuildFile(buildId, btn.getAttribute('data-build-file')));
  });
}

function pollBuild(id) {
  clearTimeout(buildState.pollTimer);
  rememberBuild(id);
  adminJson('GET', '/admin/api/builds/' + id).then((status) => {
    renderBuildSteps(Array.isArray(status.steps) ? status.steps : [], status.detail);
    $('#buildBar').parentElement.classList.toggle('is-running', status.state === 'running');
    const elapsed = status.state === 'running' ? buildElapsedText(status) : '';
    $('#buildDetail').textContent = [status.detail ? String(status.detail).trim() : '', elapsed].filter(Boolean).join(' · ');
    if (!buildState.listShownRunning && status.state === 'running') {
      buildState.listShownRunning = true;
      loadBuildList();
    }
    if (status.state === 'failed') {
      rememberBuild('');
      showBuildError(status.error || 'The build failed.');
      loadBuildList();
      return;
    }
    if (status.state === 'done') {
      rememberBuild('');
      buildState.busy = false;
      $('#buildBar').style.width = '100%';
      $('#buildDetail').textContent = '';
      $('#buildDropTitle').textContent = 'Drop another capture zip here';
      $('#buildDropSub').textContent = 'or click to choose a file';
      renderBuildDone(id, status);
      loadBuildList();
      return;
    }
    buildState.pollTimer = setTimeout(() => pollBuild(id), 2000);
  }, (problem) => {
    if (problem.status === 404) {
      rememberBuild('');
      showBuildError('This build is no longer on this computer.');
      return;
    }
    buildState.pollTimer = setTimeout(() => pollBuild(id), 4000);
  });
}

function sendBuildChunk(id, file, offset, attempt) {
  const end = Math.min(offset + buildState.chunkBytes, file.size);
  return adminJson('POST', '/admin/api/builds/' + id + '/chunks', file.slice(offset, end), {
    'X-Upload-Offset': String(offset),
    'X-Upload-Total': String(file.size),
  }).then(() => end, (problem) => {
    if (attempt < 2 && problem.status !== 422 && problem.status !== 413 && problem.status !== 401) {
      const resume = problem.status === 409 && problem.data && typeof problem.data.received_bytes === 'number' ? problem.data.received_bytes : offset;
      return sendBuildChunk(id, file, resume, attempt + 1);
    }
    throw problem;
  });
}

async function uploadBuildZip(id, file) {
  let offset = 0;
  while (offset < file.size) {
    offset = await sendBuildChunk(id, file, offset, 0);
    $('#buildBar').style.width = Math.round(offset * 100 / file.size) + '%';
    $('#buildDetail').textContent = 'Sending the zip… ' + Math.round(offset * 100 / file.size) + '%';
  }
}

async function readZipEntryText(file, matcher) {
  const tailSize = Math.min(file.size, 65536 + 22 + 20 + 56);
  const tail = new DataView(await file.slice(file.size - tailSize).arrayBuffer());
  let eocd = -1;
  for (let i = tail.byteLength - 22; i >= 0; i--) {
    if (tail.getUint32(i, true) === 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) return null;
  let count = tail.getUint16(eocd + 10, true);
  let cdSize = tail.getUint32(eocd + 12, true);
  let cdOffset = tail.getUint32(eocd + 16, true);
  if (cdOffset === 0xFFFFFFFF || cdSize === 0xFFFFFFFF || count === 0xFFFF) {
    const locator = eocd - 20;
    if (locator < 0 || tail.getUint32(locator, true) !== 0x07064b50) return null;
    const recordOffset = Number(tail.getBigUint64(locator + 8, true));
    const record = new DataView(await file.slice(recordOffset, recordOffset + 56).arrayBuffer());
    if (record.byteLength < 56 || record.getUint32(0, true) !== 0x06064b50) return null;
    cdSize = Number(record.getBigUint64(40, true));
    cdOffset = Number(record.getBigUint64(48, true));
  }
  if (cdSize <= 0 || cdSize > 64 * 1024 * 1024 || cdOffset + cdSize > file.size) return null;
  const cd = new DataView(await file.slice(cdOffset, cdOffset + cdSize).arrayBuffer());
  const decoder = new TextDecoder();
  let p = 0;
  while (p + 46 <= cd.byteLength && cd.getUint32(p, true) === 0x02014b50) {
    const method = cd.getUint16(p + 10, true);
    let compressedSize = cd.getUint32(p + 20, true);
    let size = cd.getUint32(p + 24, true);
    const nameLength = cd.getUint16(p + 28, true);
    const extraLength = cd.getUint16(p + 30, true);
    const commentLength = cd.getUint16(p + 32, true);
    let localOffset = cd.getUint32(p + 42, true);
    const name = decoder.decode(new Uint8Array(cd.buffer, cd.byteOffset + p + 46, nameLength));
    if (matcher(name)) {
      let e = p + 46 + nameLength;
      const extraEnd = e + extraLength;
      while (e + 4 <= extraEnd) {
        const id = cd.getUint16(e, true);
        const length = cd.getUint16(e + 2, true);
        if (id === 0x0001) {
          let q = e + 4;
          if (size === 0xFFFFFFFF) { size = Number(cd.getBigUint64(q, true)); q += 8; }
          if (compressedSize === 0xFFFFFFFF) { compressedSize = Number(cd.getBigUint64(q, true)); q += 8; }
          if (localOffset === 0xFFFFFFFF) { localOffset = Number(cd.getBigUint64(q, true)); }
        }
        e += 4 + length;
      }
      if (compressedSize > 4 * 1024 * 1024) return null;
      const local = new DataView(await file.slice(localOffset, localOffset + 30).arrayBuffer());
      if (local.byteLength < 30 || local.getUint32(0, true) !== 0x04034b50) return null;
      const start = localOffset + 30 + local.getUint16(26, true) + local.getUint16(28, true);
      const raw = file.slice(start, start + compressedSize);
      if (method === 0) return raw.text();
      if (method === 8 && typeof DecompressionStream === 'function') {
        return new Response(raw.stream().pipeThrough(new DecompressionStream('deflate-raw'))).text();
      }
      return null;
    }
    p += 46 + nameLength + extraLength + commentLength;
  }
  return null;
}

async function readCaptureSessionId(file) {
  const text = await readZipEntryText(file, (name) => name === 'capture.json' || /^[^/]+\/capture\.json$/.test(name));
  if (!text) return null;
  const capture = JSON.parse(text);
  const id = capture && typeof capture.session_id === 'string' ? capture.session_id.trim().toLowerCase() : '';
  return /^[0-9a-f-]{8,64}$/.test(id) ? id : null;
}

function buildRequestBody(file) {
  if (buildTargetValue() === 'existing') {
    const sessionId = $('#buildSessionId').value.trim();
    if (!sessionId) throw new Error('Fill in the scan ID, or choose Make a new scan.');
    return { session_id: sessionId };
  }
  const body = { new: true, purpose: $('#buildPurpose').value };
  [['property_id', '#buildPropertyId'], ['unit_id', '#buildUnitId'], ['organisation_id', '#buildOrganisationId'], ['floor', '#buildFloor']].forEach(([key, selector]) => {
    const value = $(selector).value.trim();
    if (value) body[key] = value;
  });
  return body;
}

function setBuildNote(html, kind) {
  const note = $('#buildTargetNote');
  if (!html) {
    note.classList.add('hidden');
    note.innerHTML = '';
    return;
  }
  note.className = 'result-box ' + (kind || 'warn');
  note.innerHTML = html;
}

function waitForStartClick(file, uploadDone) {
  const button = $('#buildStartBtn');
  button.hidden = false;
  button.disabled = false;
  const refreshLabel = () => {
    button.textContent = uploadDone.value ? 'Start build' : 'Start build when the zip is sent';
    if (uploadDone.value && !button.disabled) {
      $('#buildBar').style.width = '0%';
      $('#buildDetail').textContent = 'The zip is sent. Nothing is built yet: the build starts when you press Start build.';
    }
  };
  refreshLabel();
  const timer = setInterval(refreshLabel, 500);
  return new Promise((resolve) => {
    const onClick = () => {
      let body;
      try {
        body = buildRequestBody(file);
      } catch (err) {
        setBuildNote(escapeHtml(err.message), 'error');
        return;
      }
      clearInterval(timer);
      button.removeEventListener('click', onClick);
      button.disabled = true;
      button.textContent = uploadDone.value ? 'Starting…' : 'Waiting for the zip…';
      resolve(body);
    };
    button.addEventListener('click', onClick);
  });
}

function switchToNewScan() {
  const radio = document.querySelector('input[name="buildTarget"][value="new"]');
  if (radio) radio.checked = true;
  updateBuildTarget();
  const first = $('#buildPropertyId');
  if (first) first.focus();
}

async function decideBuildTarget(file, uploadDone) {
  if (buildTargetValue() === 'existing' && $('#buildSessionId').value.trim()) {
    return { session_id: $('#buildSessionId').value.trim() };
  }
  if (buildTargetValue() === 'new') {
    setBuildNote('The zip is being sent. Fill in the scan details if you like, then press Start build. Empty fields get a default.', 'warn');
    return waitForStartClick(file, uploadDone);
  }
  let zipScanId = null;
  try {
    zipScanId = await readCaptureSessionId(file);
  } catch (err) {
    zipScanId = null;
  }
  if (zipScanId) {
    let scan = null;
    try {
      await adminJson('GET', '/admin/storage/' + encodeURIComponent(zipScanId));
      scan = await adminJson('GET', '/scan-sessions/' + encodeURIComponent(zipScanId));
    } catch (err) {
      scan = null;
    }
    if (scan) {
      const label = scan.property_id ? escapeHtml(scan.property_id) + ' — ' + escapeHtml(scan.unit_id || '') : 'scan';
      setBuildNote('This capture belongs to <strong>' + label + '</strong> (<code>' + escapeHtml(zipScanId.slice(0, 8)) + '</code>). The build goes there.', 'ok');
      $('#buildSessionId').value = zipScanId;
      return { session_id: zipScanId };
    }
    switchToNewScan();
    setBuildNote('This capture was made for scan <code>' + escapeHtml(zipScanId) + '</code>, which is not on this server, so a new scan is made here. The zip keeps sending in the background. Fill in the details if you like, then press Start build. Empty fields get a default.', 'warn');
    return waitForStartClick(file, uploadDone);
  }
  switchToNewScan();
  setBuildNote('This zip does not say which scan it belongs to, so a new scan is made here. The zip keeps sending in the background. Fill in the details if you like, then press Start build. Empty fields get a default.', 'warn');
  return waitForStartClick(file, uploadDone);
}

function warnWhileSending(event) {
  event.preventDefault();
  event.returnValue = '';
}

async function startBuild(file) {
  if (buildState.busy) return;
  $('#buildError').classList.add('hidden');
  $('#buildDone').classList.add('hidden');
  $('#buildSame').classList.add('hidden');
  setBuildNote('');
  $('#buildStartBtn').hidden = true;
  if (!/\.zip$/i.test(file.name)) {
    showBuildError('Choose the .zip that the app exports.');
    return;
  }
  if (file.size > buildState.maxBytes) {
    showBuildError('That zip is larger than 2 GB.');
    return;
  }
  buildState.busy = true;
  $('#buildDropTitle').textContent = file.name;
  $('#buildDropSub').textContent = (file.size / 1048576).toFixed(1) + ' MB';
  $('#buildProgress').hidden = false;
  $('#buildSteps').textContent = '';
  $('#buildBar').style.width = '0%';
  $('#buildDetail').textContent = 'Sending the zip… 0%';
  const uploadDone = { value: false };
  let buildId = null;
  try {
    const created = await adminJson('POST', '/admin/api/builds', JSON.stringify({ max_frames: $('#buildQuick').checked ? 80 : 0, zip_name: file.name }), { 'Content-Type': 'application/json' });
    buildId = created.id;
    window.addEventListener('beforeunload', warnWhileSending);
    const upload = uploadBuildZip(created.id, file).finally(() => {
      window.removeEventListener('beforeunload', warnWhileSending);
    }).then(() => {
      uploadDone.value = true;
      $('#buildDetail').textContent = 'The zip is sent.';
    });
    const [, target] = await Promise.all([upload, decideBuildTarget(file, uploadDone)]);
    $('#buildStartBtn').hidden = true;
    $('#buildBar').style.width = '0%';
    buildState.barPercent = 0;
    buildState.listShownRunning = false;
    setBuildNote('');
    $('#buildDetail').textContent = 'Starting the build…';
    const started = await adminJson('POST', '/admin/api/builds/' + created.id + '/start', JSON.stringify(target), { 'Content-Type': 'application/json' });
    if (started.started === false && started.same_build) {
      $('#buildDetail').textContent = '';
      showSameBuild(created.id, started.same_build);
      return;
    }
    buildId = null;
    pollBuild(created.id);
  } catch (err) {
    $('#buildStartBtn').hidden = true;
    if (buildId) {
      try {
        await adminJson('DELETE', '/admin/api/builds/' + buildId);
      } catch (cleanupErr) {
        console.warn('Could not remove the unfinished build', cleanupErr);
      }
    }
    showBuildError((err.message || 'The upload failed.') + ' Nothing was kept, so drop the zip again to retry.');
  }
}

async function loadBuildConfig() {
  const section = $('#buildSection');
  try {
    const config = await adminJson('GET', '/admin/api/builds/config');
    buildState.enabled = config.enabled === true;
    if (typeof config.max_bytes === 'number') buildState.maxBytes = config.max_bytes;
    if (typeof config.chunk_bytes === 'number') buildState.chunkBytes = config.chunk_bytes;
  } catch (err) {
    buildState.enabled = false;
  }
  section.hidden = !buildState.enabled;
  if (!buildState.enabled) return;
  loadBuildList();
  if (buildState.busy) return;
  let saved = '';
  try { saved = localStorage.getItem(BUILD_STORAGE_KEY) || ''; } catch (e) { saved = ''; }
  if (/^[0-9a-f]{32}$/.test(saved)) {
    buildState.busy = true;
    $('#buildProgress').hidden = false;
    $('#buildDropTitle').textContent = 'A build is running';
    $('#buildDropSub').textContent = 'This page follows it';
    pollBuild(saved);
  }
}

function setupBuildSection() {
  const zone = $('#buildDropZone');
  const input = $('#buildFileInput');
  document.querySelectorAll('input[name="buildTarget"]').forEach((radio) => radio.addEventListener('change', updateBuildTarget));
  $('#buildForm').addEventListener('submit', (e) => e.preventDefault());
  zone.addEventListener('click', () => { if (!buildState.busy) input.click(); });
  zone.addEventListener('keydown', (e) => {
    if ((e.key === 'Enter' || e.key === ' ') && !buildState.busy) {
      e.preventDefault();
      input.click();
    }
  });
  input.addEventListener('change', () => {
    if (input.files && input.files[0]) startBuild(input.files[0]);
    input.value = '';
  });
  zone.addEventListener('dragover', (e) => { e.preventDefault(); zone.classList.add('dragover'); });
  zone.addEventListener('dragleave', () => zone.classList.remove('dragover'));
  zone.addEventListener('drop', (e) => {
    e.preventDefault();
    zone.classList.remove('dragover');
    const files = e.dataTransfer && e.dataTransfer.files;
    if (files && files[0] && !buildState.busy) startBuild(files[0]);
  });
  updateBuildTarget();
}

function megabytes(bytes) {
  return (Number(bytes) / 1048576).toFixed(1) + ' MB';
}

function pcModelStatusHtml(model) {
  if (!model) return '<p class="muted">This scan has no 3D scan yet.</p>';
  const parts = ['3D scan: ' + megabytes(model.bytes)];
  if (model.uploaded_at) parts.push('uploaded ' + formatTimestamp(model.uploaded_at));
  parts.push(model.plan_url ? '3D plan: ' + megabytes(model.plan_bytes) : 'no 3D plan');
  return '<p class="muted">' + escapeHtml(parts.join(' · ')) + '</p>';
}

async function sha256Hex(file) {
  if (!window.crypto || !window.crypto.subtle) {
    throw new Error('This browser cannot check the file here. Open the admin over https or on this computer.');
  }
  const digest = await window.crypto.subtle.digest('SHA-256', await file.arrayBuffer());
  return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, '0')).join('');
}

async function uploadPcModel(sessionId, modelFile, planFile, report) {
  const base = '/scan-sessions/' + encodeURIComponent(sessionId);
  report('Checking the Photo model…');
  const sha256 = await sha256Hex(modelFile);
  let offset = 0;
  while (offset < modelFile.size) {
    const end = Math.min(offset + MODEL_CHUNK_BYTES, modelFile.size);
    await adminJson('POST', base + '/lidar-model/chunks', modelFile.slice(offset, end), {
      'Content-Type': 'application/octet-stream',
      'X-Upload-Offset': String(offset),
      'X-Upload-Total': String(modelFile.size),
    });
    offset = end;
    report('Sending the Photo model… ' + Math.round(offset * 100 / modelFile.size) + '%');
  }
  await adminJson('POST', base + '/lidar-model/complete', JSON.stringify({ total_bytes: modelFile.size, sha256 }), { 'Content-Type': 'application/json' });
  if (planFile) {
    report('Sending the 3D plan…');
    await adminJson('POST', base + '/lidar-plan', planFile, { 'Content-Type': 'model/gltf-binary' });
  }
}

async function setupPcModel(sessionId) {
  const container = $('#pcModel');
  if (!container) return;
  let model = null;
  try {
    const tour = await adminJson('GET', '/scan-sessions/' + encodeURIComponent(sessionId) + '/tour.json');
    model = tour.lidar_model || null;
  } catch (err) {
    model = null;
  }
  if (state.currentSessionId !== sessionId) return;
  container.innerHTML =
    '<div id="pcModelStatus">' + pcModelStatusHtml(model) + '</div>' +
    '<p>Upload the Photo model and the 3D plan that a PC built from this scan\'s capture zip. People who open this scan\'s tour link see them right away.</p>' +
    '<div class="field"><label for="pcModelFile">Photo model (photo-model.glb)</label><input type="file" id="pcModelFile" accept=".glb,model/gltf-binary"></div>' +
    '<div class="field"><label for="pcPlanFile">3D plan (3d-plan.glb, optional)</label><input type="file" id="pcPlanFile" accept=".glb,model/gltf-binary"></div>' +
    (model ? '<label class="check"><input type="checkbox" id="pcReplace"> Replace the 3D scan this scan has now, including one sent from the phone</label>' : '') +
    '<div class="actions"><button type="button" class="primary" id="pcUploadBtn">Upload to this scan</button></div>' +
    '<div id="pcModelResult" class="result-box hidden"></div>';
  const button = container.querySelector('#pcUploadBtn');
  const result = container.querySelector('#pcModelResult');
  const report = (text, kind) => {
    result.className = 'result-box ' + (kind || 'warn');
    result.textContent = text;
  };
  button.addEventListener('click', async () => {
    const modelFile = container.querySelector('#pcModelFile').files[0];
    const planFile = container.querySelector('#pcPlanFile').files[0] || null;
    const replace = container.querySelector('#pcReplace');
    if (!modelFile) {
      report('Choose the Photo model first.', 'error');
      return;
    }
    if (!/\.glb$/i.test(modelFile.name) || (planFile && !/\.glb$/i.test(planFile.name))) {
      report('Both files must be .glb files.', 'error');
      return;
    }
    if (replace && !replace.checked) {
      report('Tick the box to confirm that the current 3D scan is replaced.', 'error');
      return;
    }
    button.disabled = true;
    try {
      await uploadPcModel(sessionId, modelFile, planFile, (text) => report(text));
      report('The Photo model' + (planFile ? ' and the 3D plan are' : ' is') + ' on this scan now.', 'ok');
      try {
        const tour = await adminJson('GET', '/scan-sessions/' + encodeURIComponent(sessionId) + '/tour.json');
        const status = container.querySelector('#pcModelStatus');
        if (status) status.innerHTML = pcModelStatusHtml(tour.lidar_model || null);
      } catch (err) {
        report('The upload worked, but the new details could not be loaded: ' + err.message, 'warn');
      }
    } catch (err) {
      report('Upload failed: ' + err.message, 'error');
    } finally {
      button.disabled = false;
    }
  });
}

function tourLinkPath(url) {
  if (!url) return null;
  try {
    const u = new URL(url, location.href);
    if (!/^\/tour\/[0-9a-fA-F-]{8,}$/.test(u.pathname)) return null;
    return u.pathname + u.search;
  } catch (e) {
    return null;
  }
}

function buildLabel(build) {
  return build.zip_name || ('Build ' + build.id.slice(0, 8));
}

function buildFilesText(build) {
  const files = build.files || {};
  const parts = [];
  if (files['photo-model.glb']) parts.push('Photo model ' + megabytes(files['photo-model.glb']));
  if (files['3d-plan.glb']) parts.push('3D plan ' + megabytes(files['3d-plan.glb']));
  return parts.join(' · ');
}

function buildStateText(build) {
  if (build.state === 'done') return build.quick ? 'Done (quick preview)' : 'Done';
  if (build.state === 'running') return 'Building…';
  if (build.state === 'waiting') return 'Zip sent, not built yet';
  if (build.state === 'uploading') return 'Zip not fully sent';
  if (build.state === 'failed') return 'Failed';
  return build.state || 'Unknown';
}

function buildScansHtml(build) {
  const ids = Array.from(new Set([build.session_id].concat(build.attached_to || []).filter(Boolean)));
  if (ids.length === 0) return '<span class="muted">Not on a scan</span>';
  return ids.map((id) => '<button type="button" class="link-btn" data-open-scan="' + escapeHtml(id) + '">' + escapeHtml(id.slice(0, 8)) + '</button>').join(' ');
}

function renderBuildList(builds) {
  clientList('builds', builds, {
    toolbar: '#buildListTools',
    container: '#buildList',
    placeholder: 'Search zip name or scan ID',
    text: (build) => [buildLabel(build), build.id, build.session_id].concat(build.attached_to || []).filter(Boolean).join(' '),
    chips: [['done', 'Done'], ['running', 'Building'], ['waiting', 'Not built yet'], ['failed', 'Failed']],
    chip: (build) => build.state === 'uploading' ? 'waiting' : build.state,
    date: (build) => build.created_at,
    sorts: [
      ['newest', 'Newest first', byText('created_at', true)],
      ['oldest', 'Oldest first', byText('created_at', false)],
      ['largest', 'Largest zip', (x, y) => (y.zip_bytes || 0) - (x.zip_bytes || 0)],
      ['name', 'Zip name A–Z', (x, y) => buildLabel(x).localeCompare(buildLabel(y), undefined, { sensitivity: 'base' })],
    ],
    render: renderBuildRows,
  });
}

function renderBuildRows(builds, container) {
  if (!builds.length) {
    container.innerHTML = emptyHtml('No builds on this computer yet.');
    return;
  }
  container.innerHTML = builds.map((build) => {
    const done = build.state === 'done' && build.files && build.files['photo-model.glb'];
    return '<div class="build-row" data-build-id="' + escapeHtml(build.id) + '">' +
      '<div class="build-main">' +
        '<strong>' + escapeHtml(buildLabel(build)) + '</strong>' +
        '<span class="muted">' + escapeHtml(formatTimestamp(build.created_at)) + ' · ' + escapeHtml(buildStateText(build)) + (build.zip_bytes ? ' · zip ' + megabytes(build.zip_bytes) : '') + '</span>' +
        (done ? '<span class="muted">' + escapeHtml(buildFilesText(build)) + '</span>' : '') +
        (build.state === 'failed' && build.error ? '<span class="error">' + escapeHtml(String(build.error).slice(0, 240)) + '</span>' : '') +
        '<span>On scan: ' + buildScansHtml(build) + '</span>' +
      '</div>' +
      '<div class="build-actions">' +
        (done && tourLinkPath(build.tour_url) ? '<a class="button-link" href="' + escapeHtml(tourLinkPath(build.tour_url)) + '#/model" target="_blank" rel="noopener">View 3D scan</a>' : '') +
        (done ? '<span class="attach-form"><input type="text" placeholder="Scan ID" data-attach-input spellcheck="false"><button type="button" data-attach>Add to scan</button></span>' : '') +
        (done ? '<button type="button" data-row-file="photo-model.glb">Download Photo model</button>' : '') +
        (done && build.files['3d-plan.glb'] ? '<button type="button" data-row-file="3d-plan.glb">Download 3D plan</button>' : '') +
        (build.state !== 'running' ? '<button type="button" class="danger-btn" data-delete-build>Delete</button>' : '') +
      '</div>' +
      '<p class="build-row-result hidden"></p>' +
    '</div>';
  }).join('');

  container.querySelectorAll('.build-row').forEach((row) => {
    const id = row.getAttribute('data-build-id');
    const result = row.querySelector('.build-row-result');
    const say = (text, isError) => {
      result.textContent = text;
      result.className = 'build-row-result ' + (isError ? 'error' : 'muted');
    };
    row.querySelectorAll('[data-open-scan]').forEach((btn) => btn.addEventListener('click', () => openSession(btn.getAttribute('data-open-scan'))));
    row.querySelectorAll('[data-row-file]').forEach((btn) => btn.addEventListener('click', () => downloadBuildFile(id, btn.getAttribute('data-row-file'))));
    const attachBtn = row.querySelector('[data-attach]');
    if (attachBtn) {
      attachBtn.addEventListener('click', async () => {
        const sessionId = row.querySelector('[data-attach-input]').value.trim();
        if (!sessionId) {
          say('Fill in the scan ID first.', true);
          return;
        }
        if (attachBtn.dataset.confirm !== '1') {
          attachBtn.dataset.confirm = '1';
          attachBtn.textContent = 'Replace its 3D scan?';
          say('This replaces the 3D scan that scan has now, including one sent from the phone. Click again to go ahead.', false);
          return;
        }
        attachBtn.disabled = true;
        say('Adding the 3D scan…', false);
        try {
          await adminJson('POST', '/admin/api/builds/' + id + '/attach', JSON.stringify({ session_id: sessionId }), { 'Content-Type': 'application/json' });
          await loadBuildList();
          showToast('The 3D scan is on scan ' + sessionId.slice(0, 8) + ' now.');
        } catch (err) {
          attachBtn.disabled = false;
          attachBtn.dataset.confirm = '';
          attachBtn.textContent = 'Add to scan';
          say('Could not add it: ' + err.message, true);
        }
      });
    }
    const deleteBtn = row.querySelector('[data-delete-build]');
    if (deleteBtn) {
      deleteBtn.addEventListener('click', async () => {
        if (deleteBtn.dataset.confirm !== '1') {
          deleteBtn.dataset.confirm = '1';
          deleteBtn.textContent = 'Delete for good?';
          say('This removes the zip and the built files from this computer. Scans that use the 3D scan keep it.', false);
          return;
        }
        deleteBtn.disabled = true;
        try {
          await adminJson('DELETE', '/admin/api/builds/' + id);
          await loadBuildList();
        } catch (err) {
          deleteBtn.disabled = false;
          say('Could not delete: ' + err.message, true);
        }
      });
    }
  });
}

async function loadBuildList() {
  const container = $('#buildList');
  if (!container) return;
  try {
    const data = await adminJson('GET', '/admin/api/builds');
    renderBuildList(Array.isArray(data.builds) ? data.builds : []);
  } catch (err) {
    renderError(container, 'Could not load the builds: ' + err.message, loadBuildList);
  }
}

function showSameBuild(newId, same) {
  const box = $('#buildSame');
  box.innerHTML =
    '<strong>This zip was built before</strong> (' + escapeHtml(formatTimestamp(same.created_at)) + (same.quick ? ', quick preview' : '') + '). ' +
    'Use that build to save 10 to 20 minutes, or build it again.' +
    '<div class="actions">' +
      '<button type="button" class="primary" id="sameUse">Use the earlier build</button>' +
      '<button type="button" id="sameRebuild">Build again</button>' +
    '</div>';
  box.classList.remove('hidden');
  box.querySelector('#sameUse').addEventListener('click', async () => {
    box.classList.add('hidden');
    try {
      await adminJson('DELETE', '/admin/api/builds/' + newId);
    } catch (err) {
      showToast('The extra upload could not be removed: ' + err.message);
    }
    buildState.busy = false;
    $('#buildProgress').hidden = true;
    $('#buildDropTitle').textContent = 'Drop the capture zip here';
    $('#buildDropSub').textContent = 'or click to choose a file';
    await loadBuildList();
    const row = document.querySelector('.build-row[data-build-id="' + same.id + '"]');
    if (row) {
      row.classList.add('highlight');
      row.scrollIntoView({ behavior: 'smooth', block: 'center' });
      const input = row.querySelector('[data-attach-input]');
      const target = $('#buildSessionId').value.trim();
      if (input && target && buildTargetValue() === 'existing') input.value = target;
    }
  });
  box.querySelector('#sameRebuild').addEventListener('click', async () => {
    box.classList.add('hidden');
    try {
      await adminJson('POST', '/admin/api/builds/' + newId + '/start', JSON.stringify({ force: true }), { 'Content-Type': 'application/json' });
      pollBuild(newId);
    } catch (err) {
      showBuildError(err.message || 'The build did not start.');
    }
  });
}

function sizeText(bytes) {
  const value = Number(bytes) || 0;
  if (value >= 1024 * 1024 * 1024) return (value / (1024 * 1024 * 1024)).toFixed(2) + ' GB';
  if (value >= 1024 * 1024) return (value / (1024 * 1024)).toFixed(1) + ' MB';
  if (value >= 1024) return Math.round(value / 1024) + ' KB';
  return value + ' B';
}

function storageKindsText(kinds) {
  const k = kinds || {};
  return '3D models ' + sizeText(k.models) + ' · LiDAR captures ' + sizeText(k.captures) + ' · photos ' + sizeText(k.photos) + ' · tour photos ' + sizeText(k.tour_photos) + (k.test_renders ? ' · test renders ' + sizeText(k.test_renders) : '');
}

function showStorage(options) {
  const opts = options || {};
  showView('storage');
  setTopnav('storage');
  if (!opts.fromHistory) setUrl('view=storage', opts.push !== false);
  loadStorage();
}

async function loadStorage() {
  const container = $('#storageContent');
  container.innerHTML = loadingHtml('Adding up the storage…');
  try {
    const data = await adminJson('GET', '/admin/storage' + (storageSort === 'largest' ? '' : '?sort=' + encodeURIComponent(storageSort)));
    renderStorage(data);
  } catch (err) {
    renderError(container, 'Could not load the storage: ' + err.message, loadStorage);
  }
}

let storageSort = 'largest';
let storageData = null;

function storageScanOrder(x, y) {
  if (storageSort === 'smallest') return (x.bytes || 0) - (y.bytes || 0);
  if (storageSort === 'newest') return String(y.created_at || '').localeCompare(String(x.created_at || ''));
  if (storageSort === 'oldest') return String(x.created_at || '').localeCompare(String(y.created_at || ''));
  return (y.bytes || 0) - (x.bytes || 0);
}

function storageGroups(scans) {
  const properties = new Map();
  scans.forEach((scan) => {
    const propertyKey = scan.property_id || '(no property)';
    const unitKey = scan.unit_id || '(no unit)';
    if (!properties.has(propertyKey)) properties.set(propertyKey, { name: propertyKey, bytes: 0, count: 0, units: new Map() });
    const property = properties.get(propertyKey);
    property.bytes += scan.bytes || 0;
    property.count += 1;
    if (!property.units.has(unitKey)) property.units.set(unitKey, []);
    property.units.get(unitKey).push(scan);
  });
  const groups = Array.from(properties.values());
  groups.forEach((property) => {
    property.units.forEach((unitScans) => unitScans.sort(storageScanOrder));
    property.first = Array.from(property.units.values()).flat().sort(storageScanOrder)[0];
  });
  if (storageSort === 'property') return groups.sort((x, y) => x.name.localeCompare(y.name, undefined, { sensitivity: 'base' }));
  if (storageSort === 'largest') return groups.sort((x, y) => y.bytes - x.bytes);
  if (storageSort === 'smallest') return groups.sort((x, y) => x.bytes - y.bytes);
  return groups.sort((x, y) => storageScanOrder(x.first, y.first));
}

function storageScanRow(scan) {
  const kinds = scan.kinds || {};
  return '<div class="build-row storage-row" data-scan-id="' + escapeHtml(scan.id) + '">' +
    '<div class="build-main">' +
      '<strong>' + escapeHtml(formatTimestamp(scan.created_at)) + '</strong> <code>' + escapeHtml(scan.id.slice(0, 8)) + '</code>' +
      '<span class="muted">' + escapeHtml(scan.organisation_id) + ' · ' + escapeHtml(scan.purpose) + '</span>' +
      '<span><strong>' + escapeHtml(sizeText(scan.bytes)) + '</strong> <span class="muted">' + escapeHtml(storageKindsText(kinds)) + '</span></span>' +
    '</div>' +
    '<div class="build-actions">' +
      '<button type="button" data-storage-open>Open</button>' +
      (kinds.captures > 0 ? '<button type="button" class="danger-btn" data-storage-kind="captures">Delete capture</button>' : '') +
      (kinds.models > 0 ? '<button type="button" class="danger-btn" data-storage-kind="models">Delete 3D model</button>' : '') +
      '<button type="button" class="danger-btn" data-storage-delete>Delete scan</button>' +
    '</div>' +
    '<p class="build-row-result hidden"></p>' +
  '</div>';
}

function renderStorage(data) {
  storageData = data;
  const container = $('#storageContent');
  const scans = Array.isArray(data.scans) ? data.scans : [];
  const groups = storageGroups(scans);
  const openGroups = new Set(Array.from(container.querySelectorAll('details.storage-group[open]')).map((el) => el.getAttribute('data-property')));
  const disk = data.disk_free_bytes !== null && data.disk_free_bytes !== undefined
    ? sizeText(data.disk_free_bytes) + ' free' + (data.disk_total_bytes ? ' of ' + sizeText(data.disk_total_bytes) : '')
    : 'unknown';
  container.innerHTML =
    '<div class="storage-totals">' +
      '<div class="storage-tile"><span class="muted">Scans</span><strong>' + escapeHtml(String(data.scan_count || 0)) + '</strong></div>' +
      '<div class="storage-tile"><span class="muted">Used by scans</span><strong>' + escapeHtml(sizeText(data.total_bytes)) + '</strong></div>' +
      '<div class="storage-tile"><span class="muted">Disk</span><strong>' + escapeHtml(disk) + '</strong></div>' +
    '</div>' +
    '<p class="muted">' + escapeHtml(storageKindsText(data.kinds)) + ' · database ' + escapeHtml(sizeText(data.database_bytes)) + '</p>' +
    (data.orphan_folders ? '<div class="build-row storage-orphans"><div class="build-main"><span>' + escapeHtml(String(data.orphan_folders)) + ' folders (' + escapeHtml(sizeText(data.orphan_bytes)) + ') belong to no scan on this server.</span></div><div class="build-actions"><button type="button" class="danger-btn" id="storageOrphanBtn">Remove these folders</button></div><p class="build-row-result hidden" id="storageOrphanResult"></p></div>' : '') +
    (data.local_build_bytes ? '<p class="muted">Builds from capture zips on this computer: ' + escapeHtml(sizeText(data.local_build_bytes)) + '. Delete them under Imports.</p>' : '') +
    '<p>Scans that are deleted here are gone for good, with their floor plan, photos, tour photos and 3D model. To delete only the LiDAR capture or only the 3D model of a scan, use the buttons on its row. To delete scans after a number of days without doing it by hand, turn on automatic deletion under Settings.</p>' +
    '<h2>Scans' + (data.scans_shown < data.scan_count ? ' (the first ' + escapeHtml(String(data.scans_shown)) + ' of ' + escapeHtml(String(data.scan_count)) + ')' : '') + ', by property and unit</h2>' +
    '<label class="storage-sort">Sort <select id="storageSortSelect">' +
      [['largest', 'Largest first'], ['smallest', 'Smallest first'], ['newest', 'Newest first'], ['oldest', 'Oldest first'], ['property', 'Property A–Z']]
        .map(([value, label]) => '<option value="' + value + '"' + (value === storageSort ? ' selected' : '') + '>' + label + '</option>').join('') +
    '</select></label>' +
    (scans.length === 0 ? emptyHtml('No scans on this server.') :
      '<div id="storageList">' + groups.map((property) =>
        '<details class="storage-group" data-property="' + escapeHtml(property.name) + '"' + (groups.length <= 3 || openGroups.has(property.name) ? ' open' : '') + '>' +
          '<summary><strong>' + escapeHtml(property.name) + '</strong> <span class="muted">' + escapeHtml(String(property.count)) + (property.count === 1 ? ' scan' : ' scans') + ' · ' + escapeHtml(sizeText(property.bytes)) + '</span></summary>' +
          Array.from(property.units.entries()).map(([unit, unitScans]) =>
            '<div class="storage-unit"><h3>' + escapeHtml(unit) + ' <span class="muted">' + escapeHtml(sizeText(unitScans.reduce((sum, scan) => sum + (scan.bytes || 0), 0))) + '</span></h3>' +
            unitScans.map(storageScanRow).join('') + '</div>').join('') +
        '</details>').join('') + '</div>');

  container.querySelector('#storageSortSelect').addEventListener('change', (event) => {
    storageSort = event.target.value;
    if (storageData && storageData.scans_shown >= storageData.scan_count) {
      renderStorage(storageData);
    } else {
      loadStorage();
    }
  });
  const orphanButton = container.querySelector('#storageOrphanBtn');
  if (orphanButton) {
    const orphanResult = container.querySelector('#storageOrphanResult');
    orphanButton.addEventListener('click', () => {
      confirmAction(orphanButton, (text, isError) => sayIn(orphanResult, text, isError), {
        message: 'This removes ' + data.orphan_folders + ' folders (' + sizeText(data.orphan_bytes) + ') that no scan on this server owns. If you restored the database from an older backup, these may be the files of scans that are missing from it. This cannot be undone. Click Remove for good to go ahead.',
        confirmLabel: 'Remove for good',
        run: () => adminJson('DELETE', '/admin/storage/orphans'),
        done: (info) => {
          showToast('Removed ' + info.folders + ' folders, ' + sizeText(info.freed_bytes) + ' freed.');
          loadStorage();
        },
      });
    });
  }
  container.querySelectorAll('.storage-row').forEach((row) => {
    const id = row.getAttribute('data-scan-id');
    const result = row.querySelector('.build-row-result');
    const say = (text, isError) => sayIn(result, text, isError);
    row.querySelector('[data-storage-open]').addEventListener('click', () => openSession(id, { returnTo: 'storage' }));
    row.querySelectorAll('[data-storage-kind]').forEach((kindButton) => {
      kindButton.addEventListener('click', () => confirmDeleteKind(id, kindButton.getAttribute('data-storage-kind'), kindButton, say, loadStorage));
    });
    const deleteBtn = row.querySelector('[data-storage-delete]');
    deleteBtn.addEventListener('click', () => {
      confirmDeleteScan(id, deleteBtn, say, () => {
        showToast('Scan ' + id.slice(0, 8) + ' deleted.');
        loadStorage();
      });
    });
  });
}

function sayIn(element, text, isError) {
  if (!element) return;
  element.textContent = text;
  element.className = 'build-row-result ' + (text ? (isError ? 'error' : 'muted') : 'hidden');
}

const CONFIRM_MIN_MS = 800;

function confirmTooSoon(button) {
  return Date.now() - Number(button.dataset.armedAt || 0) < CONFIRM_MIN_MS;
}

const STORAGE_KIND_TEXT = {
  captures: {
    what: 'the LiDAR capture of this scan (the zip the computer builds the 3D model from)',
    effect: 'The scan, its floor plan, photos and the 3D model stay. The 3D model can not be built again from this capture, and the capture can not be downloaded any more.',
  },
  models: {
    what: 'the 3D model of this scan, with its 3D plan, its picture list and the pictures behind the Photos button of the 3D view',
    effect: 'The scan, its floor plan, the photos of the app and the LiDAR capture stay. The 3D scan in the tour link stops working and the Photos button of the 3D view has no pictures until a model is sent or built again.',
  },
};

function confirmDeleteKind(sessionId, kind, button, say, after) {
  const text = STORAGE_KIND_TEXT[kind];
  confirmAction(button, say, {
    message: 'This deletes ' + text.what + '. ' + text.effect + ' This cannot be undone. Click Delete for good to go ahead.',
    confirmLabel: 'Delete for good',
    run: () => adminJson('DELETE', '/admin/storage/' + encodeURIComponent(sessionId) + '/' + kind),
    done: (info) => {
      showToast(sizeText(info.freed_bytes) + ' freed.');
      after();
    },
  });
}

function confirmAction(button, say, options) {
  if (button.dataset.confirm !== '1') {
    button.dataset.confirm = '1';
    button.dataset.armedAt = String(Date.now());
    button.dataset.idle = button.textContent;
    button.textContent = options.confirmLabel;
    say(options.message, false);
    setTimeout(() => {
      if (button.dataset.confirm === '1' && !button.disabled) {
        button.dataset.confirm = '';
        button.textContent = button.dataset.idle;
        say('', false);
      }
    }, 15000);
    return;
  }
  if (confirmTooSoon(button)) return;
  button.disabled = true;
  say('Deleting…', false);
  options.run().then(options.done).catch((err) => {
    button.disabled = false;
    button.dataset.confirm = '';
    button.textContent = button.dataset.idle;
    say('Could not delete: ' + err.message, true);
  });
}

async function confirmDeleteScan(sessionId, button, say, onDeleted) {
  if (button.dataset.confirm !== '1') {
    button.dataset.confirm = '1';
    button.dataset.armedAt = String(Date.now());
    button.textContent = 'Delete for good';
    say('This deletes the scan with its floor plan, photos, tour photos and 3D model. Its tour link stops working. This cannot be undone. Click Delete for good to go ahead.', false);
    return;
  }
  if (confirmTooSoon(button)) return;
  button.disabled = true;
  say('Deleting…', false);
  try {
    await adminJson('DELETE', '/scan-sessions/' + encodeURIComponent(sessionId));
    onDeleted();
  } catch (err) {
    button.disabled = false;
    button.dataset.confirm = '';
    button.textContent = 'Delete scan';
    say('Could not delete: ' + err.message, true);
  }
}

async function downloadLidarCapture(sessionId, button) {
  button.disabled = true;
  button.textContent = 'Downloading the LiDAR capture...';
  try {
    const blob = await apiBlob('/scan-sessions/' + encodeURIComponent(sessionId) + '/export/lidar-capture.zip');
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = 'lidar-capture-' + sessionId + '.zip';
    document.body.appendChild(a);
    a.click();
    document.body.removeChild(a);
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  } catch (err) {
    showToast('Download failed: ' + err.message);
  }
  button.disabled = false;
  button.textContent = 'Download LiDAR capture';
}

async function setupScanStorage(sessionId) {
  const container = $('#scanStorage');
  if (!container) return;
  let info = null;
  try {
    info = await adminJson('GET', '/admin/storage/' + encodeURIComponent(sessionId));
  } catch (err) {
    info = null;
  }
  if (state.currentSessionId !== sessionId) return;
  const kinds = info && info.kinds ? info.kinds : {};
  container.innerHTML =
    (info ? '<p><strong>' + escapeHtml(sizeText(info.bytes)) + '</strong> <span class="muted">' + escapeHtml(storageKindsText(info.kinds)) + '</span></p>' : '<p class="muted">The size of this scan could not be read.</p>') +
    '<div class="actions">' +
      (kinds.captures > 0 ? '<button type="button" id="scanCaptureBtn">Download LiDAR capture</button>' : '') +
      (kinds.captures > 0 ? '<button type="button" class="danger-btn" id="scanDeleteCaptureBtn">Delete capture</button>' : '') +
      (kinds.models > 0 ? '<button type="button" class="danger-btn" id="scanDeleteModelBtn">Delete 3D model</button>' : '') +
      '<button type="button" class="danger-btn" id="scanDeleteBtn">Delete scan</button></div>' +
    '<p id="scanDeleteResult" class="build-row-result hidden"></p>';
  const result = container.querySelector('#scanDeleteResult');
  const say = (text, isError) => sayIn(result, text, isError);
  const captureButton = container.querySelector('#scanCaptureBtn');
  if (captureButton) {
    captureButton.addEventListener('click', () => downloadLidarCapture(sessionId, captureButton));
  }
  [['#scanDeleteCaptureBtn', 'captures'], ['#scanDeleteModelBtn', 'models']].forEach(([selector, kind]) => {
    const kindButton = container.querySelector(selector);
    if (kindButton) {
      kindButton.addEventListener('click', () => confirmDeleteKind(sessionId, kind, kindButton, say, () => setupScanStorage(sessionId)));
    }
  });
  const button = container.querySelector('#scanDeleteBtn');
  button.addEventListener('click', () => {
    confirmDeleteScan(sessionId, button, say, () => {
      state.currentSessionId = null;
      showToast('Scan ' + sessionId.slice(0, 8) + ' deleted.');
      if (state.returnTo === 'storage') showStorage();
      else showSearch();
    });
  });
}

const TEST_RENDER_STATS = [
  ['commit', 'Commit (SHA)'],
  ['triangles', 'Triangles'],
  ['photos_used', 'Photos chosen'],
  ['photos_in_texture', 'Photos in the texture'],
  ['atlas_pages', 'Texture pages'],
  ['atlas_scale_percent', 'Photo size on the pages (%)'],
  ['faces_in_photo_percent', 'Triangles seen in a photo (%)'],
  ['faces_filled', 'Triangles filled from a less clear photo'],
  ['faces_borrowed', 'Triangles that borrowed a neighbour photo'],
  ['faces_coloured', 'Triangles coloured from around them'],
  ['outlier_faces', 'Triangles that skipped a mismatched photo'],
  ['plane_fill_faces', 'Flat gap fill triangles'],
  ['hole_fill_faces', 'Depth hole fill triangles'],
  ['below_floor_removed', 'Left out below the floor'],
  ['outward_wall_removed', 'Left out walls facing out'],
  ['fragments_removed', 'Left out small pieces'],
  ['spurs_removed', 'Left out thin spurs'],
  ['bridged_removed', 'Left out small pieces on a thin strip'],
  ['outside_room_removed', 'Left out outside the room walls'],
  ['edge_points_smoothed', 'Edge points smoothed'],
  ['flat_points', 'Points made flat'],
  ['hole_fix', 'Photo hole fix'],
  ['photo_limit', 'Photo limit'],
  ['photos_lined_up', 'Photos lined up'],
  ['faces_thin_left_out', 'Thin triangles left out'],
  ['loose_faces_removed', 'Loose triangles removed'],
  ['gain_lowest', 'Lowest photo brightness fix'],
  ['gain_highest', 'Highest photo brightness fix'],
  ['brightened_faces', 'Triangles brightened in place'],
  ['brightened_most', 'Most brightening in place'],
  ['rest_seconds', 'Rest for heat (s)'],
  ['main_photos', 'Main photos'],
  ['main_photo_faces', 'Triangles from a main photo'],
  ['cool_waits', 'Waits for the phone to cool'],
  ['cool_seconds', 'Cool-down wait (s)'],
  ['heat_at_photo_start', 'Phone heat when the Photo model started'],
  ['heat_at_photo_end', 'Phone heat when the Photo model ended'],
  ['frames', 'Frames in the capture'],
  ['photo_seconds', 'Photo model time (s)'],
  ['cleanup_seconds', 'Mesh cleanup time (s)'],
  ['plane_seconds', 'Flat gap fill time (s)'],
  ['phone', 'Phone model'],
  ['ios', 'iOS version'],
  ['heat_at_send', 'Phone heat when sent'],
  ['memory_free_mb_at_send', 'Free memory when sent (MB)'],
];

const testRenderState = { sessionId: null, renders: [], tourModel: null, viewer: null };

function testRenderStat(render, key) {
  const stats = render && render.stats ? render.stats : {};
  if (key === 'triangles' && stats.triangles === undefined) return render.triangles;
  return stats[key];
}

function testRenderCommit(render) {
  if (!render || render.render_id === 'tour') return '';
  const fromStats = render.stats && typeof render.stats.commit === 'string' ? render.stats.commit : '';
  if (fromStats) return fromStats;
  const build = String(render.app_build || '');
  const cut = build.lastIndexOf(' · ');
  return cut >= 0 ? build.slice(cut + 3) : '';
}

function testRenderTitle(render) {
  const commit = testRenderCommit(render);
  return testRenderName(render) + (commit ? ' (' + commit + ')' : '');
}

function testRenderName(render) {
  if (render.render_id === 'tour') return 'Web tour model';
  return render.label || ('Render ' + String(render.render_id).slice(0, 8));
}

async function setupTestRenders(sessionId) {
  const container = $('#testRenders');
  if (!container) return;
  let data = null;
  try {
    data = await adminJson('GET', '/scan-sessions/' + encodeURIComponent(sessionId) + '/test-renders');
  } catch (err) {
    if (state.currentSessionId !== sessionId) return;
    container.innerHTML = '<p class="muted">The test renders could not be read: ' + escapeHtml(err.message) + '</p>';
    return;
  }
  if (state.currentSessionId !== sessionId) return;
  testRenderState.sessionId = sessionId;
  testRenderState.renders = Array.isArray(data.test_renders) ? data.test_renders : [];
  testRenderState.tourModel = data.tour_model ? Object.assign({ render_id: 'tour' }, data.tour_model) : null;
  const rows = testRenderState.renders.slice();
  if (testRenderState.tourModel) rows.push(testRenderState.tourModel);
  if (rows.length === 0) {
    container.innerHTML = emptyHtml('No test renders yet. In the app, open this scan in 3D, choose Photo and tap Send as test render.');
    return;
  }
  const body = rows.map((render) => {
    const isTour = render.render_id === 'tour';
    return '<tr>' +
      '<td><input type="checkbox" class="test-render-pick" value="' + escapeHtml(render.render_id) + '" aria-label="Pick ' + escapeHtml(testRenderName(render)) + '"></td>' +
      '<td>' + escapeHtml(testRenderName(render)) + (render.app_build ? '<br><span class="muted">' + escapeHtml(render.app_build) + '</span>' : '') + '</td>' +
      '<td><code>' + escapeHtml(testRenderCommit(render) || (isTour ? 'web tour' : 'not sent')) + '</code></td>' +
      '<td>' + escapeHtml(render.uploaded_at ? new Date(render.uploaded_at).toLocaleString() : '') + '</td>' +
      '<td>' + escapeHtml(String(testRenderStat(render, 'triangles') ?? '')) + '</td>' +
      '<td>' + escapeHtml(String(testRenderStat(render, 'photos_in_texture') ?? render.photos ?? '')) + '</td>' +
      '<td>' + escapeHtml(String(testRenderStat(render, 'atlas_scale_percent') ?? '')) + '</td>' +
      '<td>' + escapeHtml(sizeText(render.bytes || 0)) + '</td>' +
      '<td><button type="button" class="link-btn" data-download-render="' + escapeHtml(render.render_id) + '">Download</button>' + (isTour ? '' : ' <button type="button" class="link-btn danger-btn" data-delete-render="' + escapeHtml(render.render_id) + '">Delete</button>') + '</td>' +
      '</tr>';
  }).join('');
  container.innerHTML =
    '<p class="muted">Renders the app built again from the same capture. Pick two to compare: the older one shows as A, the newer as B. The newest ' + escapeHtml(String(data.keep || 10)) + ' are kept.</p>' +
    wrapTable('<table><thead><tr><th></th><th>Render</th><th>Commit</th><th>Sent</th><th>Triangles</th><th>Photos</th><th>Photo size %</th><th>Size</th><th></th></tr></thead><tbody>' + body + '</tbody></table>') +
    '<div class="actions"><button type="button" id="testRenderCompareBtn" disabled>Compare the two picked</button></div>' +
    '<p id="testRenderResult" class="build-row-result hidden"></p>';
  const compare = container.querySelector('#testRenderCompareBtn');
  const picks = () => Array.from(container.querySelectorAll('.test-render-pick:checked')).map((box) => box.value);
  container.querySelectorAll('.test-render-pick').forEach((box) => {
    box.addEventListener('change', () => {
      const chosen = picks();
      if (chosen.length > 2) box.checked = false;
      compare.disabled = picks().length !== 2;
    });
  });
  compare.addEventListener('click', () => {
    const chosen = picks();
    const all = testRenderState.renders.concat(testRenderState.tourModel ? [testRenderState.tourModel] : []);
    const pair = chosen.map((id) => all.find((render) => render.render_id === id)).filter(Boolean);
    pair.sort((x, y) => String(x.uploaded_at || '').localeCompare(String(y.uploaded_at || '')));
    if (pair.length === 2) openTestRenderCompare(sessionId, pair);
  });
  container.querySelectorAll('[data-download-render]').forEach((button) => {
    button.addEventListener('click', () => {
      const all = testRenderState.renders.concat(testRenderState.tourModel ? [testRenderState.tourModel] : []);
      const render = all.find((item) => item.render_id === button.dataset.downloadRender);
      if (render) downloadTestRenderModel(sessionId, render, button);
    });
  });
  container.querySelectorAll('[data-delete-render]').forEach((button) => {
    button.addEventListener('click', async () => {
      if (button.dataset.confirm !== 'yes') {
        button.dataset.confirm = 'yes';
        button.textContent = 'Tap again to delete';
        return;
      }
      button.disabled = true;
      try {
        await adminJson('DELETE', '/scan-sessions/' + encodeURIComponent(sessionId) + '/test-renders/' + encodeURIComponent(button.dataset.deleteRender));
        setupTestRenders(sessionId);
      } catch (err) {
        button.disabled = false;
        sayIn(container.querySelector('#testRenderResult'), 'Could not delete: ' + err.message, true);
      }
    });
  });
}

function testRenderModelPath(sessionId, render) {
  const base = '/scan-sessions/' + encodeURIComponent(sessionId);
  return render.render_id === 'tour' ? base + '/export/lidar-model.glb' : base + '/test-renders/' + encodeURIComponent(render.render_id) + '/model.glb';
}

function testRenderStatsHtml(pair) {
  const known = new Map(TEST_RENDER_STATS);
  const keys = TEST_RENDER_STATS.map(([key]) => key);
  pair.forEach((render) => Object.keys(render.stats || {}).forEach((key) => { if (!keys.includes(key)) keys.push(key); }));
  const rows = keys.map((key) => {
    const a = testRenderStat(pair[0], key);
    const b = testRenderStat(pair[1], key);
    if (a === undefined && b === undefined) return '';
    let change = '';
    if (typeof a === 'number' && typeof b === 'number' && a !== b) {
      const delta = Math.round((b - a) * 100) / 100;
      change = (delta > 0 ? '+' : '') + delta + (a !== 0 ? ' (' + (delta > 0 ? '+' : '') + Math.round((b - a) / Math.abs(a) * 100) + '%)' : '');
    } else if (a !== b) {
      change = 'changed';
    }
    return '<tr' + (a !== b ? ' class="stat-differs"' : '') + '><td>' + escapeHtml(known.get(key) || (key.startsWith('seconds_') ? 'Time: ' + key.slice(8).replace(/_/g, ' ') + ' (s)' : key)) + '</td><td>' + escapeHtml(String(a ?? '–')) + '</td><td>' + escapeHtml(String(b ?? '–')) + '</td><td>' + escapeHtml(change) + '</td></tr>';
  }).join('');
  return '<table><thead><tr><th></th><th>A: ' + escapeHtml(testRenderTitle(pair[0])) + '</th><th>B: ' + escapeHtml(testRenderTitle(pair[1])) + '</th><th>B against A</th></tr></thead><tbody>' + rows + '</tbody></table>';
}

function closeTestRenderCompare() {
  const viewer = testRenderState.viewer;
  testRenderState.viewer = null;
  if (viewer) viewer.dispose();
  const overlay = $('#testRenderOverlay');
  if (overlay) overlay.remove();
  document.removeEventListener('keydown', testRenderKeydown);
}

function testRenderKeydown(event) {
  if (event.key === 'Escape') closeTestRenderCompare();
  else if (testRenderState.viewer && testRenderState.viewer.walking() && !event.ctrlKey && !event.metaKey && !event.altKey && (event.target === document.body || event.target.tagName === 'BUTTON') && ['w', 's', 'a', 'd', 'ArrowUp', 'ArrowDown'].includes(event.key)) {
    event.preventDefault();
    const forward = event.key === 'w' || event.key === 'ArrowUp' ? 0.3 : (event.key === 's' || event.key === 'ArrowDown' ? -0.3 : 0);
    const side = event.key === 'd' ? 0.3 : (event.key === 'a' ? -0.3 : 0);
    testRenderState.viewer.walk(forward, side);
  }
  else if (testRenderState.viewer && (event.key === ' ' || event.key === 'f') && event.target === document.body) {
    event.preventDefault();
    testRenderState.viewer.flip();
  }
}

function downloadTestRenderStats(sessionId, pair) {
  const text = JSON.stringify({ session_id: sessionId, a: pair[0], b: pair[1] }, null, 2);
  const url = URL.createObjectURL(new Blob([text], { type: 'application/json' }));
  const a = document.createElement('a');
  a.href = url;
  a.download = 'test-render-compare-' + sessionId.slice(0, 8) + '.json';
  document.body.appendChild(a);
  a.click();
  document.body.removeChild(a);
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

async function downloadTestRenderModel(sessionId, render, button) {
  button.disabled = true;
  try {
    const blob = await (await api(testRenderModelPath(sessionId, render), { timeoutMs: 180000 })).blob();
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = (render.render_id === 'tour' ? 'tour-model-' : 'test-render-' + String(render.render_id).slice(0, 8) + '-') + sessionId.slice(0, 8) + '.glb';
    document.body.appendChild(a);
    a.click();
    document.body.removeChild(a);
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  } catch (err) {
    showToast('Download failed: ' + err.message);
  }
  button.disabled = false;
}

async function openTestRenderCompare(sessionId, pair) {
  closeTestRenderCompare();
  const sameCapture = !pair[0].capture || !pair[1].capture || pair[0].capture === pair[1].capture;
  const overlay = document.createElement('div');
  overlay.id = 'testRenderOverlay';
  overlay.className = 'render-compare';
  overlay.setAttribute('role', 'dialog');
  overlay.setAttribute('aria-label', 'Compare test renders');
  overlay.innerHTML =
    '<div class="render-compare-bar">' +
      '<strong>A: ' + escapeHtml(testRenderTitle(pair[0])) + ' · B: ' + escapeHtml(testRenderTitle(pair[1])) + '</strong>' +
      '<div class="render-modes" role="group" aria-label="How to compare">' +
        '<button type="button" data-mode="swipe" aria-pressed="true">Swipe</button>' +
        '<button type="button" data-mode="side" aria-pressed="false">Side by side</button>' +
        '<button type="button" data-mode="flip" aria-pressed="false">Flip A/B</button>' +
        '<button type="button" data-mode="onlyA" aria-pressed="false">Only A</button>' +
        '<button type="button" data-mode="onlyB" aria-pressed="false">Only B</button>' +
      '</div>' +
      '<button type="button" id="renderWalkView" aria-pressed="false">Walk-through</button>' +
      '<button type="button" id="renderNextRoom" hidden>Next spot</button>' +
      '<button type="button" id="renderTopView">Top view</button>' +
      '<button type="button" id="renderResetView">Reset view</button>' +
      '<button type="button" id="renderStatsJson">Download numbers</button>' +
      '<button type="button" id="testRenderClose">Close</button>' +
    '</div>' +
    (sameCapture ? '' : '<p class="render-warning">These two renders come from different captures, so the difference is not only the build.</p>') +
    '<div class="render-stage" id="renderStage">' +
      '<p class="muted render-status" id="renderStatus">Loading the two models…</p>' +
      '<span class="render-tag render-tag-a" id="renderTagA">A ' + escapeHtml(testRenderCommit(pair[0])) + '</span>' +
      '<span class="render-tag render-tag-b" id="renderTagB">B ' + escapeHtml(testRenderCommit(pair[1])) + '</span>' +
      '<div class="render-divider" id="renderDivider" role="slider" aria-label="Swipe between A and B" aria-valuemin="0" aria-valuemax="100" aria-valuenow="50" tabindex="0"></div>' +
    '</div>' +
    '<p class="muted render-hint">Drag to turn, scroll or pinch to zoom, right-drag to move. In Swipe, drag the line. In Flip, press Space or tap Flip A/B. Walk-through stands inside the rooms at eye height on a dark background so gaps show: drag to look around, click the floor where the ring shows to walk there, scroll or W/S to walk, A/D to step sideways, Next spot to go to the next room. When the two renders come from different captures, each side starts in its own room and a floor click moves only that side.</p>' +
    '<div class="render-compare-stats table-wrap">' + testRenderStatsHtml(pair) + '</div>' +
    '<div class="render-photos"><h3>Camera photos</h3><div id="renderFrames"><button type="button" id="renderFramesLoad">Show the camera photos</button></div></div>' +
    '<div id="renderPhotos" class="render-photos" hidden></div>' +
    '<div class="actions">' + pair.map((render, index) => '<button type="button" data-model-download="' + index + '">Download ' + (index === 0 ? 'A' : 'B') + ' model</button>' +
      (render.log_lines > 0 ? '<button type="button" data-log-view="' + index + '">App log ' + (index === 0 ? 'A' : 'B') + ' (' + escapeHtml(String(render.log_lines)) + ' lines)</button>' : '')).join('') + '</div>' +
    '<div id="renderLogBox" class="render-log" hidden><div class="render-log-bar"><strong id="renderLogTitle"></strong><input type="search" id="renderLogFilter" placeholder="Filter lines, for example Photo model or ERROR" aria-label="Filter the log"><button type="button" id="renderLogDownload">Download log</button></div><pre id="renderLogText"></pre></div>';
  document.body.appendChild(overlay);
  overlay.querySelector('#testRenderClose').addEventListener('click', closeTestRenderCompare);
  overlay.querySelector('#renderStatsJson').addEventListener('click', () => downloadTestRenderStats(sessionId, pair));
  overlay.querySelectorAll('[data-model-download]').forEach((button) => {
    button.addEventListener('click', () => downloadTestRenderModel(sessionId, pair[Number(button.dataset.modelDownload)], button));
  });
  document.addEventListener('keydown', testRenderKeydown);
  const logBox = overlay.querySelector('#renderLogBox');
  const logText = overlay.querySelector('#renderLogText');
  const logFilter = overlay.querySelector('#renderLogFilter');
  let logLines = [];
  let logName = '';
  const showLog = () => {
    const needle = logFilter.value.trim().toLowerCase();
    logText.textContent = (needle ? logLines.filter((line) => line.toLowerCase().includes(needle)) : logLines).join('\n');
  };
  logFilter.addEventListener('input', showLog);
  overlay.querySelector('#renderLogDownload').addEventListener('click', () => {
    const url = URL.createObjectURL(new Blob([logLines.join('\n')], { type: 'text/plain' }));
    const a = document.createElement('a');
    a.href = url;
    a.download = logName;
    document.body.appendChild(a);
    a.click();
    document.body.removeChild(a);
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  });
  overlay.querySelectorAll('[data-log-view]').forEach((button) => {
    button.addEventListener('click', async () => {
      const index = Number(button.dataset.logView);
      const render = pair[index];
      button.disabled = true;
      try {
        const response = await api('/scan-sessions/' + encodeURIComponent(sessionId) + '/test-renders/' + encodeURIComponent(render.render_id) + '/log.txt');
        logLines = (await response.text()).split('\n');
        logName = 'test-render-log-' + String(render.render_id).slice(0, 8) + '.txt';
        overlay.querySelector('#renderLogTitle').textContent = 'App log ' + (index === 0 ? 'A' : 'B') + ': ' + testRenderName(render);
        logBox.hidden = false;
        showLog();
        logBox.scrollIntoView({ block: 'nearest' });
      } catch (err) {
        showToast('The app log could not be read: ' + err.message);
      }
      button.disabled = false;
    });
  });
  const status = overlay.querySelector('#renderStatus');
  let three;
  try {
    const [core, gltf, orbit] = await Promise.all([
      import('/tour/vendor/three/three.module.min.js'),
      import('/tour/vendor/three/GLTFLoader.js'),
      import('/tour/vendor/three/OrbitControls.js'),
    ]);
    three = { THREE: core, GLTFLoader: gltf.GLTFLoader, OrbitControls: orbit.OrbitControls };
  } catch (err) {
    status.textContent = 'The 3D viewer could not load: ' + err.message;
    return;
  }
  const { THREE } = three;
  const stage = overlay.querySelector('#renderStage');
  const divider = overlay.querySelector('#renderDivider');
  const tagA = overlay.querySelector('#renderTagA');
  const tagB = overlay.querySelector('#renderTagB');
  const renderer = new THREE.WebGLRenderer({ antialias: true });
  renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
  renderer.outputColorSpace = THREE.SRGBColorSpace;
  renderer.setScissorTest(true);
  const camera = new THREE.PerspectiveCamera(60, 1, 0.05, 200);
  const controls = new three.OrbitControls(camera, renderer.domElement);
  const scenes = pair.map(() => {
    const scene = new THREE.Scene();
    scene.background = new THREE.Color(0xeeeef2);
    scene.add(new THREE.AmbientLight(0xffffff, 1.0));
    return scene;
  });
  const view = { mode: 'swipe', split: 0.5, showB: false, only: false, disposed: false, home: null, walking: false, spot: 0 };
  const offsets = pair.map(() => new THREE.Vector3());
  const renderSide = (index) => {
    camera.position.add(offsets[index]);
    camera.updateMatrixWorld();
    renderer.render(scenes[index], camera);
    camera.position.sub(offsets[index]);
    camera.updateMatrixWorld();
  };
  const draw = () => {
    if (view.disposed) return;
    const width = Math.max(1, stage.clientWidth);
    const height = Math.max(1, stage.clientHeight);
    const pixelRatioWidth = width;
    if (view.mode === 'side') {
      const half = Math.floor(pixelRatioWidth / 2);
      camera.aspect = half / height;
      camera.updateProjectionMatrix();
      renderer.setViewport(0, 0, half, height);
      renderer.setScissor(0, 0, half, height);
      renderSide(0);
      renderer.setViewport(half, 0, width - half, height);
      renderer.setScissor(half, 0, width - half, height);
      renderSide(1);
    } else if (view.mode === 'flip') {
      camera.aspect = width / height;
      camera.updateProjectionMatrix();
      renderer.setViewport(0, 0, width, height);
      renderer.setScissor(0, 0, width, height);
      renderSide(view.showB ? 1 : 0);
    } else {
      const cut = Math.round(width * view.split);
      camera.aspect = width / height;
      camera.updateProjectionMatrix();
      renderer.setViewport(0, 0, width, height);
      renderer.setScissor(0, 0, cut, height);
      renderSide(0);
      renderer.setScissor(cut, 0, width - cut, height);
      renderSide(1);
    }
  };
  const layout = () => {
    divider.hidden = view.mode !== 'swipe';
    divider.style.left = (view.split * 100) + '%';
    divider.setAttribute('aria-valuenow', String(Math.round(view.split * 100)));
    tagA.hidden = view.mode === 'flip' && view.showB;
    tagB.hidden = view.mode === 'flip' && !view.showB;
    tagB.classList.toggle('render-tag-left', view.mode === 'flip');
    tagB.style.left = view.mode === 'side' ? 'calc(50% + 8px)' : (view.mode === 'swipe' ? 'calc(' + (view.split * 100) + '% + 8px)' : '');
    const pressedMode = view.mode === 'flip' && view.only ? (view.showB ? 'onlyB' : 'onlyA') : view.mode;
    overlay.querySelectorAll('[data-mode]').forEach((button) => button.setAttribute('aria-pressed', String(button.dataset.mode === pressedMode)));
    draw();
  };
  const resize = () => {
    renderer.setSize(Math.max(1, stage.clientWidth), Math.max(1, stage.clientHeight), false);
    draw();
  };
  controls.addEventListener('change', draw);
  window.addEventListener('resize', resize);
  overlay.querySelectorAll('[data-mode]').forEach((button) => {
    button.addEventListener('click', () => {
      const mode = button.dataset.mode;
      if (mode === 'onlyA' || mode === 'onlyB') {
        view.mode = 'flip';
        view.only = true;
        view.showB = mode === 'onlyB';
        layout();
        return;
      }
      if (mode === 'flip' && view.mode === 'flip' && !view.only) view.showB = !view.showB;
      view.only = false;
      view.mode = mode;
      layout();
    });
  });
  const moveSplit = (clientX) => {
    const box = stage.getBoundingClientRect();
    view.split = Math.min(0.98, Math.max(0.02, (clientX - box.left) / Math.max(1, box.width)));
    layout();
  };
  divider.addEventListener('pointerdown', (event) => {
    event.preventDefault();
    event.stopPropagation();
    divider.setPointerCapture(event.pointerId);
    const move = (e) => moveSplit(e.clientX);
    const up = () => {
      divider.removeEventListener('pointermove', move);
      divider.removeEventListener('pointerup', up);
      divider.removeEventListener('pointercancel', up);
    };
    divider.addEventListener('pointermove', move);
    divider.addEventListener('pointerup', up);
    divider.addEventListener('pointercancel', up);
  });
  divider.addEventListener('keydown', (event) => {
    if (event.key === 'ArrowLeft' || event.key === 'ArrowRight') {
      event.preventDefault();
      view.split = Math.min(0.98, Math.max(0.02, view.split + (event.key === 'ArrowLeft' ? -0.05 : 0.05)));
      layout();
    }
  });
  const walkLook = new THREE.Vector3();
  const walkStep = (forward, side) => {
    if (!view.walking) return;
    camera.getWorldDirection(walkLook);
    walkLook.y = 0;
    if (walkLook.lengthSq() < 1e-6) return;
    walkLook.normalize();
    const across = new THREE.Vector3(-walkLook.z, 0, walkLook.x);
    const move = walkLook.clone().multiplyScalar(forward).add(across.multiplyScalar(side));
    camera.position.add(move);
    controls.target.add(move);
    controls.update();
  };
  stage.addEventListener('wheel', (event) => {
    if (!view.walking) return;
    event.preventDefault();
    walkStep(event.deltaY < 0 ? 0.3 : -0.3, 0);
  }, { passive: false });
  testRenderState.viewer = {
    walking() {
      return view.walking;
    },
    walk(forward, side) {
      walkStep(forward, side);
    },
    flip() {
      view.mode = 'flip';
      view.showB = !view.showB;
      layout();
    },
    dispose() {
      view.disposed = true;
      photoUrls.forEach((url) => URL.revokeObjectURL(url));
      window.removeEventListener('resize', resize);
      controls.dispose();
      scenes.forEach((scene) => scene.traverse((node) => {
        if (node.geometry) node.geometry.dispose();
        const materials = Array.isArray(node.material) ? node.material : (node.material ? [node.material] : []);
        materials.forEach((material) => {
          if (material.map) material.map.dispose();
          material.dispose();
        });
      }));
      renderer.dispose();
    },
  };
  const loader = new three.GLTFLoader();
  const bounds = new THREE.Box3();
  const problems = [];
  const loaded = [];
  const photoUrls = [];
  await Promise.all(pair.map(async (render, index) => {
    try {
      const response = await api(testRenderModelPath(sessionId, render), { timeoutMs: 180000 });
      const bytes = await response.arrayBuffer();
      const gltf = await new Promise((resolve, reject) => loader.parse(bytes, '', resolve, reject));
      if (view.disposed) return;
      testRenderPlainBacks(gltf.scene, THREE);
      scenes[index].add(gltf.scene);
      bounds.expandByObject(gltf.scene);
      loaded[index] = gltf;
    } catch (err) {
      problems.push((index === 0 ? 'A' : 'B') + ' could not be loaded: ' + (err && err.message ? err.message : String(err)));
    }
  }));
  if (view.disposed) return;
  if (problems.length > 0) {
    status.textContent = problems.join(' ');
  } else {
    status.remove();
  }
  stage.insertBefore(renderer.domElement, stage.firstChild);
  const centre = bounds.isEmpty() ? new THREE.Vector3() : bounds.getCenter(new THREE.Vector3());
  const size = bounds.isEmpty() ? new THREE.Vector3(4, 3, 4) : bounds.getSize(new THREE.Vector3());
  const reach = Math.max(size.x, size.y, size.z, 1);
  const nextRoom = overlay.querySelector('#renderNextRoom');
  const walkButton = overlay.querySelector('#renderWalkView');
  const leaveWalk = () => {
    view.walking = false;
    offsets.forEach((offset) => offset.set(0, 0, 0));
    rings.forEach((ring) => { ring.visible = false; });
    controls.enableZoom = true;
    controls.enablePan = true;
    controls.rotateSpeed = 1;
    nextRoom.hidden = true;
    walkButton.setAttribute('aria-pressed', 'false');
    scenes.forEach((scene) => scene.background.set(0xeeeef2));
  };
  const home = () => {
    leaveWalk();
    camera.position.set(centre.x + reach * 0.6, centre.y + reach * 0.9, centre.z + reach * 0.6);
    controls.target.copy(centre);
    controls.update();
  };
  const spots = testRenderWalkSpots(scenes, THREE, bounds.isEmpty() ? 0 : bounds.min.y, centre);
  const sideSpots = scenes.map((scene, index) => {
    if (!loaded[index]) return [];
    const own = new THREE.Box3().setFromObject(loaded[index].scene);
    return testRenderWalkSpots([scene], THREE, own.isEmpty() ? 0 : own.min.y, own.isEmpty() ? centre : own.getCenter(new THREE.Vector3()), true);
  });
  const rings = scenes.map((scene) => {
    const ring = new THREE.Mesh(
      new THREE.RingGeometry(0.2, 0.28, 48),
      new THREE.MeshBasicMaterial({ color: 0xffffff, transparent: true, opacity: 0.9, side: THREE.DoubleSide, depthTest: false })
    );
    ring.renderOrder = 10;
    ring.userData.walkRing = true;
    ring.visible = false;
    scene.add(ring);
    return ring;
  });
  const standAt = (index) => {
    view.spot = index % spots.length;
    const spot = spots[view.spot];
    offsets.forEach((offset) => offset.set(0, 0, 0));
    if (!sameCapture && sideSpots[0].length > 0 && sideSpots[1].length > 0) {
      const first = sideSpots[0][view.spot % sideSpots[0].length];
      const second = sideSpots[1][view.spot % sideSpots[1].length];
      offsets[1].copy(second.position).sub(first.position);
      spot.position.copy(first.position);
      spot.target.copy(first.target);
    }
    view.walking = true;
    controls.enableZoom = false;
    controls.enablePan = false;
    controls.rotateSpeed = -0.4;
    nextRoom.hidden = spots.length < 2;
    walkButton.setAttribute('aria-pressed', 'true');
    scenes.forEach((scene) => scene.background.set(0x2a2a33));
    if (view.mode === 'swipe') view.mode = 'side';
    camera.position.copy(spot.position);
    const look = spot.target.clone().sub(spot.position);
    look.y = 0;
    if (look.lengthSq() < 1e-6) look.set(1, 0, 0);
    look.normalize();
    look.y = -0.35;
    controls.target.copy(spot.position).add(look.normalize().multiplyScalar(0.01));
    controls.update();
    layout();
  };
  const raycaster = new THREE.Raycaster();
  const pointer = new THREE.Vector2();
  const hover = { side: -1, point: null, pickedAt: 0, downX: 0, downY: 0 };
  const sideAt = (clientX, clientY) => {
    const box = stage.getBoundingClientRect();
    const x = clientX - box.left;
    const y = clientY - box.top;
    if (x < 0 || y < 0 || x > box.width || y > box.height) return null;
    let side;
    let left = 0;
    let width = box.width;
    if (view.mode === 'side') {
      side = x < box.width / 2 ? 0 : 1;
      left = side === 0 ? 0 : Math.floor(box.width / 2);
      width = side === 0 ? Math.floor(box.width / 2) : box.width - Math.floor(box.width / 2);
    } else if (view.mode === 'flip') {
      side = view.showB ? 1 : 0;
    } else {
      side = x < box.width * view.split ? 0 : 1;
    }
    return { side, ndcX: ((x - left) / Math.max(1, width)) * 2 - 1, ndcY: -(y / Math.max(1, box.height)) * 2 + 1 };
  };
  const floorNormal = new THREE.Vector3();
  const pick = (clientX, clientY) => {
    const at = sideAt(clientX, clientY);
    rings.forEach((ring) => { ring.visible = false; });
    hover.side = -1;
    hover.point = null;
    if (!at || !loaded[at.side]) return;
    pointer.set(at.ndcX, at.ndcY);
    camera.aspect = view.mode === 'side' ? (stage.clientWidth / 2) / Math.max(1, stage.clientHeight) : stage.clientWidth / Math.max(1, stage.clientHeight);
    camera.updateProjectionMatrix();
    camera.position.add(offsets[at.side]);
    camera.updateMatrixWorld();
    raycaster.setFromCamera(pointer, camera);
    const hits = raycaster.intersectObject(loaded[at.side].scene, true);
    camera.position.sub(offsets[at.side]);
    camera.updateMatrixWorld();
    const hit = hits.find((item) => item.face);
    if (!hit) return;
    floorNormal.copy(hit.face.normal).transformDirection(hit.object.matrixWorld);
    if (Math.abs(floorNormal.y) < 0.6 || hit.point.y > camera.position.y + offsets[at.side].y - 0.4) return;
    const ring = rings[at.side];
    ring.position.copy(hit.point).add(new THREE.Vector3(0, 0.02, 0));
    ring.rotation.set(-Math.PI / 2, 0, 0);
    ring.visible = true;
    hover.side = at.side;
    hover.point = hit.point.clone();
  };
  stage.addEventListener('pointermove', (event) => {
    if (!view.walking || event.buttons !== 0) return;
    const now = performance.now();
    if (now - hover.pickedAt < 50) return;
    hover.pickedAt = now;
    pick(event.clientX, event.clientY);
    draw();
  });
  stage.addEventListener('pointerleave', () => {
    rings.forEach((ring) => { ring.visible = false; });
    hover.point = null;
    draw();
  });
  stage.addEventListener('pointerdown', (event) => {
    hover.downX = event.clientX;
    hover.downY = event.clientY;
  });
  stage.addEventListener('pointerup', (event) => {
    if (!view.walking || Math.hypot(event.clientX - hover.downX, event.clientY - hover.downY) > 5) return;
    pick(event.clientX, event.clientY);
    if (!hover.point || hover.side < 0) return;
    const eye = hover.point.clone().sub(offsets[hover.side]);
    eye.y = camera.position.y;
    const move = eye.sub(camera.position);
    if (sameCapture) {
      camera.position.add(move);
      controls.target.add(move);
      controls.update();
    } else {
      offsets[hover.side].add(move);
    }
    rings.forEach((ring) => { ring.visible = false; });
    draw();
  });
  const framesBox = overlay.querySelector('#renderFrames');
  const framePose = new THREE.Matrix4();
  const frameLook = new THREE.Vector3();
  const standAtFrame = (frame) => {
    framePose.fromArray(frame.transform);
    offsets.forEach((offset) => offset.set(0, 0, 0));
    view.walking = true;
    controls.enableZoom = false;
    controls.enablePan = false;
    controls.rotateSpeed = -0.4;
    nextRoom.hidden = true;
    walkButton.setAttribute('aria-pressed', 'true');
    scenes.forEach((scene) => scene.background.set(0x2a2a33));
    if (view.mode === 'swipe') view.mode = 'side';
    camera.position.setFromMatrixPosition(framePose);
    frameLook.set(-framePose.elements[8], -framePose.elements[9], -framePose.elements[10]).normalize();
    controls.target.copy(camera.position).add(frameLook.multiplyScalar(0.01));
    controls.update();
    layout();
    stage.scrollIntoView({ block: 'nearest' });
  };
  const showFrames = async () => {
    framesBox.innerHTML = '<p class="muted">Loading the camera photos…</p>';
    let frames;
    try {
      const response = await api('/scan-sessions/' + encodeURIComponent(sessionId) + '/lidar-capture/frames', { allowNonOk: true, timeoutMs: 120000 });
      if (response.status === 404) {
        framesBox.innerHTML = '<p class="muted">No LiDAR capture was uploaded for this scan, so there are no camera photos to show.</p>';
        return;
      }
      if (!response.ok) throw new Error('HTTP ' + response.status);
      frames = (await response.json()).frames || [];
    } catch (err) {
      framesBox.innerHTML = '<p class="muted">The camera photos could not be read: ' + escapeHtml(err.message) + '</p>';
      return;
    }
    if (view.disposed) return;
    framesBox.innerHTML = '<p class="muted render-hint">' + frames.length + ' camera photos from the capture of this scan. Tap the camera on a photo to stand where it was taken, looking the same way, then compare it with A and B.</p>' +
      '<div class="render-photo-grid">' + frames.map((frame, index) =>
        '<figure class="render-photo"><span class="render-frame-picture"><img alt="Camera photo ' + frame.index + '" data-frame-img="' + frame.index + '" decoding="async" loading="lazy"></span>' +
        '<figcaption><button type="button" class="render-frame-stand" data-frame-stand="' + index + '" title="Stand where this photo was taken" aria-label="Stand where photo ' + frame.index + ' was taken">📷</button> #' + frame.index +
        (Number.isFinite(frame.blur_px) ? ' · blur ' + frame.blur_px.toFixed(0) + ' px' : '') + '</figcaption></figure>').join('') + '</div>';
    framesBox.querySelectorAll('[data-frame-stand]').forEach((button) => {
      button.addEventListener('click', () => standAtFrame(frames[Number(button.dataset.frameStand)]));
    });
    for (let start = 0; start < frames.length; start += 16) {
      if (view.disposed) return;
      const batch = frames.slice(start, start + 16).map((frame) => frame.index);
      try {
        const data = await apiJson('/scan-sessions/' + encodeURIComponent(sessionId) + '/lidar-capture/frame-pictures?size=small&indices=' + batch.join(','));
        const pictures = data && data.pictures ? data.pictures : {};
        batch.forEach((frameIndex) => {
          const img = framesBox.querySelector('[data-frame-img="' + frameIndex + '"]');
          const picture = pictures[String(frameIndex)];
          if (img && typeof picture === 'string' && picture.startsWith('data:image/jpeg;base64,')) img.src = picture;
        });
      } catch (err) {
        showToast('Some camera photos could not be loaded: ' + err.message);
        return;
      }
    }
  };
  overlay.querySelector('#renderFramesLoad').addEventListener('click', (event) => {
    event.currentTarget.remove();
    showFrames();
  });
  walkButton.addEventListener('click', () => standAt(0));
  nextRoom.addEventListener('click', () => standAt(view.spot + 1));
  overlay.querySelector('#renderResetView').addEventListener('click', home);
  overlay.querySelector('#renderTopView').addEventListener('click', () => {
    leaveWalk();
    camera.position.set(centre.x, centre.y + reach * 1.4, centre.z + 0.001);
    controls.target.copy(centre);
    controls.update();
  });
  home();
  resize();
  layout();
  const photosBox = overlay.querySelector('#renderPhotos');
  const columns = await Promise.all(pair.map(async (render, index) => {
    const gltf = loaded[index];
    if (!gltf) return null;
    try {
      return await testRenderPhotoInfo(gltf, photoUrls);
    } catch (err) {
      return { error: err && err.message ? err.message : String(err) };
    }
  }));
  if (view.disposed || columns.every((column) => !column)) return;
  photosBox.innerHTML = '<h3>Photos in each model</h3>' +
    '<p class="muted render-hint">Each picture is a photo texture inside the model. A newer app build packs parts of several photos onto one page, so one picture can hold many photos. Click a picture to light up where it is used in the 3D view, click it again to show everything.</p>' +
    '<div class="render-photo-columns">' + columns.map((column, index) => {
      const label = index === 0 ? 'A' : 'B';
      if (!column) return '<div class="render-photo-column"><strong>' + label + '</strong><p class="muted">Model not loaded.</p></div>';
      if (column.error) return '<div class="render-photo-column"><strong>' + label + '</strong><p class="muted">Photos could not be read: ' + escapeHtml(column.error) + '</p></div>';
      return '<div class="render-photo-column"><strong>' + label + ': ' + escapeHtml(String(column.photos.length)) + ' pictures, ' + escapeHtml(column.totalFaces.toLocaleString()) + ' triangles</strong>' +
        '<div class="render-photo-grid">' + column.photos.map((photo, photoIndex) =>
          '<figure class="render-photo"><button type="button" data-photo-model="' + index + '" data-photo-index="' + photoIndex + '" aria-pressed="false" title="Show where this picture is used"><img src="' + escapeHtml(photo.url) + '" alt="Picture ' + (photoIndex + 1) + ' of model ' + label + '" loading="lazy"></button>' +
          '<figcaption>#' + (photoIndex + 1) + ' · ' + escapeHtml(photo.faces.toLocaleString()) + ' tri (' + escapeHtml(column.totalFaces > 0 ? (photo.faces * 100 / column.totalFaces).toFixed(1) : '0') + '%)' +
          (photo.width ? ' · ' + escapeHtml(String(photo.width)) + '×' + escapeHtml(String(photo.height)) : '') +
          ' · <a href="' + escapeHtml(photo.url) + '" target="_blank" rel="noopener">open</a></figcaption></figure>').join('') + '</div></div>';
    }).join('') + '</div>';
  photosBox.hidden = false;
  const chosen = [null, null];
  photosBox.querySelectorAll('[data-photo-model]').forEach((button) => {
    button.addEventListener('click', () => {
      const model = Number(button.dataset.photoModel);
      const photoIndex = Number(button.dataset.photoIndex);
      chosen[model] = chosen[model] === photoIndex ? null : photoIndex;
      photosBox.querySelectorAll('[data-photo-model="' + model + '"]').forEach((other) => {
        other.setAttribute('aria-pressed', String(chosen[model] !== null && Number(other.dataset.photoIndex) === chosen[model]));
      });
      testRenderHighlightPhoto(scenes[model], chosen[model]);
      draw();
    });
  });
}

function testRenderPlainBacks(root, THREE) {
  root.traverse((node) => {
    if (!node.isMesh) return;
    const list = Array.isArray(node.material) ? node.material : [node.material];
    list.forEach((material) => {
      if (!material) return;
      material.side = THREE.FrontSide;
      material.needsUpdate = true;
    });
  });
}

async function testRenderPhotoInfo(gltf, photoUrls) {
  const json = gltf.parser.json || {};
  const images = Array.isArray(json.images) ? json.images : [];
  const textures = Array.isArray(json.textures) ? json.textures : [];
  const materials = Array.isArray(json.materials) ? json.materials : [];
  const imageOfMaterial = (materialIndex) => {
    const entry = materials[materialIndex];
    const textureIndex = entry && entry.pbrMetallicRoughness && entry.pbrMetallicRoughness.baseColorTexture ? entry.pbrMetallicRoughness.baseColorTexture.index : null;
    const texture = Number.isInteger(textureIndex) ? textures[textureIndex] : null;
    return texture && Number.isInteger(texture.source) ? texture.source : null;
  };
  const materialIndexByName = new Map();
  materials.forEach((entry, index) => {
    if (entry && typeof entry.name === 'string' && !materialIndexByName.has(entry.name)) materialIndexByName.set(entry.name, index);
  });
  const faces = images.map(() => 0);
  let totalFaces = 0;
  gltf.scene.traverse((node) => {
    if (!node.isMesh || !node.geometry) return;
    const geometry = node.geometry;
    const count = geometry.index ? geometry.index.count / 3 : (geometry.attributes.position ? geometry.attributes.position.count / 3 : 0);
    totalFaces += count;
    const material = Array.isArray(node.material) ? node.material[0] : node.material;
    if (!material) return;
    const association = gltf.parser.associations ? gltf.parser.associations.get(material) : null;
    const materialIndex = association && Number.isInteger(association.materials) ? association.materials : materialIndexByName.get(material.name);
    const image = Number.isInteger(materialIndex) ? imageOfMaterial(materialIndex) : null;
    material.userData.photoImage = image;
    if (Number.isInteger(image) && image < faces.length) faces[image] += count;
  });
  const photos = [];
  for (let index = 0; index < images.length; index += 1) {
    const entry = images[index];
    let url = '';
    if (entry && Number.isInteger(entry.bufferView)) {
      const buffer = await gltf.parser.getDependency('bufferView', entry.bufferView);
      url = URL.createObjectURL(new Blob([buffer], { type: entry.mimeType || 'image/jpeg' }));
      photoUrls.push(url);
    } else if (entry && typeof entry.uri === 'string' && entry.uri.startsWith('data:')) {
      url = entry.uri;
    }
    const textureIndex = textures.findIndex((item) => item && item.source === index);
    let width = 0;
    let height = 0;
    if (textureIndex >= 0) {
      const texture = await gltf.parser.getDependency('texture', textureIndex).catch(() => null);
      if (texture && texture.image) {
        width = texture.image.width || 0;
        height = texture.image.height || 0;
      }
    }
    photos.push({ url, width, height, faces: faces[index] || 0 });
  }
  return { photos, totalFaces };
}

function testRenderHighlightPhoto(scene, chosen) {
  scene.traverse((node) => {
    if (!node.isMesh || node.userData.walkRing) return;
    const list = Array.isArray(node.material) ? node.material : [node.material];
    list.forEach((material) => {
      if (!material || !material.color) return;
      if (!material.userData.photoBaseColor) material.userData.photoBaseColor = material.color.clone();
      material.color.copy(material.userData.photoBaseColor);
      if (chosen !== null && material.userData.photoImage !== chosen) material.color.multiplyScalar(0.03);
    });
  });
}

function testRenderWalkSpots(scenes, THREE, floorY, centre, skipStart) {
  const eye = floorY + 1.5;
  const spots = [];
  const extras = scenes.map((scene) => {
    let found = null;
    scene.traverse((node) => {
      if (!found && node.userData && (node.userData.start_view || node.userData.rooms)) found = node.userData;
    });
    return found || {};
  });
  const start = (extras.find((item) => item.start_view) || {}).start_view;
  if (!skipStart && start && Array.isArray(start.position) && Array.isArray(start.target) && start.position.every(Number.isFinite) && start.target.every(Number.isFinite)) {
    spots.push({ position: new THREE.Vector3(start.position[0], eye, start.position[2]), target: new THREE.Vector3(start.target[0], eye, start.target[2]) });
  }
  const rooms = (extras.find((item) => Array.isArray(item.rooms)) || {}).rooms || [];
  rooms.forEach((room) => {
    if (!Array.isArray(room.center) || !room.center.every(Number.isFinite)) return;
    const position = new THREE.Vector3(room.center[0], eye, room.center[2]);
    spots.push({ position, target: position.clone().add(new THREE.Vector3(1, 0, 0)) });
  });
  if (spots.length === 0) {
    spots.push({ position: new THREE.Vector3(centre.x, eye, centre.z), target: new THREE.Vector3(centre.x + 1, eye, centre.z) });
  }
  return spots;
}

function init() {
  $('#loginBtn').addEventListener('click', login);
  $('#adminKeyInput').addEventListener('keydown', (e) => {
    if (e.key === 'Enter') login();
  });
  $('#signOutBtn').addEventListener('click', signOut);
  $('#searchForm').addEventListener('submit', search);
  $('#searchClearBtn').addEventListener('click', () => {
    $('#searchForm').reset();
    search();
  });
  $('#searchForm').addEventListener('change', (event) => {
    if (event.target.matches('select, input[type="checkbox"], input[type="date"]')) search();
  });
  document.querySelectorAll('.nav-btn').forEach((btn) => {
    btn.addEventListener('click', () => {
      const target = btn.getAttribute('data-nav');
      if (target === 'search') showSearch();
      else if (target === 'imports') showImports();
      else if (target === 'settings') showSettings();
      else if (target === 'storage') showStorage();
    });
  });
  setupImportDropZone();
  setupBuildSection();
  $('#backBtn').addEventListener('click', () => {
    state.currentSessionId = null;
    const target = state.returnTo || 'search';
    state.returnTo = null;
    if (target === 'imports') showImports();
    else if (target === 'storage') showStorage();
    else showSearch();
  });
  window.addEventListener('popstate', () => {
    closeTestRenderCompare();
    if (!state.adminKey) return;
    routeFromUrl(true);
  });

  const params = new URLSearchParams(location.search);
  const deepLink = params.get('session') || params.get('import');
  const signInPrompt = deepLink ? 'Sign in to open the shared scan.' : null;

  const stored = sessionStorage.getItem(STORAGE_KEY);
  if (!stored) {
    showLogin(signInPrompt);
    return;
  }
  const checkStoredKey = () => {
    showLoading('Checking your session…');
    state.adminKey = stored;
    testKey().then(() => {
      loadRecentIdentities();
      routeFromUrl(true);
    }).catch((err) => {
      if (err.isNetwork) {
        showLoading(err.message, checkStoredKey);
        return;
      }
      state.adminKey = '';
      sessionStorage.removeItem(STORAGE_KEY);
      showLogin(signInPrompt);
    });
  };
  checkStoredKey();
}

document.addEventListener('DOMContentLoaded', init);
