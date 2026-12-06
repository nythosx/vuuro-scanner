<?php

declare(strict_types=1);

require_once __DIR__ . '/local_build_api.php';

function autoBuildEnabled(): bool
{
    return getenv('SCAN_SERVICE_AUTO_BUILD') === '1';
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
