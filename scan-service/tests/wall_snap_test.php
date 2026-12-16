<?php

declare(strict_types=1);

require __DIR__ . '/../src/autoload.php';

use VuuroScan\Adapters\RoomPlanSimulatorAdapter;
use VuuroScan\Adapters\WallSnap;

$failures = [];
$checks = 0;

function ws_check(string $label, bool $pass, string $detail = ''): void
{
    global $failures, $checks;
    $checks++;
    if ($pass) {
        echo "  [PASS] $label\n";
    } else {
        $failures[] = "$label - $detail";
        echo "  [FAIL] $label - $detail\n";
    }
}

function ws_world(array $uv, float $angle = 0.7): array
{
    return [$uv[0] * cos($angle) - $uv[1] * sin($angle), $uv[0] * sin($angle) + $uv[1] * cos($angle)];
}

function ws_local(array $xz, float $angle = 0.7): array
{
    return [$xz[0] * cos($angle) + $xz[1] * sin($angle), -$xz[0] * sin($angle) + $xz[1] * cos($angle)];
}

function ws_wall(array $a, array $b): array
{
    $p = ws_world($a);
    $q = ws_world($b);
    return ['polygonCorners' => [[$p[0], -1.4, $p[1]], [$q[0], -1.4, $q[1]], [$q[0], 1.3, $q[1]], [$p[0], 1.3, $p[1]]]];
}

function ws_has(array $outline, array $uv, float $tolerance = 0.002): bool
{
    foreach ($outline as $corner) {
        $local = ws_local($corner);
        if (abs($local[0] - $uv[0]) < $tolerance && abs($local[1] - $uv[1]) < $tolerance) {
            return true;
        }
    }
    return false;
}

function ws_silent(callable $run, ?string &$logged = null): mixed
{
    $logFile = tempnam(sys_get_temp_dir(), 'ws');
    $previous = ini_set('error_log', $logFile);
    $result = $run();
    ini_set('error_log', $previous === false ? '' : $previous);
    $logged = (string) file_get_contents($logFile);
    unlink($logFile);
    return $result;
}

$top = 1.439;
$right = 1.77;
$bottom = -2.968;
$lowerLeft = -0.096;
$notch = -1.078;
$upperLeft = -1.064;

$wallCorners = [
    [$top, $upperLeft], [$top, $right], [$bottom, $right], [$bottom, $lowerLeft], [$notch, $lowerLeft], [$notch, $upperLeft],
];
$bedroom = ['walls' => [
    ws_wall([$top, $upperLeft], [$top, $right]),
    ws_wall([$top, $right], [$notch, $right]),
    ws_wall([$notch, $right], [$bottom, $right]),
    ws_wall([$bottom, $right], [$bottom, $lowerLeft]),
    ws_wall([$bottom, $lowerLeft], [$notch, $lowerLeft]),
    ws_wall([$notch, $lowerLeft], [$notch, $upperLeft]),
    ws_wall([$notch, $upperLeft], [$top, $upperLeft]),
]];

$floorLocal = [
    [$top + 0.06, $upperLeft - 0.056], [$top + 0.06, $right + 0.085], [$bottom - 0.05, $right + 0.085],
    [$bottom - 0.05, $lowerLeft], [$notch, $lowerLeft], [$notch, $upperLeft - 0.056],
];
$floor = array_map('ws_world', $floorLocal);

echo "== A floor outline a few cm past RoomPlan's walls moves onto the walls ==\n";
$snapped = ws_silent(static fn () => WallSnap::snap($floor, $bedroom, 'floors[0]'), $logged);
ws_check('the outline keeps its six corners', count($snapped) === 6, json_encode($snapped));
foreach ($wallCorners as $corner) {
    ws_check(sprintf('a corner sits where the walls meet at (%.3f, %.3f)', $corner[0], $corner[1]), ws_has($snapped, $corner), json_encode(array_map('ws_local', $snapped)));
}
ws_check('the server log says how many edges moved and how far', preg_match('/floors\[0\]: 4 of 6 floor edges moved onto RoomPlan walls, up to 0\.085 m/', $logged) === 1, $logged);

$adapter = new RoomPlanSimulatorAdapter();
$capture = $bedroom + ['floors' => [[
    'identifier' => 'bedroom',
    'polygonCorners' => array_map(static fn (array $p): array => [$p[0], -1.43, $p[1]], $floor),
]]];
$identity = ['scan_session_id' => 's', 'property_id' => 'p', 'unit_id' => 'u', 'organisation_id' => 'o', 'purpose' => 'test'];
$adapted = ws_silent(static fn () => $adapter->adapt($capture, $identity));
$room = $adapted['rooms'][0];
$expectedArea = ($top - $bottom) * ($right - $lowerLeft) + ($top - $notch) * ($lowerLeft - $upperLeft);
$expectedPerimeter = 2 * ($top - $bottom) + 2 * ($right - $upperLeft);
ws_check('the room area follows the walls, not the wider floor', abs($room['floor_area_m2'] - round($expectedArea, 2)) < 0.011, (string) $room['floor_area_m2']);
ws_check('the perimeter follows the walls', abs($room['perimeter_m'] - round($expectedPerimeter, 2)) < 0.011, (string) $room['perimeter_m']);
$outlineLengths = [];
$outline = $room['outline_m'];
for ($i = 0; $i < count($outline); $i++) {
    $a = $outline[$i];
    $b = $outline[($i + 1) % count($outline)];
    $outlineLengths[] = round(hypot($b[0] - $a[0], $b[1] - $a[1]), 3);
}
ws_check('the wall with the door reads 2.517 m like the walls, not 2.57 m like the floor', in_array(2.517, $outlineLengths, true), json_encode($outlineLengths));
ws_check('the part after the step reads 1.890 m', array_filter($outlineLengths, static fn (float $l): bool => abs($l - 1.89) < 0.002) !== [], json_encode($outlineLengths));

echo "== Outlines that already follow the walls, or have no wall close by, stay as they are ==\n";
$onWalls = array_map('ws_world', $wallCorners);
$same = ws_silent(static fn () => WallSnap::snap($onWalls, $bedroom, 'floors[0]'), $logged);
ws_check('an outline on the walls comes back unchanged', $same === $onWalls, json_encode($same));
ws_check('and nothing is logged for it', $logged === '', $logged);
ws_check('no walls in the capture keeps the floor', WallSnap::snap($floor, ['walls' => []]) === $floor);

$far = $floorLocal;
$far[0][0] = $top + 0.3;
$far[1][0] = $top + 0.3;
$farWorld = array_map('ws_world', $far);
$farSnapped = ws_silent(static fn () => WallSnap::snap($farWorld, $bedroom));
ws_check('a floor edge 30 cm from the nearest wall is not pulled onto it', ws_has($farSnapped, [$top + 0.3, $right], 0.002), json_encode(array_map('ws_local', $farSnapped)));

$tilted = ['walls' => [ws_wall([$top + 0.05, $upperLeft], [$top + 0.05 + 2.834 * tan(deg2rad(10)), $right])]];
$tiltedSnapped = ws_silent(static fn () => WallSnap::snap($floor, $tilted));
ws_check('a wall 10 degrees off the floor edge is not used', $tiltedSnapped === $floor, json_encode($tiltedSnapped));

echo "== Two walls on one straight floor edge make a small step instead of a slanted corner ==\n";
$square = array_map('ws_world', [[0.0, 0.0], [0.0, 3.0], [-3.0, 3.0], [-3.0, 0.0]]);
$stepped = ['walls' => [
    ws_wall([-0.04, 0.0], [-0.04, 1.5]),
    ws_wall([0.03, 1.5], [0.03, 3.0]),
]];
$steppedOutline = ws_silent(static fn () => WallSnap::snap(
    array_map('ws_world', [[0.0, 0.0], [0.0, 1.5], [0.0, 3.0], [-3.0, 3.0], [-3.0, 0.0]]),
    $stepped
));
ws_check('the step keeps both wall lines', ws_has($steppedOutline, [-0.04, 1.5]) && ws_has($steppedOutline, [0.03, 1.5]), json_encode(array_map('ws_local', $steppedOutline)));
ws_check('the other corners follow the two walls', ws_has($steppedOutline, [-0.04, 0.0]) && ws_has($steppedOutline, [0.03, 3.0]), json_encode(array_map('ws_local', $steppedOutline)));
ws_check('a square without walls next to it is unchanged', ws_silent(static fn () => WallSnap::snap($square, ['walls' => [ws_wall([5.0, 5.0], [6.0, 5.0])]])) === $square);

echo "\n$checks checks, " . count($failures) . " failures\n";
exit($failures === [] ? 0 : 1);
