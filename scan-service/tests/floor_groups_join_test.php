<?php

declare(strict_types=1);

require __DIR__ . '/../src/autoload.php';

use VuuroScan\Export\FloorGroups;

$failures = [];
$checks = 0;

function fg_check(string $label, bool $pass, string $detail = ''): void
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

$roomA = ['room_id' => 'a', 'label' => 'A', 'capture_group_id' => 'group-A', 'structure_origin_m' => [0.0, 0.0], 'floor' => 'Ground'];
$roomB = ['room_id' => 'b', 'label' => 'B', 'capture_group_id' => 'group-B', 'structure_origin_m' => [10.0, 0.0], 'floor' => 'Ground'];

echo "== Two unjoined blocks on one floor are two sections ==\n";
fg_check('unjoined: 2 groups', count(FloorGroups::split([$roomA, $roomB])) === 2);

$roomB['joined_to_group_id'] = 'group-A';

echo "\n== After B joins A, one section ==\n";
fg_check('joined: 1 group', count(FloorGroups::split([$roomA, $roomB])) === 1);

echo "
== Floor totals add every room of a floor, also across scan batches ==
";
$home = [
    ['room_id' => 'k', 'capture_group_id' => 'g1', 'floor' => 'Ground floor', 'floor_area_m2' => 12.5],
    ['room_id' => 'l', 'capture_group_id' => 'g1', 'floor' => 'Ground floor', 'floor_area_m2' => 20.0],
    ['room_id' => 'm', 'capture_group_id' => 'g2', 'floor' => 'ground floor', 'floor_area_m2' => 4.5],
    ['room_id' => 'n', 'capture_group_id' => 'g3', 'floor' => '1st floor', 'floor_area_m2' => 15.25],
    ['room_id' => 'o', 'capture_group_id' => 'g3', 'floor' => '1st floor', 'floor_area_m2' => 10.75],
    ['room_id' => 'p', 'capture_group_id' => 'g4', 'floor' => null, 'floor_area_m2' => 3.0],
];
$totals = FloorGroups::floorTotals($home);
fg_check('three floor totals (two named, one not set)', count($totals) === 3, json_encode($totals));
fg_check('the higher floor comes first', ($totals[0]['floor'] ?? null) === '1st floor');
fg_check('1st floor total is 26.0 m2 with 2 rooms', abs(($totals[0]['area_m2'] ?? 0) - 26.0) < 1e-9 && ($totals[0]['rooms'] ?? 0) === 2);
fg_check('ground floor total joins both batches and the case difference: 37.0 m2, 3 rooms', abs(($totals[1]['area_m2'] ?? 0) - 37.0) < 1e-9 && ($totals[1]['rooms'] ?? 0) === 3);
fg_check('rooms without a floor are their own total, last', array_key_exists('floor', $totals[2] ?? []) && $totals[2]['floor'] === null && ($totals[2]['label'] ?? '') === 'Floor not set' && abs(($totals[2]['area_m2'] ?? 0) - 3.0) < 1e-9);
fg_check('the floor totals add up to the property total', abs(array_sum(array_column($totals, 'area_m2')) - array_sum(array_column($home, 'floor_area_m2'))) < 1e-9);
fg_check('a room finds the total of its own floor', (FloorGroups::floorTotalFor($home, $home[2])['rooms'] ?? 0) === 3);
fg_check('one floor gives one total', count(FloorGroups::floorTotals([$home[0], $home[1]])) === 1);

echo "\n" . count($failures) . " failure(s) out of $checks check(s).\n";
if ($failures !== []) {
    fwrite(STDERR, "\nTEST VERDICT: RED\n");
    exit(1);
}
echo "\nTEST VERDICT: GREEN\n";
exit(0);
