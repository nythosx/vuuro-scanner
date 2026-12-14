<?php

declare(strict_types=1);

require __DIR__ . '/../src/autoload.php';

use VuuroScan\Adapters\RoomPlanSimulatorAdapter;
use VuuroScan\Export\FloorPlanStyle;
use VuuroScan\Export\FloorPlanSvgRenderer;
use VuuroScan\Export\TileOrientation;

$failures = [];
$checks = 0;

function c_check(string $label, bool $pass, string $detail = ''): void
{
    global $failures, $checks;
    $checks++;
    echo ($pass ? '  [PASS] ' : '  [FAIL] ') . $label . ($pass || $detail === '' ? '' : ": $detail") . "\n";
    if (!$pass) {
        $failures[] = $label;
    }
}

function c_compassRotation(string $svg): ?float
{
    if (preg_match('/<g transform="translate\([^)]*\) rotate\(([-0-9.]+)\)"><polygon points="0,-16/', $svg, $m) !== 1) {
        return null;
    }
    return (float) $m[1];
}

$angle = deg2rad(14);
$corners = [[0, 0], [6, 0], [6, 3], [0, 3]];
$rotated = array_map(static fn (array $p) => [$p[0] * cos($angle) - $p[1] * sin($angle), $p[0] * sin($angle) + $p[1] * cos($angle)], $corners);
$identity = ['scan_session_id' => 'compass', 'property_id' => 'p', 'unit_id' => 'u', 'organisation_id' => 'o', 'purpose' => 'listing'];

echo "== Compass on the straightened plan ==\n";
foreach ([0.0, 90.0, 200.0] as $heading) {
    $raw = [
        'floors' => [['identifier' => 'F1', 'confidence' => 'high', 'polygonCorners' => array_map(static fn (array $p) => [$p[0], 0, $p[1]], $rotated)]],
        'heading_deg' => $heading,
    ];
    $plan = (new RoomPlanSimulatorAdapter())->adapt($raw, $identity);
    $outline = $plan['rooms'][0]['outline_m'];
    $turn = TileOrientation::angleFor($outline);
    $svg = (new FloorPlanSvgRenderer())->render($plan, 'auto', null, 'metric', null, FloorPlanStyle::from('default'));
    $rotation = c_compassRotation($svg);
    c_check("heading $heading: the compass arrow is drawn", $rotation !== null);
    if ($rotation === null) {
        continue;
    }
    $expected = fmod(720.0 - ($heading - rad2deg($turn)), 360.0);
    $diff = abs(fmod($rotation - $expected + 540.0, 360.0) - 180.0);
    c_check("heading $heading: the arrow turns with the plan (" . round($turn * 180 / M_PI, 1) . " deg)", $diff < 0.1, "got $rotation expected $expected");
}

echo "\n== Compass without turning: forward (world -Z) is up on the plan ==\n";
foreach ([[0.0, 0.0], [90.0, 270.0], [180.0, 180.0], [270.0, 90.0]] as [$heading, $expectedRotation]) {
    $square = [[0, 0], [4, 0], [4, 3], [0, 3]];
    $raw = [
        'floors' => [['identifier' => 'F1', 'confidence' => 'high', 'polygonCorners' => array_map(static fn (array $p) => [$p[0], 0, $p[1]], $square)]],
        'heading_deg' => $heading,
    ];
    $plan = (new RoomPlanSimulatorAdapter())->adapt($raw, $identity);
    $svg = (new FloorPlanSvgRenderer())->render($plan, 'auto', null, 'metric', null, FloorPlanStyle::from('default'));
    $rotation = c_compassRotation($svg);
    c_check("facing $heading at the start: north points $expectedRotation deg clockwise from up", $rotation !== null && abs($rotation - $expectedRotation) < 0.1, "got " . var_export($rotation, true));
}

echo "\n== Room size in the room's own frame ==\n";
foreach ([30, 45, -20] as $deg) {
    $t = deg2rad($deg);
    $turned = array_map(static fn (array $p) => [$p[0] * cos($t) - $p[1] * sin($t) + 2, 0, $p[0] * sin($t) + $p[1] * cos($t) - 1], [[0, 0], [4, 0], [4, 3], [0, 3]]);
    $plan = (new RoomPlanSimulatorAdapter())->adapt(['floors' => [['identifier' => 'F1', 'confidence' => 'high', 'polygonCorners' => $turned]]], $identity);
    $size = TileOrientation::sizeFor($plan['rooms'][0]['outline_m']);
    c_check("a 4 x 3 m room turned $deg deg reports 4.00 x 3.00", $size !== null && abs(max($size) - 4.0) < 0.01 && abs(min($size) - 3.0) < 0.01, json_encode($size));
}
$lSize = TileOrientation::sizeFor([[0, 0], [4, 0], [4, 1], [2, 1], [2, 3], [0, 3]]);
c_check('an L-shaped room keeps its 4.00 x 3.00 outer size', abs($lSize[0] - 4.0) < 0.01 && abs($lSize[1] - 3.0) < 0.01, json_encode($lSize));

echo "\n" . count($failures) . " failure(s) out of $checks check(s).\n";
if ($failures !== []) {
    fwrite(STDERR, "\nTEST VERDICT: RED\n");
    exit(1);
}
echo "\nTEST VERDICT: GREEN\n";
exit(0);
