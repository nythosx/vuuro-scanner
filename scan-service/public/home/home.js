(function () {
  var pill = document.getElementById('statusPill');
  var healthText = document.getElementById('healthText');
  var dbText = document.getElementById('dbText');
  var timeText = document.getElementById('timeText');
  var addressText = document.getElementById('addressText');
  var serverName = document.getElementById('serverName');

  var local = /^(localhost|127\.0\.0\.1|\[::1\])$/.test(location.hostname);
  addressText.textContent = location.origin;
  serverName.textContent = local ? 'This computer' : location.hostname;

  function setStatus(kind, text) {
    pill.className = 'pill pill-' + kind;
    pill.textContent = text;
  }

  function check() {
    fetch('/health', { cache: 'no-store' })
      .then(function (response) {
        return response.json().then(function (body) { return { ok: response.ok, body: body }; });
      })
      .then(function (result) {
        if (result.ok && result.body.status === 'ok') {
          setStatus('ok', 'Running');
          healthText.textContent = '';
          dbText.textContent = 'Reachable';
          timeText.textContent = result.body.time ? new Date(result.body.time).toLocaleString() : '';
        } else {
          setStatus('bad', 'Problem');
          healthText.textContent = '(' + ((result.body && result.body.message) || 'unavailable') + ')';
          dbText.textContent = 'Not reachable';
          timeText.textContent = '';
        }
      })
      .catch(function () {
        setStatus('bad', 'No answer');
        dbText.textContent = 'Unknown';
        timeText.textContent = '';
      });
  }

  var form = document.getElementById('tourForm');
  var input = document.getElementById('tourLink');
  var error = document.getElementById('tourError');

  form.addEventListener('submit', function (event) {
    event.preventDefault();
    error.classList.add('hidden');
    var text = input.value.trim();
    var parsed = null;
    try {
      parsed = new URL(text, location.origin);
    } catch (problem) {
      parsed = null;
    }
    if (!parsed || !/^\/tour\/[0-9a-fA-F-]{8,}/.test(parsed.pathname)) {
      error.textContent = 'That is not a tour link. It should contain /tour/ followed by the scan id.';
      error.classList.remove('hidden');
      return;
    }
    try { sessionStorage.setItem('vuuroFromHome', '1'); } catch (problem) {}
    location.href = '/tour/' + parsed.pathname.slice('/tour/'.length) + parsed.search + parsed.hash;
  });

  function markFromHome() {
    try { sessionStorage.setItem('vuuroFromHome', '1'); } catch (problem) {}
  }

  document.addEventListener('click', function (event) {
    var link = event.target && event.target.closest ? event.target.closest('a.button') : null;
    if (link) { markFromHome(); }
  });

  check();
  setInterval(check, 30000);
})();
