<?php

declare(strict_types=1);

$tour = __DIR__ . '/../public/tour';
$model = (string) file_get_contents($tour . '/tour-model.js');
$strings = (string) file_get_contents($tour . '/tour-strings.js');
$css = (string) file_get_contents($tour . '/tour.css');
$failures = [];

function tw_check(string $label, bool $pass): void
{
    global $failures;
    echo ($pass ? '  [PASS] ' : '  [FAIL] ') . $label . "\n";
    if (!$pass) {
        $failures[] = $label;
    }
}

$keys = ['walk_hint', 'walk_forward', 'walk_back', 'walk_left', 'walk_right'];
$nlStart = strpos($strings, "\n    nl: {");
$english = substr($strings, 0, $nlStart === false ? 0 : $nlStart);
$dutch = $nlStart === false ? '' : substr($strings, $nlStart);
foreach ($keys as $key) {
    tw_check("$key is in the English table and the Dutch table", str_contains($english, "$key:") && str_contains($dutch, "$key:"));
}
preg_match("/walk_hint: '([^']+)'/", $english, $hint);
tw_check('the English hint is English', isset($hint[1]) && !preg_match('/\b(Sleep|Tik|vloer|gebruik|lopen)\b/i', $hint[1]));

tw_check('the viewer reads W A S D and the arrow keys', str_contains($model, "KeyW: 'f'") && str_contains($model, "ArrowLeft: 'tl'") && str_contains($model, "KeyD: 'r'"));
tw_check('keys are ignored while typing in a field', str_contains($model, 'INPUT|TEXTAREA|SELECT'));
tw_check('the key listeners are removed on dispose', str_contains($model, "document.removeEventListener('keydown', this.walkKeyListeners.keydown)"));
tw_check('a step stops at a wall and at the edge of the floor', str_contains($model, 'this.freeDistance(') && str_contains($model, 'this.floorAhead('));
tw_check('the plan walls are pickable while their fade hides them', str_contains($model, 'wall.mesh.visible = true;'));
tw_check('plan walls stay visible while walking', str_contains($model, "var walking = this.nav === 'walk';"));
tw_check('the on-screen pad has all four keys', substr_count($model, "'walk_") >= 4 && str_contains($css, '.tour-model-pad-key.is-forward'));
tw_check('the pad is hidden outside Walk', str_contains($model, "this.walkPad.hidden = nav !== 'walk'"));
tw_check('no debug handle is left in the viewer', !str_contains($model, 'window.__v'));
tw_check('Walk and Overview fly the camera instead of cutting', str_contains($model, 'self.toggleWalk()') && str_contains($model, 'Viewer.prototype.flyTo = function') && str_contains($model, 'Viewer.prototype.updateFlight = function'));
tw_check('the flight is drawn before the orbit controls each frame', preg_match('/if \(!self\.updateFlight\(\)\) \{\s+self\.controls\.update\(\);/', $model) === 1);
tw_check('a room is entered by flying in from the overview', str_contains($model, 'self.flyIntoRoom(entering)') && str_contains($model, 'this.flyIntoRoom(item.room)'));
tw_check('the play button runs the live tour, not a timer', str_contains($model, 'this.startLive()') && !str_contains($model, 'reelTimer') && !str_contains($model, 'REEL_PLAY_MS'));
tw_check('the live tour follows a route round the walls and falls back to a look round', str_contains($model, "live.phase = target.route ? 'route' : 'look'") && str_contains($model, 'LiveRoute.buildRoute('));
tw_check('the live tour stops where the camera is and does not fly back to the overview', preg_match('/if \(live\.at >= live\.queue\.length\) \{\s+this\.stopReelPlay\(\);\s+this\.showLiveBadge\([^;]+;\s+return;/', $model) === 1 && !str_contains($model, 'flyHome(function () { self.liveNext'));
tw_check('Walk shows off during the live tour and a tap on it stops the tour in place', str_contains($model, "this.nav === 'walk' && !this.live") && preg_match('/toggleWalk = function \(\) \{\s+if \(this\.live\) \{\s+this\.stayHere\(\);/', $model) === 1);
tw_check('the fly in from above only runs when the visitor is not already inside a room', preg_match("/flyToStand = function[^}]*\{\s+var self = this;\s+var landing = stand\.clone\(\);\s+if \(this\.nav === 'walk' && !this\.flight\)/", $model) === 1);
tw_check('a badge shows while the live tour runs and says when it has finished', str_contains($model, "this.showLiveBadge('live_on', 0)") && str_contains($model, "this.showLiveBadge('live_end', LIVE_END_MS)") && str_contains($css, '.tour-model-live-badge'));
tw_check('the web viewer hides the part above the ceiling with a shader clip that follows Show ceiling', str_contains($model, 'uCeilOn') && str_contains($model, 'texelFetch(uCeilTex') && str_contains($model, 'dFdx(vHideWorld)') && str_contains($model, "!this.showCeiling && this.mode !== 'mesh' ? 1 : 0"));
tw_check('a room shows at most a few of the picked photos, the most spread out first, and a chip row jumps between rooms', str_contains($model, 'HIGHLIGHTS_PER_ROOM') && str_contains($model, 'function bestHighlights') && str_contains($model, 'tour-model-photo-room') && str_contains($css, '.tour-model-photo-rooms'));
$tourMain = (string) file_get_contents($tour . '/tour.js');
tw_check('the Photos button falls back to the picked scan photos when a room has no app photos', str_contains($model, 'Viewer.prototype.roomPhotos') && str_contains($model, 'this.highlights') && str_contains($model, 'LiveRoute.contains(shape'));
tw_check('the Photos button and the photo viewer read the same list', substr_count($model, 'roomPhotos(') >= 5);
tw_check('the tour page hands the picked scan photos to the viewer', str_contains($tourMain, 'lidar_highlights') && str_contains($tourMain, 'highlights: state.data.lidar_highlights'));
tw_check('the camera turn speed is capped along the route', str_contains($model, 'dt * LIVE_MAX_TURN_RAD_S'));
tw_check('visitors get no frame slider or path marker', !str_contains($model, 'tour-model-path') && !str_contains($model, 'pathMarker') && !str_contains($css, '.tour-model-path') && !str_contains($strings, 'model_path_label'));
tw_check('any key or pad press takes over from the live tour', substr_count($model, 'self.stopReelPlay();') >= 4);
tw_check('the route module is imported by the viewer', str_contains($model, "import * as LiveRoute from './tour-live-route.js';") && is_file($tour . '/tour-live-route.js'));

$whichNode = PHP_OS_FAMILY === 'Windows' ? 'where node 2>NUL' : 'command -v node 2>/dev/null';
$node = trim((string) @shell_exec($whichNode));
if ($node === '') {
    echo "  [SKIP] the route module test needs node" . PHP_EOL;
} else {
    $output = [];
    $code = 1;
    exec('node ' . escapeshellarg(__DIR__ . '/js/tour_live_route_test.mjs') . ' 2>&1', $output, $code);
    tw_check('the route module passes its node tests', $code === 0);
    if ($code !== 0) {
        echo implode(PHP_EOL, $output) . PHP_EOL;
    }
    $output = [];
    $code = 1;
    exec('node ' . escapeshellarg(__DIR__ . '/js/tour_room_labels_test.mjs') . ' 2>&1', $output, $code);
    tw_check('the room name matching passes its node tests', $code === 0);
    if ($code !== 0) {
        echo implode(PHP_EOL, $output) . PHP_EOL;
    }
}
tw_check('the room name module is imported by the viewer', str_contains($model, "import { matchRoomMarks } from './tour-room-labels.js';") && is_file($tour . '/tour-room-labels.js'));

if ($failures !== []) {
    echo "\n" . count($failures) . " failure(s)\n";
    exit(1);
}
echo "\nAll walk checks passed.\n";
