<?php

declare(strict_types=1);

require_once __DIR__ . '/local_build_api.php';

function autoBuildEnabled(): bool
{
    if (getenv('SCAN_SERVICE_AUTO_BUILD') !== '1') {
        return false;
    }
    if (getenv('SCAN_SERVICE_ENV') === 'production' && getenv('SCAN_SERVICE_AUTO_BUILD_ALLOW_PRODUCTION') !== '1') {
        error_log('VuuroScan auto build: SCAN_SERVICE_AUTO_BUILD=1 is ignored in production. Set SCAN_SERVICE_AUTO_BUILD_ALLOW_PRODUCTION=1 only on a server that has Python 3.10 with numpy, scipy and pillow and enough memory for a build.');
        return false;
    }
    return true;
}

function autoBuildState(string $dataRoot, string $sessionId): ?array
{
    $file = $dataRoot . '/lidar-capture/' . $sessionId . '/auto-build.json';
    if (!is_file($file)) {
        return null;
    }
    $state = json_decode((string) file_get_contents($file), true);
    if (!is_array($state) || !is_string($state['state'] ?? null)) {
        return null;
    }
    return [
        'state' => $state['state'],
        'error' => is_string($state['error'] ?? null) ? $state['error'] : null,
        'attempts' => (int) ($state['attempts'] ?? 0),
        'finished_at' => isset($state['finished']) && is_numeric($state['finished']) ? gmdate('c', (int) $state['finished']) : null,
    ];
}

function autoBuildSpawn(string $dataRoot, string $server): bool
{
    $script = dirname(__DIR__) . DIRECTORY_SEPARATOR . 'tools' . DIRECTORY_SEPARATOR . 'texture_capture' . DIRECTORY_SEPARATOR . 'build_worker.py';
    $python = localBuildPython();
    if (!is_file($script) || $python === null) {
        error_log('VuuroScan auto build: the build worker or Python 3.10 is missing, the 3D model is not built.');
        return false;
    }
    $logDir = $dataRoot . DIRECTORY_SEPARATOR . 'auto-builds';
    if (!is_dir($logDir) && !mkdir($logDir, 0777, true) && !is_dir($logDir)) {
        return false;
    }
    $log = $logDir . DIRECTORY_SEPARATOR . 'worker.log';
    autoBuildRotateLog($log);
    $arguments = [$python, $script, '--data', $dataRoot, '--server', $server];
    if (DIRECTORY_SEPARATOR === '\\') {
        $quoted = implode(' ', array_map(static fn (string $part): string => '"' . str_replace('"', '', $part) . '"', $arguments));
        $handle = popen('start /B "" ' . $quoted . ' >> "' . $log . '" 2>&1', 'r');
        if ($handle === false) {
            return false;
        }
        pclose($handle);
        return true;
    }
    $quoted = implode(' ', array_map('escapeshellarg', $arguments));
    exec('nohup ' . $quoted . ' >> ' . escapeshellarg($log) . ' 2>&1 &');
    return true;
}

function autoBuildOrigin(): string
{
    foreach (['SCAN_SERVICE_AUTO_BUILD_SERVER', 'SCAN_SERVICE_PUBLIC_BASE_URL'] as $name) {
        $configured = getenv($name);
        if (is_string($configured) && preg_match('#^https?://[^\s/]+(/[^\s]*)?$#', $configured) === 1) {
            return rtrim($configured, '/');
        }
    }
    $port = (string) ($_SERVER['SERVER_PORT'] ?? '8089');
    return 'http://127.0.0.1:' . (preg_match('/^\d{1,5}$/', $port) === 1 ? $port : '8089');
}

const AUTO_BUILD_LOG_MAX_BYTES = 5 * 1024 * 1024;

function autoBuildRotateLog(string $log, int $maxBytes = AUTO_BUILD_LOG_MAX_BYTES): bool
{
    clearstatcache(true, $log);
    if (!is_file($log) || filesize($log) <= $maxBytes) {
        return false;
    }
    $previous = $log . '.1';
    if (is_file($previous) && !unlink($previous)) {
        error_log('VuuroScan auto build: the old worker log could not be removed: ' . $previous);
        return false;
    }
    if (!rename($log, $previous)) {
        error_log('VuuroScan auto build: the worker log could not be rotated: ' . $log);
        return false;
    }
    return true;
}

const AUTO_BUILD_MAX_ATTEMPTS = 2;
const AUTO_BUILD_RUNNING_STALE_S = 6 * 3600;
const AUTO_BUILD_STATES = ['running', 'done', 'failed'];

function autoBuildReadRaw(string $file): ?array
{
    if (!is_file($file)) {
        return null;
    }
    $value = json_decode((string) file_get_contents($file), true);
    return is_array($value) ? $value : null;
}

function autoBuildCaptureSha(string $folder): ?string
{
    if (!is_file($folder . '/capture.zip')) {
        return null;
    }
    $sha = autoBuildReadRaw($folder . '/capture.json')['sha256'] ?? null;
    return is_string($sha) && preg_match('/^[a-f0-9]{64}$/', strtolower($sha)) === 1 ? strtolower($sha) : null;
}

function autoBuildModelDone(string $dataRoot, string $sessionId): bool
{
    if (preg_match('/^[a-zA-Z0-9\-]+$/', $sessionId) !== 1) {
        return false;
    }
    $folder = $dataRoot . '/lidar-capture/' . $sessionId;
    $sha = autoBuildCaptureSha($folder);
    $state = autoBuildReadRaw($folder . '/auto-build.json');
    return $sha !== null && $state !== null && ($state['state'] ?? null) === 'done' && is_string($state['sha256'] ?? null) && strtolower($state['sha256']) === $sha;
}

function autoBuildPending(string $dataRoot, ?string $only = null, int $limit = 50, ?int $now = null): array
{
    $now ??= time();
    $root = $dataRoot . '/lidar-capture';
    $found = [];
    foreach (is_dir($root) ? (scandir($root) ?: []) : [] as $name) {
        if (preg_match('/^[a-zA-Z0-9\-]+$/', $name) !== 1 || ($only !== null && $name !== $only)) {
            continue;
        }
        $folder = $root . '/' . $name;
        $sha = autoBuildCaptureSha($folder);
        if ($sha === null) {
            continue;
        }
        $state = autoBuildReadRaw($folder . '/auto-build.json') ?? [];
        $same = ($state['sha256'] ?? null) === $sha;
        $attempts = $same ? (int) ($state['attempts'] ?? 0) : 0;
        if ($same) {
            $current = $state['state'] ?? null;
            if ($current === 'done') {
                continue;
            }
            if ($current === 'running' && is_numeric($state['started'] ?? null) && $now - (int) $state['started'] < AUTO_BUILD_RUNNING_STALE_S) {
                continue;
            }
            if ($attempts >= AUTO_BUILD_MAX_ATTEMPTS && $only === null) {
                continue;
            }
        }
        $zip = $folder . '/capture.zip';
        $found[] = ['session_id' => $name, 'sha256' => $sha, 'bytes' => (int) filesize($zip), 'attempts' => $attempts, 'uploaded' => (int) filemtime($zip)];
    }
    usort($found, static fn (array $a, array $b): int => $a['uploaded'] <=> $b['uploaded']);
    return array_map(static function (array $item): array {
        unset($item['uploaded']);
        return $item;
    }, array_slice($found, 0, max(1, $limit)));
}

function autoBuildRecord(string $dataRoot, string $sessionId, array $body, ?int $now = null): array
{
    $now ??= time();
    $state = $body['state'] ?? null;
    $sha = is_string($body['sha256'] ?? null) ? strtolower($body['sha256']) : null;
    if (!in_array($state, AUTO_BUILD_STATES, true) || $sha === null || preg_match('/^[a-f0-9]{64}$/', $sha) !== 1) {
        return ['ok' => false, 'status' => 422, 'code' => 'invalid_build_state', 'message' => 'Send state as running, done or failed, and sha256 as the 64 hex characters of the capture.'];
    }
    if (preg_match('/^[a-zA-Z0-9\-]+$/', $sessionId) !== 1) {
        return ['ok' => false, 'status' => 404, 'code' => 'no_lidar_capture', 'message' => 'No LiDAR capture has been uploaded for this session yet.'];
    }
    $folder = $dataRoot . '/lidar-capture/' . $sessionId;
    $current = autoBuildCaptureSha($folder);
    if ($current === null) {
        return ['ok' => false, 'status' => 404, 'code' => 'no_lidar_capture', 'message' => 'No LiDAR capture has been uploaded for this session yet.'];
    }
    if ($current !== $sha) {
        return ['ok' => false, 'status' => 409, 'code' => 'capture_changed', 'message' => 'A newer capture was uploaded for this scan, so this build is out of date.'];
    }
    $file = $folder . '/auto-build.json';
    $old = autoBuildReadRaw($file) ?? [];
    $same = ($old['sha256'] ?? null) === $sha;
    $attempts = $same ? (int) ($old['attempts'] ?? 0) : 0;
    if ($state === 'running') {
        $record = ['state' => 'running', 'sha256' => $sha, 'attempts' => $attempts + 1, 'started' => $now, 'finished' => null, 'error' => null, 'worker' => 'remote'];
    } else {
        $error = $state === 'failed' ? mb_substr(trim((string) ($body['error'] ?? '')), 0, 500) : '';
        $record = [
            'state' => $state,
            'sha256' => $sha,
            'attempts' => max(1, $attempts),
            'started' => $same && is_numeric($old['started'] ?? null) ? (int) $old['started'] : $now,
            'finished' => $now,
            'error' => $error === '' ? null : $error,
            'worker' => 'remote',
        ];
    }
    $part = $file . '.part';
    if (file_put_contents($part, json_encode($record, JSON_UNESCAPED_SLASHES), LOCK_EX) === false || !rename($part, $file)) {
        @unlink($part);
        return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not store the build state.'];
    }
    return ['ok' => true, 'build' => autoBuildState($dataRoot, $sessionId)];
}
