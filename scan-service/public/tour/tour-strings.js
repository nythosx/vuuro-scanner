(function () {
  'use strict';

  var STRINGS = {
    en: {
      loading_tour: 'Loading tour\u2026',
      invalid_url: 'Invalid tour URL \u2014 no session id.',
      missing_token: 'Missing token in the URL. Add ?token=\u2026 to the link.',
      link_expired: 'This link is no longer valid.',
      server_http: 'Server returned HTTP {status}.',
      load_failed: 'Could not load the tour.',
      load_offline: 'No connection. The tour loads again when you are back online.',
      try_again: 'Try again',
      no_rooms: 'No rooms have been captured yet.',
      menu_plan: 'Plan',
      menu_photos: 'Photo tour',
      menu_dollhouse: 'Dollhouse',
      no_photos: 'No tour photos for this room yet.',
      back_to_plan: 'Back to plan',
      close_photo: 'Close photo tour',
      prev_photo: 'Previous photo',
      next_photo: 'Next photo',
      photo_counter: '{n} of {total}',
      photo_thumb_aria: 'Photo {n}',
      plan_aria: 'Floor plan',
      plan_total: 'Total',
      plan_total_floor: 'Total {floor}',
      plan_total_property: 'Property',
      plan_headroom: '{area} with 1.5 m headroom',
      plan_image_button: 'Plan image',
      plan_drawn_button: 'Plan with rooms',
      plan_total_width: 'Total width',
      plan_total_depth: 'Total depth',
      plan_footer: 'Indicative measurements, NEN2580-inspired, not certified. No rights can be derived from this plan.',
      minimap_aria: 'Floor plan minimap',
      plan_photo_cluster: '{count} photos',
      plan_stand_spot: '360 spot {number}',
      plan_floors_aria: 'Floors',
      plan_floor_other: 'Other',
      dollhouse_unavailable: 'Dollhouse not available for this scan.',
      loading_3d: 'Loading 3D view\u2026',
      dollhouse_load_failed: 'Could not load the dollhouse: {reason}.',
      webgl_unavailable: 'WebGL is not available in this browser',
      prev_room_aria: 'Previous room',
      next_room_aria: 'Next room',
      tour_mode_aria: 'Tour view mode',
      popout_full_tour: 'Open full tour',
      hint_plan: 'Tap a room to open its photos.',
      hint_plan_enter: 'Tap a room to stand inside it in the 3D scan.',
      hint_photos: 'Swipe, use the arrows or tap a photo below to see the next one. Tap \u00D7 to go back to the plan.',
      hint_dollhouse: 'Drag to rotate, pinch or scroll to zoom, drag with two fingers or right-click to move. Tap a dot to open its photo.',
      hint_model: 'Drag to rotate, pinch or scroll to zoom, drag with two fingers or right-click to move. Double-tap a spot to turn around it.',
      hint_model_walk: 'Drag to rotate, pinch or scroll to zoom, drag with two fingers or right-click to move. Tap the walk button to walk inside, or double-tap a spot to turn around it.',
      menu_model: '3D scan',
      model_start: 'Tap to open the 3D scan',
      model_start_note: 'Drag inside the 3D to look around. Scroll the page outside it.',
      model_plan_loading: 'Loading 3D plan…',
      model_plan_failed: 'Could not load the 3D plan: {reason}.',
      model_mode_photo: 'Photo',
      model_mode_clay: 'Clay',
      model_mode_mesh: 'Mesh',
      model_reset_view: 'Reset view',
      model_reel_overview: 'Overview',
      model_reel_room: 'Room {n}',
      model_reel_photos: 'Photos of {room} ({count})',
      model_reel_photos_none: 'No photos for this view',
      model_reel_hide: 'Hide the rooms',
      model_reel_show: 'Show the rooms',
      model_more: 'More views',
      model_reel_play: 'Play the tour',
      model_reel_pause: 'Pause the tour',
      model_nav_walk: 'Walk',
      model_nav_orbit: 'Overview',
      walk_hint: 'Drag to look around. Tap the floor, or use W A S D, to move.',
      live_on: 'Live tour. Tap Walk or drag to take over.',
      live_end: 'Live tour finished.',
      walk_forward: 'Move forward',
      walk_back: 'Move back',
      walk_left: 'Step left',
      walk_right: 'Step right',
      model_labels: 'Names',
      model_floors_aria: 'Floors',
      model_floor_all: 'All floors',
      model_floor_n: 'Floor {n}',
      model_unavailable: 'No 3D scan has been sent for this tour yet.',
      plan_image_alt: 'Floor plan',
      back_home: 'Back to Scan Service',
      model_load_failed: 'Could not load the 3D scan: {reason}.',
      model_sharp_loading: 'Loading sharper photos…',
      model_sharp_failed: 'The sharp photos did not load. Open the tour again to try once more.',
      model_script_failed: 'The 3D viewer did not start. Reload the page to try again.',
      model_context_lost: 'The 3D view stopped because the phone needed the memory. Reload the page if it does not come back.',
      model_loading_percent: 'Loading 3D scan\u2026 {percent}%',
      model_triangles: '{count} triangles',
      model_photo_one: '{count} photo',
      model_photos: '{count} photos'
    },
    nl: {
      loading_tour: 'Rondleiding laden\u2026',
      invalid_url: 'Ongeldige rondleidings-URL \u2014 geen sessie-id.',
      missing_token: 'Token ontbreekt in de URL. Voeg ?token=\u2026 toe aan de link.',
      link_expired: 'Deze link is niet meer geldig.',
      server_http: 'Server gaf HTTP {status} terug.',
      load_failed: 'Kon de rondleiding niet laden.',
      load_offline: 'Geen verbinding. De rondleiding laadt opnieuw zodra je weer online bent.',
      try_again: 'Opnieuw proberen',
      no_rooms: 'Er zijn nog geen ruimtes vastgelegd.',
      menu_plan: 'Plattegrond',
      menu_photos: 'Foto\u2019s',
      menu_dollhouse: 'Poppenhuis',
      no_photos: 'Nog geen tourfoto\u2019s voor deze ruimte.',
      back_to_plan: 'Terug naar plattegrond',
      close_photo: 'Sluit fotoweergave',
      prev_photo: 'Vorige foto',
      next_photo: 'Volgende foto',
      photo_counter: '{n} van {total}',
      photo_thumb_aria: 'Foto {n}',
      plan_aria: 'Plattegrond',
      plan_total: 'Totaal',
      plan_total_floor: 'Totaal {floor}',
      plan_total_property: 'Woning',
      plan_headroom: '{area} met 1,5 m stahoogte',
      plan_image_button: 'Plattegrond als afbeelding',
      plan_drawn_button: 'Plattegrond met kamers',
      plan_total_width: 'Totale breedte',
      plan_total_depth: 'Totale diepte',
      plan_footer: 'Indicatieve maten, geïnspireerd op NEN2580, niet gecertificeerd. Aan deze plattegrond kunnen geen rechten worden ontleend.',
      minimap_aria: 'Plattegrond-minikaart',
      plan_photo_cluster: '{count} foto\u2019s',
      plan_stand_spot: '360\u00b0-plek {number}',
      plan_floors_aria: 'Verdiepingen',
      plan_floor_other: 'Overig',
      dollhouse_unavailable: 'Poppenhuis niet beschikbaar voor deze scan.',
      loading_3d: '3D-weergave laden\u2026',
      dollhouse_load_failed: 'Kon het poppenhuis niet laden: {reason}.',
      webgl_unavailable: 'WebGL is niet beschikbaar in deze browser',
      prev_room_aria: 'Vorige ruimte',
      next_room_aria: 'Volgende ruimte',
      tour_mode_aria: 'Rondleiding weergavemodus',
      popout_full_tour: 'Open volledige rondleiding',
      hint_plan: 'Tik op een ruimte om de foto\u2019s te openen.',
      hint_plan_enter: 'Tik op een ruimte om erin te staan in de 3D-scan.',
      hint_photos: 'Gebruik de pijlen voor de volgende foto. Tik op \u00D7 om terug te gaan naar de plattegrond.',
      hint_dollhouse: 'Sleep om te draaien, knijp of scroll om te zoomen, sleep met twee vingers of rechtsklik om te verschuiven. Tik op een punt om de foto te openen.',
      hint_model: 'Sleep om te draaien, knijp of scroll om te zoomen, sleep met twee vingers of rechtsklik om te verschuiven. Dubbeltik op een plek om eromheen te draaien.',
      hint_model_walk: 'Sleep om te draaien, knijp of scroll om te zoomen, sleep met twee vingers of rechtsklik om te verschuiven. Tik op de loopknop om binnen te lopen, of dubbeltik op een plek om eromheen te draaien.',
      menu_model: '3D-scan',
      model_start: 'Tik om de 3D-scan te openen',
      model_start_note: 'Sleep in de 3D om rond te kijken. Scroll de pagina erbuiten.',
      model_plan_loading: '3D-plan laden…',
      model_plan_failed: 'Kon het 3D-plan niet laden: {reason}.',
      model_mode_photo: 'Foto',
      model_mode_clay: 'Klei',
      model_mode_mesh: 'Mesh',
      model_reset_view: 'Beeld herstellen',
      model_reel_overview: 'Overzicht',
      model_reel_room: 'Kamer {n}',
      model_reel_photos: 'Foto’s van {room} ({count})',
      model_reel_photos_none: 'Geen foto’s voor dit beeld',
      model_reel_hide: 'Kamers verbergen',
      model_reel_show: 'Kamers tonen',
      model_more: 'Meer weergaven',
      model_reel_play: 'Rondleiding afspelen',
      model_reel_pause: 'Rondleiding pauzeren',
      model_nav_walk: 'Lopen',
      model_nav_orbit: 'Overzicht',
      walk_hint: 'Sleep om rond te kijken. Tik op de vloer of gebruik W A S D om te lopen.',
      live_on: 'Live rondleiding. Tik op Lopen of sleep om zelf te sturen.',
      live_end: 'Live rondleiding klaar.',
      walk_forward: 'Vooruit',
      walk_back: 'Achteruit',
      walk_left: 'Stap naar links',
      walk_right: 'Stap naar rechts',
      model_labels: 'Namen',
      model_floors_aria: 'Verdiepingen',
      model_floor_all: 'Alle verdiepingen',
      model_floor_n: 'Verdieping {n}',
      model_unavailable: 'Voor deze rondleiding is nog geen 3D-scan verstuurd.',
      plan_image_alt: 'Plattegrond',
      back_home: 'Terug naar Scan Service',
      model_load_failed: 'Kon de 3D-scan niet laden: {reason}.',
      model_sharp_loading: 'Scherpere foto\'s laden…',
      model_sharp_failed: 'De scherpe foto\'s zijn niet geladen. Open de rondleiding opnieuw om het nog eens te proberen.',
      model_script_failed: 'De 3D-weergave is niet gestart. Laad de pagina opnieuw om het nog eens te proberen.',
      model_context_lost: 'De 3D-weergave is gestopt omdat de telefoon het geheugen nodig had. Laad de pagina opnieuw als hij niet terugkomt.',
      model_loading_percent: '3D-scan laden\u2026 {percent}%',
      model_triangles: '{count} driehoeken',
      model_photo_one: '{count} foto',
      model_photos: '{count} foto\u2019s'
    }
  };

  var DUTCH_ENABLED = false;

  function resolveLang() {
    if (!DUTCH_ENABLED) {
      return 'en';
    }
    var attr = document.body ? document.body.getAttribute('data-tour-lang') : null;
    if (attr === 'en' || attr === 'nl') {
      return attr;
    }
    var nav = (navigator.language || '').toLowerCase();
    if (nav.indexOf('nl') === 0) {
      return 'nl';
    }
    return 'en';
  }

  var lang = resolveLang();

  function t(key, vars) {
    var table = STRINGS[lang] || STRINGS.en;
    var text = table[key];
    if (typeof text !== 'string') {
      text = STRINGS.en[key];
    }
    if (typeof text !== 'string') {
      return key;
    }
    if (vars) {
      Object.keys(vars).forEach(function (k) {
        text = text.split('{' + k + '}').join(String(vars[k]));
      });
    }
    return text;
  }

  window.TourStrings = { t: t, lang: lang };
})();
