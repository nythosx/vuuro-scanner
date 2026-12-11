<?php

declare(strict_types=1);

require __DIR__ . '/../src/autoload.php';

use VuuroScan\Export\RoomLabelFit;

$failures = [];
$checks = 0;

function rl_check(string $label, bool $pass, string $detail = ''): void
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

$width = RoomLabelFit::estimatedWidth(...);
$widest = static function (array $fit) use ($width): float {
    $max = 0.0;
    foreach ($fit['lines'] as $line) {
        $max = max($max, $width($fit['size'], $line));
    }
    return $max;
};

$short = RoomLabelFit::fit('Kitchen', 200, [16, 14, 12], $width);
rl_check('a short name stays on one line at the full size', $short['lines'] === ['Kitchen'] && $short['size'] === 16, json_encode($short));

$studio = RoomLabelFit::fit('Kitchen + Bedroom + Living room', 160, [16, 14, 12, 11, 10], $width);
rl_check('a several uses name wraps to at most two lines', count($studio['lines']) <= 2, json_encode($studio));
rl_check('every wrapped line fits inside the room', $widest($studio) <= 160, json_encode($studio));
rl_check('no words are lost when it fits', implode(' ', $studio['lines']) === 'Kitchen + Bedroom + Living room', json_encode($studio));

$long = str_repeat('Walk-in closet ', 4);
$tight = RoomLabelFit::fit($long, 70, [11, 10, 9], $width);
rl_check('a name too long for a small room is cut with an ellipsis', count($tight['lines']) === 2 && str_ends_with($tight['lines'][1], "\u{2026}"), json_encode($tight));
rl_check('the cut name still fits', $widest($tight) <= 70, json_encode($tight));
rl_check('the cut name uses the smallest size', $tight['size'] === 9, json_encode($tight));

$tiny = RoomLabelFit::fit('Bathroom', 5, [10], $width);
rl_check('a very narrow room still gets a readable minimum width', $widest($tiny) <= RoomLabelFit::MIN_WIDTH_PX, json_encode($tiny));

$flat = RoomLabelFit::fit('Walk-in closet + Laundry room + Storage', 120, [11, 10, 9], $width, "\u{2026}", RoomLabelFit::linesThatFit(20, 12.65, 13));
rl_check('a low room gets one line only', count($flat['lines']) === 1 && str_ends_with($flat['lines'][0], "\u{2026}"), json_encode($flat));
rl_check('a tall room may use two lines', RoomLabelFit::linesThatFit(200, 12.65, 13) === 2);

rl_check('a line never ends with the plus', RoomLabelFit::lines('Kitchen + Bedroom + Living room', 19) === ['Kitchen + Bedroom', '+ Living room'], json_encode(RoomLabelFit::lines('Kitchen + Bedroom + Living room', 19)));
$plusFit = RoomLabelFit::fit('Kitchen + Bedroom + Living room + Dining room', 160, [16, 14, 12], $width);
rl_check('a fitted label carries the plus to the next line', !str_ends_with(rtrim($plusFit['lines'][0]), '+'), json_encode($plusFit));

$pose = ['originX' => 0.0, 'originZ' => 0.0, 'rotationRad' => 0.0];
$roomWidth = RoomLabelFit::roomWidthPx([[0, 0], [3, 0], [3, 2], [0, 2]], $pose, fn (float $x, float $z): array => [$x * 50, $z * 50]);
rl_check('the room width is measured from its outline', abs($roomWidth - 150 * RoomLabelFit::ROOM_SHARE) < 0.01, (string) $roomWidth);

echo "\n$checks checks, " . count($failures) . " failed\n";
exit($failures === [] ? 0 : 1);
