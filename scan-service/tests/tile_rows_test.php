<?php

declare(strict_types=1);

require __DIR__ . '/../src/autoload.php';

use VuuroScan\Adapters\RoomPlanSimulatorAdapter;
use VuuroScan\Export\FloorPlanImageRenderer;
use VuuroScan\Export\FloorPlanSvgRenderer;
use VuuroScan\Export\TileRows;

$failures = [];
$checks = 0;

function tr_check(string $label, bool $pass, string $detail = ''): void
{
    global $failures, $checks;
    $checks++;
    echo ($pass ? '  [PASS] ' : '  [FAIL] ') . $label . ($pass || $detail === '' ? '' : ": $detail") . "\n";
    if (!$pass) {
        $failures[] = $label;
    }
}

echo "== Room tiles wrap into rows ==\n";
$one = TileRows::layout([400, 300], [200, 250], 32);
tr_check('tiles that fit stay on one row', $one['positions'] === [[0, 0], [432, 0]] && $one['width'] === 732 && $one['height'] === 250, json_encode($one));
$wrapped = TileRows::layout([2000, 2000, 500], [300, 200, 100], 32, 3200);
tr_check('a tile that would pass the row width starts a new row', $wrapped['positions'] === [[0, 0], [0, 332], [2032, 332]] && $wrapped['width'] === 2532 && $wrapped['height'] === 532, json_encode($wrapped));
$wide = TileRows::layout([5000], [100], 32, 3200);
tr_check('a single tile wider than the row keeps its own row', $wide['positions'] === [[0, 0]] && $wide['width'] === 5000, json_encode($wide));

$raw = json_decode((string) file_get_contents(__DIR__ . '/../fixtures/roomplan_captured_room_single_room.json'), true, 512, JSON_THROW_ON_ERROR);
$plan = (new RoomPlanSimulatorAdapter())->adapt($raw, ['scan_session_id' => 's', 'property_id' => 'p', 'unit_id' => 'u', 'organisation_id' => 'o', 'purpose' => 'listing']);
$room = $plan['rooms'][0];
$plan['rooms'] = [];
for ($i = 0; $i < 10; $i++) {
    $room['room_id'] = "room-$i";
    $plan['rooms'][] = $room;
}
$svg = (new FloorPlanSvgRenderer())->render($plan, 'tiles');
preg_match('/viewBox="0 0 (\d+) (\d+)"/', $svg, $size);
tr_check('ten room tiles render as an SVG sheet under the 4000 px bound', isset($size[1]) && (int) $size[1] <= 4000 && (int) $size[2] <= 4000, json_encode($size));
tr_check('ten room tiles use more than one row', substr_count($svg, 'translate(24,') >= 2, (string) substr_count($svg, 'translate(24,'));
$png = (new FloorPlanImageRenderer())->render($plan, 'tiles');
$info = getimagesizefromstring($png);
tr_check('ten room tiles render as a PNG sheet under the 4000 px bound', $info !== false && $info[0] <= 4000 && $info[1] <= 4000, json_encode($info ? [$info[0], $info[1]] : null));

echo "\n" . count($failures) . " failure(s) out of $checks check(s).\n";
if ($failures !== []) {
    fwrite(STDERR, "\nTEST VERDICT: RED\n");
    exit(1);
}
echo "\nTEST VERDICT: GREEN\n";
exit(0);
