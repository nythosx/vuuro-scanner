<?php

declare(strict_types=1);

require_once __DIR__ . '/../src/autoload.php';

use VuuroScan\Export\TestRenderStore;

$failures = 0;

function trs_check(string $label, mixed $actual, mixed $expected): void
{
    global $failures;
    if ($actual !== $expected) {
        fwrite(STDERR, "FAIL $label\n  expected: " . var_export($expected, true) . "\n  actual:   " . var_export($actual, true) . "\n");
        $failures++;
    } else {
        echo "PASS $label\n";
    }
}

function trs_glb(): string
{
    $gltf = [
        'asset' => ['version' => '2.0'],
        'buffers' => [['byteLength' => 36]],
        'bufferViews' => [['buffer' => 0, 'byteOffset' => 0, 'byteLength' => 36]],
        'accessors' => [['bufferView' => 0, 'componentType' => 5126, 'count' => 3, 'type' => 'VEC3']],
        'meshes' => [['primitives' => [['attributes' => ['POSITION' => 0]]]]],
    ];
    $json = json_encode($gltf);
    $json .= str_repeat(' ', (4 - strlen($json) % 4) % 4);
    $bin = pack('g*', 0, 0, 0, 1, 0, 0, 0, 1, 0);
    $body = pack('VV', strlen($json), 0x4E4F534A) . $json . pack('VV', strlen($bin), 0x004E4942) . $bin;
    return pack('VVV', 0x46546C67, 2, 12 + strlen($body)) . $body;
}

$root = sys_get_temp_dir() . '/test_render_store_test_' . bin2hex(random_bytes(4));
$store = new TestRenderStore($root);
$session = '11111111-2222-3333-4444-555555555555';
$model = trs_glb();
$total = strlen($model);

$store->appendChunk($session, 'render-done-1', 0, $total, $model);
$done = $store->complete($session, 'render-done-1', $total, hash('sha256', $model), ['label' => 'old build', 'stats' => ['fps' => 30]]);
trs_check('a full test render is stored', $done['ok'] ?? null, true);
trs_check('the stored render is listed', array_column($store->list($session), 'render_id'), ['render-done-1']);

$half = intdiv($total, 2);
foreach (['render-part-old', 'render-part-a', 'render-part-b', 'render-part-c'] as $index => $id) {
    $store->appendChunk($session, $id, 0, $total, substr($model, 0, $half));
    touch($root . '/' . $session . '/' . $id . '/model.part', time() - ($id === 'render-part-old' ? 7200 : 30 * (4 - $index)));
}
$store->sweepPartials($session);
trs_check('the unfinished upload older than an hour is gone', is_dir($root . '/' . $session . '/render-part-old'), false);
trs_check('the oldest recent unfinished upload past the limit is gone', is_dir($root . '/' . $session . '/render-part-a'), false);
trs_check('the two newest unfinished uploads stay', [is_dir($root . '/' . $session . '/render-part-b'), is_dir($root . '/' . $session . '/render-part-c')], [true, true]);
trs_check('a finished render is never swept', $store->modelPath($session, 'render-done-1') !== null, true);

touch($root . '/' . $session . '/render-part-c/model.part', time() - 7200);
$store->appendChunk($session, 'render-part-c', $half, $total, substr($model, $half));
trs_check('a later chunk of an upload does not sweep it', $store->receivedBytes($session, 'render-part-c'), $total);
$fresh = $store->appendChunk($session, 'render-new-1', 0, $total, substr($model, 0, $half));
trs_check('a new upload is accepted', $fresh['ok'] ?? null, true);
trs_check('an upload that just got a chunk is kept', is_dir($root . '/' . $session . '/render-part-c'), true);
touch($root . '/' . $session . '/render-part-b/model.part', time() - 7200);
$store->appendChunk($session, 'render-new-2', 0, $total, substr($model, 0, $half));
trs_check('starting a new upload sweeps a stale one', is_dir($root . '/' . $session . '/render-part-b'), false);
trs_check('starting a new upload keeps the newest unfinished ones', [is_dir($root . '/' . $session . '/render-part-c'), is_dir($root . '/' . $session . '/render-new-1')], [true, true]);

for ($i = 0; $i < TestRenderStore::MAX_KEEP + 1; $i++) {
    $id = sprintf('render-keep-%02d', $i);
    $store->appendChunk($session, $id, 0, $total, $model);
    $store->complete($session, $id, $total, hash('sha256', $model), []);
}
trs_check('only the newest finished renders are kept', count($store->list($session)), TestRenderStore::MAX_KEEP);

$store->deleteSession($session);
@rmdir($root);
echo $failures === 0 ? "\nAll test render store checks passed\n" : "\n$failures failed\n";
exit($failures === 0 ? 0 : 1);
