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
        $failures[] = "$label: $detail";
        echo "  [FAIL] $label: $detail\n";
    }
}

function capture_zip(string $sessionId, int $padBytes): string
{
    $path = tempnam(sys_get_temp_dir(), 'netcap');
    $zip = new ZipArchive();
    $zip->open($path, ZipArchive::OVERWRITE);
    $zip->addFromString('lidar-net/capture.json', json_encode(['session_id' => $sessionId]));
    $zip->addFromString('lidar-net/mesh/anchors.json', '[]');
    $zip->addFromString('lidar-net/frames/frame-0001.json', '{}');
    $zip->addFromString('lidar-net/frames/frame-0001.jpg', random_bytes($padBytes));
    $zip->setCompressionName('lidar-net/frames/frame-0001.jpg', ZipArchive::CM_STORE);
    $zip->close();
    $bytes = (string) file_get_contents($path);
    unlink($path);
    return $bytes;
}

function capture_chunk(string $baseUrl, string $sessionId, ?string $token, int $offset, int $total, string $bytes): array
{
    [$status, , $raw] = net_http_raw_literal('POST', "$baseUrl/scan-sessions/$sessionId/lidar-capture/chunks", $bytes, $token, [
        'X-Upload-Offset' => (string) $offset,
        'X-Upload-Total' => (string) $total,
    ]);
    $decoded = json_decode($raw, true);
    return [$status, is_array($decoded) ? $decoded : []];
}

function send_capture(string $baseUrl, string $sessionId, string $token, string $zip, int $chunk): bool
{
    $offset = 0;
    $total = strlen($zip);
    while ($offset < $total) {
        $piece = substr($zip, $offset, $chunk);
        [$status, $body] = capture_chunk($baseUrl, $sessionId, $token, $offset, $total, $piece);
        if ($status !== 200 || ($body['received_bytes'] ?? null) !== $offset + strlen($piece)) {
            return false;
        }
        $offset += strlen($piece);
    }
    return true;
}

echo "== Setup ==\n";
[$createStatus, $session] = net_http_json('POST', "$baseUrl/scan-sessions", [
    'property_id' => 'prop-net-capture', 'unit_id' => 'unit-net-capture', 'organisation_id' => 'org-net-capture',
    'purpose' => 'listing', 'occupied' => false, 'floor' => 'Attic',
]);
check('session created (HTTP 201)', $createStatus === 201, "got HTTP $createStatus");
$sessionId = (string) ($session['id'] ?? '');
$accessToken = (string) ($session['access_token'] ?? '');
$fixture = json_decode((string) file_get_contents(__DIR__ . '/../fixtures/roomplan_captured_room_single_room.json'), true, 512, JSON_THROW_ON_ERROR);
[$captureStatus] = net_http_json('POST', "$baseUrl/scan-sessions/$sessionId/capture", ['raw_capture' => $fixture], $accessToken);
check('a room was captured', $captureStatus === 200, "got HTTP $captureStatus");

echo "\n== Before any upload ==\n";
[$statusBefore, $before] = net_http_json('GET', "$baseUrl/scan-sessions/$sessionId/lidar-capture", null, $accessToken);
check('the capture status opens with the access token', $statusBefore === 200, "got HTTP $statusBefore");
check('there is no capture yet', array_key_exists('lidar_capture', $before) && $before['lidar_capture'] === null && ($before['received_bytes'] ?? null) === 0);
[$missingStatus] = net_http_raw('GET', "$baseUrl/scan-sessions/$sessionId/export/lidar-capture.zip", null, $accessToken);
check('the capture download answers 404 before an upload', $missingStatus === 404, "got HTTP $missingStatus");

echo "\n== Chunked upload ==\n";
$zip = capture_zip($sessionId, 9 * 1024 * 1024);
$total = strlen($zip);
$chunk = 4 * 1024 * 1024;
[$noTokenStatus] = capture_chunk($baseUrl, $sessionId, null, 0, $total, substr($zip, 0, $chunk));
check('a chunk without the token is refused', $noTokenStatus === 401, "got HTTP $noTokenStatus");
[, $tourBody] = net_http_json('GET', "$baseUrl/scan-sessions/$sessionId/tour.json", null, $accessToken);
parse_str((string) parse_url((string) ($tourBody['viewer_url'] ?? ''), PHP_URL_QUERY), $viewerQuery);
$viewToken = (string) ($viewerQuery['token'] ?? '');
check('the tour link gives a view token', $viewToken !== '');
[$viewUploadStatus] = capture_chunk($baseUrl, $sessionId, $viewToken, 0, $total, substr($zip, 0, $chunk));
check('the read-only view token cannot upload a capture', $viewUploadStatus === 401, "got HTTP $viewUploadStatus");

check('every chunk was accepted', send_capture($baseUrl, $sessionId, $accessToken, $zip, $chunk));
[, $midway] = net_http_json('GET', "$baseUrl/scan-sessions/$sessionId/lidar-capture", null, $accessToken);
check('the status says how many bytes arrived, so the app can go on after a break', ($midway['received_bytes'] ?? null) === $total);
[$badShaStatus] = net_http_json('POST', "$baseUrl/scan-sessions/$sessionId/lidar-capture/complete", ['total_bytes' => $total, 'sha256' => str_repeat('a', 64)], $accessToken);
check('a wrong checksum is refused with 422', $badShaStatus === 422, "got HTTP $badShaStatus");

send_capture($baseUrl, $sessionId, $accessToken, $zip, $chunk);
[$doneStatus, $doneBody] = net_http_json('POST', "$baseUrl/scan-sessions/$sessionId/lidar-capture/complete", ['total_bytes' => $total, 'sha256' => hash('sha256', $zip), 'capture' => 'lidar-net'], $accessToken);
check('completing the upload answers 201', $doneStatus === 201, "got HTTP $doneStatus: " . json_encode($doneBody));
check('the answer carries the download url', str_contains((string) ($doneBody['lidar_capture']['url'] ?? ''), "/scan-sessions/$sessionId/export/lidar-capture.zip"));
check('the answer counts the frames and finds the mesh', ($doneBody['lidar_capture']['frames'] ?? null) === 1 && ($doneBody['lidar_capture']['has_mesh'] ?? null) === true);
check('the answer names the capture and its checksum, so the app can tell which capture the server holds', ($doneBody['lidar_capture']['capture'] ?? null) === 'lidar-net' && ($doneBody['lidar_capture']['sha256'] ?? null) === hash('sha256', $zip));

echo "\n== Download ==\n";
[$getStatus, $getType, $getBody] = net_http_raw('GET', "$baseUrl/scan-sessions/$sessionId/export/lidar-capture.zip", null, $accessToken);
check('the capture downloads with the access token', $getStatus === 200 && $getBody === $zip, "got HTTP $getStatus, " . strlen($getBody) . " of $total bytes");
check('the download is served as a zip', str_starts_with($getType, 'application/zip'), "got $getType");
[$viewGetStatus] = net_http_raw('GET', "$baseUrl/scan-sessions/$sessionId/export/lidar-capture.zip?token=" . rawurlencode($viewToken));
check('the view token from the tour link cannot download the capture', $viewGetStatus === 401, "got HTTP $viewGetStatus");
if ($adminKey !== '') {
    [$adminStatus, , $adminBody] = net_http_raw_literal('GET', "$baseUrl/scan-sessions/$sessionId/export/lidar-capture.zip", null, null, ['X-Admin-Api-Key' => $adminKey]);
    check('the admin key downloads the capture', $adminStatus === 200 && $adminBody === $zip, "got HTTP $adminStatus");
    [$storageStatus, , $storageRaw] = net_http_raw_literal('GET', "$baseUrl/admin/storage/$sessionId", null, null, ['X-Admin-Api-Key' => $adminKey]);
    $storage = json_decode($storageRaw, true);
    check('the admin storage shows the capture size', $storageStatus === 200 && ($storage['kinds']['captures'] ?? 0) >= $total, "got HTTP $storageStatus: $storageRaw");
}

echo "\n== A zip that is not a capture ==\n";
$plain = 'this is not a zip';
capture_chunk($baseUrl, $sessionId, $accessToken, 0, strlen($plain), $plain);
[$plainStatus, $plainBody] = net_http_json('POST', "$baseUrl/scan-sessions/$sessionId/lidar-capture/complete", ['total_bytes' => strlen($plain), 'sha256' => hash('sha256', $plain)], $accessToken);
check('a file that is not a capture zip is refused with 422', $plainStatus === 422, "got HTTP $plainStatus: " . json_encode($plainBody));
[, , $stillBody] = net_http_raw('GET', "$baseUrl/scan-sessions/$sessionId/export/lidar-capture.zip", null, $accessToken);
check('the refused file keeps the earlier capture', $stillBody === $zip);

echo "\n== Delete ==\n";
[$deleteStatus] = net_http_json('DELETE', "$baseUrl/scan-sessions/$sessionId", null, $accessToken);
check('the scan can be deleted', in_array($deleteStatus, [200, 202, 204], true), "got HTTP $deleteStatus");

echo "\n";
if ($failures === []) {
    echo "ALL $checks CHECKS PASSED\n";
    exit(0);
}
echo count($failures) . " of $checks CHECKS FAILED\n";
foreach ($failures as $failure) {
    echo "  - $failure\n";
}
exit(1);
