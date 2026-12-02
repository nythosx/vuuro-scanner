<?php

declare(strict_types=1);

const LOCAL_BUILD_MAX_BYTES = 2 * 1024 * 1024 * 1024;
const LOCAL_BUILD_MAX_CHUNK = 12 * 1024 * 1024;
const LOCAL_BUILD_PURPOSES = ['listing', 'check_in', 'check_out', 'renovation', 'other'];
const LOCAL_BUILD_FILES = ['photo-model.glb', '3d-plan.glb'];
const LOCAL_BUILD_KEEP_FAILED_SECONDS = 600;
const LOCAL_BUILD_KEEP_UNFINISHED_SECONDS = 1800;
const LOCAL_BUILD_KEEP_WAITING_SECONDS = 86400;

function localBuildEnabled(): bool
{
    if ((getenv('SCAN_SERVICE_ENV') ?: 'development') === 'production') {
        return false;
    }
    if (getenv('SCAN_SERVICE_LOCAL_BUILD') === '0') {
        return false;
    }
    return in_array($_SERVER['REMOTE_ADDR'] ?? '', ['127.0.0.1', '::1'], true);
}

function localBuildRoot(): string
{
    return dirname(__DIR__) . DIRECTORY_SEPARATOR . 'data' . DIRECTORY_SEPARATOR . 'local-builds';
}

function localBuildReply(int $status, array $body): void
{
    http_response_code($status);
    header('Content-Type: application/json');
    header('Cache-Control: no-store');
    echo json_encode($body);
}

function localBuildFolder(string $id): ?string
{
    if (preg_match('/^[0-9a-f]{32}$/', $id) !== 1) {
        return null;
    }
    $folder = localBuildRoot() . DIRECTORY_SEPARATOR . $id;
    return is_dir($folder) ? $folder : null;
}

function localBuildPython(): ?string
{
    $configured = getenv('SCAN_SERVICE_PYTHON');
    if (is_string($configured) && $configured !== '') {
        return $configured;
    }
    $windows = DIRECTORY_SEPARATOR === chr(92);
    $candidates = $windows ? ['python', 'py', 'python3'] : ['python3', 'python'];
    $silence = $windows ? ' >NUL 2>&1' : ' >/dev/null 2>&1';
    foreach ($candidates as $candidate) {
        $code = 1;
        @exec($candidate . ' -c "import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)"' . $silence, $unused, $code);
        if ($code === 0) {
            return $candidate;
        }
    }
    return null;
}

function localBuildOrigin(): string
{
    $https = ($_SERVER['HTTPS'] ?? '') !== '' && ($_SERVER['HTTPS'] ?? '') !== 'off';
    return ($https ? 'https' : 'http') . '://' . ($_SERVER['HTTP_HOST'] ?? '127.0.0.1:8089');
}

function localBuildTarget(mixed $body, ?string $zipName = null): array
{
    if (!is_array($body)) {
        return ['target' => null];
    }
    $sessionId = $body['session_id'] ?? null;
    if (is_string($sessionId) && trim($sessionId) !== '') {
        $sessionId = trim($sessionId);
        if (preg_match('/^[0-9a-fA-F-]{8,64}$/', $sessionId) !== 1) {
            return ['error' => 'That scan ID does not look right. Copy it from the scan page in the admin.'];
        }
        return ['target' => ['session_id' => strtolower($sessionId)]];
    }
    if (($body['from_zip'] ?? false) === true) {
        return ['target' => ['from_zip' => true]];
    }
    $fields = ['property_id' => 'Property ID', 'unit_id' => 'Unit ID', 'organisation_id' => 'Organisation ID', 'floor' => 'Floor'];
    $givesIdentity = ($body['new'] ?? false) === true;
    foreach (array_keys($fields) as $field) {
        if (is_string($body[$field] ?? null) && trim($body[$field]) !== '') {
            $givesIdentity = true;
        }
    }
    if (!$givesIdentity) {
        return ['target' => null];
    }
    $base = $zipName !== null && $zipName !== '' ? (string) preg_replace('/\.zip$/i', '', $zipName) : 'capture';
    $defaults = ['property_id' => 'unassigned', 'unit_id' => substr($base, 0, 60), 'organisation_id' => 'unassigned', 'floor' => 'Ground floor'];
    $identity = [];
    foreach ($fields as $field => $label) {
        $value = $body[$field] ?? null;
        $value = is_string($value) ? trim($value) : '';
        if ($value === '') {
            $value = $defaults[$field];
        }
        if (strlen($value) > ($field === 'floor' ? 60 : 200)) {
            return ['error' => "The $label is too long."];
        }
        $identity[$field] = $value;
    }
    $purpose = $body['purpose'] ?? 'listing';
    if (!is_string($purpose) || !in_array($purpose, LOCAL_BUILD_PURPOSES, true)) {
        return ['error' => 'Choose a purpose: listing, check_in, check_out, renovation or other.'];
    }
    $identity['purpose'] = $purpose;
    return ['target' => ['new' => $identity]];
}

function localBuildSpawn(string $folder, string $zip): bool
{
    $script = dirname(__DIR__) . DIRECTORY_SEPARATOR . 'tools' . DIRECTORY_SEPARATOR . 'texture_capture' . DIRECTORY_SEPARATOR . 'local_build.py';
    if (!is_file($script)) {
        return false;
    }
    $python = localBuildPython();
    if ($python === null) {
        return false;
    }
    $arguments = [
        $python,
        $script,
        $zip,
        '--folder', $folder,
        '--server', localBuildOrigin(),
        '--options', $folder . DIRECTORY_SEPARATOR . 'options.json',
    ];
    $log = $folder . DIRECTORY_SEPARATOR . 'build.log';
    if (DIRECTORY_SEPARATOR === '\\') {
        $quoted = implode(' ', array_map(static fn (string $part): string => '"' . str_replace('"', '', $part) . '"', $arguments));
        $handle = popen('start /B "" ' . $quoted . ' > "' . $log . '" 2>&1', 'r');
        if ($handle === false) {
            return false;
        }
        pclose($handle);
        return true;
    }
    $quoted = implode(' ', array_map('escapeshellarg', $arguments));
    exec('nohup ' . $quoted . ' > ' . escapeshellarg($log) . ' 2>&1 &');
    return true;
}

function localBuildReadJson(string $file): ?array
{
    if (!is_file($file)) {
        return null;
    }
    $decoded = json_decode((string) file_get_contents($file), true);
    return is_array($decoded) ? $decoded : null;
}

function localBuildStatus(string $folder): array
{
    $status = localBuildReadJson($folder . DIRECTORY_SEPARATOR . 'status.json');
    if ($status === null) {
        $startedFile = $folder . DIRECTORY_SEPARATOR . 'started';
        $started = is_file($startedFile) ? (int) file_get_contents($startedFile) : 0;
        $status = ['state' => $started > 0 ? 'running' : 'uploading', 'steps' => [], 'detail' => '', 'error' => null, 'tour_url' => null, 'session_id' => null];
        $totalFile = $folder . DIRECTORY_SEPARATOR . 'zip_total';
        $zipFile = $folder . DIRECTORY_SEPARATOR . 'capture.zip';
        if ($started === 0 && is_file($totalFile) && is_file($zipFile) && (int) file_get_contents($totalFile) === (int) filesize($zipFile)) {
            $status['state'] = 'waiting';
        }
        if ($started > 0 && time() - $started > 30) {
            $logFile = $folder . DIRECTORY_SEPARATOR . 'build.log';
            $tail = is_file($logFile) ? trim(substr((string) file_get_contents($logFile), -600)) : '';
            $status['state'] = 'failed';
            $status['error'] = 'The build did not start. Python 3.10 or newer with numpy, scipy and pillow is needed (pip install numpy scipy pillow).' . ($tail !== '' ? ' ' . $tail : '');
        }
    }
    $status['files'] = array_values(array_filter(LOCAL_BUILD_FILES, static fn (string $name): bool => is_file($folder . DIRECTORY_SEPARATOR . $name)));
    return $status;
}

function localBuildSummary(string $id, string $folder): array
{
    $meta = localBuildReadJson($folder . DIRECTORY_SEPARATOR . 'meta.json') ?? [];
    $options = localBuildReadJson($folder . DIRECTORY_SEPARATOR . 'options.json') ?? [];
    $status = localBuildStatus($folder);
    $sizes = [];
    foreach ($status['files'] as $name) {
        $sizes[$name] = (int) filesize($folder . DIRECTORY_SEPARATOR . $name);
    }
    $zipFile = $folder . DIRECTORY_SEPARATOR . 'capture.zip';
    $sessionId = $status['session_id'] ?? ($options['session_id'] ?? null);
    if (!is_string($sessionId) && is_string($status['tour_url'] ?? null) && preg_match('#/tour/([0-9a-fA-F-]{8,64})(?:[?\#]|$)#', $status['tour_url'], $tourMatch) === 1) {
        $sessionId = strtolower($tourMatch[1]);
    }
    return [
        'id' => $id,
        'zip_name' => isset($meta['zip_name']) && is_string($meta['zip_name']) ? $meta['zip_name'] : null,
        'zip_bytes' => isset($meta['zip_bytes']) && is_int($meta['zip_bytes']) ? $meta['zip_bytes'] : (is_file($zipFile) ? (int) filesize($zipFile) : null),
        'created_at' => isset($meta['created_at']) && is_string($meta['created_at']) ? $meta['created_at'] : gmdate('c', (int) filemtime($folder)),
        'quick' => (int) ($options['max_frames'] ?? 0) > 0,
        'state' => (string) ($status['state'] ?? 'unknown'),
        'error' => $status['error'] ?? null,
        'session_id' => is_string($sessionId) ? $sessionId : null,
        'tour_url' => $status['tour_url'] ?? null,
        'files' => $sizes,
        'attached_to' => array_values(array_filter(is_array($meta['attached_to'] ?? null) ? $meta['attached_to'] : [], 'is_string')),
    ];
}

function localBuildLastTouched(string $folder): int
{
    $latest = 0;
    foreach (['status.json', 'capture.zip', 'zip_total', 'started', 'meta.json'] as $name) {
        $path = $folder . DIRECTORY_SEPARATOR . $name;
        if (is_file($path)) {
            $latest = max($latest, (int) filemtime($path));
        }
    }
    return $latest;
}

function localBuildSweep(string $folder, string $state): bool
{
    $limits = ['failed' => LOCAL_BUILD_KEEP_FAILED_SECONDS, 'uploading' => LOCAL_BUILD_KEEP_UNFINISHED_SECONDS, 'waiting' => LOCAL_BUILD_KEEP_WAITING_SECONDS];
    if (!isset($limits[$state])) {
        return false;
    }
    clearstatcache();
    if (time() - localBuildLastTouched($folder) < $limits[$state]) {
        return false;
    }
    if (!localBuildRemove($folder)) {
        error_log('VuuroScan could not remove the old local build ' . $folder);
        return false;
    }
    return true;
}

function localBuildList(): array
{
    $root = localBuildRoot();
    $builds = [];
    foreach (is_dir($root) ? (scandir($root) ?: []) : [] as $entry) {
        $folder = localBuildFolder($entry);
        if ($folder === null) {
            continue;
        }
        $summary = localBuildSummary($entry, $folder);
        if (localBuildSweep($folder, (string) $summary['state']) || in_array($summary['state'], ['failed', 'uploading'], true)) {
            continue;
        }
        $builds[] = $summary;
    }
    usort($builds, static fn (array $a, array $b): int => strcmp((string) $b['created_at'], (string) $a['created_at']));
    return $builds;
}

function localBuildFindSame(string $exceptId, string $sha256, bool $quick): ?array
{
    foreach (localBuildList() as $build) {
        if ($build['id'] === $exceptId || $build['state'] !== 'done' || $build['quick'] !== $quick || !isset($build['files']['photo-model.glb'])) {
            continue;
        }
        $meta = localBuildReadJson(localBuildRoot() . DIRECTORY_SEPARATOR . $build['id'] . DIRECTORY_SEPARATOR . 'meta.json') ?? [];
        if (($meta['zip_sha256'] ?? null) === $sha256) {
            return $build;
        }
    }
    return null;
}

function localBuildRemove(string $folder): bool
{
    $items = new \RecursiveIteratorIterator(new \RecursiveDirectoryIterator($folder, \FilesystemIterator::SKIP_DOTS), \RecursiveIteratorIterator::CHILD_FIRST);
    foreach ($items as $item) {
        $ok = $item->isDir() && !$item->isLink() ? rmdir($item->getPathname()) : unlink($item->getPathname());
        if (!$ok) {
            return false;
        }
    }
    return rmdir($folder);
}

function localBuildWriteMeta(string $folder, array $changes): bool
{
    $file = $folder . DIRECTORY_SEPARATOR . 'meta.json';
    $meta = localBuildReadJson($file) ?? [];
    foreach ($changes as $key => $value) {
        $meta[$key] = $value;
    }
    return file_put_contents($file, json_encode($meta, JSON_UNESCAPED_SLASHES), LOCK_EX) !== false;
}

function localBuildGuard(): bool
{
    if (!adminAuthorized()) {
        localBuildReply(401, ['error' => 'invalid_or_missing_admin_api_key', 'message' => 'This needs a valid admin key.']);
        return false;
    }
    if (!localBuildEnabled()) {
        localBuildReply(403, ['error' => 'local_build_disabled', 'message' => 'Building from a zip only works on a local development server, opened from the same computer.']);
        return false;
    }
    return true;
}

function localBuildApi(string $method, string $path): bool
{
    if ($path !== '/admin/api/builds' && !str_starts_with($path, '/admin/api/builds/')) {
        return false;
    }
    if (preg_match('#^/admin/api/builds/[0-9a-f]{32}/attach$#', $path) === 1) {
        return false;
    }
    if (!adminAuthorized()) {
        localBuildReply(401, ['error' => 'invalid_or_missing_admin_api_key', 'message' => 'This needs a valid admin key.']);
        return true;
    }
    if ($method === 'GET' && $path === '/admin/api/builds/config') {
        localBuildReply(200, localBuildEnabled() ? ['enabled' => true, 'max_bytes' => LOCAL_BUILD_MAX_BYTES, 'chunk_bytes' => 4 * 1024 * 1024] : ['enabled' => false]);
        return true;
    }
    if (!localBuildGuard()) {
        return true;
    }
    if ($method === 'GET' && $path === '/admin/api/builds') {
        localBuildReply(200, ['builds' => localBuildList()]);
        return true;
    }
    if ($method === 'POST' && $path === '/admin/api/builds') {
        $raw = (string) file_get_contents('php://input', false, null, 0, 16384);
        $options = json_decode($raw, true);
        $zipName = isset($options['zip_name']) && is_string($options['zip_name']) ? substr(basename(str_replace('\\', '/', $options['zip_name'])), 0, 200) : null;
        $parsed = localBuildTarget($options, $zipName);
        if (isset($parsed['error'])) {
            localBuildReply(422, ['error' => 'invalid_build_target', 'message' => $parsed['error']]);
            return true;
        }
        $maxFrames = isset($options['max_frames']) && is_int($options['max_frames']) ? max(0, min(400, $options['max_frames'])) : 0;
        $id = bin2hex(random_bytes(16));
        $folder = localBuildRoot() . DIRECTORY_SEPARATOR . $id;
        if (!mkdir($folder, 0777, true) && !is_dir($folder)) {
            localBuildReply(500, ['error' => 'cannot_create_folder', 'message' => 'Could not make a folder for this build.']);
            return true;
        }
        $saved = file_put_contents($folder . DIRECTORY_SEPARATOR . 'options.json', json_encode(($parsed['target'] ?? []) + ['max_frames' => $maxFrames], JSON_UNESCAPED_SLASHES));
        if ($saved === false || !localBuildWriteMeta($folder, ['zip_name' => $zipName, 'created_at' => gmdate('c')])) {
            localBuildReply(500, ['error' => 'cannot_save_options', 'message' => 'Could not save the build options.']);
            return true;
        }
        localBuildReply(201, ['id' => $id]);
        return true;
    }
    if (preg_match('#^/admin/api/builds/([0-9a-f]{32})(/chunks|/start|/files/[a-z0-9.-]+)?$#', $path, $m) !== 1) {
        localBuildReply(404, ['error' => 'not_found']);
        return true;
    }
    $folder = localBuildFolder($m[1]);
    if ($folder === null) {
        localBuildReply(404, ['error' => 'unknown_build', 'message' => 'This build is not on this computer.']);
        return true;
    }
    $zip = $folder . DIRECTORY_SEPARATOR . 'capture.zip';
    $suffix = $m[2] ?? '';
    if ($method === 'GET' && str_starts_with($suffix, '/files/')) {
        $name = substr($suffix, strlen('/files/'));
        $file = $folder . DIRECTORY_SEPARATOR . $name;
        if (!in_array($name, LOCAL_BUILD_FILES, true) || !is_file($file)) {
            localBuildReply(404, ['error' => 'no_such_file', 'message' => 'That file was not built.']);
            return true;
        }
        header('Content-Type: model/gltf-binary');
        header('Content-Length: ' . (string) filesize($file));
        header('Content-Disposition: attachment; filename="' . $name . '"');
        header('Cache-Control: no-store');
        readfile($file);
        return true;
    }
    if ($method === 'GET' && $suffix === '') {
        localBuildReply(200, localBuildStatus($folder));
        return true;
    }
    if ($method === 'DELETE' && $suffix === '') {
        if ((localBuildStatus($folder)['state'] ?? '') === 'running') {
            localBuildReply(409, ['error' => 'build_running', 'message' => 'This build is still running. Wait until it is done or failed.']);
            return true;
        }
        if (!localBuildRemove($folder)) {
            localBuildReply(500, ['error' => 'cannot_delete', 'message' => 'Could not remove every file of this build. Close any program that has them open and try again.']);
            return true;
        }
        localBuildReply(200, ['deleted' => true]);
        return true;
    }
    if ($method === 'POST' && $suffix === '/chunks') {
        $offsetHeader = (string) ($_SERVER['HTTP_X_UPLOAD_OFFSET'] ?? '');
        $totalHeader = (string) ($_SERVER['HTTP_X_UPLOAD_TOTAL'] ?? '');
        if (!ctype_digit($offsetHeader) || !ctype_digit($totalHeader)) {
            localBuildReply(422, ['error' => 'missing_upload_range']);
            return true;
        }
        $offset = (int) $offsetHeader;
        $total = (int) $totalHeader;
        if ($total < 1 || $total > LOCAL_BUILD_MAX_BYTES) {
            localBuildReply(413, ['error' => 'too_large', 'message' => 'The zip is larger than 2 GB.']);
            return true;
        }
        if (is_file($folder . DIRECTORY_SEPARATOR . 'started')) {
            localBuildReply(409, ['error' => 'already_started', 'message' => 'This build has already started.']);
            return true;
        }
        file_put_contents($folder . DIRECTORY_SEPARATOR . 'zip_total', (string) $total);
        clearstatcache();
        $have = is_file($zip) ? (int) filesize($zip) : 0;
        if ($offset !== $have) {
            localBuildReply(409, ['error' => 'wrong_offset', 'received_bytes' => $have]);
            return true;
        }
        $body = (string) file_get_contents('php://input', false, null, 0, LOCAL_BUILD_MAX_CHUNK + 1);
        if ($body === '' || strlen($body) > LOCAL_BUILD_MAX_CHUNK || $offset + strlen($body) > $total) {
            localBuildReply(422, ['error' => 'bad_chunk']);
            return true;
        }
        if ($offset === 0 && !str_starts_with($body, "PK")) {
            localBuildReply(422, ['error' => 'not_a_zip', 'message' => 'That file is not a zip.']);
            return true;
        }
        if (file_put_contents($zip, $body, FILE_APPEND) !== strlen($body)) {
            localBuildReply(500, ['error' => 'cannot_save_chunk', 'message' => 'Could not save this part of the zip. Check the free disk space.']);
            return true;
        }
        localBuildReply(200, ['received_bytes' => $offset + strlen($body)]);
        return true;
    }
    if ($method === 'POST' && $suffix === '/start') {
        if (!is_file($zip) || is_file($folder . DIRECTORY_SEPARATOR . 'started')) {
            localBuildReply(409, ['error' => 'nothing_to_start', 'message' => 'Send the zip first.']);
            return true;
        }
        $request = json_decode((string) file_get_contents('php://input', false, null, 0, 16384), true);
        $force = is_array($request) && ($request['force'] ?? false) === true;
        $options = localBuildReadJson($folder . DIRECTORY_SEPARATOR . 'options.json') ?? [];
        $meta = localBuildReadJson($folder . DIRECTORY_SEPARATOR . 'meta.json') ?? [];
        $parsed = localBuildTarget($request, is_string($meta['zip_name'] ?? null) ? $meta['zip_name'] : null);
        if (isset($parsed['error'])) {
            localBuildReply(422, ['error' => 'invalid_build_target', 'message' => $parsed['error']]);
            return true;
        }
        if ($parsed['target'] !== null) {
            $options = $parsed['target'] + ['max_frames' => (int) ($options['max_frames'] ?? 0)];
            if (file_put_contents($folder . DIRECTORY_SEPARATOR . 'options.json', json_encode($options, JSON_UNESCAPED_SLASHES)) === false) {
                localBuildReply(500, ['error' => 'cannot_save_options', 'message' => 'Could not save the build options.']);
                return true;
            }
        }
        if (!isset($options['session_id']) && !isset($options['from_zip']) && !isset($options['new'])) {
            localBuildReply(422, ['error' => 'no_build_target', 'message' => 'Choose the scan to add the build to, or make a new scan.']);
            return true;
        }
        $sha256 = (string) hash_file('sha256', $zip);
        if (!localBuildWriteMeta($folder, ['zip_sha256' => $sha256, 'zip_bytes' => (int) filesize($zip)])) {
            localBuildReply(500, ['error' => 'cannot_save_options', 'message' => 'Could not save the build details.']);
            return true;
        }
        if (!$force) {
            $same = localBuildFindSame($m[1], $sha256, (int) ($options['max_frames'] ?? 0) > 0);
            if ($same !== null) {
                localBuildReply(200, ['started' => false, 'same_build' => $same]);
                return true;
            }
        }
        file_put_contents($folder . DIRECTORY_SEPARATOR . 'started', (string) time());
        if (!localBuildSpawn($folder, $zip)) {
            @unlink($folder . DIRECTORY_SEPARATOR . 'started');
            localBuildReply(500, ['error' => 'cannot_start', 'message' => 'Could not find Python 3.10 or newer. Install it, or set SCAN_SERVICE_PYTHON to the python command.']);
            return true;
        }
        localBuildReply(202, ['started' => true]);
        return true;
    }
    localBuildReply(405, ['error' => 'method_not_allowed']);
    return true;
}
