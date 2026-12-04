<?php

declare(strict_types=1);

require_once __DIR__ . '/lib/render_scenarios.php';

use VuuroScan\Adapters\RoomPlanSimulatorAdapter;
use VuuroScan\Export\FloorPlanStyle;
use VuuroScan\Export\FloorPlanSvgRenderer;
use VuuroScan\Export\UnitFormatter;

$failures = [];
$checks = 0;

function hr_check(string $label, bool $pass, string $detail = ''): void
{
    global $failures, $checks;
    $checks++;
    if ($pass) {
        echo "  [PASS] $label\n";
    } else {
        $failures[] = "$label: $detail";
        echo "  [FAIL] $label: $detail\n";
    }
}

$identity = [
    'scan_session_id' => 'sess-headroom',
    'property_id' => 'prop-headroom',
    'unit_id' => 'attic',
    'organisation_id' => 'org-headroom',
    'purpose' => 'listing',
    'floor' => 'Attic',
];
$fixture = json_decode((string) file_get_contents(__DIR__ . '/../fixtures/roomplan_captured_room_single_room.json'), true, 512, JSON_THROW_ON_ERROR);
$adapter = new RoomPlanSimulatorAdapter();

echo "== A sloped room sends the share of the floor with 1.5 m headroom ==\n";
$sloped = $fixture;
$sloped['headroom_1_5m_share'] = 0.795;
$room = $adapter->adapt($sloped, $identity)['rooms'][0];
$expected = round($room['floor_area_m2'] * 0.795, 2);
hr_check('the share is kept on the room', $room['headroom_1_5m_share'] === 0.795, var_export($room['headroom_1_5m_share'], true));
hr_check('the headroom area is the floor area times the share', $room['headroom_area_m2'] === $expected, var_export($room['headroom_area_m2'], true) . ' vs ' . $expected);

echo "\n== A room with a flat ceiling shows no headroom area ==\n";
$flat = $fixture;
$flat['headroom_1_5m_share'] = 1.0;
$flatRoom = $adapter->adapt($flat, $identity)['rooms'][0];
hr_check('no headroom area when the whole floor has 1.5 m', $flatRoom['headroom_area_m2'] === null);
$none = $adapter->adapt($fixture, $identity)['rooms'][0];
hr_check('no headroom area without a measurement', $none['headroom_area_m2'] === null && $none['headroom_1_5m_share'] === null);

echo "\n== Wrong values are ignored ==\n";
foreach ([1.4, -0.2, 'half', NAN] as $bad) {
    $wrong = $fixture;
    $wrong['headroom_1_5m_share'] = $bad;
    $wrongRoom = $adapter->adapt($wrong, $identity)['rooms'][0];
    hr_check('ignores ' . var_export($bad, true), $wrongRoom['headroom_area_m2'] === null);
}

echo "\n== The plan summary names the headroom area ==\n";
$plan = scenario_plan([array_merge(
    scenario_room('room-01-attic', 'Attic', [[0.0, 0.0], [6.0, 0.0], [6.0, 4.0], [0.0, 4.0]], [0.0, 0.0], 'Attic', 'attic-g1', null),
    ['headroom_1_5m_share' => 0.7, 'headroom_area_m2' => 16.8]
)]);
$svg = (new FloorPlanSvgRenderer())->render($plan, 'auto', null, UnitFormatter::METRIC, null, FloorPlanStyle::from('default'));
hr_check('the svg summary has the headroom line', str_contains($svg, 'with at least 1.5 m headroom'));

echo "\n$checks checks, " . count($failures) . " failed\n";
echo count($failures) === 0 ? "TEST VERDICT: GREEN\n" : "TEST VERDICT: RED\n";
exit(count($failures) === 0 ? 0 : 1);
