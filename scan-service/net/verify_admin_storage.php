<?php

declare(strict_types=1);

require_once __DIR__ . '/lib/http_client.php';

$baseUrl = $argv[1] ?? 'http://127.0.0.1:8089';
$adminKey = $argv[2] ?? 'net-test-admin-key';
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

function storage_glb(int $padBytes): string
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

function storage_call(string $method, string $url, string $key): array
{
    [$status, $type, $raw] = net_http_raw_literal($method, $url, null, null, ['X-Admin-Api-Key' => $key]);
    $decoded = json_decode((string) $raw, true);
    return [$status, is_array($decoded) ? $decoded : [], (string) $type];
}

echo "== Setup ==\n";
[$createStatus, $session] = net_http_json('POST', "$baseUrl/scan-sessions", [
    'property_id' => 'prop-net-storage', 'unit_id' => 'unit-net-storage', 'organisation_id' => 'org-net-storage',
    'purpose' => 'listing', 'occupied' => false, 'floor' => 'Ground',
]);
check('session created (HTTP 201)', $createStatus === 201, "got HTTP $createStatus");
$sessionId = (string) ($session['id'] ?? '');
$accessToken = (string) ($session['access_token'] ?? '');
$fixture = json_decode((string) file_get_contents(__DIR__ . '/../fixtures/roomplan_captured_room_single_room.json'), true, 512, JSON_THROW_ON_ERROR);
net_http_json('POST', "$baseUrl/scan-sessions/$sessionId/capture", ['raw_capture' => $fixture], $accessToken);
$model = storage_glb(20000);
net_http_raw_literal('POST', "$baseUrl/scan-sessions/$sessionId/lidar-model/chunks", $model, $accessToken, ['X-Upload-Offset' => '0', 'X-Upload-Total' => (string) strlen($model)]);
[$modelStatus] = net_http_json('POST', "$baseUrl/scan-sessions/$sessionId/lidar-model/complete", ['total_bytes' => strlen($model), 'sha256' => hash('sha256', $model)], $accessToken);
check('a 3D model was stored', $modelStatus === 201, "got HTTP $modelStatus");
[, $tour] = net_http_json('GET', "$baseUrl/scan-sessions/$sessionId/tour.json", null, $accessToken);
parse_str((string) parse_url((string) ($tour['viewer_url'] ?? ''), PHP_URL_QUERY), $viewerQuery);
$viewToken = (string) ($viewerQuery['token'] ?? '');

echo "\n== Storage view ==\n";
[$noKey] = storage_call('GET', "$baseUrl/admin/storage", '');
check('the storage view needs the admin key', $noKey === 401, "got HTTP $noKey");
[$wrongKey] = storage_call('GET', "$baseUrl/admin/storage", 'wrong-admin-key');
check('a wrong admin key cannot see the storage', $wrongKey === 401, "got HTTP $wrongKey");
[$overviewStatus, $overview, $overviewType] = storage_call('GET', "$baseUrl/admin/storage", $adminKey);
check('the storage view answers with JSON, not the admin page', $overviewStatus === 200 && str_starts_with($overviewType, 'application/json'), "got HTTP $overviewStatus $overviewType");
check('the storage view counts scans and bytes', is_int($overview['scan_count'] ?? null) && $overview['scan_count'] >= 1 && is_int($overview['total_bytes'] ?? null) && isset($overview['kinds']['models'], $overview['kinds']['photos'], $overview['kinds']['tour_photos']));
$listed = null;
foreach ($overview['scans'] ?? [] as $scan) {
    if (($scan['id'] ?? '') === $sessionId) {
        $listed = $scan;
    }
}
check('the new scan is listed with its 3D model size', $listed !== null && ($listed['kinds']['models'] ?? 0) >= strlen($model) && ($listed['property_id'] ?? null) === 'prop-net-storage', json_encode($listed));
$sizes = array_map(static fn (array $scan): int => (int) $scan['bytes'], $overview['scans'] ?? []);
$sorted = $sizes;
rsort($sorted);
check('the largest scans come first', $sizes === $sorted);
[$oneStatus, $one] = storage_call('GET', "$baseUrl/admin/storage/$sessionId", $adminKey);
check('the size of one scan can be read', $oneStatus === 200 && ($one['kinds']['models'] ?? 0) >= strlen($model) && ($one['bytes'] ?? 0) >= strlen($model), "got HTTP $oneStatus");
[$unknownStatus] = storage_call('GET', "$baseUrl/admin/storage/00000000-0000-0000-0000-000000000000", $adminKey);
check('an unknown scan is a 404', $unknownStatus === 404, "got HTTP $unknownStatus");
[$oneNoKey] = storage_call('GET', "$baseUrl/admin/storage/$sessionId", '');
check('the size of one scan needs the admin key', $oneNoKey === 401, "got HTTP $oneNoKey");

echo "\n== Folders that belong to no scan ==\n";
$orphanName = 'orphan-net-' . bin2hex(random_bytes(4));
$orphanDir = __DIR__ . '/../data/lidar-model/' . $orphanName;
mkdir($orphanDir, 0755, true);
file_put_contents($orphanDir . '/leftover.bin', str_repeat('x', 5000));
[, $withOrphan] = storage_call('GET', "$baseUrl/admin/storage", $adminKey);
check('a folder without a scan is counted', ($withOrphan['orphan_folders'] ?? 0) >= 1 && ($withOrphan['orphan_bytes'] ?? 0) >= 5000, json_encode([$withOrphan['orphan_folders'] ?? null, $withOrphan['orphan_bytes'] ?? null]));
if (($withOrphan['orphan_folders'] ?? 0) !== 1) {
    echo "  [SKIP] this server's data folder has other folders that belong to no scan, so removing them is not tried here\n";
    [$orphanNoKey] = storage_call('DELETE', "$baseUrl/admin/storage/orphans", '');
    check('removing orphan folders needs the admin key', $orphanNoKey === 401 && is_dir($orphanDir), "got HTTP $orphanNoKey");
    @unlink($orphanDir . '/leftover.bin');
    @rmdir($orphanDir);
} else {
    [$orphanNoKey] = storage_call('DELETE', "$baseUrl/admin/storage/orphans", '');
    check('removing orphan folders needs the admin key', $orphanNoKey === 401 && is_dir($orphanDir), "got HTTP $orphanNoKey");
    [$orphanStatus, $orphanBody] = storage_call('DELETE', "$baseUrl/admin/storage/orphans", $adminKey);
    check('the admin key removes the orphan folders', $orphanStatus === 200 && ($orphanBody['folders'] ?? 0) >= 1 && ($orphanBody['freed_bytes'] ?? 0) >= 5000, "got HTTP $orphanStatus " . json_encode($orphanBody));
    clearstatcache();
    check('the orphan folder is gone', !is_dir($orphanDir));
    [$orphanLogStatus, $orphanLog] = storage_call('GET', "$baseUrl/admin/admin-log", $adminKey);
    $orphanLogged = array_filter($orphanLog['admin_log'] ?? [], static fn ($row) => ($row['action'] ?? '') === 'delete_orphan_folder' && ($row['scan_session_id'] ?? '') === $orphanName);
    check('removing an orphan folder is written in the admin log', $orphanLogStatus === 200 && count($orphanLogged) >= 1, "got HTTP $orphanLogStatus");
}
check('the folder of a real scan is kept', is_dir(__DIR__ . '/../data/lidar-model/' . $sessionId));

echo "\n== Delete only the 3D model or the capture ==\n";
[$kindNoKey] = storage_call('DELETE', "$baseUrl/admin/storage/$sessionId/models", '');
check('deleting the 3D model needs the admin key', $kindNoKey === 401, "got HTTP $kindNoKey");
[$kindViewToken] = net_http_json('DELETE', "$baseUrl/admin/storage/$sessionId/models", null, $viewToken);
check('the view token cannot delete the 3D model', $kindViewToken === 401, "got HTTP $kindViewToken");
[$kindUnknown] = storage_call('DELETE', "$baseUrl/admin/storage/00000000-0000-0000-0000-000000000000/models", $adminKey);
check('an unknown scan is a 404', $kindUnknown === 404, "got HTTP $kindUnknown");
[$kindOther] = storage_call('DELETE', "$baseUrl/admin/storage/$sessionId/photos", $adminKey);
check('only the 3D model and the capture can be deleted this way', $kindOther === 404 || $kindOther === 405, "got HTTP $kindOther");
[$modelDelete, $modelBody] = storage_call('DELETE', "$baseUrl/admin/storage/$sessionId/models", $adminKey);
check('the admin key deletes only the 3D model', $modelDelete === 200 && ($modelBody['deleted'] ?? null) === true && ($modelBody['freed_bytes'] ?? 0) >= strlen($model) && ($modelBody['kinds']['models'] ?? -1) === 0, "got HTTP $modelDelete " . json_encode($modelBody));
clearstatcache();
check('its 3D model folder is removed', !is_dir(__DIR__ . '/../data/lidar-model/' . $sessionId));
[$stillThere] = storage_call('GET', "$baseUrl/admin/storage/$sessionId", $adminKey);
check('the scan itself stays', $stillThere === 200, "got HTTP $stillThere");
$captureDir = __DIR__ . '/../data/lidar-capture/' . $sessionId;
mkdir($captureDir, 0755, true);
file_put_contents($captureDir . '/auto-build.json', json_encode(['state' => 'running']));
file_put_contents($captureDir . '/capture.zip', str_repeat('z', 3000));
[$runningDelete] = storage_call('DELETE', "$baseUrl/admin/storage/$sessionId/captures", $adminKey);
clearstatcache();
check('a capture that the computer is building now is not deleted', $runningDelete === 409 && is_file($captureDir . '/capture.zip'), "got HTTP $runningDelete");
file_put_contents($captureDir . '/auto-build.json', json_encode(['state' => 'done']));
[$doneDelete, $doneBody] = storage_call('DELETE', "$baseUrl/admin/storage/$sessionId/captures", $adminKey);
clearstatcache();
check('a capture is deleted once the build is done', $doneDelete === 200 && ($doneBody['freed_bytes'] ?? 0) >= 3000 && !is_dir($captureDir), "got HTTP $doneDelete " . json_encode($doneBody));
[$captureDelete, $captureBody] = storage_call('DELETE', "$baseUrl/admin/storage/$sessionId/captures", $adminKey);
check('deleting a capture that is not there is fine', $captureDelete === 200 && ($captureBody['freed_bytes'] ?? -1) === 0, "got HTTP $captureDelete");
[, $kindLog] = storage_call('GET', "$baseUrl/admin/admin-log", $adminKey);
$kindLogged = null;
foreach ($kindLog['admin_log'] ?? [] as $row) {
    if (($row['scan_session_id'] ?? '') === $sessionId && ($row['action'] ?? '') === 'delete_lidar_model') {
        $kindLogged = $row;
        break;
    }
}
check('the admin log keeps the 3D model delete', $kindLogged !== null, json_encode($kindLog['admin_log'][0] ?? null));

echo "\n== Delete a scan from the admin ==\n";
[$viewDelete] = net_http_json('DELETE', "$baseUrl/scan-sessions/$sessionId", null, $viewToken);
check('the view token from the tour link cannot delete the scan', $viewDelete === 401, "got HTTP $viewDelete");
[$wrongDelete] = storage_call('DELETE', "$baseUrl/scan-sessions/$sessionId", 'wrong-admin-key');
check('a wrong admin key cannot delete the scan', $wrongDelete === 401, "got HTTP $wrongDelete");
[$deleteStatus, $deleteBody] = storage_call('DELETE', "$baseUrl/scan-sessions/$sessionId", $adminKey);
check('the admin key deletes the scan', $deleteStatus === 200 && ($deleteBody['deleted'] ?? null) === true, "got HTTP $deleteStatus");
[$readAfter] = storage_call('GET', "$baseUrl/scan-sessions/$sessionId", $adminKey);
check('the deleted scan cannot be read any more', $readAfter === 404 || $readAfter === 401, "got HTTP $readAfter");
[$tourAfter] = net_http_raw('GET', "$baseUrl/scan-sessions/$sessionId/export/lidar-model.glb?token=" . rawurlencode($viewToken));
check('its tour link no longer gets the 3D model', $tourAfter === 401 || $tourAfter === 404, "got HTTP $tourAfter");
clearstatcache();
check('its 3D model folder is removed', !is_dir(__DIR__ . '/../data/lidar-model/' . $sessionId));
[, $overviewAfter] = storage_call('GET', "$baseUrl/admin/storage", $adminKey);
$stillListed = false;
foreach ($overviewAfter['scans'] ?? [] as $scan) {
    if (($scan['id'] ?? '') === $sessionId) {
        $stillListed = true;
    }
}
check('the deleted scan is gone from the storage view', !$stillListed);
[$appDeleteAgain] = net_http_json('DELETE', "$baseUrl/scan-sessions/$sessionId", null, $accessToken);
check('deleting it again does not work', $appDeleteAgain === 401 || $appDeleteAgain === 404, "got HTTP $appDeleteAgain");

echo "
== The admin delete is logged on its own ==
";
[$logStatus, $logBody] = storage_call('GET', "$baseUrl/admin/admin-log", $adminKey);
$logged = null;
foreach ($logBody['admin_log'] ?? [] as $row) {
    if (($row['scan_session_id'] ?? '') === $sessionId) {
        $logged = $row;
        break;
    }
}
check('the admin log answers with the admin key', $logStatus === 200, "got HTTP $logStatus");
check('the admin log keeps the delete after the scan rows are gone', ($logged['action'] ?? null) === 'delete_scan', json_encode($logged));
check('the admin log keeps which scan it was', ($logged['property_id'] ?? null) === 'prop-net-storage' && ($logged['unit_id'] ?? null) === 'unit-net-storage', json_encode($logged));
check('the admin log has the time', is_string($logged['occurred_at'] ?? null) && strtotime((string) $logged['occurred_at']) !== false, json_encode($logged));
[$logNoKey] = storage_call('GET', "$baseUrl/admin/admin-log", '');
check('the admin log needs the admin key', $logNoKey === 401, "got HTTP $logNoKey");
[$logWrongKey] = storage_call('GET', "$baseUrl/admin/admin-log", 'wrong-admin-key');
check('a wrong admin key cannot read the admin log', $logWrongKey === 401, "got HTTP $logWrongKey");

echo "\n" . count($failures) . " failure(s) out of $checks check(s).\n";
exit($failures === [] ? 0 : 1);
