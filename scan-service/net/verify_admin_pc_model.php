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

function pc_glb(int $padBytes): string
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

function admin_raw(string $method, string $url, ?string $body, string $key, array $headers = []): array
{
    [$status, $type, $raw] = net_http_raw_literal($method, $url, $body, null, $headers + ['X-Admin-Api-Key' => $key]);
    $decoded = json_decode((string) $raw, true);
    return [$status, is_array($decoded) ? $decoded : [], (string) $raw, (string) $type];
}

echo "== Setup ==\n";
[$createStatus, $session] = net_http_json('POST', "$baseUrl/scan-sessions", [
    'property_id' => 'prop-net-pc-model', 'unit_id' => 'unit-net-pc-model', 'organisation_id' => 'org-net-pc-model',
    'purpose' => 'listing', 'occupied' => false, 'floor' => 'Ground',
]);
check('session created (HTTP 201)', $createStatus === 201, "got HTTP $createStatus");
$sessionId = (string) ($session['id'] ?? '');
$accessToken = (string) ($session['access_token'] ?? '');
$fixture = json_decode((string) file_get_contents(__DIR__ . '/../fixtures/roomplan_captured_room_single_room.json'), true, 512, JSON_THROW_ON_ERROR);
[$captureStatus] = net_http_json('POST', "$baseUrl/scan-sessions/$sessionId/capture", ['raw_capture' => $fixture], $accessToken);
check('a room was captured', $captureStatus === 200, "got HTTP $captureStatus");
[, $tour] = net_http_json('GET', "$baseUrl/scan-sessions/$sessionId/tour.json", null, $accessToken);
$viewerUrl = (string) ($tour['viewer_url'] ?? '');
parse_str((string) parse_url($viewerUrl, PHP_URL_QUERY), $viewerQuery);
$viewToken = (string) ($viewerQuery['token'] ?? '');
check('the tour link has a view token', str_starts_with($viewToken, 'view-'), $viewerUrl);

echo "\n== Phone model first ==\n";
$phoneModel = pc_glb(64);
$chunkHeaders = ['X-Upload-Offset' => '0', 'X-Upload-Total' => (string) strlen($phoneModel)];
[$phoneChunk] = net_http_raw_literal('POST', "$baseUrl/scan-sessions/$sessionId/lidar-model/chunks", $phoneModel, $accessToken, $chunkHeaders);
[$phoneDone] = net_http_json('POST', "$baseUrl/scan-sessions/$sessionId/lidar-model/complete", ['total_bytes' => strlen($phoneModel), 'sha256' => hash('sha256', $phoneModel)], $accessToken);
check('the app can still upload its model with the access token', $phoneChunk === 200 && $phoneDone === 201, "chunk $phoneChunk, complete $phoneDone");

echo "\n== Admin key uploads a PC model to the same scan ==\n";
$pcModel = pc_glb(4096);
$half = intdiv(strlen($pcModel), 2);
$total = (string) strlen($pcModel);
[$noKeyChunk] = net_http_raw_literal('POST', "$baseUrl/scan-sessions/$sessionId/lidar-model/chunks", substr($pcModel, 0, $half), null, ['X-Upload-Offset' => '0', 'X-Upload-Total' => $total]);
check('without a key or token the upload is refused', $noKeyChunk === 401, "got HTTP $noKeyChunk");
[$wrongKeyChunk] = admin_raw('POST', "$baseUrl/scan-sessions/$sessionId/lidar-model/chunks", substr($pcModel, 0, $half), 'wrong-admin-key', ['X-Upload-Offset' => '0', 'X-Upload-Total' => $total]);
check('a wrong admin key is refused', $wrongKeyChunk === 401, "got HTTP $wrongKeyChunk");
[$firstChunk] = admin_raw('POST', "$baseUrl/scan-sessions/$sessionId/lidar-model/chunks", substr($pcModel, 0, $half), $adminKey, ['X-Upload-Offset' => '0', 'X-Upload-Total' => $total]);
[$secondChunk, $secondBody] = admin_raw('POST', "$baseUrl/scan-sessions/$sessionId/lidar-model/chunks", substr($pcModel, $half), $adminKey, ['X-Upload-Offset' => (string) $half, 'X-Upload-Total' => $total]);
check('the admin key can send the model in chunks', $firstChunk === 200 && $secondChunk === 200 && ($secondBody['received_bytes'] ?? null) === strlen($pcModel), "got HTTP $firstChunk and $secondChunk");
[$completeStatus, $completeBody] = admin_raw('POST', "$baseUrl/scan-sessions/$sessionId/lidar-model/complete", json_encode(['total_bytes' => strlen($pcModel), 'sha256' => hash('sha256', $pcModel)]), $adminKey, ['Content-Type' => 'application/json']);
check('the admin key can finish the model upload', $completeStatus === 201 && ($completeBody['lidar_model']['bytes'] ?? null) === strlen($pcModel), "got HTTP $completeStatus");
$planGlb = pc_glb(128);
[$planStatus, $planBody] = admin_raw('POST', "$baseUrl/scan-sessions/$sessionId/lidar-plan", $planGlb, $adminKey, ['Content-Type' => 'model/gltf-binary']);
check('the admin key can upload the 3D plan', $planStatus === 201 && ($planBody['lidar_model']['plan_bytes'] ?? null) === strlen($planGlb), "got HTTP $planStatus");

echo "\n== The tour link from the app shows it ==\n";
[$modelGet, , $modelBody] = net_http_raw('GET', "$baseUrl/scan-sessions/$sessionId/export/lidar-model.glb?token=" . rawurlencode($viewToken));
check('the view token from the tour link gets the PC model, not the phone model', $modelGet === 200 && $modelBody === $pcModel, "got HTTP $modelGet");
[$planGet, , $planGetBody] = net_http_raw('GET', "$baseUrl/scan-sessions/$sessionId/export/lidar-plan.glb?token=" . rawurlencode($viewToken));
check('the view token from the tour link gets the 3D plan', $planGet === 200 && $planGetBody === $planGlb, "got HTTP $planGet");
[, $tourAfter] = net_http_json('GET', "$baseUrl/scan-sessions/$sessionId/tour.json?token=" . rawurlencode($viewToken));
check('tour.json lists the PC model and the plan', ($tourAfter['lidar_model']['bytes'] ?? null) === strlen($pcModel) && str_contains((string) ($tourAfter['lidar_model']['plan_url'] ?? ''), '/export/lidar-plan.glb'));
[$adminDelete] = admin_raw('DELETE', "$baseUrl/scan-sessions/$sessionId/lidar-model", null, $adminKey);
check('the admin key still cannot delete the model', $adminDelete === 401, "got HTTP $adminDelete");

echo "\n== Build from a zip is in the admin ==\n";
[$configNoKey] = admin_raw('GET', "$baseUrl/admin/api/builds/config", null, '');
check('the build config needs the admin key', $configNoKey === 401, "got HTTP $configNoKey");
[$configStatus, $config] = admin_raw('GET', "$baseUrl/admin/api/builds/config", null, $adminKey);
check('the build config answers with the admin key', $configStatus === 200 && array_key_exists('enabled', $config), "got HTTP $configStatus");
[$createNoKey] = admin_raw('POST', "$baseUrl/admin/api/builds", json_encode(['session_id' => $sessionId]), 'wrong-admin-key', ['Content-Type' => 'application/json']);
check('a wrong admin key cannot start a build', $createNoKey === 401, "got HTTP $createNoKey");
if (($config['enabled'] ?? false) === true) {
    [$partStatus, $partBody] = admin_raw('POST', "$baseUrl/admin/api/builds", json_encode(['property_id' => 'p', 'zip_name' => 'lidar-net-test.zip']), $adminKey, ['Content-Type' => 'application/json']);
    $partOptions = json_decode((string) @file_get_contents(__DIR__ . '/../data/local-builds/' . ($partBody['id'] ?? 'x') . '/options.json'), true);
    check('a new scan with only some fields gets defaults for the rest', $partStatus === 201 && ($partOptions['new'] ?? null) === ['property_id' => 'p', 'unit_id' => 'lidar-net-test', 'organisation_id' => 'unassigned', 'floor' => 'Ground floor', 'purpose' => 'listing'], json_encode($partOptions));
    admin_raw('DELETE', "$baseUrl/admin/api/builds/" . ($partBody['id'] ?? 'x'), null, $adminKey);
    [$noTargetStatus, $noTargetBody] = admin_raw('POST', "$baseUrl/admin/api/builds", json_encode(['zip_name' => 'x.zip']), $adminKey, ['Content-Type' => 'application/json']);
    check('a build can be made before its scan is chosen', $noTargetStatus === 201, "got HTTP $noTargetStatus");
    $noTargetZip = "PK\x03\x04" . str_repeat('q', 40);
    admin_raw('POST', "$baseUrl/admin/api/builds/" . ($noTargetBody['id'] ?? 'x') . '/chunks', $noTargetZip, $adminKey, ['X-Upload-Offset' => '0', 'X-Upload-Total' => (string) strlen($noTargetZip)]);
    [$noTargetStart, $noTargetStartBody] = admin_raw('POST', "$baseUrl/admin/api/builds/" . ($noTargetBody['id'] ?? 'x') . '/start', '{}', $adminKey, ['Content-Type' => 'application/json']);
    check('it does not start until a scan is chosen (422)', $noTargetStart === 422 && ($noTargetStartBody['error'] ?? null) === 'no_build_target', "got HTTP $noTargetStart");
    admin_raw('DELETE', "$baseUrl/admin/api/builds/" . ($noTargetBody['id'] ?? 'x'), null, $adminKey);
    [$badIdStatus] = admin_raw('POST', "$baseUrl/admin/api/builds", json_encode(['session_id' => '../../etc']), $adminKey, ['Content-Type' => 'application/json']);
    check('a scan ID that is not an ID is refused (422)', $badIdStatus === 422, "got HTTP $badIdStatus");
    [$fromZipStatus, $fromZip] = admin_raw('POST', "$baseUrl/admin/api/builds", json_encode(['from_zip' => true]), $adminKey, ['Content-Type' => 'application/json']);
    $fromZipOptions = json_decode((string) @file_get_contents(__DIR__ . '/../data/local-builds/' . ($fromZip['id'] ?? 'x') . '/options.json'), true);
    check('a build can take its scan from the zip, without a scan ID', $fromZipStatus === 201 && ($fromZipOptions['from_zip'] ?? null) === true && !isset($fromZipOptions['session_id']), "got HTTP $fromZipStatus");
    admin_raw('DELETE', "$baseUrl/admin/api/builds/" . ($fromZip['id'] ?? 'x'), null, $adminKey);
    [$longStatus] = admin_raw('POST', "$baseUrl/admin/api/builds", json_encode(['property_id' => str_repeat('p', 201)]), $adminKey, ['Content-Type' => 'application/json']);
    check('a property ID that is too long is refused (422)', $longStatus === 422, "got HTTP $longStatus");
    [$buildStatus, $build] = admin_raw('POST', "$baseUrl/admin/api/builds", json_encode(['session_id' => $sessionId, 'max_frames' => 80]), $adminKey, ['Content-Type' => 'application/json']);
    $buildId = (string) ($build['id'] ?? '');
    check('a build for an existing scan is made (201)', $buildStatus === 201 && preg_match('/^[0-9a-f]{32}$/', $buildId) === 1, "got HTTP $buildStatus");
    $buildFolder = __DIR__ . '/../data/local-builds/' . $buildId;
    $options = is_file($buildFolder . '/options.json') ? json_decode((string) file_get_contents($buildFolder . '/options.json'), true) : null;
    check('the build remembers the scan and the photo limit', is_array($options) && ($options['session_id'] ?? null) === $sessionId && ($options['max_frames'] ?? null) === 80, json_encode($options));
    [$notZip] = admin_raw('POST', "$baseUrl/admin/api/builds/$buildId/chunks", 'not a zip', $adminKey, ['X-Upload-Offset' => '0', 'X-Upload-Total' => '9']);
    check('a file that is not a zip is refused (422)', $notZip === 422, "got HTTP $notZip");
    [$statusGet, $statusBody] = admin_raw('GET', "$baseUrl/admin/api/builds/$buildId", null, $adminKey);
    check('the build status answers before the zip is sent', $statusGet === 200 && ($statusBody['state'] ?? null) === 'uploading' && ($statusBody['files'] ?? null) === [], "got HTTP $statusGet");
    [$noFile] = admin_raw('GET', "$baseUrl/admin/api/builds/$buildId/files/photo-model.glb", null, $adminKey);
    check('a file that was not built is a 404', $noFile === 404, "got HTTP $noFile");
    [$otherFile] = admin_raw('GET', "$baseUrl/admin/api/builds/$buildId/files/options.json", null, $adminKey);
    check('only the built model files can be downloaded', $otherFile === 404, "got HTTP $otherFile");
    [$statusNoKey] = admin_raw('GET', "$baseUrl/admin/api/builds/$buildId", null, '');
    check('the build status needs the admin key', $statusNoKey === 401, "got HTTP $statusNoKey");
    [$firstDelete] = admin_raw('DELETE', "$baseUrl/admin/api/builds/$buildId", null, $adminKey);
    check('a build that never started can be deleted', $firstDelete === 200 && !is_dir($buildFolder), "got HTTP $firstDelete");

    echo "\n== A zip is built once and picked from the list ==\n";
    $tinyZip = "PK\x03\x04" . str_repeat('z', 60);
    $doneId = bin2hex(random_bytes(16));
    $doneFolder = __DIR__ . '/../data/local-builds/' . $doneId;
    mkdir($doneFolder, 0777, true);
    $builtModel = pc_glb(2048);
    $builtPlan = pc_glb(96);
    file_put_contents($doneFolder . '/photo-model.glb', $builtModel);
    file_put_contents($doneFolder . '/3d-plan.glb', $builtPlan);
    file_put_contents($doneFolder . '/capture.zip', $tinyZip);
    file_put_contents($doneFolder . '/options.json', json_encode(['max_frames' => 0]));
    file_put_contents($doneFolder . '/status.json', json_encode(['state' => 'done', 'steps' => [], 'detail' => '', 'error' => null, 'tour_url' => null, 'session_id' => null]));
    file_put_contents($doneFolder . '/meta.json', json_encode(['zip_name' => 'net-test-capture.zip', 'zip_sha256' => hash('sha256', $tinyZip), 'zip_bytes' => strlen($tinyZip), 'created_at' => gmdate('c')]));
    [$listStatus, $list] = admin_raw('GET', "$baseUrl/admin/api/builds", null, $adminKey);
    $listed = null;
    foreach ($list['builds'] ?? [] as $entry) {
        if (($entry['id'] ?? '') === $doneId) {
            $listed = $entry;
        }
    }
    check('the build list shows a finished build with its zip name and file sizes', $listStatus === 200 && ($listed['zip_name'] ?? null) === 'net-test-capture.zip' && ($listed['files']['photo-model.glb'] ?? null) === strlen($builtModel) && ($listed['state'] ?? null) === 'done', "got HTTP $listStatus");
    [$listNoKey] = admin_raw('GET', "$baseUrl/admin/api/builds", null, '');
    check('the build list needs the admin key', $listNoKey === 401, "got HTTP $listNoKey");
    [$attachNoKey] = admin_raw('POST', "$baseUrl/admin/api/builds/$doneId/attach", json_encode(['session_id' => $sessionId]), '', ['Content-Type' => 'application/json']);
    check('adding a build to a scan needs the admin key', $attachNoKey === 401, "got HTTP $attachNoKey");
    [$attachMissing] = admin_raw('POST', "$baseUrl/admin/api/builds/$doneId/attach", json_encode(['session_id' => '00000000-0000-0000-0000-000000000000']), $adminKey, ['Content-Type' => 'application/json']);
    check('a build cannot be added to a scan that does not exist', $attachMissing === 401 || $attachMissing === 404, "got HTTP $attachMissing");
    [$attachStatus, $attachBody] = admin_raw('POST', "$baseUrl/admin/api/builds/$doneId/attach", json_encode(['session_id' => $sessionId]), $adminKey, ['Content-Type' => 'application/json']);
    check('a finished build is added to a scan without building again', $attachStatus === 201 && ($attachBody['lidar_model']['bytes'] ?? null) === strlen($builtModel), "got HTTP $attachStatus " . json_encode($attachBody));
    [, , $servedModel] = net_http_raw('GET', "$baseUrl/scan-sessions/$sessionId/export/lidar-model.glb?token=" . rawurlencode($viewToken));
    [, , $servedPlan] = net_http_raw('GET', "$baseUrl/scan-sessions/$sessionId/export/lidar-plan.glb?token=" . rawurlencode($viewToken));
    check('the tour link now gets the model and the plan of that build', $servedModel === $builtModel && $servedPlan === $builtPlan);
    [, $listAfter] = admin_raw('GET', "$baseUrl/admin/api/builds", null, $adminKey);
    $attachedTo = [];
    foreach ($listAfter['builds'] ?? [] as $entry) {
        if (($entry['id'] ?? '') === $doneId) {
            $attachedTo = $entry['attached_to'] ?? [];
        }
    }
    check('the list remembers which scan uses the build', in_array($sessionId, $attachedTo, true), json_encode($attachedTo));

    [, $again] = admin_raw('POST', "$baseUrl/admin/api/builds", json_encode(['zip_name' => 'C:\\fake\\net-test-capture.zip']), $adminKey, ['Content-Type' => 'application/json']);
    $againId = (string) ($again['id'] ?? '');
    [$againChunk] = admin_raw('POST', "$baseUrl/admin/api/builds/$againId/chunks", $tinyZip, $adminKey, ['X-Upload-Offset' => '0', 'X-Upload-Total' => (string) strlen($tinyZip)]);
    [$againStart, $againBody] = admin_raw('POST', "$baseUrl/admin/api/builds/$againId/start", json_encode(['new' => true, 'unit_id' => 'chosen-while-sending']), $adminKey, ['Content-Type' => 'application/json']);
    check('the same zip again is not built again but points at the earlier build', $againChunk === 200 && $againStart === 200 && ($againBody['started'] ?? null) === false && ($againBody['same_build']['id'] ?? null) === $doneId, "got HTTP $againStart " . json_encode($againBody));
    $againMeta = json_decode((string) @file_get_contents(__DIR__ . '/../data/local-builds/' . $againId . '/meta.json'), true);
    check('only the file name of the zip is kept', ($againMeta['zip_name'] ?? null) === 'net-test-capture.zip', json_encode($againMeta));
    $againOptions = json_decode((string) @file_get_contents(__DIR__ . '/../data/local-builds/' . $againId . '/options.json'), true);
    check('the scan chosen at start is saved with defaults', ($againOptions['new']['unit_id'] ?? null) === 'chosen-while-sending' && ($againOptions['new']['property_id'] ?? null) === 'unassigned', json_encode($againOptions));
    [$againDelete] = admin_raw('DELETE', "$baseUrl/admin/api/builds/$againId", null, $adminKey);
    check('the extra upload can be deleted', $againDelete === 200 && !is_dir(__DIR__ . '/../data/local-builds/' . $againId), "got HTTP $againDelete");
    [$doneDelete] = admin_raw('DELETE', "$baseUrl/admin/api/builds/$doneId", null, $adminKey);
    [, , $stillModel] = net_http_raw('GET', "$baseUrl/scan-sessions/$sessionId/export/lidar-model.glb?token=" . rawurlencode($viewToken));
    check('deleting a build keeps the 3D scan on the scan that uses it', $doneDelete === 200 && !is_dir($doneFolder) && $stillModel === $builtModel, "got HTTP $doneDelete");
} else {
    check('the build is turned off on this server', true);
}
[$oldConfig, , $oldBody] = net_http_raw('GET', "$baseUrl/home/api/config");
check('the old home page build API is gone', $oldConfig === 404 && !str_contains((string) $oldBody, '"enabled"'), "got HTTP $oldConfig");
[$homeStatus, , $homeBody] = net_http_raw('GET', "$baseUrl/");
check('the home page has no zip drop any more', $homeStatus === 200 && !str_contains((string) $homeBody, 'buildCard') && !str_contains((string) $homeBody, 'capture zip here'), "got HTTP $homeStatus");

echo "\n== Clean up ==\n";
[$sessionDeleteStatus] = net_http_json('DELETE', "$baseUrl/scan-sessions/$sessionId", null, $accessToken);
check('the session can be deleted', $sessionDeleteStatus === 200, "got HTTP $sessionDeleteStatus");

$buildRoot = __DIR__ . '/../data/local-builds/';
$sweepCases = [
    'failed long ago' => ['state' => 'failed', 'age' => 3600, 'gone' => true, 'listed' => false],
    'failed just now' => ['state' => 'failed', 'age' => 0, 'gone' => false, 'listed' => false],
    'upload stopped long ago' => ['state' => 'uploading', 'age' => 7200, 'gone' => true, 'listed' => false],
    'upload going on' => ['state' => 'uploading', 'age' => 0, 'gone' => false, 'listed' => false],
    'sent, not started, two days old' => ['state' => 'waiting', 'age' => 172800, 'gone' => true, 'listed' => false],
    'sent, not started, today' => ['state' => 'waiting', 'age' => 60, 'gone' => false, 'listed' => true],
];
$sweepIds = [];
foreach ($sweepCases as $label => $case) {
    $id = bin2hex(random_bytes(16));
    $sweepIds[$label] = $id;
    $folder = $buildRoot . $id;
    mkdir($folder, 0775, true);
    file_put_contents("$folder/meta.json", json_encode(['zip_name' => "sweep-$id.zip", 'created_at' => gmdate('c')]));
    file_put_contents("$folder/capture.zip", 'PK' . str_repeat('z', 10));
    if ($case['state'] === 'failed') {
        file_put_contents("$folder/status.json", json_encode(['state' => 'failed', 'steps' => [], 'detail' => '', 'error' => 'x', 'tour_url' => null, 'session_id' => null]));
    } else {
        file_put_contents("$folder/zip_total", $case['state'] === 'waiting' ? '12' : '99');
    }
    foreach (glob("$folder/*") as $file) {
        touch($file, time() - $case['age']);
    }
}
[, $sweepList] = admin_raw('GET', "$baseUrl/admin/api/builds", null, $adminKey);
$listedIds = array_column($sweepList['builds'] ?? [], 'id');
foreach ($sweepCases as $label => $case) {
    $id = $sweepIds[$label];
    check("old build cleanup: $label is " . ($case['gone'] ? 'removed' : 'kept') . ' and ' . ($case['listed'] ? 'listed' : 'not listed'), is_dir($buildRoot . $id) === !$case['gone'] && in_array($id, $listedIds, true) === $case['listed'], 'on disk: ' . (is_dir($buildRoot . $id) ? 'yes' : 'no'));
    if (is_dir($buildRoot . $id)) {
        admin_raw('DELETE', "$baseUrl/admin/api/builds/$id", null, $adminKey);
    }
}

echo "\n" . count($failures) . " failure(s) out of $checks check(s).\n";
exit($failures === [] ? 0 : 1);
