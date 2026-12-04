<?php

declare(strict_types=1);

require_once __DIR__ . '/../src/autoload.php';

use VuuroScan\Export\LidarCaptureStore;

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

function captureZip(array $files): string
{
    $path = tempnam(sys_get_temp_dir(), 'capzip');
    $zip = new ZipArchive();
    $zip->open($path, ZipArchive::OVERWRITE);
    foreach ($files as $name => $body) {
        $zip->addFromString($name, $body);
    }
    $zip->close();
    $bytes = (string) file_get_contents($path);
    unlink($path);
    return $bytes;
}

$root = sys_get_temp_dir() . '/lidar_capture_store_test_' . bin2hex(random_bytes(4));
$store = new LidarCaptureStore($root);
$session = '11111111-2222-3333-4444-555555555555';

$good = captureZip([
    'lidar-20261204-1/capture.json' => '{"session_id":"' . $session . '"}',
    'lidar-20261204-1/mesh/anchors.json' => '[]',
    'lidar-20261204-1/frames/frame-0001.json' => '{}',
    'lidar-20261204-1/frames/frame-0001.jpg' => 'jpg',
    'lidar-20261204-1/frames/frame-0002.json' => '{}',
    '__MACOSX/lidar-20261204-1/frames/._frame-0003.json' => 'x',
]);
$half = intdiv(strlen($good), 2);

check('no capture before upload', $store->meta($session), null);
check('first chunk is stored', $store->appendChunk($session, 0, strlen($good), substr($good, 0, $half))['ok'], true);
$wrong = $store->appendChunk($session, 5, strlen($good), 'x');
check('a chunk at the wrong offset is refused', [$wrong['code'], $wrong['received_bytes']], ['offset_mismatch', $half]);
$early = $store->complete($session, strlen($good), hash('sha256', $good), []);
check('complete before all bytes arrive is refused', $early['code'], 'upload_incomplete');
check('second chunk is stored', $store->appendChunk($session, $half, strlen($good), substr($good, $half))['received_bytes'], strlen($good));
$bad = $store->complete($session, strlen($good), str_repeat('0', 64), []);
check('a wrong checksum is refused', $bad['code'], 'checksum_mismatch');
check('a wrong checksum drops the part', $store->receivedBytes($session), 0);

$store->appendChunk($session, 0, strlen($good), $good);
$done = $store->complete($session, strlen($good), hash('sha256', $good), ['capture' => 'lidar-20261204-1']);
check('a full capture is stored', $done['ok'], true);
check('frames are counted without the __MACOSX copies', $done['meta']['frames'], 2);
check('the mesh is found', $done['meta']['has_mesh'], true);
check('the stored zip is the uploaded zip', hash_file('sha256', (string) $store->zipPath($session)), hash('sha256', $good));
check('meta is read back', $store->meta($session)['capture'], 'lidar-20261204-1');

$noCapture = captureZip(['lidar-x/mesh/anchors.json' => '[]']);
$store->appendChunk($session, 0, strlen($noCapture), $noCapture);
$refused = $store->complete($session, strlen($noCapture), hash('sha256', $noCapture), []);
check('a zip without capture.json is refused', $refused['code'], 'invalid_capture_zip');
check('a refused zip keeps the earlier capture', hash_file('sha256', (string) $store->zipPath($session)), hash('sha256', $good));

$notZip = 'not a zip at all';
$store->appendChunk($session, 0, strlen($notZip), $notZip);
check('a file that is not a zip is refused', $store->complete($session, strlen($notZip), hash('sha256', $notZip), [])['code'], 'invalid_capture_zip');

$flat = captureZip(['capture.json' => '{}', 'mesh/anchors.json' => '[]', 'frames/a.json' => '{}']);
check('a capture at the top of the zip is read', LidarCaptureStore::zipContents(writeTemp($flat)), ['ok' => true, 'frames' => 1, 'has_mesh' => true]);

check('a capture over the limit is refused', $store->appendChunk($session, 0, LidarCaptureStore::MAX_BYTES + 1, 'x')['code'], 'lidar_capture_too_large');

$store->deleteSession($session);
check('delete removes the capture', $store->zipPath($session), null);
check('delete removes the folder', is_dir($root . '/' . $session), false);
@rmdir($root);

function writeTemp(string $bytes): string
{
    $path = tempnam(sys_get_temp_dir(), 'capflat');
    file_put_contents($path, $bytes);
    register_shutdown_function(static fn () => @unlink($path));
    return $path;
}

exit($failures === 0 ? 0 : 1);
