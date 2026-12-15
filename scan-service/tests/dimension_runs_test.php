<?php

declare(strict_types=1);

require __DIR__ . '/../src/autoload.php';

use VuuroScan\Export\DimensionLayout;
use VuuroScan\Export\DimensionRuns;
use VuuroScan\Export\ExportLanguage;
use VuuroScan\Export\FloorPlanImageRenderer;
use VuuroScan\Export\FloorPlanSvgRenderer;

$failures = [];
$checks = 0;

function dr_check(string $label, bool $pass, string $detail = ''): void
{
    global $failures, $checks;
    $checks++;
    if ($pass) {
        echo "  [PASS] $label\n";
    } else {
        $failures[] = "$label — $detail";
        echo "  [FAIL] $label — $detail\n";
    }
}

function dr_near(array $actual, array $expected): bool
{
    if (count($actual) !== count($expected)) {
        return false;
    }
    foreach ($expected as $i => $v) {
        if (abs($actual[$i] - $v) > 0.01) {
            return false;
        }
    }
    return true;
}

function dr_show(array $values): string
{
    return '[' . implode(', ', array_map(static fn ($v) => number_format($v, 2), $values)) . ']';
}

echo "== One room: a straight wall split into segments ==\n";
$attic = [[0.0, 0.0], [2.30, 0.0], [4.98, 0.0], [8.88, 0.0], [8.88, 6.0], [0.0, 6.0]];
$x = DimensionRuns::forOutline($attic, 0);
dr_check('collinear points on one wall give one dimension', dr_near($x, [0.0, 8.88]), dr_show($x));
$z = DimensionRuns::forOutline($attic, 1);
dr_check('the other axis is the room depth', dr_near($z, [0.0, 6.0]), dr_show($z));

$skewed = [[0.0, 0.0], [2.30, 0.03], [4.98, 0.05], [8.88, 0.09], [8.90, 6.0], [0.0, 6.0]];
$x = DimensionRuns::forOutline($skewed, 0);
dr_check('a slightly crooked wall still gives one dimension', dr_near($x, [0.0, 8.90]), dr_show($x));

echo "== One room: a real jog keeps its break ==\n";
$lShape = [[0.0, 0.0], [5.0, 0.0], [5.0, 2.0], [8.0, 2.0], [8.0, 6.0], [0.0, 6.0]];
$x = DimensionRuns::forOutline($lShape, 0);
dr_check('the step in the outline breaks the chain', dr_near($x, [0.0, 5.0, 8.0]), dr_show($x));
$z = DimensionRuns::forOutline($lShape, 1);
dr_check('the step breaks the other axis too', dr_near($z, [0.0, 2.0, 6.0]), dr_show($z));

$tinyJog = [[0.0, 0.0], [4.0, 0.0], [4.0, 0.1], [8.0, 0.1], [8.0, 5.0], [0.0, 5.0]];
$x = DimensionRuns::forOutline($tinyJog, 0);
dr_check('a jog shorter than 0.3 m does not break the chain', dr_near($x, [0.0, 8.0]), dr_show($x));

echo "== One room: open edges are not walls ==\n";
$open = [[0.0, 0.0], [3.0, 0.0], [3.0, 2.0], [6.0, 2.0], [6.0, 4.0], [0.0, 4.0]];
$x = DimensionRuns::forOutline($open, 0, [1]);
dr_check('an open edge does not add a break', dr_near($x, [0.0, 6.0]), dr_show($x));

echo "== Fused plan: shared walls do not split the outer wall ==\n";
$rooms = [
    ['outline_m' => [[0.0, 0.0], [2.30, 0.0], [2.30, 3.10], [0.0, 3.10]], 'open_edges' => []],
    ['outline_m' => [[0.0, 0.0], [2.68, 0.0], [2.68, 3.10], [0.0, 3.10]], 'open_edges' => []],
    ['outline_m' => [[0.0, 0.0], [3.90, 0.0], [3.90, 3.10], [0.0, 3.10]], 'open_edges' => []],
];
$pose = static fn (float $x) => ['originX' => $x, 'originZ' => 0.0, 'rotationRad' => 0.0];
$poses = [$pose(0.0), $pose(2.30), $pose(4.98)];
$tiers = [0 => [1 => 0.1], 1 => [1 => 0.1, 3 => 0.1], 2 => [3 => 0.1]];
$x = DimensionRuns::forFused($rooms, $poses, $tiers, 0);
dr_check('three rooms in a row give one outer dimension', dr_near($x, [0.0, 8.88]), dr_show($x));
$x = DimensionRuns::forFused($rooms, $poses, [], 0);
dr_check('without shared-wall marks every wall still breaks', dr_near($x, [0.0, 2.30, 4.98, 8.88]), dr_show($x));

echo "== Per side: each side shows only the walls that face it ==\n";
$stepped = [[0.0, 0.0], [5.8, 0.0], [5.8, 3.9], [2.9, 3.9], [2.9, 6.7], [5.2, 6.7], [5.2, 8.9], [4.6, 8.9], [4.6, 10.8], [0.7, 10.8], [0.7, 9.0], [0.0, 9.0]];
$top = DimensionRuns::forOutline($stepped, 0, [], 'min');
dr_check('top side: the long straight wall is one dimension', dr_near($top, [0.0, 5.8]), dr_show($top));
$bottom = DimensionRuns::forOutline($stepped, 0, [], 'max');
dr_check('bottom side: the jogs on that side break the chain', dr_near($bottom, [0.0, 0.7, 4.6, 5.2, 5.8]), dr_show($bottom));
$left = DimensionRuns::forOutline($stepped, 1, [], 'min');
dr_check('left side: the long wall stays one dimension', dr_near($left, [0.0, 9.0, 10.8]), dr_show($left));
$right = DimensionRuns::forOutline($stepped, 1, [], 'max');
dr_check('right side: the recess and steps keep their breaks', dr_near($right, [0.0, 3.9, 6.7, 8.9, 10.8]), dr_show($right));

$markAttic = [[0.536, 10.77], [0.714, 8.983], [0.0, 8.912], [0.499, 3.904], [0.888, 0.0], [6.648, 0.574], [6.263, 4.438], [4.008, 4.214], [3.732, 6.991], [5.979, 7.215], [5.758, 9.433], [5.116, 9.369], [4.932, 11.208]];
$angle = -atan2(0.574, 5.76);
$rotatedAttic = array_map(static fn (array $p): array => [$p[0] * cos($angle) - $p[1] * sin($angle), $p[0] * sin($angle) + $p[1] * cos($angle)], $markAttic);
$atticTop = DimensionRuns::forOutline($rotatedAttic, 0, [], 'min');
dr_check('device attic: the top wall is one dimension', count($atticTop) === 2, dr_show($atticTop));
$atticLeft = DimensionRuns::forOutline($rotatedAttic, 1, [], 'min');
dr_check('device attic: the long left wall is one 8.96 m dimension', count($atticLeft) === 3 && abs($atticLeft[1] - $atticLeft[0] - 8.96) < 0.02, dr_show($atticLeft));

$splitWallAttic = [[1.79, 0.0], [4.10, 0.03], [6.85, -0.02], [10.74, 0.01], [10.75, 5.76], [6.85, 5.78], [4.10, 5.74], [1.80, 5.76], [1.79, 5.09], [0.0, 5.09], [0.01, 3.2], [0.0, 0.69], [1.78, 0.69]];
$splitTop = DimensionRuns::forOutline($splitWallAttic, 0, [], 'min');
dr_check('split long wall: top is the step plus one long dimension', count($splitTop) === 3 && abs($splitTop[2] - $splitTop[1] - 8.96) < 0.03, dr_show($splitTop));
$splitRight = DimensionRuns::forOutline($splitWallAttic, 1, [], 'max');
dr_check('split long wall: the straight right side is one dimension', count($splitRight) === 2, dr_show($splitRight));

echo "== Rendered tile ==\n";
$plan = [
    'property_id' => 'prop-dim-test',
    'unit_id' => 'unit-dim-test',
    'organisation_id' => 'org-dim-test',
    'purpose' => 'listing',
    'captured_at' => gmdate('c'),
    'capture_provider' => 'test',
    'measurement_basis' => 'indicative_nen2580_inspired',
    'rooms' => [[
        'room_id' => 'attic',
        'label' => 'Attic',
        'floor_area_m2' => 53.3,
        'perimeter_m' => 29.8,
        'confidence' => 'high',
        'bounding_dimensions_m' => ['width_m' => 8.88, 'length_m' => 6.0],
        'outline_m' => $attic,
        'structure_origin_m' => null,
        'openings' => [],
        'height_m' => null,
        'room_type' => null,
        'heading_deg' => null,
    ]],
    'photos' => [],
    'notes' => [],
];
$svg = (new FloorPlanSvgRenderer())->render($plan);
dr_check('the SVG shows the full wall length', str_contains($svg, '8.88 m'));
dr_check('the SVG no longer shows the split pieces', !str_contains($svg, '2.30 m') && !str_contains($svg, '2.68 m') && !str_contains($svg, '3.90 m'));

$fusedRoom = static fn (string $label, array $outline, array $origin): array => [
    'room_id' => strtolower($label),
    'label' => $label,
    'floor_area_m2' => 12.0,
    'perimeter_m' => 14.0,
    'confidence' => 'high',
    'bounding_dimensions_m' => ['width_m' => 4.0, 'length_m' => 3.0],
    'outline_m' => $outline,
    'structure_origin_m' => $origin,
    'openings' => [],
    'height_m' => null,
    'room_type' => null,
    'heading_deg' => null,
    'capture_group_id' => 'walk-1',
];
$fusedPlan = $plan;
$fusedPlan['rooms'] = [
    $fusedRoom('Living', [[0, 0], [5, 0], [5, 4], [0, 4]], [0.0, 0.0]),
    $fusedRoom('Kitchen', [[0, 0], [3, 0], [3, 3], [0, 3]], [5.12, 0.0]),
    $fusedRoom('Hall', [[0, 0], [2, 0], [2, 2.5], [0, 2.5]], [0.0, 4.12]),
];
$fusedSvg = (new FloorPlanSvgRenderer())->render($fusedPlan, 'fused');
dr_check('the fused plan names the total width', str_contains($fusedSvg, '>Total width 8.00 m<'));
dr_check('the fused plan names the total depth', str_contains($fusedSvg, '>Total depth 6.50 m<'));
dr_check('the fused plan dimensions the bottom side per wall', str_contains($fusedSvg, '>2.00 m<') && str_contains($fusedSvg, '>3.00 m<'));
dr_check('the fused plan dimensions the right side per wall', str_contains($fusedSvg, '>2.50 m<'));
$dimsGroup = preg_match('/<g class="dims".*?<\/g>/s', $fusedSvg, $dimsMatch) === 1 ? $dimsMatch[0] : '';
dr_check('the fused plan draws arrows on every dimension line', substr_count($dimsGroup, '<line') >= 8 && substr_count($dimsGroup, '<line') === substr_count($dimsGroup, 'marker-start="url(#ar-s)" marker-end="url(#ar-e)"'), (string) substr_count($dimsGroup, '<line'));

echo "== Walkthrough dimension layout ==
";
$summary = static fn (array $lines): array => array_map(static fn (array $l): string => $l['tier'] . ':' . number_format($l['meters'], 2) . ($l['total'] !== null ? ':' . $l['total'] : ''), $lines);
$rect = $summary(DimensionLayout::lines([['points' => [[0, 0], [4, 0], [4, 3], [0, 3]]]]));
dr_check('a plain rectangle gets one line per side and no total', $rect === ['0:4.00', '0:4.00', '0:3.00', '0:3.00'], json_encode($rect));
$ell = $summary(DimensionLayout::lines([['points' => [[0, 0], [2, 0], [2, 1], [4, 1], [4, 3], [0, 3]]]]));
dr_check('a stepped side gets its parts and a total width on the outer row', in_array('1:4.00:width', $ell, true) && count(array_keys($ell, '0:2.00', true)) === 3, json_encode($ell));
dr_check('a stepped side gets a total depth on the outer row', in_array('1:3.00:depth', $ell, true), json_encode($ell));
$collinear = $summary(DimensionLayout::lines([['points' => $attic]]));
dr_check('points along one straight wall give one dimension', in_array('0:8.88', $collinear, true) && !in_array('0:2.30', $collinear, true) && !in_array('1:8.88:width', $collinear, true), json_encode($collinear));
$diagonal = $summary(DimensionLayout::lines([['points' => [[0, 0], [4, 0], [4, 3], [1, 3], [0, 2]]]]));
dr_check('a slanted wall is measured along the wall', in_array('0:1.41', $diagonal, true), json_encode($diagonal));
$tiny = $summary(DimensionLayout::lines([['points' => [[0, 0], [0.2, 0], [0.2, 0.2], [4, 0.2], [4, 3], [0, 3]]]]));
dr_check('a wall part under 0.30 m gets no line of its own', !in_array('0:0.20', $tiny, true), json_encode($tiny));
$open = $summary(DimensionLayout::lines([['points' => [[0, 0], [4, 0], [4, 3], [0, 3]], 'skip' => [0 => true]]]));
dr_check('an open side gets no dimension', count($open) === 3, json_encode($open));
$normals = array_map(static fn (array $l): array => $l['normal'], DimensionLayout::lines([['points' => [[0, 0], [0, 3], [4, 3], [4, 0]]]]));
dr_check('lines sit outside the room whichever way the outline runs', in_array([0.0, -1.0], $normals, true) && in_array([1.0, 0.0], $normals, true), json_encode($normals));

$shortStep = DimensionLayout::lines([['points' => [[0, 0], [4, 0], [4, 3], [0.37, 3], [0.37, 2.6], [0, 2.6]]]], 10 / 60);
dr_check('a short wall part still gets its own line with arrows', in_array('0:0.37', $summary($shortStep), true) && in_array('0:0.40', $summary($shortStep), true), json_encode($summary($shortStep)));
$places = array_map(static fn (array $l): string => $l['place'], array_values(array_filter($shortStep, static fn (array $l): bool => $l['normal'] === [0.0, 1.0] && $l['tier'] === 0)));
dr_check('the parts of one side know which is first and last', $places === ['first', 'last'], json_encode($places));

$twoRooms = DimensionLayout::lines([['points' => [[0, 0], [3.9, 0], [3.9, 3], [0, 3]]], ['points' => [[4.1, 0], [8.0, 0], [8.0, 3], [4.1, 3]]]]);
$bottomParts = array_values(array_map(static fn (array $l): string => sprintf('%.2f', $l['meters']), array_filter($twoRooms, static fn (array $l): bool => $l['normal'] === [0.0, -1.0] && $l['tier'] === 0)));
dr_check('two rooms 0.2 m apart each keep their own 3.90 m width', $bottomParts === ['3.90', '3.90'], json_encode($bottomParts));

$stepPlan = $plan;
$stepPlan['rooms'][0]['outline_m'] = [[0, 0], [2, 0], [2, 1], [4, 1], [4, 3], [0, 3]];
$stepPlan['rooms'][0]['bounding_dimensions_m'] = ['width_m' => 4.0, 'length_m' => 3.0];
$stepSvg = (new FloorPlanSvgRenderer())->render($stepPlan);
dr_check('the room tile SVG names the total width with arrows', str_contains($stepSvg, '>Total width 4.00 m<') && str_contains($stepSvg, 'marker-end="url(#ar-e)"'));
$png = (new FloorPlanImageRenderer())->render($stepPlan);
dr_check('the room tile PNG still renders with dimension lines', str_starts_with($png, "\x89PNG"));
$nlSvg = ExportLanguage::run('nl', static fn (): string => (new FloorPlanSvgRenderer())->render($stepPlan));
dr_check('the Dutch plan says Totale breedte', str_contains($nlSvg, '>Totale breedte 4,00 m<') || str_contains($nlSvg, '>Totale breedte 4.00 m<'), (string) (preg_match('/Totale[^<]*/', $nlSvg, $mm) ? $mm[0] : 'none'));

$notchPlan = $plan;
$notchPlan['rooms'][0]['outline_m'] = [[0, 0], [4, 0], [4, 3], [2.2, 3], [2.2, 2.6], [1.9, 2.6], [1.9, 3], [0, 3]];
$notchPlan['rooms'][0]['bounding_dimensions_m'] = ['width_m' => 4.0, 'length_m' => 3.0];
$notchLines = DimensionLayout::lines([['points' => $notchPlan['rooms'][0]['outline_m']]], 10 / 60);
$notchPlaces = array_map(static fn (array $l): string => sprintf('%s:%.2f', $l['place'], $l['meters']), array_values(array_filter($notchLines, static fn (array $l): bool => abs($l['meters'] - 0.30) < 0.001)));
dr_check('the 0.30 m part in the notch is a middle part of its side', $notchPlaces === ['middle:0.30'], json_encode($notchPlaces));
$notchSvg = (new FloorPlanSvgRenderer())->render($notchPlan);
preg_match_all('/<line x1="([-\d.]+)" y1="([-\d.]+)" x2="([-\d.]+)" y2="([-\d.]+)" marker-start="url\(#ar-s\)" marker-end="url\(#ar-e\)"\/><text x="([-\d.]+)" y="([-\d.]+)"[^>]*>([^<]+)<\/text>/', $notchSvg, $dims, PREG_SET_ORDER);
$sideOf = static function (array $m): float {
    $dx = (float) $m[3] - (float) $m[1];
    $dy = (float) $m[4] - (float) $m[2];
    $len = hypot($dx, $dy) ?: 1.0;
    return ((float) $m[5] - ((float) $m[1] + (float) $m[3]) / 2) * (-$dy / $len) + ((float) $m[6] - ((float) $m[2] + (float) $m[4]) / 2) * ($dx / $len);
};
$cramped = array_values(array_filter($dims, static fn (array $m): bool => str_starts_with($m[7], '0.30')));
$neighbours = array_values(array_filter($dims, static fn (array $m): bool => str_starts_with($m[7], '1.90') || str_starts_with($m[7], '1.80')));
dr_check(
    'a middle part too short for its number puts the number on the wall side of its line, away from its neighbours',
    count($cramped) === 1 && $neighbours !== [] && $sideOf($cramped[0]) * $sideOf($neighbours[0]) < 0,
    json_encode(['cramped' => array_map($sideOf, $cramped), 'neighbours' => array_map($sideOf, $neighbours)])
);
$notchPng = (new FloorPlanImageRenderer())->render($notchPlan);
dr_check('the notched room still renders as a PNG', str_starts_with($notchPng, "\x89PNG"));

echo "\n$checks check(s), " . count($failures) . " failure(s).\n";
if ($failures !== []) {
    echo "TEST VERDICT: RED\n";
    foreach ($failures as $f) {
        fwrite(STDERR, " - $f\n");
    }
    exit(1);
}

echo "\nTEST VERDICT: GREEN\n";
exit(0);
