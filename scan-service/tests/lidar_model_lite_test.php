<?php

declare(strict_types=1);

require_once __DIR__ . '/../src/autoload.php';

use VuuroScan\Export\LidarModelKtx2;
use VuuroScan\Export\LidarModelLite;
use VuuroScan\Export\LidarModelStore;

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

function modelWith(string $photo, string $mime): array
{
    $positions = pack('g*', 0, 0, 0, 1, 0, 0, 0, 1, 0);
    $pad = str_repeat("\0", (4 - strlen($photo) % 4) % 4);
    $uvs = pack('g*', 0, 0, 1, 0, 0, 1);
    $bin = $positions . $photo . $pad . $uvs;
    $photoOffset = strlen($positions);
    $uvOffset = $photoOffset + strlen($photo) + strlen($pad);
    $glb = LidarModelKtx2::pack(json_encode([
        'asset' => ['version' => '2.0'],
        'buffers' => [['byteLength' => strlen($bin)]],
        'bufferViews' => [
            ['buffer' => 0, 'byteOffset' => 0, 'byteLength' => strlen($positions)],
            ['buffer' => 0, 'byteOffset' => $photoOffset, 'byteLength' => strlen($photo)],
            ['buffer' => 0, 'byteOffset' => $uvOffset, 'byteLength' => strlen($uvs)],
        ],
        'accessors' => [
            ['bufferView' => 0, 'componentType' => 5126, 'count' => 3, 'type' => 'VEC3'],
            ['bufferView' => 2, 'componentType' => 5126, 'count' => 3, 'type' => 'VEC2'],
        ],
        'images' => [['bufferView' => 1, 'mimeType' => $mime]],
        'samplers' => [['magFilter' => 9729]],
        'textures' => [['sampler' => 0, 'source' => 0]],
        'materials' => [['pbrMetallicRoughness' => ['baseColorTexture' => ['index' => 0]]]],
        'meshes' => [['primitives' => [['attributes' => ['POSITION' => 0, 'TEXCOORD_0' => 1], 'material' => 0]]]],
    ]), $bin);
    return [$glb, $positions, $uvs];
}

[$fakeModel, $positions, $uvs] = modelWith("\xFF\xD8fake-jpeg\xFF\xD9", 'image/jpeg');
$seen = [];
$result = LidarModelLite::rewrite($fakeModel, function (string $bytes, string $mime) use (&$seen): array {
    $seen[] = [$bytes, $mime];
    return ['ok' => true, 'data' => 'small'];
});
check('the rewrite succeeds', $result['ok'], true);
check('the photo bytes were handed over', $seen, [["\xFF\xD8fake-jpeg\xFF\xD9", 'image/jpeg']]);
$parsed = LidarModelKtx2::parse($result['data']);
$views = $parsed['json']['bufferViews'];
check('the photo stays a JPEG', $parsed['json']['images'][0]['mimeType'], 'image/jpeg');
check('the texture still points at the photo', $parsed['json']['textures'][0]['source'], 0);
check('no compression extension is added', array_key_exists('extensionsRequired', $parsed['json']), false);
check('the photo view holds the smaller bytes', substr($parsed['bin'], $views[1]['byteOffset'], $views[1]['byteLength']), 'small');
check('the positions are unchanged', substr($parsed['bin'], $views[0]['byteOffset'], $views[0]['byteLength']), $positions);
check('the photo positions are unchanged', substr($parsed['bin'], $views[2]['byteOffset'], $views[2]['byteLength']), $uvs);
check('every view starts on a 4 byte boundary', array_values(array_filter($views, fn (array $view): bool => $view['byteOffset'] % 4 !== 0)), []);
check('the buffer length matches the data', $parsed['json']['buffers'][0]['byteLength'], strlen($parsed['bin']));

$failed = LidarModelLite::rewrite($fakeModel, fn (): array => ['ok' => false, 'message' => 'resize crashed']);
check('a failed photo fails the whole rewrite', [$failed['ok'], str_contains($failed['message'], 'resize crashed')], [false, true]);
check('a broken file is refused', LidarModelLite::rewrite('nope')['ok'], false);

if (function_exists('imagecreatetruecolor')) {
    $big = imagecreatetruecolor(2048, 1024);
    for ($x = 0; $x < 2048; $x += 16) {
        imagefilledrectangle($big, $x, 0, $x + 7, 1023, imagecolorallocate($big, ($x * 7) % 256, ($x * 3) % 256, ($x * 5) % 256));
    }
    ob_start();
    imagejpeg($big, null, 95);
    $bigJpeg = (string) ob_get_clean();
    $shrunk = LidarModelLite::shrinkImage($bigJpeg, 'image/jpeg');
    $size = getimagesizefromstring((string) ($shrunk['data'] ?? ''));
    check('a large photo is scaled so its long side is 1024 px', $size === false ? null : [$size[0], $size[1]], [1024, 512]);
    check('the scaled photo is a JPEG', $size === false ? null : $size['mime'], 'image/jpeg');
    $small = imagecreatetruecolor(300, 200);
    ob_start();
    imagejpeg($small, null, 90);
    $smallJpeg = (string) ob_get_clean();
    check('a small JPEG is kept as it is', LidarModelLite::shrinkImage($smallJpeg, 'image/jpeg')['data'] ?? null, $smallJpeg);
    check('a photo that is not an image is refused', LidarModelLite::shrinkImage('nope', 'image/jpeg')['ok'], false);

    [$bigModel] = modelWith($bigJpeg, 'image/jpeg');
    [$smallModel] = modelWith($smallJpeg, 'image/jpeg');
    $root = sys_get_temp_dir() . '/lidar_model_lite_test_' . bin2hex(random_bytes(4));
    $store = new LidarModelStore($root);
    $session = '11111111-2222-3333-4444-555555555555';
    $store->appendChunk($session, 0, strlen($bigModel), $bigModel);
    $store->complete($session, strlen($bigModel), hash('sha256', $bigModel), []);
    check('no light model before it is built', $store->litePath($session), null);
    $built = $store->buildLite($session);
    check('the light model is built', $built['ok'], true);
    check('the light model is stored', $store->litePath($session) !== null, true);
    check('the light model is much smaller', $built['bytes'] < strlen($bigModel) * LidarModelLite::MAX_SHARE, true);
    check('the status says done', $store->liteStatus($session)['state'] ?? null, 'done');
    $calls = 0;
    $again = $store->buildLite($session, function () use (&$calls): array {
        $calls++;
        return ['ok' => true, 'data' => 'x'];
    });
    check('building again for the same model does no work', [$again['ok'], $calls], [true, 0]);
    $store->appendChunk($session, 0, strlen($smallModel), $smallModel);
    $store->complete($session, strlen($smallModel), hash('sha256', $smallModel), []);
    check('a new upload drops the old light model', $store->litePath($session), null);
    check('a new upload drops the old light status', $store->liteStatus($session), null);
    $same = $store->buildLite($session);
    check('a light model that is not much smaller is refused', [$same['ok'], $store->litePath($session)], [false, null]);
    check('the refusal is remembered', $store->liteStatus($session)['state'] ?? null, 'failed');
    $store->deleteSession($session);
    check('delete removes the folder with the light model files', is_dir($root . '/' . $session), false);
    @rmdir($root);
}

echo "\n$failures failure(s)\n";
exit($failures === 0 ? 0 : 1);
