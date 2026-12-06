<?php

declare(strict_types=1);

require_once __DIR__ . '/../src/autoload.php';

use VuuroScan\Export\LidarHighlightStore;

$failures = 0;

function check(string $label, mixed $actual, mixed $expected): void
{
    global $failures;
    if ($actual !== $expected) {
        fwrite(STDERR, "FAIL $label\n  expected: " . var_export($expected, true) . "\n  actual:   " . var_export($actual, true) . "\n");
        $failures++;
    } else {
        echo "PASS $label\n";
    }
}

function pack_zip(array $files): string
{
    $path = tempnam(sys_get_temp_dir(), 'hl');
    $zip = new ZipArchive();
    $zip->open($path, ZipArchive::OVERWRITE);
    foreach ($files as $name => $bytes) {
        $zip->addFromString($name, $bytes);
    }
    $zip->close();
    $data = (string) file_get_contents($path);
    unlink($path);
    return $data;
}

function entry(string $file, array $extra = []): array
{
    return array_merge(['file' => $file, 'index' => 7, 'position_m' => [1.5, 0.2, -2.0], 'forward' => [0.0, 1.0], 'width' => 1200, 'height' => 1600], $extra);
}

$jpeg = "\xFF\xD8\xFF\xE0" . str_repeat('x', 100);
$root = sys_get_temp_dir() . '/lidar_highlight_test_' . bin2hex(random_bytes(4));
$store = new LidarHighlightStore($root);
$session = '11111111-2222-3333-4444-555555555555';

$noModel = $store->save($session, pack_zip(['highlights.json' => json_encode(['photos' => [entry('highlight-001.jpg')]]), 'highlight-001.jpg' => $jpeg]));
check('no photos before the 3D model', [$noModel['ok'], $noModel['code'] ?? null], [false, 'no_lidar_model']);

mkdir($root . '/' . $session, 0755, true);

$good = pack_zip([
    'highlights.json' => json_encode(['photos' => [entry('highlight-001.jpg', ['rank' => 3]), entry('highlight-002.jpg', ['index' => 9, 'rank' => 1])]]),
    'highlight-001.jpg' => $jpeg,
    'highlight-002.jpg' => $jpeg,
]);
$saved = $store->save($session, $good);
check('a valid set is stored', [$saved['ok'], $saved['count']], [true, 2]);
$items = $store->items($session);
check('the list has both photos', array_column($items, 'n'), [1, 2]);
check('the list keeps the position', $items[0]['position_m'], [1.5, 0.2, -2.0]);
check('the list keeps the rank', array_column($items, 'rank'), [3, 1]);
check('a photo file is found', $store->path($session, 2) !== null, true);
check('an unknown photo is not found', $store->path($session, 3), null);
check('a number past the range is not found', $store->path($session, 1000), null);

$smaller = $store->save($session, pack_zip(['highlights.json' => json_encode(['photos' => [entry('highlight-001.jpg')]]), 'highlight-001.jpg' => $jpeg]));
check('a new set replaces the old one', [$smaller['ok'], count($store->items($session)), $store->path($session, 2)], [true, 1, null]);

$bad = [
    'a name with a path' => pack_zip(['highlights.json' => json_encode(['photos' => [entry('../highlight-001.jpg')]]), '../highlight-001.jpg' => $jpeg]),
    'a name that is not a photo' => pack_zip(['highlights.json' => json_encode(['photos' => [entry('evil.php')]]), 'evil.php' => $jpeg]),
    'a file that is not a jpeg' => pack_zip(['highlights.json' => json_encode(['photos' => [entry('highlight-001.jpg')]]), 'highlight-001.jpg' => 'GIF89a' . str_repeat('x', 50)]),
    'a missing file' => pack_zip(['highlights.json' => json_encode(['photos' => [entry('highlight-001.jpg')]])]),
    'a position that is not a number' => pack_zip(['highlights.json' => json_encode(['photos' => [entry('highlight-001.jpg', ['position_m' => [1, 'x', 3]])]]), 'highlight-001.jpg' => $jpeg]),
    'an empty list' => pack_zip(['highlights.json' => json_encode(['photos' => []])]),
    'no list file' => pack_zip(['highlight-001.jpg' => $jpeg]),
    'two photos with the same name' => pack_zip(['highlights.json' => json_encode(['photos' => [entry('highlight-001.jpg'), entry('highlight-001.jpg')]]), 'highlight-001.jpg' => $jpeg]),
];
foreach ($bad as $label => $zipBytes) {
    $result = $store->save($session, $zipBytes);
    check("rejected: $label", $result['ok'], false);
}
check('a rejected set keeps the stored photos', count($store->items($session)), 1);

$notZip = $store->save($session, 'this is not a zip');
check('rejected: not a zip', [$notZip['ok'], $notZip['code'] ?? null], [false, 'bad_highlights']);
$empty = $store->save($session, '');
check('rejected: empty body', $empty['ok'], false);
check('no part file is left behind', glob($root . '/' . $session . '/*.part') ?: [], []);

foreach (glob($root . '/' . $session . '/*') ?: [] as $file) {
    unlink($file);
}
rmdir($root . '/' . $session);
rmdir($root);

if ($failures > 0) {
    fwrite(STDERR, "TEST VERDICT: RED ($failures failures)\n");
    exit(1);
}
echo "TEST VERDICT: GREEN\n";
