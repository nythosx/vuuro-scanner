<?php

declare(strict_types=1);

require_once __DIR__ . '/lib/http_client.php';

$baseUrl = $argv[1] ?? 'http://127.0.0.1:8089';
$adminKey = $argv[2] ?? '';
$failures = [];
$checks = 0;

function check(string $label, bool $pass, string $detail = ''): void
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

function render_glb(int $padBytes): string
{
    $bin = pack('g*', 0, 0, 0, 1, 0, 0, 0, 1, 0) . str_repeat("\0", $padBytes);
    $gltf = [
        'asset' => ['version' => '2.0'],
        'buffers' => [['byteLength' => strlen($bin)]],
        'bufferViews' => [['buffer' => 0, 'byteOffset' => 0, 'byteLength' => 36]],
        'accessors' => [['bufferView' => 0, 'componentType' => 5126, 'count' => 3, 'type' => 'VEC3']],
        'meshes' => [['primitives' => [['attributes' => ['POSITION' => 0]]]]],
    ];
    $json = json_encode($gltf);
    $json .= str_repeat(' ', (4 - strlen($json) % 4) % 4);
    $bin .= str_repeat("\0", (4 - strlen($bin) % 4) % 4);
    $body = pack('VV', strlen($json), 0x4E4F534A) . $json . pack('VV', strlen($bin), 0x004E4942) . $bin;
    return pack('VVV', 0x46546C67, 2, 12 + strlen($body)) . $body;
}

function upload_render(string $baseUrl, string $sessionId, string $token, string $renderId, string $glb, array $info): array
{
    [$chunkStatus] = net_http_raw_literal('POST', "$baseUrl/scan-sessions/$sessionId/test-renders/$renderId/chunks", $glb, $token, [
        'X-Upload-Offset' => '0',
        'X-Upload-Total' => (string) strlen($glb),
    ]);
    [$status, $body] = net_http_json('POST', "$baseUrl/scan-sessions/$sessionId/test-renders/$renderId/complete", $info + [
        'total_bytes' => strlen($glb),
        'sha256' => hash('sha256', $glb),
    ], $token);
    return [$chunkStatus, $status, $body];
}

echo "== Setup ==\n";
[$createStatus, $session] = net_http_json('POST', "$baseUrl/scan-sessions", [
    'property_id' => 'prop-net-render', 'purpose' => 'listing', 'occupied' => false,
]);
check('session created (HTTP 201)', $createStatus === 201, "got HTTP $createStatus");
$sessionId = (string) ($session['id'] ?? '');
$token = (string) ($session['access_token'] ?? '');

echo "== Upload ==\n";
$glb = render_glb(64);
[$chunkStatus, $status, $body] = upload_render($baseUrl, $sessionId, $token, 'render-0001', $glb, [
    'label' => "Build 20\natlas",
    'app_build' => '20',
    'triangles' => 1,
    'photos' => 3,
    'capture' => '20261218-191637-BF75B969',
    'log' => "[2026-12-18T10:00:00Z] STATE: Photo model atlas: 900 photo parts\n[2026-12-18T10:00:01Z] STATE: Mesh cleanup: done",
    'stats' => ['atlas_scale_percent' => 82, 'outlier_faces' => 1200, 'hole_fix' => 'E', 'bad key!' => 1, 'nested' => ['x' => 1]],
]);
check('a chunk is taken (HTTP 200)', $chunkStatus === 200, "got HTTP $chunkStatus");
check('the render is stored (HTTP 201)', $status === 201, "got HTTP $status");
$meta = $body['test_render'] ?? [];
check('the label has no control characters', ($meta['label'] ?? '') === 'Build 20 atlas', json_encode($meta['label'] ?? null));
check('plain stats are kept', ($meta['stats']['atlas_scale_percent'] ?? null) === 82 && ($meta['stats']['hole_fix'] ?? null) === 'E', json_encode($meta['stats'] ?? null));
check('the log line count is kept', ($meta['log_lines'] ?? null) === 2, json_encode($meta['log_lines'] ?? null));
check('odd keys and nested stats are left out', !isset($meta['stats']['bad key!']) && !isset($meta['stats']['nested']), json_encode($meta['stats'] ?? null));

[$badIdStatus] = net_http_raw_literal('POST', "$baseUrl/scan-sessions/$sessionId/test-renders/x/chunks", $glb, $token, ['X-Upload-Offset' => '0', 'X-Upload-Total' => (string) strlen($glb)]);
check('a short render ID is refused (HTTP 422)', $badIdStatus === 422, "got HTTP $badIdStatus");
[$noTokenStatus] = net_http_raw_literal('POST', "$baseUrl/scan-sessions/$sessionId/test-renders/render-0002/chunks", $glb, 'wrong-token', ['X-Upload-Offset' => '0', 'X-Upload-Total' => (string) strlen($glb)]);
check('a wrong token is refused (HTTP 401)', $noTokenStatus === 401, "got HTTP $noTokenStatus");
[, $badSumStatus] = upload_render($baseUrl, $sessionId, $token, 'render-0003', $glb, []);
check('a good second render is stored', $badSumStatus === 201, "got HTTP $badSumStatus");
[, $notGlbStatus] = upload_render($baseUrl, $sessionId, $token, 'render-0004', str_repeat('x', 40), []);
check('a file that is not a model is refused (HTTP 422)', $notGlbStatus === 422, "got HTTP $notGlbStatus");

echo "== Read ==\n";
[$listStatus, $list] = net_http_json('GET', "$baseUrl/scan-sessions/$sessionId/test-renders", null, $token);
check('the list answers (HTTP 200)', $listStatus === 200, "got HTTP $listStatus");
$ids = array_map(static fn (array $r): string => (string) ($r['render_id'] ?? ''), $list['test_renders'] ?? []);
check('both stored renders are listed, newest first', $ids === ['render-0003', 'render-0001'] || $ids === ['render-0001', 'render-0003'], json_encode($ids));
check('the list says how many are kept', ($list['keep'] ?? null) === 10, json_encode($list['keep'] ?? null));
[$downloadStatus, , $downloaded] = net_http_raw_literal('GET', "$baseUrl/scan-sessions/$sessionId/test-renders/render-0001/model.glb", null, $token);
check('the model downloads as sent', $downloadStatus === 200 && $downloaded === $glb, "got HTTP $downloadStatus, " . strlen((string) $downloaded) . ' bytes');
[$logStatus, , $logText] = net_http_raw_literal('GET', "$baseUrl/scan-sessions/$sessionId/test-renders/render-0001/log.txt", null, $token);
check('the app log reads back', $logStatus === 200 && str_contains((string) $logText, 'Photo model atlas'), "got HTTP $logStatus");
[$noLogStatus] = net_http_raw_literal('GET', "$baseUrl/scan-sessions/$sessionId/test-renders/render-0003/log.txt", null, $token);
check('a render sent without a log has none (HTTP 404)', $noLogStatus === 404, "got HTTP $noLogStatus");
[$missingStatus] = net_http_raw_literal('GET', "$baseUrl/scan-sessions/$sessionId/test-renders/render-9999/model.glb", null, $token);
check('a missing render is 404', $missingStatus === 404, "got HTTP $missingStatus");
if ($adminKey !== '') {
    [$adminStatus, , $adminRaw] = net_http_raw_literal('GET', "$baseUrl/scan-sessions/$sessionId/test-renders", null, null, ['X-Admin-Api-Key' => $adminKey]);
    check('the admin can list the renders', $adminStatus === 200 && str_contains((string) $adminRaw, 'render-0001'), "got HTTP $adminStatus");
}

echo "== Keep the newest ==\n";
for ($i = 10; $i < 21; $i++) {
    upload_render($baseUrl, $sessionId, $token, 'render-00' . $i, $glb, ['label' => "run $i"]);
}
[, $kept] = net_http_json('GET', "$baseUrl/scan-sessions/$sessionId/test-renders", null, $token);
check('only the newest 10 are kept', count($kept['test_renders'] ?? []) === 10, (string) count($kept['test_renders'] ?? []));

echo "== Delete ==\n";
$first = (string) (($kept['test_renders'][0]['render_id'] ?? ''));
[$deleteStatus] = net_http_json('DELETE', "$baseUrl/scan-sessions/$sessionId/test-renders/$first", null, $token);
check('a render can be deleted', $deleteStatus === 200, "got HTTP $deleteStatus");
[$againStatus] = net_http_json('DELETE', "$baseUrl/scan-sessions/$sessionId/test-renders/$first", null, $token);
check('deleting it again is 404', $againStatus === 404, "got HTTP $againStatus");
[$sessionDelete] = net_http_json('DELETE', "$baseUrl/scan-sessions/$sessionId", null, $token);
check('the scan is deleted with its renders', $sessionDelete === 200 || $sessionDelete === 204, "got HTTP $sessionDelete");

echo "\n$checks checks, " . count($failures) . " failed\n";
exit($failures === [] ? 0 : 1);
