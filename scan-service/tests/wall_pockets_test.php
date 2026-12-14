<?php

declare(strict_types=1);

require __DIR__ . '/../src/autoload.php';

use VuuroScan\Adapters\WallPockets;

$failures = [];
$checks = 0;

function wp_check(string $label, bool $pass, string $detail = ''): void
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

function wp_area(array $points): float
{
    $sum = 0.0;
    $count = count($points);
    for ($i = 0; $i < $count; $i++) {
        $sum += $points[$i][0] * $points[($i + 1) % $count][1] - $points[($i + 1) % $count][0] * $points[$i][1];
    }
    return abs($sum / 2);
}

function wp_has(array $outline, array $point): bool
{
    foreach ($outline as $corner) {
        if (abs($corner[0] - $point[0]) < 0.02 && abs($corner[1] - $point[1]) < 0.02) {
            return true;
        }
    }
    return false;
}

function wp_surface(array $a, array $b): array
{
    return ['polygonCorners' => [[$a[0], 0.0, $a[1]], [$b[0], 0.0, $b[1]], [$b[0], 2.5, $b[1]], [$a[0], 2.5, $a[1]]]];
}

$kitchenOutline = [[-1.259, 2.722], [-1.79, -0.245], [2.575, -1.026], [2.64, -0.661], [2.986, -0.723], [3.214, 0.551], [5.374, 0.164], [5.612, 1.493]];
$kitchen = [
    'walls' => [
        wp_surface([5.612, 1.492], [-1.259, 2.722]),
        wp_surface([-1.79, -0.245], [2.575, -1.026]),
        wp_surface([-1.259, 2.722], [-1.79, -0.245]),
        wp_surface([5.374, 0.164], [5.612, 1.492]),
        wp_surface([2.987, -0.724], [3.215, 0.551]),
        wp_surface([2.868, 0.613], [3.215, 0.551]),
        wp_surface([3.215, 0.551], [5.374, 0.164]),
        wp_surface([2.64, -0.662], [2.868, 0.613]),
        wp_surface([2.575, -1.026], [2.64, -0.662]),
        wp_surface([2.64, -0.662], [2.987, -0.724]),
    ],
    'doors' => [
        wp_surface([3.37, 0.523], [4.156, 0.382]),
        wp_surface([5.41, 0.364], [5.579, 1.305]),
    ],
    'windows' => [
        wp_surface([-1.406, 1.901], [-1.658, 0.49]),
    ],
];

echo "== A thin space closed off by RoomPlan's own walls is wall, not floor ==\n";
$logFile = tempnam(sys_get_temp_dir(), 'wp');
$previousLog = ini_set('error_log', $logFile);
$closed = WallPockets::close($kitchenOutline, $kitchen, 'floors[0]');
ini_set('error_log', $previousLog === false ? '' : $previousLog);
$logged = (string) file_get_contents($logFile);
unlink($logFile);
wp_check('the server log says how much floor was left out and for which floor', preg_match('/floors\[0\]: (0\.4\d) m2 of thin space/', $logged, $match) === 1, $logged);
wp_check('the kitchen wall next to the fridge follows the kitchen side of the wall', wp_has($closed, [2.868, 0.613]), json_encode($closed));
wp_check('the 35 cm step behind the fridge is gone', !wp_has($closed, [2.986, -0.723]), json_encode($closed));
$removed = wp_area($kitchenOutline) - wp_area($closed);
wp_check('only the 35 cm by 1.29 m space is taken off the floor', $removed > 0.4 && $removed < 0.5, sprintf('%.3f m2', $removed));
wp_check('the logged area is the area taken off the floor', isset($match[1]) && abs((float) $match[1] - $removed) < 0.006, sprintf('%s vs %.3f', $match[1] ?? 'none', $removed));wp_check('the kitchen wall is one straight wall, without a corner where the step was', !wp_has($closed, [2.64, -0.661]), json_encode($closed));
wp_check('the rest of the room keeps its corners', wp_has($closed, [5.612, 1.493]) && wp_has($closed, [-1.79, -0.245]), json_encode($closed));

echo "\n== Real recesses stay ==\n";
$withDoor = $kitchen;
$withDoor['doors'][] = wp_surface([2.65, -0.3], [2.75, 0.3]);
wp_check('a door next to the space keeps the outline as it is', WallPockets::close($kitchenOutline, $withDoor) === $kitchenOutline);

$deep = [[0.0, 0.0], [4.0, 0.0], [4.0, 1.0], [5.0, 1.0], [5.0, 3.0], [0.0, 3.0]];
$deepWalls = ['walls' => [wp_surface([4.0, 1.0], [4.0, 3.0])]];
wp_check('a recess deeper than 0.6 m stays floor', WallPockets::close($deep, $deepWalls) === $deep);

$shallow = [[0.0, 0.0], [4.0, 0.0], [4.0, 1.0], [4.4, 1.0], [4.4, 3.0], [0.0, 3.0]];
wp_check('a step with no wall across it stays as scanned', WallPockets::close($shallow, ['walls' => []]) === $shallow);
wp_check('a capture without walls is left alone', WallPockets::close($kitchenOutline, []) === $kitchenOutline);

$shallowWalls = ['walls' => [wp_surface([4.0, 1.0], [4.0, 3.0])]];
$shallowClosed = WallPockets::close($shallow, $shallowWalls);
wp_check('a 40 cm space with a wall across it becomes wall', !wp_has($shallowClosed, [4.4, 3.0]) && wp_has($shallowClosed, [4.0, 3.0]), json_encode($shallowClosed));

echo "\n" . count($failures) . " failure(s) out of $checks check(s).\n";
if ($failures !== []) {
    exit(1);
}
exit(0);
