<?php

declare(strict_types=1);

require __DIR__ . '/../src/autoload.php';
require_once __DIR__ . '/../src/auto_build.php';

use VuuroScan\Adapters\RoomPlanSimulatorAdapter;
use VuuroScan\Export\DollhouseGltfWriter;
use VuuroScan\Export\ExportLanguage;
use VuuroScan\Export\FloorPlanImageRenderer;
use VuuroScan\Export\FloorPlanStyle;
use VuuroScan\Export\FloorPlanPdfRenderer;
use VuuroScan\Export\FloorPlanSvgRenderer;
use VuuroScan\ScanComparison;
use VuuroScan\ScanSessionRepository;
use VuuroScan\Storage\Database;

ini_set('display_errors', '0');
error_reporting(E_ALL);
set_exception_handler(static function (\Throwable $e): void {
    error_log("VuuroScan UNCAUGHT " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
    http_response_code(500);
    header('Content-Type: application/json');
    echo json_encode([
        'error' => 'internal_error',
        'message' => "Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.",
    ], JSON_PRETTY_PRINT);
});

const DEFAULT_ADMIN_API_KEY = 'change-me-local-dev';
const DEFAULT_EXPORT_SECRET = 'change-me-local-dev-signing';
const MIN_PRODUCTION_APP_KEY_LENGTH = 24;
const MIN_PRODUCTION_ADMIN_KEY_LENGTH = 32;

$scanServiceEnv = getenv('SCAN_SERVICE_ENV') ?: 'development';
if ($scanServiceEnv === 'production') {
    $adminKey = getenv('SCAN_SERVICE_ADMIN_API_KEY');
    $exportSecret = getenv('SCAN_SERVICE_EXPORT_SECRET');
    if (!is_string($adminKey) || $adminKey === DEFAULT_ADMIN_API_KEY || strlen(trim($adminKey)) < MIN_PRODUCTION_ADMIN_KEY_LENGTH) {
        throw new \RuntimeException('SCAN_SERVICE_ENV=production requires SCAN_SERVICE_ADMIN_API_KEY to be set to a random value of at least ' . MIN_PRODUCTION_ADMIN_KEY_LENGTH . ' characters.');
    }
    if ($exportSecret === false || $exportSecret === '' || $exportSecret === DEFAULT_EXPORT_SECRET) {
        throw new \RuntimeException('SCAN_SERVICE_ENV=production requires SCAN_SERVICE_EXPORT_SECRET to be set to a real, non-default value.');
    }
    $appKey = getenv('SCAN_SERVICE_APP_KEY');
    if (!is_string($appKey) || strlen(trim($appKey)) < MIN_PRODUCTION_APP_KEY_LENGTH) {
        throw new \RuntimeException('SCAN_SERVICE_ENV=production requires SCAN_SERVICE_APP_KEY to be set to a random value of at least ' . MIN_PRODUCTION_APP_KEY_LENGTH . ' characters.');
    }
}

header('X-Content-Type-Options: nosniff');

$corsOrigin = getenv('SCAN_SERVICE_CORS_ORIGIN') ?: 'http://127.0.0.1:8090';
if (($_SERVER['HTTP_ORIGIN'] ?? null) === $corsOrigin) {
    header("Access-Control-Allow-Origin: $corsOrigin");
    header('Access-Control-Allow-Methods: GET, POST, DELETE, OPTIONS');
    header('Access-Control-Allow-Headers: Content-Type, X-Scan-Access-Token, Idempotency-Key, X-Admin-Api-Key, X-Scan-App-Key, X-Scan-Compare-Token');
}

if ($_SERVER['REQUEST_METHOD'] === 'OPTIONS') {
    http_response_code(204);
    return;
}

$adminStaticPath = parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH);
if ($adminStaticPath !== false && str_starts_with((string) $adminStaticPath, '/admin/api/builds')) {
    if ($scanServiceEnv === 'production') {
        http_response_code(404);
        header('Content-Type: application/json');
        echo json_encode(['error' => 'not_found', 'message' => 'Not found.']);
        return;
    }
    require_once __DIR__ . '/../src/local_build_api.php';
    if (localBuildApi($_SERVER['REQUEST_METHOD'], rtrim((string) $adminStaticPath, '/'))) {
        return;
    }
}
if (in_array($_SERVER['REQUEST_METHOD'], ['GET', 'HEAD'], true) && $adminStaticPath !== false && ($adminStaticPath === '/' || $adminStaticPath === '/privacy' || str_starts_with((string) $adminStaticPath, '/home/'))) {
    $relative = match ($adminStaticPath) {
        '/' => 'index.html',
        '/privacy' => 'privacy.html',
        default => ltrim(substr((string) $adminStaticPath, strlen('/home/')), '/'),
    };
    if ($relative === '') {
        $relative = 'index.html';
    }
    $homeDir = realpath(__DIR__ . '/home');
    $homeFile = $homeDir !== false ? realpath($homeDir . DIRECTORY_SEPARATOR . $relative) : false;
    if ($homeDir !== false && $homeFile !== false && str_starts_with($homeFile, $homeDir . DIRECTORY_SEPARATOR) && is_file($homeFile)) {
        $ext = strtolower(pathinfo($homeFile, PATHINFO_EXTENSION));
        $mimeMap = [
            'html' => 'text/html; charset=utf-8',
            'css' => 'text/css; charset=utf-8',
            'js' => 'application/javascript; charset=utf-8',
        ];
        if (isset($mimeMap[$ext])) {
            header('Content-Type: ' . $mimeMap[$ext]);
            if ($ext === 'html') {
                header("Content-Security-Policy: default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none';");
            }
            readfile($homeFile);
            return;
        }
    }
    http_response_code(404);
    header('Content-Type: text/plain; charset=utf-8');
    echo 'Page not found.';
    return;
}
if (in_array($_SERVER['REQUEST_METHOD'], ['GET', 'HEAD'], true) && $adminStaticPath !== false && !in_array(rtrim((string) $adminStaticPath, '/'), ['/admin/recent-identities', '/admin/settings', '/admin/settings/history', '/admin/admin-log'], true) && !str_starts_with((string) $adminStaticPath, '/admin/storage') && !str_starts_with((string) $adminStaticPath, '/admin/auto-builds') && ($adminStaticPath === '/admin' || str_starts_with($adminStaticPath, '/admin/'))) {
    $relative = $adminStaticPath === '/admin' ? 'index.html' : ltrim(substr($adminStaticPath, strlen('/admin/')), '/');
    if ($relative === '') {
        $relative = 'index.html';
    }
    $adminDir = realpath(__DIR__ . '/admin');
    $adminFile = $adminDir !== false ? realpath($adminDir . DIRECTORY_SEPARATOR . $relative) : false;
    if ($adminDir !== false && $adminFile !== false && str_starts_with($adminFile, $adminDir) && is_file($adminFile)) {
        $ext = strtolower(pathinfo($adminFile, PATHINFO_EXTENSION));
        $mimeMap = [
            'html' => 'text/html; charset=utf-8',
            'css' => 'text/css; charset=utf-8',
            'js' => 'application/javascript; charset=utf-8',
            'svg' => 'image/svg+xml',
            'png' => 'image/png',
            'jpg' => 'image/jpeg',
            'ico' => 'image/x-icon',
        ];
        header('Content-Type: ' . ($mimeMap[$ext] ?? 'application/octet-stream'));
        if ($ext === 'html') {
            header("Content-Security-Policy: default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data: blob:; connect-src 'self' blob:; object-src 'none'; base-uri 'none'; frame-ancestors 'none';");
        }
        readfile($adminFile);
        return;
    }
    http_response_code(404);
    header('Content-Type: text/plain; charset=utf-8');
    echo 'Admin asset not found.';
    return;
}

header('Content-Type: application/json');

if ($_SERVER['REQUEST_METHOD'] === 'GET' && rtrim(parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH), '/') === '/health') {
    try {
        Database::connect();
        respond(200, ['status' => 'ok', 'time' => gmdate('c')]);
    } catch (\Throwable $e) {
        respond(503, ['status' => 'unavailable', 'message' => 'The Scan Service cannot reach its database right now.']);
    }
    return;
}

const MAX_REQUEST_BODY_BYTES = 8 * 1024 * 1024;

function json_body(string $raw): array
{
    if ($raw === '') {
        return [];
    }
    $decoded = json_decode($raw, true);
    return is_array($decoded) ? $decoded : [];
}

function rateLimited(ScanSessionRepository $repo, string $bucket, int $max, int $windowSeconds): bool
{
    $count = $repo->recordAndCountRecentEvents($bucket, $windowSeconds);
    if ($count > $max) {
        if (!str_ends_with($bucket, ':denied_auth')
            && preg_match('/^([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}):/', $bucket, $auditMatch) === 1) {
            $repo->logAccess($auditMatch[1], 'rate_limited', 'denied');
        }
        header("Retry-After: $windowSeconds");
        $windowMinutes = max(1, (int) round($windowSeconds / 60));
        respondError(429, 'rate_limited', "You're making requests faster than we can safely process (limit: $max per $windowMinutes minute(s)). Please slow down and try again shortly.", ['limit' => $max, 'window_seconds' => $windowSeconds]);
        return true;
    }
    return false;
}

function pollForIdempotentResponse(ScanSessionRepository $repo, string $sessionId, string $idempotencyKey): ?array
{
    for ($attempt = 0; $attempt < 60; $attempt++) {
        usleep(50_000);
        $result = $repo->findIdempotentResponse($sessionId, $idempotencyKey);
        if ($result !== null) {
            return $result;
        }
    }
    return null;
}

function idempotencyFingerprint(array $body): string
{
    $relevant = [
        'raw_capture' => $body['raw_capture'] ?? null,
        'capture_provider' => $body['capture_provider'] ?? null,
        'capture_location' => $body['capture_location'] ?? null,
    ];
    try {
        return hash('sha256', json_encode($relevant, JSON_THROW_ON_ERROR));
    } catch (\JsonException $e) {
        return hash('sha256', serialize($relevant));
    }
}

const SKYBOX_BACKGROUND_SECONDS = 300;

function skyboxStore(): \VuuroScan\Export\StandSkyboxStore
{
    return new \VuuroScan\Export\StandSkyboxStore(__DIR__ . '/../data/skybox');
}

function finishDepthFitInBackground(): void
{
    finishResponseEarly();
    ignore_user_abort(true);
    set_time_limit(120);
}

function finishResponseEarly(): bool
{
    if (function_exists('frankenphp_finish_request')) {
        return frankenphp_finish_request();
    }
    if (function_exists('fastcgi_finish_request')) {
        return fastcgi_finish_request();
    }
    return false;
}

function lidarModelStore(): \VuuroScan\Export\LidarModelStore
{
    return new \VuuroScan\Export\LidarModelStore(__DIR__ . '/../data/lidar-model');
}

function testRenderStore(): \VuuroScan\Export\TestRenderStore
{
    return new \VuuroScan\Export\TestRenderStore(__DIR__ . '/../data/test-render');
}

function lidarHighlightStore(): \VuuroScan\Export\LidarHighlightStore
{
    return new \VuuroScan\Export\LidarHighlightStore(__DIR__ . '/../data/lidar-model');
}

function lidarHighlightList(string $sessionId): array
{
    $base = publicBaseUrl() . "/scan-sessions/{$sessionId}/export/lidar-highlight/";
    return array_map(static fn (array $item): array => [
        'url' => $base . $item['n'] . '.jpg',
        'frame' => $item['frame'],
        'rank' => $item['rank'],
        'position_m' => $item['position_m'],
        'forward' => $item['forward'],
        'width' => $item['width'],
        'height' => $item['height'],
    ], lidarHighlightStore()->items($sessionId));
}

function lidarCaptureStore(): \VuuroScan\Export\LidarCaptureStore
{
    return new \VuuroScan\Export\LidarCaptureStore(__DIR__ . '/../data/lidar-capture');
}

function rawCaptureStore(): \VuuroScan\Export\RawCaptureStore
{
    return new \VuuroScan\Export\RawCaptureStore(__DIR__ . '/../data/raw-capture');
}

function saveRawCapture(string $sessionId, array $rooms, array $rawCapture): void
{
    $roomIds = array_values(array_filter(array_map(static fn (array $room) => $room['room_id'] ?? null, $rooms), 'is_string'));
    if (!rawCaptureStore()->save($sessionId, $roomIds, $rawCapture)) {
        error_log("VuuroScan wall fit: the RoomPlan capture for session $sessionId was not kept, its walls will not be fitted to the LiDAR depth.");
    }
}

function refitRoomsFromDepth(ScanSessionRepository $repo, string $sessionId): void
{
    $zipPath = lidarCaptureStore()->zipPath($sessionId);
    $entries = rawCaptureStore()->all($sessionId);
    if ($zipPath === null || $entries === []) {
        return;
    }
    $raws = array_map(static fn (array $entry) => $entry['raw_capture'], $entries);
    try {
        $results = \VuuroScan\Adapters\DepthWallFit::refine($raws, $zipPath);
    } catch (\Throwable $e) {
        error_log('VuuroScan wall fit ' . get_class($e) . ': ' . $e->getMessage() . ' at ' . $e->getFile() . ':' . $e->getLine());
        $repo->logAccess($sessionId, 'wall_fit', 'failed');
        return;
    }
    foreach ($results as $key => $result) {
        if ($result['skipped'] !== null) {
            error_log("VuuroScan wall fit session $sessionId: skipped, {$result['skipped']}.");
            $repo->logAccess($sessionId, 'wall_fit', 'skipped');
            continue;
        }
        foreach ($result['walls'] as $wall) {
            error_log(sprintf('VuuroScan wall fit session %s: wall %s %.3f m -> %.3f m (start %s; end %s)', $sessionId, (string) $wall['wall'], $wall['length_m'], $wall['fitted_length_m'], $wall['start'], $wall['end']));
        }
        if (!$result['changed']) {
            $repo->logAccess($sessionId, 'wall_fit', 'unchanged');
            continue;
        }
        foreach ($entries[$key]['room_ids'] as $floorIndex => $roomId) {
            $change = $repo->refitRoom($sessionId, (string) $roomId, static fn (array $room) => RoomPlanSimulatorAdapter::refitOutline($room, $entries[$key]['raw_capture'], $result['raw_capture'], (int) $floorIndex));
            $repo->logAccess($sessionId, 'wall_fit', $change === null ? 'unchanged' : sprintf('%s %.2f m2 -> %.2f m2', (string) $roomId, $change['before']['floor_area_m2'], $change['after']['floor_area_m2']));
        }
    }
}

function lidarCaptureInfo(string $sessionId): ?array
{
    $meta = lidarCaptureStore()->meta($sessionId);
    if ($meta === null) {
        return null;
    }
    return [
        'url' => publicBaseUrl() . "/scan-sessions/{$sessionId}/export/lidar-capture.zip",
        'bytes' => (int) ($meta['bytes'] ?? 0),
        'uploaded_at' => (string) ($meta['uploaded_at'] ?? ''),
        'frames' => (int) ($meta['frames'] ?? 0),
        'has_mesh' => (bool) ($meta['has_mesh'] ?? false),
        'capture' => isset($meta['capture']) && is_string($meta['capture']) ? $meta['capture'] : null,
        'sha256' => isset($meta['sha256']) && is_string($meta['sha256']) ? $meta['sha256'] : null,
        'build' => autoBuildState(__DIR__ . '/../data', $sessionId),
    ];
}

function lidarModelInfo(string $sessionId): ?array
{
    $meta = lidarModelStore()->meta($sessionId);
    if ($meta === null) {
        return null;
    }
    $info = [
        'url' => publicBaseUrl() . "/scan-sessions/{$sessionId}/export/lidar-model.glb",
        'bytes' => (int) ($meta['bytes'] ?? 0),
        'uploaded_at' => (string) ($meta['uploaded_at'] ?? ''),
        'triangles' => $meta['triangles'] ?? null,
        'photos' => $meta['photos'] ?? null,
    ];
    if (!lidarModelStore()->liteRefused($sessionId)) {
        $info['lite_url'] = publicBaseUrl() . "/scan-sessions/{$sessionId}/export/lidar-model.lite.glb";
    }
    $plan = lidarModelStore()->planPath($sessionId);
    if ($plan !== null) {
        $info['plan_url'] = publicBaseUrl() . "/scan-sessions/{$sessionId}/export/lidar-plan.glb";
        $info['plan_bytes'] = (int) filesize($plan);
    }
    $ktx2 = lidarModelStore()->ktx2Path($sessionId);
    if ($ktx2 !== null) {
        $info['ktx2_url'] = publicBaseUrl() . "/scan-sessions/{$sessionId}/export/lidar-model.ktx2.glb";
        $info['ktx2_bytes'] = (int) filesize($ktx2);
    }
    return $info;
}

function startLidarModelKtx2(string $sessionId): string
{
    if (\VuuroScan\Export\LidarModelKtx2::encoder() === null) {
        return 'no_encoder';
    }
    if (DIRECTORY_SEPARATOR !== '/' || !function_exists('exec')) {
        return 'no_background';
    }
    $configured = getenv('SCAN_SERVICE_PHP_CLI');
    $php = is_string($configured) && $configured !== '' ? $configured : (is_executable('/usr/local/bin/php') ? '/usr/local/bin/php' : 'php');
    $script = realpath(__DIR__ . '/../tools/encode-lidar-ktx2.php');
    $logDir = __DIR__ . '/../data/lidar-model';
    if ($script === false || !is_dir($logDir)) {
        return 'no_script';
    }
    $command = 'nohup ' . escapeshellarg($php) . ' ' . escapeshellarg($script) . ' ' . escapeshellarg($sessionId)
        . ' >> ' . escapeshellarg($logDir . '/ktx2.log') . ' 2>&1 &';
    $output = [];
    $code = 0;
    exec($command, $output, $code);
    return $code === 0 ? 'started' : 'start_failed';
}

const STORAGE_KINDS = ['models' => 'lidar-model', 'captures' => 'lidar-capture', 'photos' => 'photos', 'tour_photos' => 'skybox', 'test_renders' => 'test-render'];

function storageFolderBytes(string $folder): int
{
    if (!is_dir($folder)) {
        return 0;
    }
    $bytes = 0;
    $items = new \RecursiveIteratorIterator(new \RecursiveDirectoryIterator($folder, \FilesystemIterator::SKIP_DOTS));
    foreach ($items as $item) {
        if ($item->isFile()) {
            $bytes += (int) $item->getSize();
        }
    }
    return $bytes;
}

function sessionStorageBytes(string $sessionId): array
{
    $safeId = (string) preg_replace('/[^a-zA-Z0-9\-]/', '', $sessionId);
    $kinds = [];
    foreach (STORAGE_KINDS as $kind => $folder) {
        $kinds[$kind] = $safeId === '' ? 0 : storageFolderBytes(__DIR__ . '/../data/' . $folder . '/' . $safeId);
    }
    return ['bytes' => array_sum($kinds), 'kinds' => $kinds];
}

const STORAGE_DELETABLE = ['models' => 'lidar-model', 'captures' => 'lidar-capture'];

function storageOrphanFolders(ScanSessionRepository $repo): array
{
    $known = [];
    foreach ($repo->listSessionSummaries() as $row) {
        $known[(string) $row['id']] = true;
    }
    $folders = [];
    foreach (STORAGE_KINDS as $folder) {
        $base = __DIR__ . '/../data/' . $folder;
        foreach (is_dir($base) ? (scandir($base) ?: []) : [] as $entry) {
            $path = $base . '/' . $entry;
            if ($entry === '.' || $entry === '..' || isset($known[$entry]) || is_link($path) || !is_dir($path) || preg_match('/^[a-zA-Z0-9\-]{1,64}$/', $entry) !== 1) {
                continue;
            }
            $folders[] = $path;
        }
    }
    return $folders;
}

function deleteStorageFolder(string $folder): int
{
    $bytes = storageFolderBytes($folder);
    $items = new \RecursiveIteratorIterator(new \RecursiveDirectoryIterator($folder, \FilesystemIterator::SKIP_DOTS), \RecursiveIteratorIterator::CHILD_FIRST);
    foreach ($items as $item) {
        if ($item->isDir() && !$item->isLink()) {
            @rmdir($item->getPathname());
        } else {
            @unlink($item->getPathname());
        }
    }
    @rmdir($folder);
    return $bytes;
}

const STORAGE_SORTS = ['largest', 'smallest', 'newest', 'oldest', 'property'];

function storageScanOrder(string $sort): callable
{
    return match ($sort) {
        'smallest' => static fn (array $a, array $b): int => $a['bytes'] <=> $b['bytes'] ?: strcmp($b['created_at'], $a['created_at']),
        'newest' => static fn (array $a, array $b): int => strcmp($b['created_at'], $a['created_at']) ?: strcmp($a['id'], $b['id']),
        'oldest' => static fn (array $a, array $b): int => strcmp($a['created_at'], $b['created_at']) ?: strcmp($a['id'], $b['id']),
        'property' => static fn (array $a, array $b): int => strcasecmp($a['property_id'], $b['property_id']) ?: strcasecmp($a['unit_id'], $b['unit_id']) ?: strcmp($b['created_at'], $a['created_at']),
        default => static fn (array $a, array $b): int => $b['bytes'] <=> $a['bytes'] ?: strcmp($b['created_at'], $a['created_at']),
    };
}

function storageOverview(ScanSessionRepository $repo, int $limit, string $sort = 'largest'): array
{
    $sessions = [];
    foreach ($repo->listSessionSummaries() as $row) {
        $sessions[(string) $row['id']] = $row;
    }
    $perScan = [];
    $kindTotals = array_fill_keys(array_keys(STORAGE_KINDS), 0);
    $orphanBytes = 0;
    $orphanFolders = 0;
    foreach (STORAGE_KINDS as $kind => $folder) {
        $base = __DIR__ . '/../data/' . $folder;
        foreach (is_dir($base) ? (scandir($base) ?: []) : [] as $entry) {
            if ($entry === '.' || $entry === '..' || !is_dir($base . '/' . $entry)) {
                continue;
            }
            $bytes = storageFolderBytes($base . '/' . $entry);
            $kindTotals[$kind] += $bytes;
            if (!isset($sessions[$entry])) {
                $orphanBytes += $bytes;
                $orphanFolders++;
                continue;
            }
            $perScan[$entry] ??= array_fill_keys(array_keys(STORAGE_KINDS), 0);
            $perScan[$entry][$kind] += $bytes;
        }
    }
    $scans = [];
    foreach ($sessions as $id => $row) {
        $kinds = $perScan[$id] ?? array_fill_keys(array_keys(STORAGE_KINDS), 0);
        $scans[] = [
            'id' => $id,
            'property_id' => (string) $row['property_id'],
            'unit_id' => (string) $row['unit_id'],
            'organisation_id' => (string) $row['organisation_id'],
            'purpose' => (string) $row['purpose'],
            'created_at' => (string) $row['created_at'],
            'bytes' => array_sum($kinds),
            'kinds' => $kinds,
        ];
    }
    usort($scans, storageScanOrder($sort));
    $dataDir = __DIR__ . '/../data';
    $databasePath = getenv('SCAN_SERVICE_DB_PATH') ?: $dataDir . '/scan_service.sqlite';
    $databaseBytes = is_file($databasePath) ? (int) filesize($databasePath) : 0;
    $free = @disk_free_space($dataDir);
    $diskTotal = @disk_total_space($dataDir);
    $localBuilds = $dataDir . '/local-builds';
    return [
        'scan_count' => count($scans),
        'total_bytes' => array_sum($kindTotals) + $databaseBytes,
        'kinds' => $kindTotals,
        'database_bytes' => $databaseBytes,
        'orphan_bytes' => $orphanBytes,
        'orphan_folders' => $orphanFolders,
        'local_build_bytes' => is_dir($localBuilds) ? storageFolderBytes($localBuilds) : 0,
        'disk_free_bytes' => is_float($free) ? (int) $free : null,
        'disk_total_bytes' => is_float($diskTotal) ? (int) $diskTotal : null,
        'scans' => array_slice($scans, 0, $limit),
        'scans_shown' => min($limit, count($scans)),
        'sort' => in_array($sort, STORAGE_SORTS, true) ? $sort : 'largest',
    ];
}

function deleteSessionPhotoDir(string $sessionId): void
{
    skyboxStore()->deleteSession($sessionId);
    lidarModelStore()->deleteSession($sessionId);
    testRenderStore()->deleteSession($sessionId);
    lidarCaptureStore()->deleteSession($sessionId);
    rawCaptureStore()->deleteSession($sessionId);
    $photoDir = __DIR__ . '/../data/photos/' . $sessionId;
    if (!is_dir($photoDir)) {
        return;
    }
    foreach (glob($photoDir . '/*') ?: [] as $file) {
        if (is_file($file)) {
            unlink($file);
        }
    }
    rmdir($photoDir);
}

function backupDatabaseIfDue(PDO $db): void
{
    \VuuroScan\Storage\DatabaseBackup::create($db, \VuuroScan\Storage\Database::resolvePath());
}

function ownedPhotoFilePath(string $sessionId, ?string $url): ?string
{
    if ($url === null) {
        return null;
    }
    $path = parse_url($url, PHP_URL_PATH);
    if (!is_string($path)) {
        return null;
    }
    $prefix = "/scan-sessions/$sessionId/photo-uploads/";
    if (!str_starts_with($path, $prefix)) {
        return null;
    }
    $filename = substr($path, strlen($prefix));
    if (!preg_match('#^[a-f0-9\-]+\.(?:jpg|png|heic|webp)$#', $filename)) {
        return null;
    }
    $filePath = __DIR__ . '/../data/photos/' . $sessionId . '/' . $filename;
    return is_file($filePath) ? $filePath : null;
}

function deleteUploadedPhotoFileIfOwned(string $sessionId, ?string $url): void
{
    $filePath = ownedPhotoFilePath($sessionId, $url);
    if ($filePath !== null) {
        unlink($filePath);
    }
}

function canonicalSortRecursive(array $data): array
{
    if (array_is_list($data)) {
        return array_map(static fn ($v) => is_array($v) ? canonicalSortRecursive($v) : $v, $data);
    }
    ksort($data);
    foreach ($data as $key => $value) {
        if (is_array($value)) {
            $data[$key] = canonicalSortRecursive($value);
        }
    }
    return $data;
}

function canonicalJson(array $data): string
{
    $sorted = canonicalSortRecursive($data);
    return json_encode($sorted, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR);
}

function verifyBundleSignature(array $bundle, ?string $secret): array
{
    $signatureBlock = $bundle['signature'] ?? null;
    if (!is_array($signatureBlock)) {
        return ['status' => 'unsigned', 'algorithm' => null];
    }
    $algorithm = $signatureBlock['algorithm'] ?? null;
    $received = $signatureBlock['value'] ?? null;

    if (!is_string($algorithm) || $algorithm !== 'hmac-sha256' || !is_string($received) || $received === '') {
        return ['status' => 'unsigned', 'algorithm' => null];
    }

    if (!is_string($secret) || $secret === '') {
        return ['status' => 'unverified', 'algorithm' => $algorithm];
    }

    $payloadForVerification = $bundle;
    unset($payloadForVerification['signature']);
    unset($payloadForVerification['signature_note']);

    try {
        $canonical = canonicalJson($payloadForVerification);
    } catch (\JsonException $e) {
        return ['status' => 'invalid', 'algorithm' => $algorithm];
    }

    $expected = hash_hmac('sha256', $canonical, $secret);
    if (hash_equals($expected, $received)) {
        return ['status' => 'valid', 'algorithm' => $algorithm];
    }
    return ['status' => 'invalid', 'algorithm' => $algorithm];
}

function ipInCidr(string $ip, string $cidr): bool
{
    if (!str_contains($cidr, '/')) {
        return $ip === $cidr;
    }
    [$subnet, $bits] = explode('/', $cidr, 2);
    $ipBin = @inet_pton($ip);
    $subnetBin = @inet_pton($subnet);
    if ($ipBin === false || $subnetBin === false || strlen($ipBin) !== strlen($subnetBin)) {
        return false;
    }
    $bits = (int) $bits;
    $bytes = intdiv($bits, 8);
    $remainderBits = $bits % 8;
    if ($bytes > 0 && substr($ipBin, 0, $bytes) !== substr($subnetBin, 0, $bytes)) {
        return false;
    }
    if ($remainderBits === 0) {
        return true;
    }
    $mask = ~(0xFF >> $remainderBits) & 0xFF;
    return (ord($ipBin[$bytes]) & $mask) === (ord($subnetBin[$bytes]) & $mask);
}

function isTrustedProxy(string $ip): bool
{
    static $trustedProxies = null;
    if ($trustedProxies === null) {
        $configured = getenv('SCAN_SERVICE_TRUSTED_PROXIES');
        $trustedProxies = is_string($configured) && $configured !== ''
            ? array_map('trim', explode(',', $configured))
            : ['127.0.0.1', '::1', '172.16.0.0/12'];
    }
    foreach ($trustedProxies as $cidr) {
        if (ipInCidr($ip, $cidr)) {
            return true;
        }
    }
    return false;
}

function tourPlanLayout(array $rooms): array
{
    $byGroup = [];
    $layout = [];
    foreach ($rooms as $i => $room) {
        $key = mb_strtolower(trim((string) ($room['floor'] ?? '')), 'UTF-8') . '|' . \VuuroScan\Export\FloorGroups::batchToken($room);
        $byGroup[$key][] = $i;
        $layout[$i] = ['group' => $key, 'pose' => null];
    }
    foreach ($byGroup as $indices) {
        $subset = [];
        foreach ($indices as $i) {
            $room = $rooms[$i];
            $origin = $room['structure_origin_m'] ?? null;
            if (!is_array($origin) || count($origin) < 2 || !is_numeric($origin[0]) || !is_numeric($origin[1]) || !is_array($room['outline_m'] ?? null) || count($room['outline_m']) < 3) {
                continue 2;
            }
            $room['structure_origin_m'] = [(float) $origin[0], (float) $origin[1]];
            $subset[] = $room;
        }
        try {
            $fusion = \VuuroScan\Export\RoomFusionSolver::solve($subset);
        } catch (\Throwable $e) {
            error_log('VuuroScan tour plan layout skipped: ' . $e->getMessage());
            continue;
        }
        foreach ($indices as $k => $i) {
            $pose = $fusion['poses'][$k] ?? null;
            if (!is_array($pose) || !is_finite((float) $pose['originX']) || !is_finite((float) $pose['originZ']) || !is_finite((float) $pose['rotationRad'])) {
                continue;
            }
            $layout[$i]['pose'] = ['origin_m' => [(float) $pose['originX'], (float) $pose['originZ']], 'rotation_rad' => (float) $pose['rotationRad']];
        }
    }
    return $layout;
}

function tourOpenings(mixed $openings): array
{
    $result = [];
    foreach (is_array($openings) ? $openings : [] as $opening) {
        $category = is_array($opening) ? ($opening['category'] ?? null) : null;
        $position = is_array($opening) ? ($opening['position_m'] ?? null) : null;
        if (!in_array($category, ['door', 'window', 'opening'], true) || !is_array($position) || count($position) < 2 || !is_numeric($position[0]) || !is_numeric($position[1])) {
            continue;
        }
        $width = $opening['width_m'] ?? null;
        $result[] = [
            'category' => $category,
            'position_m' => [(float) $position[0], (float) $position[1]],
            'width_m' => is_numeric($width) && (float) $width > 0 ? (float) $width : null,
        ];
    }
    return $result;
}

function clientIp(): string
{
    $remote = $_SERVER['REMOTE_ADDR'] ?? 'unknown';
    if ($remote === 'unknown' || !isTrustedProxy($remote)) {
        return $remote;
    }
    $forwarded = $_SERVER['HTTP_X_FORWARDED_FOR'] ?? '';
    if (!is_string($forwarded) || $forwarded === '') {
        return $remote;
    }
    $client = $remote;
    foreach (array_reverse(array_map('trim', explode(',', $forwarded))) as $hop) {
        if (filter_var($hop, FILTER_VALIDATE_IP) === false) {
            break;
        }
        $client = $hop;
        if (!isTrustedProxy($hop)) {
            break;
        }
    }
    return $client;
}

function respond(int $status, array $body): void
{
    http_response_code($status);
    echo json_encode($body, JSON_PRETTY_PRINT | JSON_PRESERVE_ZERO_FRACTION | JSON_THROW_ON_ERROR);
}

function requestScheme(): string
{
    $remote = $_SERVER['REMOTE_ADDR'] ?? '';
    if (is_string($remote) && $remote !== '' && isTrustedProxy($remote)) {
        $forwarded = $_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '';
        if (is_string($forwarded) && $forwarded !== '') {
            $first = strtolower(trim(explode(',', $forwarded)[0]));
            if ($first === 'https' || $first === 'http') {
                return $first;
            }
        }
    }
    $https = $_SERVER['HTTPS'] ?? '';
    return (is_string($https) && $https !== '' && $https !== 'off') ? 'https' : 'http';
}

function publicBaseUrl(): string
{
    $configured = getenv('SCAN_SERVICE_PUBLIC_BASE_URL');
    if (is_string($configured) && $configured !== '') {
        return rtrim($configured, '/');
    }
    return requestScheme() . '://' . ($_SERVER['HTTP_HOST'] ?? 'localhost');
}

function respondError(int $status, string $errorCode, string $message, array $extra = []): void
{
    respond($status, ['error' => $errorCode, 'message' => $message, ...$extra]);
}

function require_fields(array $body, array $fields): ?array
{
    $missing = array_values(array_filter($fields, static fn ($f) => !array_key_exists($f, $body) || $body[$f] === ''));
    return $missing === [] ? null : $missing;
}

function first_not_string(array $body, array $fields): ?string
{
    foreach ($fields as $field) {
        if (array_key_exists($field, $body) && !is_string($body[$field])) {
            return $field;
        }
    }
    return null;
}

function first_too_long(array $body, array $maxLengths): ?array
{
    foreach ($maxLengths as $field => $max) {
        $value = $body[$field] ?? null;



        if (is_string($value) && mb_strlen($value, 'UTF-8') > $max) {
            return [$field, $max];
        }
    }
    return null;
}

function is_http_url(string $url): bool
{
    return (bool) preg_match('#^https?://#i', $url);
}

function presented_token(): ?string
{
    $header = $_SERVER['HTTP_X_SCAN_ACCESS_TOKEN'] ?? null;
    return is_string($header) && $header !== '' ? $header : null;
}

function presented_token_with_query_fallback(): ?string
{
    $header = presented_token();
    if ($header !== null) {
        return $header;
    }
    $query = $_GET['token'] ?? null;
    return is_string($query) && $query !== '' ? $query : null;
}

function adminAuthorized(): bool
{
    $configuredKey = getenv('SCAN_SERVICE_ADMIN_API_KEY');
    if (!is_string($configuredKey) || $configuredKey === '') {
        return false;
    }
    $presentedKey = $_SERVER['HTTP_X_ADMIN_API_KEY'] ?? '';
    return is_string($presentedKey) && $presentedKey !== '' && hash_equals($configuredKey, $presentedKey);
}

function appKeyAuthorized(): bool
{
    $configuredKey = getenv('SCAN_SERVICE_APP_KEY');
    if (!is_string($configuredKey) || trim($configuredKey) === '') {
        return true;
    }
    $presentedKey = $_SERVER['HTTP_X_SCAN_APP_KEY'] ?? '';
    return is_string($presentedKey) && $presentedKey !== '' && hash_equals(trim($configuredKey), $presentedKey);
}

const DUTCH_ENABLED = false;

function defaultExportLanguage(\VuuroScan\ServiceSettings $settings): string
{
    return DUTCH_ENABLED ? $settings->exportLanguage() : 'en';
}

function tourLanguage(\VuuroScan\ServiceSettings $settings): string
{
    if (!DUTCH_ENABLED) {
        return 'en';
    }
    $tourLang = $settings->exportLanguage();
    if (isset($_GET['lang']) && is_string($_GET['lang']) && ExportLanguage::isSupported($_GET['lang'])) {
        $tourLang = $_GET['lang'];
    }
    return $tourLang;
}

function exportLanguageFromQuery(\VuuroScan\ServiceSettings $settings): string
{
    if (!isset($_GET['lang'])) {
        return defaultExportLanguage($settings);
    }
    $lang = $_GET['lang'];
    if (!ExportLanguage::isSupported($lang)) {
        respondError(422, 'invalid_lang', "'lang' must be 'en' or 'nl' if given.");
        exit;
    }
    return DUTCH_ENABLED ? $lang : 'en';
}

function parseFloorPlanStyleFromQuery(string $automaticStyle = 'default'): FloorPlanStyle
{
    $style = $_GET['style'] ?? 'default';
    if (!in_array($style, ['default', 'funda', 'auto'], true)) {
        respondError(422, 'invalid_style', "'style' must be 'default', 'funda' or 'auto' if given.");
        exit;
    }
    if ($style === 'auto') {
        $style = $automaticStyle;
    }
    $walkPathParam = $_GET['walk_path'] ?? null;
    if ($walkPathParam !== null && !in_array((string) $walkPathParam, ['0', '1'], true)) {
        respondError(422, 'invalid_walk_path', "'walk_path' must be '0' or '1' if given.");
        exit;
    }
    $furnitureParam = $_GET['furniture'] ?? null;
    if ($furnitureParam !== null && !in_array($furnitureParam, ['all', 'none', 'fixtures'], true)) {
        $cats = array_values(array_filter(array_map('trim', explode(',', $furnitureParam))));
        foreach ($cats as $cat) {
            if (!\VuuroScan\Export\FurnitureCatalog::isKnown($cat)) {
                respondError(422, 'invalid_furniture', "'furniture' must be 'all', 'none', 'fixtures', or a comma-separated list of known categories.", ['unknown' => $cat, 'allowed' => \VuuroScan\Export\FurnitureCatalog::ALL]);
                exit;
            }
        }
    }
    $orientationParam = $_GET['orientation'] ?? null;
    if ($orientationParam !== null && !in_array($orientationParam, FloorPlanStyle::ORIENTATIONS, true)) {
        respondError(422, 'invalid_orientation', "'orientation' must be one of: as_captured, longest_horizontal.");
        exit;
    }
    $roomFillParam = $_GET['room_fill'] ?? null;
    if ($roomFillParam !== null && !in_array($roomFillParam, FloorPlanStyle::ROOM_FILLS, true)) {
        respondError(422, 'invalid_room_fill', "'room_fill' must be one of: default, white.");
        exit;
    }
    $titleParam = isset($_GET['title']) ? trim((string) $_GET['title']) : null;
    if ($titleParam !== null && mb_strlen($titleParam, 'UTF-8') > 120) {
        respondError(422, 'field_too_long', "'title' is too long. Please keep it to 120 characters or fewer.", ['field' => 'title', 'max_length' => 120]);
        exit;
    }
    return FloorPlanStyle::from($style, $walkPathParam, $furnitureParam, $orientationParam, $roomFillParam, $titleParam);
}


function attachTourMetadata(array $floorPlan, array $session, ?string $token, \VuuroScan\ServiceSettings $settings): array
{
    if (($floorPlan['rooms'] ?? []) === [] || $token === null || $token === '') {
        $floorPlan['tour'] = null;
        return $floorPlan;
    }
    $base = publicBaseUrl();
    $lang = tourLanguage($settings);
    $sessionId = (string) $session['id'];
    $viewToken = str_starts_with($token, 'view-') ? $token : ScanSessionRepository::viewTokenFromHash($sessionId, hash('sha256', $token));
    $floorPlan['tour'] = [
        'viewer_url' => $base . '/tour/' . rawurlencode($sessionId)
            . '?token=' . rawurlencode($viewToken)
            . '&lang=' . rawurlencode($lang),
        'plan_image_url' => $base . "/scan-sessions/{$sessionId}/export/floorplan.png?style=auto&lang=" . urlencode($lang) . '&unit=metric',
        'dollhouse_glb_url' => $base . "/scan-sessions/{$sessionId}/export/dollhouse.glb",
        'lidar_model' => lidarModelInfo($sessionId),
    ];
    return $floorPlan;
}

function deletionStatus(array $session, \VuuroScan\ServiceSettings $settings): array
{
    $requestedAt = (string) ($session['deletion_requested_at'] ?? '');
    $requestedTs = $requestedAt === '' ? false : strtotime($requestedAt);
    $graceDays = $settings->tenantGraceDays();
    return [
        'requested' => $requestedAt !== '',
        'deletion_requested_at' => $requestedAt,
        'purge_after' => $requestedTs === false ? '' : gmdate('c', $requestedTs + $graceDays * 86400),
        'grace_period_days' => $graceDays,
        'requests_enabled' => $settings->tenantDeletionEnabled(),
    ];
}

function purgeExpiredSessions(ScanSessionRepository $repo, \VuuroScan\ServiceSettings $settings, int $limit): int
{
    $purged = 0;
    foreach ($repo->findTenantDeletionCandidates($settings->tenantGraceDays(), $limit) as $tenantRequestedId) {
        $repo->deleteSession($tenantRequestedId);
        deleteSessionPhotoDir($tenantRequestedId);
        $purged++;
    }
    foreach ($repo->findExpiredBeyondGracePeriod($limit) as $expiredId) {
        $repo->deleteSession($expiredId);
        deleteSessionPhotoDir($expiredId);
        $purged++;
    }
    foreach ($settings->activeRetentionDays() as $purpose => $days) {
        foreach ($repo->findEarlyPurgeCandidates($purpose, $days, $limit) as $expiredId) {
            $repo->deleteSession($expiredId);
            deleteSessionPhotoDir($expiredId);
            $purged++;
        }
    }
    return $purged;
}

const ADMIN_READ_ACTIONS = ['read', 'view_access_log', 'view_client_events', 'export_png', 'export_pdf', 'export_svg', 'export_vuuroscan', 'read_photo_upload', 'compare', 'read_tour', 'view_tour_readiness', 'export_lidar_capture', 'read_test_renders', 'export_lidar_model'];
const ADMIN_WRITE_ACTIONS = ['publish_to_platform', 'upload_lidar_model', 'delete_session', 'delete_test_render'];
const ADMIN_MODEL_UPLOAD_LIMIT = 300;
const SCAN_PURPOSES = ['listing', 'check_in', 'check_out', 'renovation', 'other'];
const SCAN_STATUSES = ['created', 'captured'];
const SCAN_LIST_SORTS = ['newest', 'oldest', 'property'];

function scanListFilters(array $query): array
{
    $more = [];
    $purposeText = isset($query['purpose']) && is_string($query['purpose']) ? trim($query['purpose']) : '';
    if ($purposeText !== '') {
        $purposes = array_values(array_unique(array_filter(array_map('trim', explode(',', $purposeText)), static fn (string $item): bool => $item !== '')));
        foreach ($purposes as $purpose) {
            if (!in_array($purpose, SCAN_PURPOSES, true)) {
                return ['error' => ['invalid_purpose', 'purpose must be one or more of: ' . implode(', ', SCAN_PURPOSES) . ', separated by commas.']];
            }
        }
        $more['purposes'] = $purposes;
    }
    $sort = isset($query['sort']) && is_string($query['sort']) ? trim($query['sort']) : '';
    if ($sort !== '') {
        if (!in_array($sort, SCAN_LIST_SORTS, true)) {
            return ['error' => ['invalid_sort', 'sort must be one of: ' . implode(', ', SCAN_LIST_SORTS) . '.']];
        }
        $more['sort'] = $sort;
    }
    $status = isset($query['status']) && is_string($query['status']) ? trim($query['status']) : '';
    if ($status !== '') {
        if (!in_array($status, SCAN_STATUSES, true)) {
            return ['error' => ['invalid_status', 'status must be one of: ' . implode(', ', SCAN_STATUSES) . '.']];
        }
        $more['status'] = $status;
    }
    $occupied = isset($query['occupied']) && is_string($query['occupied']) ? trim($query['occupied']) : '';
    if ($occupied !== '') {
        if ($occupied !== 'yes' && $occupied !== 'no') {
            return ['error' => ['invalid_occupied', 'occupied must be yes or no.']];
        }
        $more['occupied'] = $occupied === 'yes';
    }
    foreach (['created_from', 'created_to'] as $field) {
        $value = isset($query[$field]) && is_string($query[$field]) ? trim($query[$field]) : '';
        if ($value === '') {
            continue;
        }
        $date = \DateTimeImmutable::createFromFormat('!Y-m-d', $value, new \DateTimeZone('UTC'));
        if ($date === false || $date->format('Y-m-d') !== $value) {
            return ['error' => ['invalid_' . $field, "$field must be a date like 2026-12-08."]];
        }
        $more[$field] = $value;
    }
    if (isset($more['created_from'], $more['created_to']) && $more['created_from'] > $more['created_to']) {
        return ['error' => ['invalid_date_range', 'created_from must be on or before created_to.']];
    }
    return ['filters' => $more];
}
const VIEW_TOKEN_ACTIONS = ['read_tour', 'read_photo_upload', 'export_png', 'export_dollhouse', 'export_lidar_model'];

function compareRequested(): bool
{
    $token = $_SERVER['HTTP_X_SCAN_COMPARE_TOKEN'] ?? '';
    return (is_string($token) && $token !== '') || trim((string) ($_GET['with'] ?? '')) !== '';
}

function resolveComparison(ScanSessionRepository $repo, array $session): ?array
{
    $withId = trim((string) ($_GET['with'] ?? ''));
    if ($withId !== '') {
        if ($withId === $session['id']) {
            respondError(422, 'compare_with_itself', 'Pick a different scan of the same unit to compare with.');
            return null;
        }
        $other = $repo->find($withId);
    } else {
        $counterpartPurpose = match ((string) $session['purpose']) {
            'check_out' => 'check_in',
            'check_in' => 'check_out',
            default => null,
        };
        if ($counterpartPurpose === null) {
            respondError(422, 'compare_needs_with', 'Only check-in and check-out scans have a default comparison. Add ?with=<scan id> to compare this scan with another scan of the same unit.');
            return null;
        }
        $other = $repo->findLatestForUnit((string) $session['property_id'], (string) $session['unit_id'], (string) $session['organisation_id'], $counterpartPurpose, (string) $session['id']);
        if ($other === null) {
            $purposeLabel = $counterpartPurpose === 'check_in' ? 'check-in' : 'check-out';
            respondError(404, 'no_scan_to_compare', "There is no {$purposeLabel} scan of this unit to compare with yet.");
            return null;
        }
    }

    $compareToken = $_SERVER['HTTP_X_SCAN_COMPARE_TOKEN'] ?? '';
    $isAdmin = adminAuthorized();
    $granted = $other !== null && ($isAdmin || (is_string($compareToken) && $repo->tokenMatches($other, $compareToken) && !$repo->isTokenExpired($other)));
    if (!$granted) {
        if ($other !== null) {
            if (rateLimited($repo, $other['id'] . ':denied_auth', 20, 300)) {
                return null;
            }
            $repo->logAccess($other['id'], 'compare', 'denied');
        } elseif (rateLimited($repo, clientIp() . ':session_not_found', 30, 300)) {
            return null;
        }
        respondError(401, 'invalid_or_missing_compare_token', "Comparing two scans needs a valid access token for both. Send the other scan's token in the X-Scan-Compare-Token header.");
        return null;
    }
    foreach (['property_id', 'unit_id', 'organisation_id'] as $identityField) {
        if ((string) $other[$identityField] !== (string) $session[$identityField]) {
            respondError(403, 'not_same_unit', 'Only scans of the same property, unit and organisation can be compared.');
            return null;
        }
    }
    $repo->logAccess($other['id'], 'compare', $isAdmin ? 'granted_admin_read' : 'granted');

    [$earlier, $later] = $repo->createdBefore($other, $session) ? [$other, $session] : [$session, $other];
    $earlierPlan = $repo->findFloorPlan($earlier['id']);
    $laterPlan = $repo->findFloorPlan($later['id']);
    if ($earlierPlan === null || $laterPlan === null) {
        respondError(404, 'no_floor_plan_yet', 'Both scans need at least one captured room before they can be compared.');
        return null;
    }
    return [$earlier, $later, $earlierPlan, $laterPlan];
}

function comparisonScanSummary(array $session, array $floorPlan): array
{
    return [
        'id' => $session['id'],
        'purpose' => $session['purpose'],
        'created_at' => $session['created_at'],
        'captured_at' => $floorPlan['captured_at'] ?? null,
    ];
}

function refusePhoneModelOverComputerModel(ScanSessionRepository $repo, array $session): bool
{
    if (adminAuthorized() || !autoBuildModelDone(__DIR__ . '/../data', $session['id'])) {
        return false;
    }
    $repo->logAccess($session['id'], 'upload_lidar_model', 'rejected_computer_model_kept');
    respondError(409, 'computer_model_kept', "This scan's 3D walkthrough was already built on the computer from all its photos, which is sharper than the model built on the phone, so the phone's model was not sent. The web tour keeps the computer's walkthrough.");
    return true;
}

function authorizeSession(ScanSessionRepository $repo, string $sessionId, string $action, bool $allowQueryToken = false): ?array
{
    $session = $repo->find($sessionId);
    $token = ($allowQueryToken ? presented_token_with_query_fallback() : presented_token()) ?? '';

    $adminAllowedActions = array_merge(ADMIN_READ_ACTIONS, ADMIN_WRITE_ACTIONS);
    if ($session !== null && adminAuthorized() && in_array($action, $adminAllowedActions, true)) {
        $isWrite = in_array($action, ADMIN_WRITE_ACTIONS, true);
        $isModelUpload = $action === 'upload_lidar_model';
        $bucket = $isModelUpload ? 'admin_model_upload' : ($isWrite ? 'admin_session_write' : 'admin_session_read');
        $bucketLimit = $isModelUpload ? ADMIN_MODEL_UPLOAD_LIMIT : ($isWrite ? 30 : 120);
        if (rateLimited($repo, clientIp() . ':' . $bucket, $bucketLimit, 300)) {
            return null;
        }
        $outcome = $isWrite ? 'granted_admin_write' : 'granted_admin_read';
        $repo->logAccess($session['id'], $action, $outcome);
        return $session;
    }

    $viaViewToken = false;
    if ($session !== null) {
        $granted = $repo->tokenMatches($session, $token);
        if (!$granted && in_array($action, VIEW_TOKEN_ACTIONS, true) && $repo->viewTokenMatches($session, $token)) {
            $granted = true;
            $viaViewToken = true;
        }
    } else {
        hash_equals('00000000-0000-0000-0000-000000000000', $token);
        $granted = false;
    }

    if ($session !== null && !$granted) {
        if (rateLimited($repo, $session['id'] . ':denied_auth', 20, 300)) {
            return null;
        }
    } elseif ($session === null) {
        if (rateLimited($repo, clientIp() . ':session_not_found', 30, 300)) {
            return null;
        }
    }

    if ($session !== null && !($granted && $action === 'upload_photo')) {
        $repo->logAccess($session['id'], $action, $granted ? ($viaViewToken ? 'granted_view' : 'granted') : 'denied');
    }

    if (!$granted) {
        respondError(401, 'invalid_or_missing_access_token', 'This request needs a valid access token. Include the X-Scan-Access-Token header you were given when the session was created.');
        return null;
    }

    if ($repo->isTokenExpired($session)) {

        if ($action === 'rotate_token' && !$repo->isBeyondRotateGracePeriod($session)) {
            $repo->logAccess($session['id'], $action, 'granted_grace_rotation');
            return $session;
        }
        $repo->logAccess($session['id'], $action, 'expired');
        $graceDays = (int) round(ScanSessionRepository::ROTATE_GRACE_PERIOD_SECONDS / 86400);
        respondError(
            401,
            'token_expired',
            $action === 'rotate_token'
                ? "This token expired more than {$graceDays} days ago, past the rotation grace period. There is no recovery path once that window closes. A new session is needed."
                : "Your access token has expired. Call POST /scan-sessions/{id}/rotate-token with your current token within {$graceDays} days of expiry to get a new one."
        );
        return null;
    }

    return $session;
}

$db = Database::connect();
$repo = new ScanSessionRepository($db);
$settings = new \VuuroScan\ServiceSettings($db);

$method = $_SERVER['REQUEST_METHOD'];
$path = rtrim(parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH), '/');

$rawRequestBody = '';
if ($method === 'POST') {
    $postBodyReadMax = (int) (getenv('SCAN_SERVICE_RATE_LIMIT_POST_BODY_READ_MAX') ?: 500);
    $postBodyReadWindowSeconds = (int) (getenv('SCAN_SERVICE_RATE_LIMIT_POST_BODY_READ_WINDOW_SECONDS') ?: 300);
    if (rateLimited($repo, clientIp() . ':post_body_read', $postBodyReadMax, $postBodyReadWindowSeconds)) {
        return;
    }

    $contentType = $_SERVER['CONTENT_TYPE'] ?? '';
    $isMultipart = is_string($contentType) && stripos($contentType, 'multipart/form-data') === 0;

    $declaredLength = $_SERVER['CONTENT_LENGTH'] ?? null;
    if (!$isMultipart && is_string($declaredLength) && ctype_digit($declaredLength) && (int) $declaredLength > MAX_REQUEST_BODY_BYTES) {
        $maxMb = round(MAX_REQUEST_BODY_BYTES / (1024 * 1024), 1);
        respondError(413, 'payload_too_large', "This request is larger than the {$maxMb}MB limit. If this is a real capture, check for an unexpectedly large field rather than retrying as-is.", ['max_bytes' => MAX_REQUEST_BODY_BYTES]);
        return;
    }

    $rawRequestBody = file_get_contents('php://input', false, null, 0, MAX_REQUEST_BODY_BYTES + 1);
    if ($rawRequestBody === false) {
        $rawRequestBody = '';
    }
    if (strlen($rawRequestBody) > MAX_REQUEST_BODY_BYTES) {
        $maxMb = round(MAX_REQUEST_BODY_BYTES / (1024 * 1024), 1);
        respondError(413, 'payload_too_large', "This request is larger than the {$maxMb}MB limit. If this is a real capture, check for an unexpectedly large field rather than retrying as-is.", ['max_bytes' => MAX_REQUEST_BODY_BYTES]);
        return;
    }
}


const TOUR_MODULE_IMPORT = '#(\bfrom\s*|\bimport\s*\(?\s*)([\'"])(\.{1,2}/[A-Za-z0-9_./-]+\.js)\2#';

function tourModuleFile(string $fileDir, string $specifier, string $tourDir): ?string
{
    $file = realpath($fileDir . DIRECTORY_SEPARATOR . $specifier);
    if ($file === false || !str_starts_with($file, $tourDir . DIRECTORY_SEPARATOR) || !is_file($file)) {
        return null;
    }
    return $file;
}

function tourAssetHash(string $file, string $tourDir, array $visiting = []): ?string
{
    static $known = [];
    if (isset($known[$file])) {
        return $known[$file];
    }
    $code = file_get_contents($file);
    if (!is_string($code)) {
        return null;
    }
    $parts = [md5($code)];
    if (strtolower((string) pathinfo($file, PATHINFO_EXTENSION)) === 'js') {
        $visiting[$file] = true;
        preg_match_all(TOUR_MODULE_IMPORT, $code, $matches);
        foreach (array_unique($matches[3]) as $specifier) {
            $child = tourModuleFile(dirname($file), $specifier, $tourDir);
            if ($child !== null && !isset($visiting[$child])) {
                $parts[] = tourAssetHash($child, $tourDir, $visiting) ?? '';
            }
        }
    }
    $hash = substr(count($parts) === 1 ? $parts[0] : md5(implode(':', $parts)), 0, 12);
    $known[$file] = $hash;
    return $hash;
}

function versionModuleImports(string $code, string $fileDir, string $tourDir): string
{
    return (string) preg_replace_callback(
        TOUR_MODULE_IMPORT,
        static function (array $match) use ($fileDir, $tourDir): string {
            $file = tourModuleFile($fileDir, $match[3], $tourDir);
            $hash = $file === null ? null : tourAssetHash($file, $tourDir);
            return $hash === null ? $match[0] : $match[1] . $match[2] . $match[3] . '?v=' . $hash . $match[2];
        },
        $code
    );
}

function versionTourAssets(string $html, string $tourDir): string
{
    return (string) preg_replace_callback(
        '#(src|href)="/tour/([A-Za-z0-9_./-]+\.(?:js|css))"#',
        static function (array $match) use ($tourDir): string {
            $file = realpath($tourDir . DIRECTORY_SEPARATOR . $match[2]);
            $hash = $file !== false && is_file($file) ? tourAssetHash($file, $tourDir) : null;
            if ($hash === null) {
                return $match[0];
            }
            return $match[1] . '="/tour/' . $match[2] . '?v=' . $hash . '"';
        },
        $html
    );
}

if ($method === 'GET' && ($path === '/tour' || str_starts_with($path, '/tour/'))) {
    $tourDir = realpath(__DIR__ . '/tour');
    if ($tourDir === false || !is_dir($tourDir)) {
        http_response_code(404);
        header('Content-Type: text/plain; charset=utf-8');
        echo 'Tour viewer is not installed on this server.';
        return;
    }
    $relative = $path === '/tour' ? '' : substr($path, strlen('/tour/'));
    $extension = $relative === '' ? '' : strtolower((string) pathinfo($relative, PATHINFO_EXTENSION));
    if ($extension !== '') {
        $target = realpath($tourDir . DIRECTORY_SEPARATOR . $relative);
        if ($target === false || !str_starts_with($target, $tourDir . DIRECTORY_SEPARATOR) || !is_file($target)) {
            http_response_code(404);
            header('Content-Type: text/plain; charset=utf-8');
            echo 'Tour asset not found.';
            return;
        }
        $mimeMap = [
            'html' => 'text/html; charset=utf-8',
            'js' => 'application/javascript; charset=utf-8',
            'css' => 'text/css; charset=utf-8',
            'svg' => 'image/svg+xml',
            'png' => 'image/png',
            'jpg' => 'image/jpeg',
            'jpeg' => 'image/jpeg',
            'ico' => 'image/x-icon',
            'json' => 'application/json; charset=utf-8',
            'wasm' => 'application/wasm',
        ];
        header('Content-Type: ' . ($mimeMap[$extension] ?? 'application/octet-stream'));
        $versioned = isset($_GET['v']) && is_string($_GET['v']) && preg_match('/^[0-9a-f]{12}$/', $_GET['v']) === 1;
        header('Cache-Control: ' . ($versioned ? 'public, max-age=31536000, immutable' : 'public, max-age=300'));
        if ($relative === 'vendor/three/basis/ktx2_worker.js') {
            header("Content-Security-Policy: default-src 'none'; script-src 'self' 'unsafe-eval' 'wasm-unsafe-eval'; connect-src 'self';");
        }
        if ($extension === 'html') {
            header("Content-Security-Policy: default-src 'self'; script-src 'self'; worker-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; connect-src 'self' blob:; object-src 'none'; base-uri 'none';");
        }
        if ($extension === 'js') {
            $code = file_get_contents($target);
            if (is_string($code) && preg_match('#\b(?:from|import)\s*\(?\s*[\'"]\.{1,2}/#', $code) === 1) {
                echo versionModuleImports($code, dirname($target), $tourDir);
                return;
            }
        }
        readfile($target);
        return;
    }
    $indexFile = $tourDir . DIRECTORY_SEPARATOR . 'index.html';
    if (!is_file($indexFile)) {
        http_response_code(404);
        header('Content-Type: text/plain; charset=utf-8');
        echo 'Tour viewer is not installed on this server.';
        return;
    }
    header('Content-Type: text/html; charset=utf-8');
    header('Cache-Control: no-store');
    header("Content-Security-Policy: default-src 'self'; script-src 'self'; worker-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; connect-src 'self' blob:; object-src 'none'; base-uri 'none';");
    $tourLang = tourLanguage($settings);
    $shellHtml = versionTourAssets((string) @file_get_contents($indexFile), $tourDir);
    $shellHtml = preg_replace(
        '#<body(\s[^>]*)?>#',
        '<body$1 data-tour-lang="' . htmlspecialchars($tourLang, ENT_QUOTES, 'UTF-8') . '">',
        $shellHtml,
        1
    );
    echo $shellHtml;
    return;
}

if ($method === 'POST' && $path === '/scan-sessions') {
    if (!appKeyAuthorized()) {
        if (rateLimited($repo, clientIp() . ':denied_app_key', 20, 300)) {
            return;
        }
        respondError(401, 'invalid_or_missing_app_key', "This app isn't allowed to start scans on this Scan Service. Update Vuuro Scan to the latest version, or check that the app points at the right server.");
        return;
    }
    $createSessionMax = (int) (getenv('SCAN_SERVICE_RATE_LIMIT_CREATE_SESSION_MAX') ?: 60);
    $createSessionWindowSeconds = (int) (getenv('SCAN_SERVICE_RATE_LIMIT_CREATE_SESSION_WINDOW_SECONDS') ?: 600);
    if (rateLimited($repo, clientIp() . ':create_session', $createSessionMax, $createSessionWindowSeconds)) {
        return;
    }

    $body = json_body($rawRequestBody);
    foreach (['property_id', 'unit_id', 'organisation_id'] as $identityField) {
        if (is_string($body[$identityField] ?? null)) {
            $body[$identityField] = trim($body[$identityField]);
        }
    }
    foreach (['unit_id', 'organisation_id'] as $optionalField) {
        if (!array_key_exists($optionalField, $body) || $body[$optionalField] === null) {
            $body[$optionalField] = '';
        }
    }
    $missing = require_fields($body, ['property_id', 'purpose', 'occupied']);
    if ($missing !== null) {
        $fieldList = implode(', ', $missing);
        respondError(422, 'missing_required_fields', "Please provide the following before starting a scan: $fieldList.", ['fields' => $missing]);
        return;
    }
    $notString = first_not_string($body, ['property_id', 'unit_id', 'organisation_id']);
    if ($notString !== null) {
        respondError(422, 'field_must_be_string', "'$notString' must be a plain string.", ['field' => $notString]);
        return;
    }
    $tooLong = first_too_long($body, ['property_id' => 200, 'unit_id' => 200, 'organisation_id' => 200]);
    if ($tooLong !== null) {
        [$tooLongField, $tooLongMax] = $tooLong;
        respondError(422, 'field_too_long', "'$tooLongField' is too long. Please keep it to $tooLongMax characters or fewer.", ['field' => $tooLongField, 'max_length' => $tooLongMax]);
        return;
    }
    $validPurposes = SCAN_PURPOSES;
    if (!in_array($body['purpose'], $validPurposes, true)) {
        respondError(422, 'invalid_purpose', 'Please choose a valid purpose for this scan: listing, check_in, check_out, renovation, or other.', ['allowed' => $validPurposes]);
        return;
    }
    if (!is_bool($body['occupied'])) {
        respondError(422, 'occupied_must_be_boolean', "Please specify whether the unit is currently occupied (true or false). 'occupied' isn't optional, so a scan can't accidentally skip the consent check that depends on it.");
        return;
    }
    $consentObtained = $body['consent_obtained'] ?? false;
    if (!is_bool($consentObtained)) {
        respondError(422, 'consent_obtained_must_be_boolean', "Please specify 'consent_obtained' as true or false.");
        return;
    }
    if ($body['occupied'] === true && $consentObtained !== true) {
        respondError(403, 'consent_required', 'This unit is marked occupied, so tenant consent must be recorded (consent_obtained: true) before a scan session can be created.');
        return;
    }

    $tokenTtlSeconds = $body['access_token_ttl_seconds'] ?? ScanSessionRepository::DEFAULT_TOKEN_TTL_SECONDS;
    if (!is_int($tokenTtlSeconds) || $tokenTtlSeconds < ScanSessionRepository::MIN_TOKEN_TTL_SECONDS || $tokenTtlSeconds > ScanSessionRepository::MAX_TOKEN_TTL_SECONDS) {
        respondError(
            422,
            'invalid_access_token_ttl_seconds',
            'access_token_ttl_seconds must be between ' . ScanSessionRepository::MIN_TOKEN_TTL_SECONDS . ' and ' . ScanSessionRepository::MAX_TOKEN_TTL_SECONDS . ' seconds. Omit it entirely to use the default.',
            ['min' => ScanSessionRepository::MIN_TOKEN_TTL_SECONDS, 'max' => ScanSessionRepository::MAX_TOKEN_TTL_SECONDS]
        );
        return;
    }

    $defaultFloor = '';
    if (array_key_exists('floor', $body) && $body['floor'] !== null) {
        if (!is_string($body['floor'])) {
            respondError(422, 'field_must_be_string', "'floor' must be a plain string.", ['field' => 'floor']);
            return;
        }
        $trimmed = trim($body['floor']);
        if (mb_strlen($trimmed, 'UTF-8') > 60) {
            respondError(422, 'field_too_long', "'floor' is too long. Please keep it to 60 characters or fewer.", ['field' => 'floor', 'max_length' => 60]);
            return;
        }
        if (preg_match('/[\x00-\x1f\x7f]/', $trimmed) === 1) {
            respondError(422, 'invalid_floor', "'floor' must not contain control characters.");
            return;
        }
        $defaultFloor = $trimmed;
    }

    $session = $repo->create(
        $body['property_id'],
        $body['unit_id'],
        $body['organisation_id'],
        $body['purpose'],
        $body['occupied'],
        $consentObtained,
        $tokenTtlSeconds,
        $defaultFloor
    );

    backupDatabaseIfDue($db);

    if ($repo->lastInsertRowId() % 10 === 0) {
        purgeExpiredSessions($repo, $settings, 20);
    }
    respond(201, [
        ...$session,
        'occupied' => (bool) $session['occupied'],
        'consent_obtained' => (bool) $session['consent_obtained'],
        'default_floor' => $session['default_floor'] ?? '',
    ]);
    return;
}

if ($method === 'POST' && $path === '/scan-sessions/activity') {
    if (rateLimited($repo, clientIp() . ':activity', 30, 60)) {
        return;
    }

    $body = json_body($rawRequestBody);
    $entries = $body['sessions'] ?? null;
    if (!is_array($entries) || !array_is_list($entries)) {
        respondError(422, 'missing_sessions', "Please include a 'sessions' array of {id, token} entries.");
        return;
    }
    if (count($entries) > 100) {
        respondError(422, 'too_many_sessions', 'At most 100 sessions can be checked at once.');
        return;
    }

    $results = [];
    foreach ($entries as $entry) {
        if (!is_array($entry)) {
            continue;
        }
        $id = $entry['id'] ?? null;
        $token = $entry['token'] ?? null;
        if (!is_string($id) || $id === '' || !is_string($token) || $token === '') {
            continue;
        }
        $session = $repo->find($id);
        if ($session === null || !$repo->tokenMatches($session, $token) || $repo->isTokenExpired($session)) {
            continue;
        }
        $floorPlan = $repo->findFloorPlan($id);
        if ($floorPlan === null || !is_string($floorPlan['captured_at'] ?? null)) {
            continue;
        }
        $results[] = [
            'id' => $id,
            'captured_at' => $floorPlan['captured_at'],
            'rooms' => array_map(static fn (array $room): array => [
                'label' => (string) ($room['label'] ?? ''),
                'floor' => $room['floor'] ?? null,
                'floor_area_m2' => (float) ($room['floor_area_m2'] ?? 0),
                'room_type' => $room['room_type'] ?? null,
            ], array_values(array_filter($floorPlan['rooms'] ?? [], 'is_array'))),
        ];
    }

    respond(200, ['sessions' => $results]);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/note-only$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'mark_note_only');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':mark_note_only', 5, 300)) {
        return;
    }
    $floorPlan = $repo->createNoteOnlyFloorPlan($session['id']);
    respond(200, $floorPlan);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/request-deletion$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'request_deletion');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':request_deletion', 3, 3600)) {
        return;
    }
    if (!$settings->tenantDeletionEnabled()) {
        respondError(403, 'tenant_deletion_disabled', 'Deletion requests are switched off for this Scan Service. Ask the property manager to delete this scan instead.');
        return;
    }
    respond(200, deletionStatus($repo->requestDeletion($session['id']), $settings));
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/deletion-request$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'read_deletion_request');
    if ($session === null) {
        return;
    }
    respond(200, deletionStatus($session, $settings));
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/cancel-deletion$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'cancel_deletion');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':cancel_deletion', 5, 3600)) {
        return;
    }
    respond(200, deletionStatus($repo->cancelDeletion($session['id']), $settings));
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/default-floor$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'set_default_floor');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':set_default_floor', 30, 300)) {
        return;
    }

    $body = json_body($rawRequestBody);
    if (!array_key_exists('floor', $body)) {
        respondError(422, 'missing_required_fields', "Please include a 'floor' field (empty string clears it).", ['fields' => ['floor']]);
        return;
    }
    if ($body['floor'] !== null && !is_string($body['floor'])) {
        respondError(422, 'field_must_be_string', "'floor' must be a plain string or null.", ['field' => 'floor']);
        return;
    }
    $floor = is_string($body['floor']) ? trim($body['floor']) : '';
    if (mb_strlen($floor, 'UTF-8') > 60) {
        respondError(422, 'field_too_long', "'floor' is too long. Please keep it to 60 characters or fewer.", ['field' => 'floor', 'max_length' => 60]);
        return;
    }
    if (preg_match('/[\x00-\x1f\x7f]/', $floor) === 1) {
        respondError(422, 'invalid_floor', "'floor' must not contain control characters.");
        return;
    }

    $updated = $repo->setDefaultFloor($session['id'], $floor);
    respond(200, [
        'id' => $updated['id'],
        'default_floor' => $updated['default_floor'] ?? '',
    ]);
    return;
}

if ($method === 'GET' && $path === '/scan-sessions') {
    if (!adminAuthorized()) {
        if (rateLimited($repo, clientIp() . ':denied_admin_auth:list_sessions', 20, 300)) {
            return;
        }
        respondError(401, 'invalid_or_missing_admin_api_key', 'This request needs a valid admin key. Include the X-Admin-Api-Key header, and set SCAN_SERVICE_ADMIN_API_KEY on the server to enable this endpoint at all.');
        return;
    }
    $adminListKeyHash = substr(hash('sha256', (string) ($_SERVER['HTTP_X_ADMIN_API_KEY'] ?? '')), 0, 16);
    if (rateLimited($repo, 'list_sessions:' . $adminListKeyHash, 60, 300)) {
        return;
    }

    $propertyId = isset($_GET['property_id']) && is_string($_GET['property_id']) && $_GET['property_id'] !== '' ? $_GET['property_id'] : null;
    $unitId = isset($_GET['unit_id']) && is_string($_GET['unit_id']) && $_GET['unit_id'] !== '' ? $_GET['unit_id'] : null;
    $organisationId = isset($_GET['organisation_id']) && is_string($_GET['organisation_id']) && $_GET['organisation_id'] !== '' ? $_GET['organisation_id'] : null;
    $pageSize = isset($_GET['limit']) && is_string($_GET['limit']) && in_array($_GET['limit'], ['25', '50', '100'], true) ? (int) $_GET['limit'] : 100;
    $offset = isset($_GET['offset']) && is_string($_GET['offset']) && ctype_digit($_GET['offset']) ? min((int) $_GET['offset'], 1000000) : 0;
    $listFilters = scanListFilters($_GET);
    if (isset($listFilters['error'])) {
        respondError(422, $listFilters['error'][0], $listFilters['error'][1]);
        return;
    }
    $rows = $repo->findByFilters($propertyId, $unitId, $organisationId, $pageSize + 1, $offset, $listFilters['filters']);
    respond(200, [
        'sessions' => array_slice($rows, 0, $pageSize),
        'has_more' => count($rows) > $pageSize,
        'total' => $repo->countByFilters($propertyId, $unitId, $organisationId, $listFilters['filters']),
        'offset' => $offset,
        'limit' => $pageSize,
    ]);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/rotate-token$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'rotate_token');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':rotate_token', 10, 300)) {
        return;
    }

    $body = json_body($rawRequestBody);
    $tokenTtlSeconds = $body['access_token_ttl_seconds'] ?? ScanSessionRepository::DEFAULT_TOKEN_TTL_SECONDS;
    if (!is_int($tokenTtlSeconds) || $tokenTtlSeconds < ScanSessionRepository::MIN_TOKEN_TTL_SECONDS || $tokenTtlSeconds > ScanSessionRepository::MAX_TOKEN_TTL_SECONDS) {
        respondError(
            422,
            'invalid_access_token_ttl_seconds',
            'access_token_ttl_seconds must be between ' . ScanSessionRepository::MIN_TOKEN_TTL_SECONDS . ' and ' . ScanSessionRepository::MAX_TOKEN_TTL_SECONDS . ' seconds. Omit it entirely to use the default.',
            ['min' => ScanSessionRepository::MIN_TOKEN_TTL_SECONDS, 'max' => ScanSessionRepository::MAX_TOKEN_TTL_SECONDS]
        );
        return;
    }

    $updated = $repo->rotateToken($session['id'], $tokenTtlSeconds);
    respond(200, [
        'id' => $updated['id'],
        'access_token' => $updated['access_token'],
        'expires_at' => $updated['expires_at'],
    ]);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/capture$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'capture');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':capture', 60, 300)) {
        return;
    }

    $body = json_body($rawRequestBody);
    $idempotencyKey = $_SERVER['HTTP_IDEMPOTENCY_KEY'] ?? null;
    $holdsIdempotencyClaim = false;
    if (is_string($idempotencyKey) && $idempotencyKey !== '') {
        if (mb_strlen($idempotencyKey, 'UTF-8') > 200) {
            respondError(422, 'idempotency_key_too_long', "The Idempotency-Key header is too long. Please keep it to 200 characters or fewer.", ['max_length' => 200]);
            return;
        }

        $fingerprint = idempotencyFingerprint($body);

        $existingFingerprint = $repo->idempotencyKeyFingerprint($session['id'], $idempotencyKey);
        if ($existingFingerprint !== null && $existingFingerprint !== $fingerprint) {
            respondError(
                409,
                'idempotency_key_reused',
                'This Idempotency-Key was already used for a different capture on this session. Idempotency-Keys must be unique per distinct request. Use a new key for a new capture.'
            );
            return;
        }

        $cached = $repo->findIdempotentResponse($session['id'], $idempotencyKey);
        if ($cached !== null) {
            respond(200, $cached);
            return;
        }

        $holdsIdempotencyClaim = $repo->claimIdempotencyKey($session['id'], $idempotencyKey, $fingerprint);
        if (!$holdsIdempotencyClaim) {
            $result = pollForIdempotentResponse($repo, $session['id'], $idempotencyKey);
            if ($result !== null) {
                respond(200, $result);
            } else {
                respondError(
                    409,
                    'capture_in_progress',
                    'Another request with this Idempotency-Key is still being processed for this session. Please retry shortly.'
                );
            }
            return;
        }
    }

    if (empty($body['raw_capture']) || !is_array($body['raw_capture'])) {

        if ($holdsIdempotencyClaim) {
            $repo->releaseIdempotencyKey($session['id'], $idempotencyKey);
        }
        respondError(422, 'missing_raw_capture', "Please include a 'raw_capture' field with the RoomPlan capture data for this room.");
        return;
    }

    if (array_key_exists('capture_provider', $body) && !is_string($body['capture_provider'])) {
        if ($holdsIdempotencyClaim) {
            $repo->releaseIdempotencyKey($session['id'], $idempotencyKey);
        }
        respondError(422, 'field_must_be_string', "'capture_provider' must be a plain string.", ['field' => 'capture_provider']);
        return;
    }

    $tooLongCaptureProvider = first_too_long($body, ['capture_provider' => 200]);
    if ($tooLongCaptureProvider !== null) {
        if ($holdsIdempotencyClaim) {
            $repo->releaseIdempotencyKey($session['id'], $idempotencyKey);
        }
        respondError(422, 'field_too_long', "'capture_provider' is too long. Please keep it to 200 characters or fewer.", ['field' => 'capture_provider', 'max_length' => 200]);
        return;
    }

    if (array_key_exists('capture_location', $body) && $body['capture_location'] !== null) {
        $loc = $body['capture_location'];
        $locValid = is_array($loc)
            && isset($loc['lat'], $loc['lon'], $loc['accuracy_m'])
            && (is_int($loc['lat']) || is_float($loc['lat'])) && is_finite((float) $loc['lat']) && abs((float) $loc['lat']) <= 90
            && (is_int($loc['lon']) || is_float($loc['lon'])) && is_finite((float) $loc['lon']) && abs((float) $loc['lon']) <= 180
            && (is_int($loc['accuracy_m']) || is_float($loc['accuracy_m'])) && is_finite((float) $loc['accuracy_m']) && (float) $loc['accuracy_m'] >= 0
            && (!isset($loc['captured_at']) || is_string($loc['captured_at']));
        if (!$locValid) {
            if ($holdsIdempotencyClaim) {
                $repo->releaseIdempotencyKey($session['id'], $idempotencyKey);
            }
            respondError(422, 'invalid_capture_location', "'capture_location', when present, needs numeric lat (-90..90), lon (-180..180), and accuracy_m (>=0).", ['field' => 'capture_location']);
            return;
        }
    }

    $floorForThisCapture = null;
    if (array_key_exists('floor', $body) && $body['floor'] !== null) {
        if (!is_string($body['floor'])) {
            if ($holdsIdempotencyClaim) {
                $repo->releaseIdempotencyKey($session['id'], $idempotencyKey);
            }
            respondError(422, 'field_must_be_string', "'floor' must be a plain string.", ['field' => 'floor']);
            return;
        }
        $trimmedFloor = trim($body['floor']);
        if (mb_strlen($trimmedFloor, 'UTF-8') > 60) {
            if ($holdsIdempotencyClaim) {
                $repo->releaseIdempotencyKey($session['id'], $idempotencyKey);
            }
            respondError(422, 'field_too_long', "'floor' is too long. Please keep it to 60 characters or fewer.", ['field' => 'floor', 'max_length' => 60]);
            return;
        }
        if (preg_match('/[\x00-\x1f\x7f]/', $trimmedFloor) === 1) {
            if ($holdsIdempotencyClaim) {
                $repo->releaseIdempotencyKey($session['id'], $idempotencyKey);
            }
            respondError(422, 'invalid_floor', "'floor' must not contain control characters.");
            return;
        }
        $floorForThisCapture = $trimmedFloor === '' ? null : $trimmedFloor;
    } else {
        $sessionDefault = trim((string) ($session['default_floor'] ?? ''));
        $floorForThisCapture = $sessionDefault === '' ? null : $sessionDefault;
    }

    if ($floorForThisCapture === null) {
        if ($holdsIdempotencyClaim) {
            $repo->releaseIdempotencyKey($session['id'], $idempotencyKey);
        }
        respondError(422, 'floor_required', "Every room needs a floor. Set a default floor for this session first, or include a non-empty 'floor' on this capture.");
        return;
    }

    $adapter = new RoomPlanSimulatorAdapter();
    try {
        $roomIndexOffset = $repo->roomCount($session['id']);
        $capturedFloorPlan = $adapter->adapt($body['raw_capture'], [
            'scan_session_id' => $session['id'],
            'property_id' => $session['property_id'],
            'unit_id' => $session['unit_id'],
            'organisation_id' => $session['organisation_id'],
            'purpose' => $session['purpose'],
            'capture_provider' => $body['capture_provider'] ?? 'roomplan',
            'capture_location' => $body['capture_location'] ?? null,
            'floor' => $floorForThisCapture,
        ], $roomIndexOffset);
        $openingWarning = RoomPlanSimulatorAdapter::openingWarning($body['raw_capture'], $capturedFloorPlan);
        if ($openingWarning !== null) {
            error_log("VuuroScan WARNING session {$session['id']}: $openingWarning");
        }
    } catch (\InvalidArgumentException $e) {
        if ($holdsIdempotencyClaim) {
            $repo->releaseIdempotencyKey($session['id'], $idempotencyKey);
        }
        respondError(422, 'unprocessable_capture', "This capture couldn't be processed: " . $e->getMessage() . ' Please rescan this room.');
        return;
    } catch (\Throwable $e) {
        if ($holdsIdempotencyClaim) {
            $repo->releaseIdempotencyKey($session['id'], $idempotencyKey);
        }
        error_log("VuuroScan " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
        respondError(500, 'internal_error', "Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.");
        return;
    }
    try {
        if (RoomPlanSimulatorAdapter::replacesRoomId($body['raw_capture']) !== null) {
            $floorPlan = $repo->replaceRoomInPlace($session['id'], $capturedFloorPlan['rooms'][0], (string) $capturedFloorPlan['captured_at']);
        } else {
            $floorPlan = $repo->appendCapture($session['id'], $capturedFloorPlan);
        }
        $repo->markCaptured($session['id']);
    } catch (\VuuroScan\UnknownRoomException $e) {
        if ($holdsIdempotencyClaim) {
            $repo->releaseIdempotencyKey($session['id'], $idempotencyKey);
        }
        respondError(422, 'unknown_room_id', 'The room this scan should replace no longer exists on this session.');
        return;
    } catch (\InvalidArgumentException $e) {
        if ($holdsIdempotencyClaim) {
            $repo->releaseIdempotencyKey($session['id'], $idempotencyKey);
        }
        if ($e->getMessage() !== 'replace_floor_mismatch') {
            throw $e;
        }
        respondError(409, 'replace_floor_mismatch', 'A room can only be replaced by a scan on the same floor.');
        return;
    } catch (\OverflowException $e) {
        if ($holdsIdempotencyClaim) {
            $repo->releaseIdempotencyKey($session['id'], $idempotencyKey);
        }
        respondError(422, 'too_many_rooms', $e->getMessage() . ' Start a new scan session to continue capturing rooms.');
        return;
    } catch (\RuntimeException $e) {
        if ($holdsIdempotencyClaim) {
            $repo->releaseIdempotencyKey($session['id'], $idempotencyKey);
        }
        if (str_contains($e->getMessage(), 'room_id(s) already present')) {
            respondError(409, 'room_id_conflict', 'One or more room IDs in this capture already exist on this session. Regenerate the room_id(s) and retry.', ['retry_after_ms' => 250]);
            return;
        }
        throw $e;
    } catch (\Throwable $e) {
        if ($holdsIdempotencyClaim) {
            $repo->releaseIdempotencyKey($session['id'], $idempotencyKey);
        }
        throw $e;
    }
    saveRawCapture($session['id'], $capturedFloorPlan['rooms'], $body['raw_capture']);
    $floorPlan = attachTourMetadata($floorPlan, $session, presented_token(), $settings);
    if ($holdsIdempotencyClaim) {
        $repo->completeIdempotencyKey($session['id'], $idempotencyKey, $floorPlan);
    }
    respond(200, $floorPlan);
    if (lidarCaptureStore()->zipPath($session['id']) !== null) {
        finishDepthFitInBackground();
        refitRoomsFromDepth($repo, $session['id']);
    }
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/rooms$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'replace_rooms');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':replace_rooms', 20, 300)) {
        return;
    }

    $body = json_body($rawRequestBody);
    if (empty($body['captures']) || !is_array($body['captures']) || !array_is_list($body['captures'])) {
        respondError(422, 'missing_captures', "Please include a 'captures' field with one raw_capture entry per fused room.");
        return;
    }
    if (count($body['captures']) > ScanSessionRepository::MAX_ROOMS_PER_SESSION) {
        respondError(422, 'too_many_rooms', 'captures[] has ' . count($body['captures']) . ' entries, exceeding the ' . ScanSessionRepository::MAX_ROOMS_PER_SESSION . '-room limit.');
        return;
    }

    $replaceGroups = [];
    foreach ($body['captures'] as $index => $capture) {
        if (!is_array($capture) || empty($capture['raw_capture']) || !is_array($capture['raw_capture'])) {
            respondError(422, 'missing_raw_capture', "captures[$index] must include a 'raw_capture' field with the RoomPlan capture data for this room.");
            return;
        }
        $group = $capture['raw_capture']['capture_group_id'] ?? null;
        if (!is_string($group) || $group === '') {
            respondError(422, 'missing_capture_group', "captures[$index].raw_capture must include the 'capture_group_id' of the walkthrough it replaces, so rooms from other scans are kept.");
            return;
        }
        $replaceGroups[$group] = true;
    }
    $replaceGroups = array_keys($replaceGroups);
    $replacedRoomIds = [];
    foreach ($body['captures'] as $capture) {
        $replacedId = RoomPlanSimulatorAdapter::replacesRoomId($capture['raw_capture']);
        if ($replacedId !== null) {
            $replacedRoomIds[] = $replacedId;
        }
    }
    $existingPlan = $repo->findFloorPlan($session['id']);
    $keptRoomCount = 0;
    foreach ($existingPlan['rooms'] ?? [] as $existingRoom) {
        if (!in_array($existingRoom['capture_group_id'] ?? null, $replaceGroups, true) && !in_array($existingRoom['room_id'] ?? null, $replacedRoomIds, true)) {
            $keptRoomCount++;
        }
    }

    $adapter = new RoomPlanSimulatorAdapter();
    $rooms = [];
    $keptRaw = [];
    $captureProvider = 'roomplan';
    $capturedAt = gmdate('c');
    $sessionDefault = trim((string) ($session['default_floor'] ?? ''));
    foreach ($body['captures'] as $index => $capture) {
        if (isset($capture['capture_provider']) && !is_string($capture['capture_provider'])) {
            respondError(422, 'field_must_be_string', "captures[$index].capture_provider must be a plain string.");
            return;
        }
        $floorForCapture = null;
        if (array_key_exists('floor', $capture) && $capture['floor'] !== null) {
            if (!is_string($capture['floor'])) {
                respondError(422, 'field_must_be_string', "captures[$index].floor must be a plain string.");
                return;
            }
            $trimmedFloor = trim($capture['floor']);
            if (mb_strlen($trimmedFloor, 'UTF-8') > 60) {
                respondError(422, 'field_too_long', "captures[$index].floor is too long.", ['field' => "captures[$index].floor", 'max_length' => 60]);
                return;
            }
            $floorForCapture = $trimmedFloor === '' ? null : $trimmedFloor;
        } else {
            $floorForCapture = $sessionDefault === '' ? null : $sessionDefault;
        }
        if ($floorForCapture === null) {
            respondError(422, 'floor_required', "captures[$index] needs a floor. Set a default floor for this session first, or include a non-empty 'floor' on each capture.");
            return;
        }
        try {
            $adapted = $adapter->adapt($capture['raw_capture'], [
                'scan_session_id' => $session['id'],
                'property_id' => $session['property_id'],
                'unit_id' => $session['unit_id'],
                'organisation_id' => $session['organisation_id'],
                'purpose' => $session['purpose'],
                'capture_provider' => $capture['capture_provider'] ?? 'roomplan',
                'capture_location' => $capture['capture_location'] ?? null,
                'floor' => $floorForCapture,
            ], $keptRoomCount + count($rooms));
        } catch (\InvalidArgumentException $e) {
            respondError(422, 'unprocessable_capture', "captures[$index] couldn't be processed: " . $e->getMessage());
            return;
        } catch (\Throwable $e) {
            error_log("VuuroScan " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
            respondError(500, 'internal_error', "Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.");
            return;
        }
        $rooms = array_merge($rooms, $adapted['rooms']);
        $keptRaw[] = [$adapted['rooms'], $capture['raw_capture']];
        $captureProvider = $adapted['capture_provider'];
        $capturedAt = $adapted['captured_at'];
    }

    try {
        $floorPlan = $repo->replaceRooms($session['id'], $rooms, $captureProvider, $capturedAt, $replaceGroups, $replacedRoomIds);
    } catch (\OverflowException $e) {
        respondError(422, 'too_many_rooms', $e->getMessage());
        return;
    } catch (\InvalidArgumentException $e) {
        respondError(409, 'room_id_conflict', $e->getMessage());
        return;
    } catch (\VuuroScan\NoFloorPlanYetException $e) {
        respondError(409, 'no_floor_plan_yet', $e->getMessage());
        return;
    } catch (\RuntimeException $e) {
        error_log("VuuroScan replace rooms " . get_class($e) . ": " . $e->getMessage());
        respondError(503, 'replace_rooms_busy', 'The rooms could not be saved just now. Please try again in a moment.');
        return;
    }

    foreach ($keptRaw as [$keptRooms, $keptCapture]) {
        saveRawCapture($session['id'], $keptRooms, $keptCapture);
    }
    respond(200, attachTourMetadata($floorPlan, $session, presented_token(), $settings));
    if (lidarCaptureStore()->zipPath($session['id']) !== null) {
        finishDepthFitInBackground();
        refitRoomsFromDepth($repo, $session['id']);
    }
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/photos$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'attach_photo');
    if ($session === null) {
        return;
    }
    $sessionId = $session['id'];

    if (rateLimited($repo, $sessionId . ':attach_photo', 60, 300)) {
        return;
    }

    $body = json_body($rawRequestBody);
    $missing = require_fields($body, ['url']);
    if ($missing !== null) {
        respondError(422, 'missing_required_fields', "Please include a 'url' pointing to the uploaded photo.", ['fields' => $missing]);
        return;
    }
    $notString = first_not_string($body, ['url', 'caption', 'taken_at']);
    if ($notString !== null) {
        respondError(422, 'field_must_be_string', "'$notString' must be a plain string.", ['field' => $notString]);
        return;
    }
    if (!is_http_url($body['url'])) {
        respondError(422, 'invalid_url_scheme', "The photo 'url' must start with http:// or https://.");
        return;
    }
    $tooLong = first_too_long($body, ['url' => 2000, 'caption' => 2000, 'taken_at' => 100]);
    if ($tooLong !== null) {
        [$tooLongField, $tooLongMax] = $tooLong;
        respondError(422, 'field_too_long', "'$tooLongField' is too long. Please keep it to $tooLongMax characters or fewer.", ['field' => $tooLongField, 'max_length' => $tooLongMax]);
        return;
    }
    if (array_key_exists('room_id', $body) && $body['room_id'] !== null && !is_string($body['room_id'])) {
        respondError(422, 'field_must_be_string', "'room_id' must be a string.", ['field' => 'room_id']);
        return;
    }
    if (array_key_exists('tags', $body) && (!is_array($body['tags']) || !\VuuroScan\InspectionTag::isValidList($body['tags']))) {
        respondError(422, 'invalid_tags', "'tags' must be an array of valid inspection tag values.", ['allowed' => \VuuroScan\InspectionTag::VALUES]);
        return;
    }

    $photo = [
        'photo_id' => ScanSessionRepository::uuid(),
        'url' => $body['url'],
        'caption' => $body['caption'] ?? '',
        'room_id' => $body['room_id'] ?? null,
        'taken_at' => $body['taken_at'] ?? gmdate('c'),
        'tags' => array_values($body['tags'] ?? []),
    ];

    try {
        $floorPlan = $repo->appendPhoto($sessionId, $photo);
    } catch (\OverflowException $e) {


        respondError(422, 'too_many_photos', $e->getMessage() . ' Start a new scan session to continue attaching photos.');
        return;
    } catch (\RuntimeException $e) {
        respondError(409, 'no_floor_plan_yet', 'Please capture at least one room in this session before attaching photos.');
        return;
    } catch (\InvalidArgumentException $e) {
        respondError(422, 'unknown_room_id', $e->getMessage() . ' Omit room_id to attach this photo to the session generally, or check it against a room_id already returned by a capture call.');
        return;
    } catch (\Throwable $e) {
        error_log("VuuroScan " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
        respondError(500, 'internal_error', "Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.");
        return;
    }

    respond(201, $floorPlan);
    return;
}

const MAX_PHOTO_UPLOAD_BYTES = 25 * 1024 * 1024;
const PHOTO_UPLOAD_MIME_EXTENSIONS = [
    'image/jpeg' => 'jpg',
    'image/png' => 'png',
    'image/heic' => 'heic',
    'image/webp' => 'webp',
];

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/photo-uploads$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'upload_photo');
    if ($session === null) {
        return;
    }
    $sessionId = $session['id'];

    if (rateLimited($repo, $sessionId . ':upload_photo', 30, 300)) {
        return;
    }

    if (!isset($_FILES['photo']) || !is_array($_FILES['photo'])) {
        $repo->logAccess($sessionId, 'upload_photo', 'rejected_missing_file');
        respondError(422, 'missing_photo_file', "Please include a 'photo' file field (multipart/form-data) with the image to upload.");
        return;
    }

    $file = $_FILES['photo'];
    if ($file['error'] !== UPLOAD_ERR_OK) {
        $tooLarge = in_array($file['error'], [UPLOAD_ERR_INI_SIZE, UPLOAD_ERR_FORM_SIZE], true);
        $repo->logAccess($sessionId, 'upload_photo', $tooLarge ? 'rejected_too_large' : 'rejected_upload_error_' . (int) $file['error']);
        respondError(
            422,
            $tooLarge ? 'photo_too_large' : 'photo_upload_failed',
            $tooLarge ? 'The uploaded photo is too large.' : 'The photo upload failed. Please try again.',
            ['upload_error_code' => (int) $file['error']]
        );
        return;
    }

    if ($file['size'] > MAX_PHOTO_UPLOAD_BYTES) {
        $maxMb = round(MAX_PHOTO_UPLOAD_BYTES / (1024 * 1024), 1);
        $repo->logAccess($sessionId, 'upload_photo', 'rejected_too_large');
        respondError(422, 'photo_too_large', "Photos are limited to {$maxMb}MB.", ['max_bytes' => MAX_PHOTO_UPLOAD_BYTES]);
        return;
    }




    $mime = (new \finfo(FILEINFO_MIME_TYPE))->file($file['tmp_name']);
    if (!isset(PHOTO_UPLOAD_MIME_EXTENSIONS[$mime])) {
        $repo->logAccess($sessionId, 'upload_photo', 'rejected_unsupported_type');
        respondError(
            422,
            'unsupported_photo_type',
            'Photos must be JPEG, PNG, HEIC, or WebP.',
            ['allowed' => array_values(PHOTO_UPLOAD_MIME_EXTENSIONS)]
        );
        return;
    }

    $photoUploadId = ScanSessionRepository::uuid();
    $filename = $photoUploadId . '.' . PHOTO_UPLOAD_MIME_EXTENSIONS[$mime];
    $storageDir = __DIR__ . '/../data/photos/' . $sessionId;
    if (!is_dir($storageDir) && !mkdir($storageDir, 0755, true) && !is_dir($storageDir)) {
        $repo->logAccess($sessionId, 'upload_photo', 'failed_storage_error');
        respondError(500, 'internal_error', 'Could not create photo storage for this session.');
        return;
    }
    if (!move_uploaded_file($file['tmp_name'], $storageDir . '/' . $filename)) {
        $repo->logAccess($sessionId, 'upload_photo', 'failed_storage_error');
        respondError(500, 'internal_error', 'Could not save the uploaded photo.');
        return;
    }

    $repo->logAccess($sessionId, 'upload_photo', 'stored');
    $url = publicBaseUrl() . "/scan-sessions/{$sessionId}/photo-uploads/{$filename}";
    respond(201, ['url' => $url, 'photo_upload_id' => $photoUploadId]);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/photo-uploads/([a-f0-9\-]+\.(?:jpg|png|heic|webp))$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'read_photo_upload', true);
    if ($session === null) {
        return;
    }

    if (rateLimited($repo, $session['id'] . ':' . clientIp() . ':read_photo_upload', 600, 300)) {
        return;
    }

    $filename = $m[2];
    $filePath = __DIR__ . '/../data/photos/' . $session['id'] . '/' . $filename;
    if (!is_file($filePath)) {
        respondError(404, 'photo_not_found', 'No uploaded photo found at this URL.');
        return;
    }

    $extension = pathinfo($filename, PATHINFO_EXTENSION);
    $mimeByExtension = array_flip(PHOTO_UPLOAD_MIME_EXTENSIONS);
    header('Content-Type: ' . ($mimeByExtension[$extension] ?? 'application/octet-stream'));
    header('Cache-Control: private, max-age=86400, immutable');
    readfile($filePath);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/photos-360$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'upload_photo_360');
    if ($session === null) {
        return;
    }
    $sessionId = $session['id'];

    if (rateLimited($repo, $sessionId . ':upload_photo_360', 600, 300)) {
        return;
    }

    $idempotencyKey = $_SERVER['HTTP_IDEMPOTENCY_KEY'] ?? '';
    if (!is_string($idempotencyKey) || $idempotencyKey === '') {
        respondError(422, 'missing_idempotency_key', "Please include the Idempotency-Key header so a retry cannot store the same tour photo twice.");
        return;
    }
    if (mb_strlen($idempotencyKey, 'UTF-8') > 200) {
        respondError(422, 'idempotency_key_too_long', 'The Idempotency-Key header is too long. Please keep it to 200 characters or fewer.', ['max_length' => 200]);
        return;
    }

    $photoRepo = new Photo360Repository($db);
    $existing = $photoRepo->findByIdempotencyKey($sessionId, $idempotencyKey);
    if ($existing !== null) {
        respond(200, $photoRepo->serialize($existing));
        return;
    }

    if (!isset($_FILES['photo']) || !is_array($_FILES['photo'])) {
        $repo->logAccess($sessionId, 'upload_photo_360', 'rejected_missing_file');
        respondError(422, 'missing_photo_file', "Please include a 'photo' file field (multipart/form-data) with the image to upload.");
        return;
    }

    $file = $_FILES['photo'];
    if ($file['error'] !== UPLOAD_ERR_OK) {
        $tooLarge = in_array($file['error'], [UPLOAD_ERR_INI_SIZE, UPLOAD_ERR_FORM_SIZE], true);
        $repo->logAccess($sessionId, 'upload_photo_360', $tooLarge ? 'rejected_too_large' : 'rejected_upload_error_' . (int) $file['error']);
        respondError(
            422,
            $tooLarge ? 'photo_too_large' : 'photo_upload_failed',
            $tooLarge ? 'The uploaded photo is too large.' : 'The photo upload failed. Please try again.',
            ['upload_error_code' => (int) $file['error']]
        );
        return;
    }

    if ($file['size'] > MAX_PHOTO_UPLOAD_BYTES) {
        $maxMb = round(MAX_PHOTO_UPLOAD_BYTES / (1024 * 1024), 1);
        $repo->logAccess($sessionId, 'upload_photo_360', 'rejected_too_large');
        respondError(422, 'photo_too_large', "Photos are limited to {$maxMb}MB.", ['max_bytes' => MAX_PHOTO_UPLOAD_BYTES]);
        return;
    }

    $mime = (new \finfo(FILEINFO_MIME_TYPE))->file($file['tmp_name']);
    if (!isset(PHOTO_UPLOAD_MIME_EXTENSIONS[$mime])) {
        $repo->logAccess($sessionId, 'upload_photo_360', 'rejected_unsupported_type');
        respondError(422, 'unsupported_photo_type', 'Photos must be JPEG, PNG, HEIC, or WebP.', ['allowed' => array_values(PHOTO_UPLOAD_MIME_EXTENSIONS)]);
        return;
    }

    $zoomRaw = $_POST['zoom'] ?? '1.0';
    if (!is_string($zoomRaw) || !is_numeric($zoomRaw)) {
        respondError(422, 'invalid_zoom', "'zoom' must be numeric when given.");
        return;
    }
    $zoomValue = (float) $zoomRaw;
    if (!is_finite($zoomValue) || $zoomValue < 1.0 || $zoomValue > 2.0) {
        respondError(422, 'invalid_zoom', "'zoom' must be between 1.0 and 2.0.");
        return;
    }
    $pitchRaw = $_POST['pitch_deg'] ?? '0';
    if (!is_string($pitchRaw) || !is_numeric($pitchRaw)) {
        respondError(422, 'invalid_pitch', "'pitch_deg' must be numeric when given.");
        return;
    }
    $pitchValue = (float) $pitchRaw;
    if (!is_finite($pitchValue) || $pitchValue < -90.0 || $pitchValue > 90.0) {
        respondError(422, 'invalid_pitch', "'pitch_deg' must be between -90 and 90.");
        return;
    }
    $roomId = isset($_POST['room_id']) && is_string($_POST['room_id']) ? trim($_POST['room_id']) : '';
    if ($roomId === '') {
        $repo->logAccess($sessionId, 'upload_photo_360', 'rejected_missing_room');
        respondError(422, 'missing_room_id', "A tour photo must be attached to a room. Include a 'room_id' field.");
        return;
    }

    $floorPlan = $repo->findFloorPlan($sessionId);
    if ($floorPlan === null) {
        respondError(409, 'no_floor_plan_yet', 'Please capture at least one room in this session before uploading tour photos.');
        return;
    }
    $knownRoomIds = array_column($floorPlan['rooms'], 'room_id');
    if (!in_array($roomId, $knownRoomIds, true)) {
        respondError(422, 'unknown_room_id', "room_id '{$roomId}' does not match any room captured in this session.");
        return;
    }

    $positionXRaw = $_POST['position_x'] ?? null;
    $positionZRaw = $_POST['position_z'] ?? null;
    $headingRaw = $_POST['heading_deg'] ?? null;
    if (!is_string($positionXRaw) || !is_numeric($positionXRaw)
        || !is_string($positionZRaw) || !is_numeric($positionZRaw)
        || !is_string($headingRaw) || !is_numeric($headingRaw)) {
        respondError(422, 'invalid_photo_360_fields', "'position_x', 'position_z' and 'heading_deg' must each be numeric form fields.");
        return;
    }
    $positionX = (float) $positionXRaw;
    $positionZ = (float) $positionZRaw;
    $headingDeg = (float) $headingRaw;
    if (!is_finite($positionX) || abs($positionX) > 1000 || !is_finite($positionZ) || abs($positionZ) > 1000) {
        respondError(422, 'invalid_position', "'position_x' and 'position_z' must be finite numbers within ±1000 m.");
        return;
    }
    if (!is_finite($headingDeg) || $headingDeg < 0 || $headingDeg >= 360) {
        respondError(422, 'invalid_heading', "'heading_deg' must be a number in [0, 360).");
        return;
    }

    $standIdRaw = $_POST['stand_id'] ?? '';
    if (!is_string($standIdRaw)) {
        respondError(422, 'invalid_stand_id', "'stand_id' must be a plain string when given.");
        return;
    }
    $standIdValue = trim($standIdRaw);
    if ($standIdValue !== '' && preg_match('/^[A-Za-z0-9-]{1,64}$/', $standIdValue) !== 1) {
        respondError(422, 'invalid_stand_id', "'stand_id' must be 1-64 letters, digits or dashes when given.");
        return;
    }

    $capturedAtValue = gmdate('c');
    if (isset($_POST['captured_at'])) {
        $capturedAtRaw = $_POST['captured_at'];
        $capturedAtTime = is_string($capturedAtRaw) && preg_match('/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$/', $capturedAtRaw) === 1
            ? strtotime($capturedAtRaw)
            : false;
        if ($capturedAtTime === false || $capturedAtTime > time() + 600 || $capturedAtTime < time() - 90 * 86400) {
            respondError(422, 'invalid_captured_at', "'captured_at' must be an ISO 8601 time from the last 90 days when given.");
            return;
        }
        $capturedAtValue = gmdate('c', $capturedAtTime);
    }

    $cameraTransformJson = '';
    if (isset($_POST['camera_transform'])) {
        $cameraTransformRaw = $_POST['camera_transform'];
        if (!is_string($cameraTransformRaw)) {
            respondError(422, 'invalid_camera_transform', "'camera_transform' must be a JSON array of 16 numbers.");
            return;
        }
        $decodedTransform = json_decode($cameraTransformRaw, true);
        if (!is_array($decodedTransform) || !array_is_list($decodedTransform) || count($decodedTransform) !== 16) {
            respondError(422, 'invalid_camera_transform', "'camera_transform' must be a JSON array of 16 numbers.");
            return;
        }
        foreach ($decodedTransform as $cameraComponent) {
            if ((!is_int($cameraComponent) && !is_float($cameraComponent)) || !is_finite((float) $cameraComponent)) {
                respondError(422, 'invalid_camera_transform', "'camera_transform' must contain only finite numbers.");
                return;
            }
        }
        $cameraTransformJson = json_encode($decodedTransform, JSON_THROW_ON_ERROR);
    }

    $intrinsicsJson = '';
    if (isset($_POST['intrinsics'])) {
        $intrinsicsRaw = $_POST['intrinsics'];
        if (!is_string($intrinsicsRaw)) {
            respondError(422, 'invalid_intrinsics', "'intrinsics' must be a JSON array of 4 numbers.");
            return;
        }
        $decodedIntrinsics = json_decode($intrinsicsRaw, true);
        if (!is_array($decodedIntrinsics) || !array_is_list($decodedIntrinsics) || count($decodedIntrinsics) !== 4) {
            respondError(422, 'invalid_intrinsics', "'intrinsics' must be a JSON array of 4 numbers.");
            return;
        }
        foreach ($decodedIntrinsics as $intrinsicComponent) {
            if ((!is_int($intrinsicComponent) && !is_float($intrinsicComponent)) || !is_finite((float) $intrinsicComponent) || (float) $intrinsicComponent <= 0) {
                respondError(422, 'invalid_intrinsics', "'intrinsics' must contain only finite positive numbers.");
                return;
            }
        }
        $intrinsicsJson = json_encode($decodedIntrinsics, JSON_THROW_ON_ERROR);
    }

    $photoUploadId = ScanSessionRepository::uuid();
    $filename = $photoUploadId . '.' . PHOTO_UPLOAD_MIME_EXTENSIONS[$mime];
    $storageDir = __DIR__ . '/../data/photos/' . $sessionId;
    if (!is_dir($storageDir) && !mkdir($storageDir, 0755, true) && !is_dir($storageDir)) {
        $repo->logAccess($sessionId, 'upload_photo_360', 'failed_storage_error');
        respondError(500, 'internal_error', 'Could not create photo storage for this session.');
        return;
    }
    $depthUrl = '';
    if (isset($_FILES['depth']) && is_array($_FILES['depth'])) {
        $depthFile = $_FILES['depth'];
        if ($depthFile['error'] !== UPLOAD_ERR_OK) {
            $depthTooLarge = in_array($depthFile['error'], [UPLOAD_ERR_INI_SIZE, UPLOAD_ERR_FORM_SIZE], true);
            respondError(422, $depthTooLarge ? 'depth_too_large' : 'depth_upload_failed', $depthTooLarge ? 'The depth file is limited to 1 MB.' : 'The depth file upload failed.');
            return;
        }
        if ($depthFile['size'] > 1024 * 1024) {
            respondError(422, 'depth_too_large', 'The depth file is limited to 1 MB.');
            return;
        }
    }

    $depthWidthValue = 0;
    $depthHeightValue = 0;
    if (isset($_POST['depth_width']) || isset($_POST['depth_height'])) {
        $depthWidthRaw = $_POST['depth_width'] ?? null;
        $depthHeightRaw = $_POST['depth_height'] ?? null;
        if (!is_string($depthWidthRaw) || !is_string($depthHeightRaw)
            || preg_match('/^[1-9][0-9]{0,3}$/', $depthWidthRaw) !== 1
            || preg_match('/^[1-9][0-9]{0,3}$/', $depthHeightRaw) !== 1) {
            respondError(422, 'invalid_depth_size', "'depth_width' and 'depth_height' must both be whole numbers from 1 to 9999.");
            return;
        }
        $depthWidthValue = (int) $depthWidthRaw;
        $depthHeightValue = (int) $depthHeightRaw;
        $hasDepthFile = isset($_FILES['depth']) && is_array($_FILES['depth']) && $_FILES['depth']['error'] === UPLOAD_ERR_OK;
        if (!$hasDepthFile || (int) $_FILES['depth']['size'] !== $depthWidthValue * $depthHeightValue * 2) {
            respondError(422, 'invalid_depth_size', "'depth_width' x 'depth_height' x 2 bytes must match the uploaded depth file.");
            return;
        }
    }

    $depthIntrinsicsJson = '';
    if (isset($_POST['depth_intrinsics'])) {
        $depthIntrinsicsRaw = $_POST['depth_intrinsics'];
        $decodedDepthIntrinsics = is_string($depthIntrinsicsRaw) ? json_decode($depthIntrinsicsRaw, true) : null;
        if (!is_array($decodedDepthIntrinsics) || !array_is_list($decodedDepthIntrinsics) || count($decodedDepthIntrinsics) !== 4) {
            respondError(422, 'invalid_depth_intrinsics', "'depth_intrinsics' must be a JSON array of 4 numbers.");
            return;
        }
        foreach ($decodedDepthIntrinsics as $depthIntrinsicComponent) {
            if ((!is_int($depthIntrinsicComponent) && !is_float($depthIntrinsicComponent)) || !is_finite((float) $depthIntrinsicComponent) || (float) $depthIntrinsicComponent <= 0) {
                respondError(422, 'invalid_depth_intrinsics', "'depth_intrinsics' must contain only finite positive numbers.");
                return;
            }
        }
        $depthIntrinsicsJson = json_encode($decodedDepthIntrinsics, JSON_THROW_ON_ERROR);
    }

    if (isset($_FILES['depth']) && is_array($_FILES['depth']) && $_FILES['depth']['error'] === UPLOAD_ERR_OK && $depthWidthValue === 0) {
        respondError(422, 'invalid_depth_size', "'depth_width' and 'depth_height' are required with a depth file.");
        return;
    }

    if (!move_uploaded_file($file['tmp_name'], $storageDir . '/' . $filename)) {
        $repo->logAccess($sessionId, 'upload_photo_360', 'failed_storage_error');
        respondError(500, 'internal_error', 'Could not save the uploaded photo.');
        return;
    }

    if (isset($_FILES['depth']) && is_array($_FILES['depth']) && $_FILES['depth']['error'] === UPLOAD_ERR_OK) {
        $depthFilename = $photoUploadId . '.depth';
        if (!move_uploaded_file($_FILES['depth']['tmp_name'], $storageDir . '/' . $depthFilename)) {
            @unlink($storageDir . '/' . $filename);
            respondError(500, 'internal_error', 'Could not save the uploaded depth file.');
            return;
        }
        $depthUrl = publicBaseUrl() . "/scan-sessions/{$sessionId}/photo-uploads/{$depthFilename}";
    }

    $url = publicBaseUrl() . "/scan-sessions/{$sessionId}/photo-uploads/{$filename}";
    try {
        $row = $photoRepo->insert(
            $sessionId,
            $roomId,
            $url,
            $positionX,
            $positionZ,
            $headingDeg,
            $capturedAtValue,
            $idempotencyKey,
            $zoomValue,
            $pitchValue,
            $standIdValue,
            $cameraTransformJson,
            $intrinsicsJson,
            $depthUrl,
            $depthUrl !== '' ? $depthWidthValue : 0,
            $depthUrl !== '' ? $depthHeightValue : 0,
            $depthUrl !== '' ? $depthIntrinsicsJson : ''
        );
    } catch (\PDOException $e) {
        @unlink($storageDir . '/' . $filename);
        if ($depthUrl !== '') {
            @unlink($storageDir . '/' . $photoUploadId . '.depth');
        }
        $existing = $photoRepo->findByIdempotencyKey($sessionId, $idempotencyKey);
        if ($existing !== null) {
            respond(200, $photoRepo->serialize($existing));
            return;
        }
        throw $e;
    }

    $repo->logAccess($sessionId, 'upload_photo_360', 'stored');
    respond(201, $photoRepo->serialize($row));
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/notes$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'attach_note');
    if ($session === null) {
        return;
    }
    $sessionId = $session['id'];

    if (rateLimited($repo, $sessionId . ':attach_note', 600, 300)) {
        return;
    }

    $body = json_body($rawRequestBody);
    $missing = require_fields($body, ['text']);
    if ($missing !== null) {
        respondError(422, 'missing_required_fields', "Please include a 'text' field with the note's content.", ['fields' => $missing]);
        return;
    }
    if (!is_string($body['text'])) {
        respondError(422, 'field_must_be_string', "'text' must be a plain string.", ['field' => 'text']);
        return;
    }
    $tooLong = first_too_long($body, ['text' => 5000]);
    if ($tooLong !== null) {
        [$tooLongField, $tooLongMax] = $tooLong;
        respondError(422, 'field_too_long', "'$tooLongField' is too long. Please keep it to $tooLongMax characters or fewer.", ['field' => $tooLongField, 'max_length' => $tooLongMax]);
        return;
    }
    if (array_key_exists('room_id', $body) && $body['room_id'] !== null && !is_string($body['room_id'])) {
        respondError(422, 'field_must_be_string', "'room_id' must be a string.", ['field' => 'room_id']);
        return;
    }
    if (array_key_exists('tags', $body) && (!is_array($body['tags']) || !\VuuroScan\InspectionTag::isValidList($body['tags']))) {
        respondError(422, 'invalid_tags', "'tags' must be an array of valid inspection tag values.", ['allowed' => \VuuroScan\InspectionTag::VALUES]);
        return;
    }

    $note = [
        'note_id' => ScanSessionRepository::uuid(),
        'text' => $body['text'],
        'room_id' => $body['room_id'] ?? null,
        'created_at' => gmdate('c'),
        'tags' => array_values($body['tags'] ?? []),
    ];

    try {
        $floorPlan = $repo->appendNote($sessionId, $note);
    } catch (\OverflowException $e) {
        respondError(422, 'too_many_notes', $e->getMessage() . ' Start a new scan session to continue attaching notes.');
        return;
    } catch (\RuntimeException $e) {
        respondError(409, 'no_floor_plan_yet', 'Please capture at least one room in this session before attaching notes.');
        return;
    } catch (\InvalidArgumentException $e) {
        respondError(422, 'unknown_room_id', $e->getMessage() . ' Omit room_id to attach this note to the session generally, or check it against a room_id already returned by a capture call.');
        return;
    } catch (\Throwable $e) {
        error_log("VuuroScan " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
        respondError(500, 'internal_error', "Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.");
        return;
    }

    respond(201, $floorPlan);
    return;
}

if ($method === 'DELETE' && preg_match('#^/scan-sessions/([^/]+)/photos/([^/]+)$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'delete_photo');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':delete_photo', 60, 300)) {
        return;
    }

    $photoUrl = null;
    $existingFloorPlan = $repo->findFloorPlan($session['id']);
    foreach (($existingFloorPlan !== null ? $existingFloorPlan['photos'] : []) as $existingPhoto) {
        if ($existingPhoto['photo_id'] === $m[2]) {
            $photoUrl = $existingPhoto['url'];
            break;
        }
    }

    try {
        $floorPlan = $repo->deletePhoto($session['id'], $m[2]);
    } catch (\RuntimeException $e) {
        respondError(409, 'no_floor_plan_yet', 'This session has no captured rooms yet.');
        return;
    } catch (\InvalidArgumentException $e) {
        respondError(404, 'photo_not_found', $e->getMessage());
        return;
    } catch (\Throwable $e) {
        error_log("VuuroScan " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
        respondError(500, 'internal_error', "Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.");
        return;
    }

    $stillReferenced = false;
    foreach ($floorPlan['photos'] as $remainingPhoto) {
        if ($remainingPhoto['url'] === $photoUrl) {
            $stillReferenced = true;
            break;
        }
    }
    if (!$stillReferenced) {
        deleteUploadedPhotoFileIfOwned($session['id'], $photoUrl);
    }

    respond(200, $floorPlan);
    return;
}

if ($method === 'DELETE' && preg_match('#^/scan-sessions/([^/]+)/notes/([^/]+)$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'delete_note');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':delete_note', 60, 300)) {
        return;
    }

    try {
        $floorPlan = $repo->deleteNote($session['id'], $m[2]);
    } catch (\RuntimeException $e) {
        respondError(409, 'no_floor_plan_yet', 'This session has no captured rooms yet.');
        return;
    } catch (\InvalidArgumentException $e) {
        respondError(404, 'note_not_found', $e->getMessage());
        return;
    } catch (\Throwable $e) {
        error_log("VuuroScan " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
        respondError(500, 'internal_error', "Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.");
        return;
    }

    respond(200, $floorPlan);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/notes/([^/]+)$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'update_note');
    if ($session === null) {
        return;
    }
    $sessionId = $session['id'];
    $noteId = $m[2];

    if (rateLimited($repo, $sessionId . ':update_note', 600, 300)) {
        return;
    }

    $body = json_body($rawRequestBody);
    $missing = require_fields($body, ['text']);
    if ($missing !== null) {
        respondError(422, 'missing_required_fields', "Please include a 'text' field with the note's new content.", ['fields' => $missing]);
        return;
    }
    if (!is_string($body['text'])) {
        respondError(422, 'field_must_be_string', "'text' must be a plain string.", ['field' => 'text']);
        return;
    }
    $tooLong = first_too_long($body, ['text' => 5000]);
    if ($tooLong !== null) {
        [$tooLongField, $tooLongMax] = $tooLong;
        respondError(422, 'field_too_long', "'$tooLongField' is too long. Please keep it to $tooLongMax characters or fewer.", ['field' => $tooLongField, 'max_length' => $tooLongMax]);
        return;
    }
    $tags = null;
    if (array_key_exists('tags', $body)) {
        if (!is_array($body['tags']) || !\VuuroScan\InspectionTag::isValidList($body['tags'])) {
            respondError(422, 'invalid_tags', "'tags' must be an array of valid inspection tag values.", ['allowed' => \VuuroScan\InspectionTag::VALUES]);
            return;
        }
        $tags = array_values($body['tags']);
    }

    try {
        $floorPlan = $repo->updateNote($sessionId, $noteId, $body['text'], $tags);
    } catch (\RuntimeException $e) {
        respondError(409, 'no_floor_plan_yet', 'This session has no captured rooms yet.');
        return;
    } catch (\InvalidArgumentException $e) {
        respondError(404, 'note_not_found', $e->getMessage());
        return;
    } catch (\Throwable $e) {
        error_log("VuuroScan " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
        respondError(500, 'internal_error', "Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.");
        return;
    }

    respond(200, $floorPlan);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/rooms/([^/]+)/room-type$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'update_room_type');
    if ($session === null) {
        return;
    }
    $sessionId = $session['id'];
    $roomId = $m[2];

    if (rateLimited($repo, $sessionId . ':update_room_type', 60, 300)) {
        return;
    }

    $body = json_body($rawRequestBody);
    if (!array_key_exists('room_type', $body)) {
        respondError(422, 'missing_required_fields', "Please include a 'room_type' field (or null to clear it).", ['fields' => ['room_type']]);
        return;
    }
    $confirmed = $body['room_type'];
    if ($confirmed !== null) {
        if (!is_string($confirmed) || !\VuuroScan\RoomType::isValidConfirmedValue($confirmed)) {
            respondError(422, 'invalid_room_type', 'room_type must be a non-empty value of at most ' . \VuuroScan\RoomType::CUSTOM_MAX_LENGTH . ' characters, or null to clear it.', ['suggested' => \VuuroScan\RoomType::CONFIRMED_VALUES]);
            return;
        }
        $confirmed = trim($confirmed);
    }

    try {
        $floorPlan = $repo->updateRoomType($sessionId, $roomId, $confirmed);
    } catch (\RuntimeException $e) {
        respondError(409, 'no_floor_plan_yet', 'This session has no captured rooms yet.');
        return;
    } catch (\InvalidArgumentException $e) {
        respondError(422, 'unknown_room_id', $e->getMessage());
        return;
    } catch (\Throwable $e) {
        error_log("VuuroScan " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
        respondError(500, 'internal_error', "Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.");
        return;
    }

    respond(200, $floorPlan);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/rooms/([^/]+)/label$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'update_room_label');
    if ($session === null) {
        return;
    }
    $sessionId = $session['id'];
    $roomId = $m[2];

    if (rateLimited($repo, $sessionId . ':update_room_label', 60, 300)) {
        return;
    }

    $body = json_body($rawRequestBody);
    if (!array_key_exists('label', $body) || !is_string($body['label'])) {
        respondError(422, 'missing_required_fields', "Please include a non-empty 'label' string field.", ['fields' => ['label']]);
        return;
    }
    $label = trim($body['label']);
    if ($label === '' || mb_strlen($label) > 60) {
        respondError(422, 'invalid_room_label', 'label must be non-empty and at most 60 characters.');
        return;
    }

    try {
        $floorPlan = $repo->updateRoomLabel($sessionId, $roomId, $label);
    } catch (\RuntimeException $e) {
        respondError(409, 'no_floor_plan_yet', 'This session has no captured rooms yet.');
        return;
    } catch (\InvalidArgumentException $e) {
        respondError(422, 'unknown_room_id', $e->getMessage());
        return;
    } catch (\Throwable $e) {
        error_log("VuuroScan " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
        respondError(500, 'internal_error', "Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.");
        return;
    }

    respond(200, $floorPlan);
    return;
}


if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/groups/([^/]+)/placement$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'place_group');
    if ($session === null) {
        return;
    }
    $sessionId = $session['id'];
    $groupId = $m[2];
    if (rateLimited($repo, $sessionId . ':place_group', 30, 300)) {
        return;
    }
    $body = json_body($rawRequestBody);
    $rotationDeg = $body['rotation_deg'] ?? 0.0;
    $translationM = $body['translation_m'] ?? [0.0, 0.0];
    $joinToGroupId = array_key_exists('join_to_group_id', $body) ? $body['join_to_group_id'] : null;
    $floorForPlacement = null;
    $limitToFloor = array_key_exists('floor', $body);
    if ($limitToFloor && $body['floor'] !== null) {
        if (!is_string($body['floor'])) {
            respondError(422, 'invalid_floor', 'floor must be a string or null.');
            return;
        }
        $trimmedFloor = trim($body['floor']);
        $floorForPlacement = $trimmedFloor === '' ? null : $trimmedFloor;
    }
    if (!is_int($rotationDeg) && !is_float($rotationDeg)) {
        respondError(422, 'invalid_rotation', 'rotation_deg must be a number.');
        return;
    }
    if (!is_array($translationM) || !array_is_list($translationM) || count($translationM) !== 2) {
        respondError(422, 'invalid_translation', 'translation_m must be a two-element array.');
        return;
    }
    foreach ($translationM as $tElement) {
        if (!is_int($tElement) && !is_float($tElement)) {
            respondError(422, 'invalid_translation', 'translation_m elements must be numbers.');
            return;
        }
    }
    if ($joinToGroupId !== null && !is_string($joinToGroupId)) {
        respondError(422, 'invalid_join_target', 'join_to_group_id must be a string or null.');
        return;
    }
    try {
        $floorPlan = $repo->placeGroup($sessionId, $groupId, $joinToGroupId, (float) $rotationDeg, [(float) $translationM[0], (float) $translationM[1]], $floorForPlacement, $limitToFloor);
    } catch (\VuuroScan\UnknownRoomException $e) {
        $code = $e->getMessage() === 'join_target_not_found' ? 'group_not_found' : 'group_not_found';
        respondError(404, $code, 'That group does not exist on this session.');
        return;
    } catch (\InvalidArgumentException $e) {
        $msg = $e->getMessage();
        $map = [
            'group_has_splits' => [409, 'group_has_splits', 'This group has room splits. Undo the splits before placing it.'],
            'group_missing_origin' => [409, 'group_missing_origin', 'This group has no structure origin and cannot be placed.'],
            'floor_mismatch' => [409, 'floor_mismatch', 'The group and its join target are on different floors.'],
            'floor_required' => [409, 'floor_required', 'This group spans several floors. Send the floor to place one floor at a time.'],
            'cannot_join_to_self' => [409, 'cannot_join_to_self', 'A group cannot join itself.'],
            'group_too_far' => [409, 'group_too_far', 'The group is too far from the join target.'],
            'invalid_rotation' => [422, 'invalid_rotation', 'rotation_deg is out of range.'],
            'invalid_translation' => [422, 'invalid_translation', 'translation_m is out of range.'],
        ];
        if (isset($map[$msg])) {
            [$status, $code, $text] = $map[$msg];
            respondError($status, $code, $text);
        } else {
            respondError(422, 'invalid_placement', 'The placement request was rejected.');
        }
        return;
    } catch (\RuntimeException $e) {
        respondError(409, 'no_floor_plan_yet', 'This session has no captured FloorPlan yet.');
        return;
    }
    respond(200, $floorPlan);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/rooms/([^/]+)/floor$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'update_room_floor');
    if ($session === null) {
        return;
    }
    $sessionId = $session['id'];
    if (rateLimited($repo, $sessionId . ':update_room_floor', 60, 300)) {
        return;
    }

    $body = json_body($rawRequestBody);
    if (!array_key_exists('floor', $body) || ($body['floor'] !== null && !is_string($body['floor']))) {
        respondError(422, 'missing_required_fields', "Please include a 'floor' field: a floor name, or null to clear it.", ['fields' => ['floor']]);
        return;
    }
    $floor = $body['floor'] === null ? null : trim($body['floor']);
    if ($floor === '') {
        $floor = null;
    }
    if ($floor !== null && (mb_strlen($floor, 'UTF-8') > 60 || preg_match('/[\x00-\x1f\x7f]/', $floor) === 1)) {
        respondError(422, 'invalid_floor', 'floor must be at most 60 characters with no control characters.');
        return;
    }

    try {
        $floorPlan = $repo->updateRoomFloor($sessionId, $m[2], $floor);
    } catch (\RuntimeException $e) {
        respondError(409, 'no_floor_plan_yet', 'This session has no captured rooms yet.');
        return;
    } catch (\InvalidArgumentException $e) {
        respondError(422, 'unknown_room_id', $e->getMessage());
        return;
    }
    respond(200, $floorPlan);
    return;
}

if ($method === 'DELETE' && preg_match('#^/scan-sessions/([^/]+)/rooms/([^/]+)$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'delete_room');
    if ($session === null) {
        return;
    }
    $sessionId = $session['id'];
    if (rateLimited($repo, $sessionId . ':delete_room', 30, 300)) {
        return;
    }

    try {
        $floorPlan = $repo->deleteRoom($sessionId, $m[2]);
    } catch (\LengthException $e) {
        respondError(409, 'last_room', $e->getMessage());
        return;
    } catch (\RuntimeException $e) {
        respondError(409, 'no_floor_plan_yet', 'This session has no captured rooms yet.');
        return;
    } catch (\InvalidArgumentException $e) {
        respondError(422, 'unknown_room_id', $e->getMessage());
        return;
    }
    $repo->logAccess($sessionId, 'delete_room', 'deleted');
    respond(200, $floorPlan);
    return;
}

function split_point(mixed $value): ?array
{
    if (!is_array($value) || !array_is_list($value) || count($value) !== 2) {
        return null;
    }
    foreach ($value as $coordinate) {
        if ((!is_int($coordinate) && !is_float($coordinate)) || !is_finite((float) $coordinate) || abs((float) $coordinate) > 1000) {
            return null;
        }
    }
    return [(float) $value[0], (float) $value[1]];
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/rooms/([^/]+)/split$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'split_room');
    if ($session === null) {
        return;
    }
    $sessionId = $session['id'];
    $roomId = $m[2];

    if (rateLimited($repo, $sessionId . ':split_room', 30, 300)) {
        return;
    }

    $body = json_body($rawRequestBody);
    $line = $body['line_m'] ?? null;
    $start = is_array($line) && array_is_list($line) && count($line) === 2 ? split_point($line[0]) : null;
    $end = is_array($line) && array_is_list($line) && count($line) === 2 ? split_point($line[1]) : null;
    if ($start === null || $end === null) {
        respondError(422, 'invalid_split_line', "'line_m' must be two [x, z] points in the room's own metres, e.g. [[0, 2.5], [6, 2.5]].");
        return;
    }
    $keepPoint = split_point($body['keep_point_m'] ?? null);
    if ($keepPoint === null) {
        respondError(422, 'invalid_keep_point', "'keep_point_m' must be one [x, z] point inside the part that keeps the room's name.");
        return;
    }
    $mode = $body['mode'] ?? null;
    if ($mode !== 'split' && $mode !== 'trim') {
        respondError(422, 'invalid_split_mode', "'mode' must be 'split' (make two rooms) or 'trim' (keep one part, drop the other).");
        return;
    }

    try {
        $floorPlan = $repo->splitRoom($sessionId, $roomId, [$start, $end], $keepPoint, $mode);
    } catch (\VuuroScan\UnknownRoomException $e) {
        respondError(422, 'unknown_room_id', $e->getMessage());
        return;
    } catch (\InvalidArgumentException $e) {
        respondError(422, 'invalid_split', $e->getMessage());
        return;
    } catch (\OverflowException $e) {
        respondError(422, 'too_many_rooms', $e->getMessage());
        return;
    } catch (\RuntimeException $e) {
        respondError(409, 'no_floor_plan_yet', 'This session has no captured rooms yet.');
        return;
    } catch (\Throwable $e) {
        error_log("VuuroScan " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
        respondError(500, 'internal_error', "Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.");
        return;
    }

    respond(200, $floorPlan);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/room-splits/undo$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'undo_room_split');
    if ($session === null) {
        return;
    }
    $sessionId = $session['id'];

    if (rateLimited($repo, $sessionId . ':undo_room_split', 30, 300)) {
        return;
    }

    try {
        $floorPlan = $repo->undoLastSplit($sessionId);
    } catch (\VuuroScan\UnknownRoomException $e) {
        respondError(409, 'nothing_to_undo', $e->getMessage());
        return;
    } catch (\RuntimeException $e) {
        respondError(409, 'no_floor_plan_yet', 'This session has no captured rooms yet.');
        return;
    } catch (\Throwable $e) {
        error_log("VuuroScan " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
        respondError(500, 'internal_error', "Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.");
        return;
    }

    respond(200, $floorPlan);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/export/floorplan\.png$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'export_png', true);
    if ($session === null) {
        return;
    }




    if (rateLimited($repo, $session['id'] . ':export_png', 120, 300)) {
        return;
    }

    $floorPlan = $repo->findFloorPlan($session['id']);
    if ($floorPlan === null) {
        respondError(404, 'no_floor_plan_yet', 'This session doesn\'t have a captured floor plan yet. Capture at least one room before exporting.');
        return;
    }
    if ($floorPlan['rooms'] === []) {
        respondError(422, 'no_floor_plan_geometry', 'This is a notes-only session, so there is no floor plan to draw. Export the PDF instead to get the notes and photos.');
        return;
    }

    $layout = $_GET['layout'] ?? 'auto';
    if (!in_array($layout, ['auto', 'tiles'], true)) {
        respondError(422, 'invalid_layout', "'layout' must be 'auto' or 'tiles' if given.");
        return;
    }
    $roomId = isset($_GET['room_id']) ? (string) $_GET['room_id'] : null;
    $unit = $_GET['unit'] ?? \VuuroScan\Export\UnitFormatter::METRIC;
    if (!in_array($unit, \VuuroScan\Export\UnitFormatter::VALID, true)) {
        respondError(422, 'invalid_unit', "'unit' must be 'metric' or 'imperial' if given.");
        return;
    }
    $label = isset($_GET['label']) ? trim((string) $_GET['label']) : null;
    if ($label !== null && mb_strlen($label, 'UTF-8') > 120) {
        respondError(422, 'field_too_long', "'label' is too long. Please keep it to 120 characters or fewer.", ['field' => 'label', 'max_length' => 120]);
        return;
    }
    if (isset($_GET['floor'])) {
        $wantedFloor = mb_strtolower(trim((string) $_GET['floor']), 'UTF-8');
        $floorRooms = array_values(array_filter(
            $floorPlan['rooms'],
            static fn (array $room) => mb_strtolower(trim((string) ($room['floor'] ?? '')), 'UTF-8') === $wantedFloor
        ));
        if ($floorRooms === []) {
            respondError(404, 'no_rooms_on_floor', 'This scan has no rooms on that floor.');
            return;
        }
        $floorPlan = [...$floorPlan, 'rooms' => $floorRooms];
    }
    if (isset($_GET['group'])) {
        $wantedGroup = (string) $_GET['group'];
        $groupRooms = array_values(array_filter(
            $floorPlan['rooms'],
            static function (array $room) use ($wantedGroup): bool {
                $block = $room['joined_to_group_id'] ?? $room['capture_group_id'] ?? null;
                return $wantedGroup === 'none' ? $block === null : $block === $wantedGroup;
            }
        ));
        if ($groupRooms === []) {
            respondError(404, 'no_rooms_in_group', 'This scan has no rooms in that group.');
            return;
        }
        $floorPlan = [...$floorPlan, 'rooms' => $groupRooms];
    }
    $planStyle = parseFloorPlanStyleFromQuery($settings->planStyleFor((string) $session['purpose']) === 'full' ? 'default' : 'funda');
    $exportLanguage = exportLanguageFromQuery($settings);

    try {
        $png = ExportLanguage::run($exportLanguage, static fn () => (new FloorPlanImageRenderer())->render($floorPlan, $layout, $roomId, $unit, $label, $planStyle));
    } catch (\InvalidArgumentException $e) {
        respondError(422, 'unrenderable_floor_plan', "This floor plan couldn't be rendered: " . $e->getMessage());
        return;
    } catch (\Throwable $e) {
        error_log("VuuroScan " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
        respondError(500, 'internal_error', "Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.");
        return;
    }
    header('Cache-Control: private, no-store');
    header('Content-Type: image/png');
    echo $png;
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/export/floorplan\.svg$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'export_svg');
    if ($session === null) {
        return;
    }

    if (rateLimited($repo, $session['id'] . ':export_svg', 30, 300)) {
        return;
    }

    $floorPlan = $repo->findFloorPlan($session['id']);
    if ($floorPlan === null) {
        respondError(404, 'no_floor_plan_yet', 'This session doesn\'t have a captured floor plan yet. Capture at least one room before exporting.');
        return;
    }
    if ($floorPlan['rooms'] === []) {
        respondError(422, 'no_floor_plan_geometry', 'This is a notes-only session, so there is no floor plan to draw. Export the PDF instead to get the notes and photos.');
        return;
    }

    $layout = $_GET['layout'] ?? 'auto';
    if (!in_array($layout, ['auto', 'tiles'], true)) {
        respondError(422, 'invalid_layout', "'layout' must be 'auto' or 'tiles' if given.");
        return;
    }
    $roomId = isset($_GET['room_id']) ? (string) $_GET['room_id'] : null;
    $unit = $_GET['unit'] ?? \VuuroScan\Export\UnitFormatter::METRIC;
    if (!in_array($unit, \VuuroScan\Export\UnitFormatter::VALID, true)) {
        respondError(422, 'invalid_unit', "'unit' must be 'metric' or 'imperial' if given.");
        return;
    }
    $label = isset($_GET['label']) ? trim((string) $_GET['label']) : null;
    if ($label !== null && mb_strlen($label, 'UTF-8') > 120) {
        respondError(422, 'field_too_long', "'label' is too long. Please keep it to 120 characters or fewer.", ['field' => 'label', 'max_length' => 120]);
        return;
    }
    $planStyle = parseFloorPlanStyleFromQuery($settings->planStyleFor((string) $session['purpose']) === 'full' ? 'default' : 'funda');
    $exportLanguage = exportLanguageFromQuery($settings);

    try {
        $svg = ExportLanguage::run($exportLanguage, static fn () => (new FloorPlanSvgRenderer())->render($floorPlan, $layout, $roomId, $unit, $label, $planStyle));
    } catch (\InvalidArgumentException $e) {
        respondError(422, 'unrenderable_floor_plan', "This floor plan couldn't be rendered: " . $e->getMessage());
        return;
    } catch (\Throwable $e) {
        error_log("VuuroScan " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
        respondError(500, 'internal_error', "Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.");
        return;
    }
    header('Cache-Control: private, no-store');
    header('Content-Type: image/svg+xml');
    echo $svg;
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/lidar-model/chunks$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'upload_lidar_model');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':upload_lidar_model', 120, 300)) {
        return;
    }
    if (refusePhoneModelOverComputerModel($repo, $session)) {
        return;
    }
    $offsetHeader = (string) ($_SERVER['HTTP_X_UPLOAD_OFFSET'] ?? '');
    $totalHeader = (string) ($_SERVER['HTTP_X_UPLOAD_TOTAL'] ?? '');
    if (!ctype_digit($offsetHeader) || !ctype_digit($totalHeader)) {
        respondError(422, 'missing_upload_range', 'Send X-Upload-Offset and X-Upload-Total as whole byte counts.');
        return;
    }
    $result = lidarModelStore()->appendChunk($session['id'], (int) $offsetHeader, (int) $totalHeader, $rawRequestBody);
    if (!$result['ok']) {
        $repo->logAccess($session['id'], 'upload_lidar_model', 'rejected_' . $result['code']);
        respondError($result['status'], $result['code'], $result['message'], isset($result['received_bytes']) ? ['received_bytes' => $result['received_bytes']] : []);
        return;
    }
    respond(200, ['received_bytes' => $result['received_bytes']]);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/lidar-model/complete$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'upload_lidar_model');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':complete_lidar_model', 20, 300)) {
        return;
    }
    if (refusePhoneModelOverComputerModel($repo, $session)) {
        return;
    }
    $body = json_body($rawRequestBody);
    $total = $body['total_bytes'] ?? null;
    $sha256 = $body['sha256'] ?? null;
    if (!is_int($total) || !is_string($sha256) || preg_match('/^[a-fA-F0-9]{64}$/', $sha256) !== 1) {
        respondError(422, 'invalid_completion', 'Send total_bytes as a whole number and sha256 as 64 hex characters.');
        return;
    }
    $result = lidarModelStore()->complete($session['id'], $total, $sha256, $body);
    if (!$result['ok']) {
        $repo->logAccess($session['id'], 'upload_lidar_model', 'rejected_' . $result['code']);
        respondError($result['status'], $result['code'], $result['message'], isset($result['received_bytes']) ? ['received_bytes' => $result['received_bytes']] : []);
        return;
    }
    $repo->logAccess($session['id'], 'upload_lidar_model', 'stored');
    $repo->logAccess($session['id'], 'compress_lidar_model', startLidarModelKtx2($session['id']));
    respond(201, ['lidar_model' => lidarModelInfo($session['id'])]);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/test-renders/([^/]+)/chunks$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'upload_test_render');
    if ($session === null) {
        return;
    }
    if (!\VuuroScan\Export\TestRenderStore::validId($m[2])) {
        respondError(422, 'invalid_render_id', 'A test render ID is 8 to 64 letters, digits or dashes.');
        return;
    }
    if (rateLimited($repo, $session['id'] . ':upload_test_render', 120, 300)) {
        return;
    }
    $offsetHeader = (string) ($_SERVER['HTTP_X_UPLOAD_OFFSET'] ?? '');
    $totalHeader = (string) ($_SERVER['HTTP_X_UPLOAD_TOTAL'] ?? '');
    if (!ctype_digit($offsetHeader) || !ctype_digit($totalHeader)) {
        respondError(422, 'missing_upload_range', 'Send X-Upload-Offset and X-Upload-Total as whole byte counts.');
        return;
    }
    $result = testRenderStore()->appendChunk($session['id'], $m[2], (int) $offsetHeader, (int) $totalHeader, $rawRequestBody);
    if (!$result['ok']) {
        $repo->logAccess($session['id'], 'upload_test_render', 'rejected_' . $result['code']);
        respondError($result['status'], $result['code'], $result['message'], isset($result['received_bytes']) ? ['received_bytes' => $result['received_bytes']] : []);
        return;
    }
    respond(200, ['received_bytes' => $result['received_bytes']]);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/test-renders/([^/]+)/complete$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'upload_test_render');
    if ($session === null) {
        return;
    }
    if (!\VuuroScan\Export\TestRenderStore::validId($m[2])) {
        respondError(422, 'invalid_render_id', 'A test render ID is 8 to 64 letters, digits or dashes.');
        return;
    }
    if (rateLimited($repo, $session['id'] . ':complete_test_render', 20, 300)) {
        return;
    }
    $body = json_body($rawRequestBody);
    $total = $body['total_bytes'] ?? null;
    $sha256 = $body['sha256'] ?? null;
    if (!is_int($total) || !is_string($sha256) || preg_match('/^[a-fA-F0-9]{64}$/', $sha256) !== 1) {
        respondError(422, 'invalid_completion', 'Send total_bytes as a whole number and sha256 as 64 hex characters.');
        return;
    }
    $result = testRenderStore()->complete($session['id'], $m[2], $total, $sha256, $body);
    if (!$result['ok']) {
        $repo->logAccess($session['id'], 'upload_test_render', 'rejected_' . $result['code']);
        respondError($result['status'], $result['code'], $result['message'], isset($result['received_bytes']) ? ['received_bytes' => $result['received_bytes']] : []);
        return;
    }
    $repo->logAccess($session['id'], 'upload_test_render', 'stored');
    respond(201, ['test_render' => $result['meta']]);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/test-renders$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'read_test_renders');
    if ($session === null) {
        return;
    }
    $renders = testRenderStore()->list($session['id']);
    respond(200, [
        'test_renders' => $renders,
        'keep' => \VuuroScan\Export\TestRenderStore::MAX_KEEP,
        'tour_model' => lidarModelStore()->meta($session['id']),
    ]);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/test-renders/([^/]+)/model\.glb$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'read_test_renders');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':' . clientIp() . ':read_test_render', 60, 300)) {
        return;
    }
    $modelPath = testRenderStore()->modelPath($session['id'], $m[2]);
    if ($modelPath === null) {
        respondError(404, 'no_test_render', 'There is no test render with that ID for this scan.');
        return;
    }
    header('Content-Type: model/gltf-binary');
    header('Content-Length: ' . (string) filesize($modelPath));
    header('Cache-Control: private, no-store');
    readfile($modelPath);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/test-renders/([^/]+)/log\.txt$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'read_test_renders');
    if ($session === null) {
        return;
    }
    $logPath = testRenderStore()->logPath($session['id'], $m[2]);
    if ($logPath === null) {
        respondError(404, 'no_test_render_log', 'This test render has no app log.');
        return;
    }
    header('Content-Type: text/plain; charset=utf-8');
    header('Content-Length: ' . (string) filesize($logPath));
    header('Cache-Control: private, no-store');
    header('X-Content-Type-Options: nosniff');
    readfile($logPath);
    return;
}

if ($method === 'DELETE' && preg_match('#^/scan-sessions/([^/]+)/test-renders/([^/]+)$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'delete_test_render');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':delete_test_render', 30, 300)) {
        return;
    }
    if (!testRenderStore()->delete($session['id'], $m[2])) {
        respondError(404, 'no_test_render', 'There is no test render with that ID for this scan.');
        return;
    }
    respond(200, ['deleted' => true]);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/lidar-capture/chunks$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'upload_lidar_capture');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':upload_lidar_capture', 300, 300)) {
        return;
    }
    $offsetHeader = (string) ($_SERVER['HTTP_X_UPLOAD_OFFSET'] ?? '');
    $totalHeader = (string) ($_SERVER['HTTP_X_UPLOAD_TOTAL'] ?? '');
    if (!ctype_digit($offsetHeader) || !ctype_digit($totalHeader)) {
        respondError(422, 'missing_upload_range', 'Send X-Upload-Offset and X-Upload-Total as whole byte counts.');
        return;
    }
    $result = lidarCaptureStore()->appendChunk($session['id'], (int) $offsetHeader, (int) $totalHeader, $rawRequestBody);
    if (!$result['ok']) {
        $repo->logAccess($session['id'], 'upload_lidar_capture', 'rejected_' . $result['code']);
        respondError($result['status'], $result['code'], $result['message'], isset($result['received_bytes']) ? ['received_bytes' => $result['received_bytes']] : []);
        return;
    }
    respond(200, ['received_bytes' => $result['received_bytes']]);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/lidar-capture/complete$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'upload_lidar_capture');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':complete_lidar_capture', 20, 300)) {
        return;
    }
    $body = json_body($rawRequestBody);
    $total = $body['total_bytes'] ?? null;
    $sha256 = $body['sha256'] ?? null;
    if (!is_int($total) || !is_string($sha256) || preg_match('/^[a-fA-F0-9]{64}$/', $sha256) !== 1) {
        respondError(422, 'invalid_completion', 'Send total_bytes as a whole number and sha256 as 64 hex characters.');
        return;
    }
    $result = lidarCaptureStore()->complete($session['id'], $total, $sha256, $body);
    if (!$result['ok']) {
        $repo->logAccess($session['id'], 'upload_lidar_capture', 'rejected_' . $result['code']);
        respondError($result['status'], $result['code'], $result['message'], isset($result['received_bytes']) ? ['received_bytes' => $result['received_bytes']] : []);
        return;
    }
    $repo->logAccess($session['id'], 'upload_lidar_capture', 'stored');
    if (autoBuildEnabled()) {
        $repo->logAccess($session['id'], 'auto_build', autoBuildSpawn(__DIR__ . '/../data', autoBuildOrigin()) ? 'started' : 'not_started');
    }
    respond(201, ['lidar_capture' => lidarCaptureInfo($session['id'])]);
    finishDepthFitInBackground();
    refitRoomsFromDepth($repo, $session['id']);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/lidar-capture$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'upload_lidar_capture');
    if ($session === null) {
        return;
    }
    respond(200, ['lidar_capture' => lidarCaptureInfo($session['id']), 'received_bytes' => lidarCaptureStore()->receivedBytes($session['id'])]);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/lidar-capture/frames$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'read_test_renders');
    if ($session === null) {
        return;
    }
    $store = lidarCaptureStore();
    $zipPath = $store->zipPath($session['id']);
    if ($zipPath === null) {
        respondError(404, 'no_lidar_capture', 'No LiDAR capture has been uploaded for this session yet.');
        return;
    }
    respond(200, [
        'lidar_capture' => $store->meta($session['id']),
        'frames' => \VuuroScan\Export\CaptureFrames::list($zipPath, $store->cacheDir($session['id'])),
    ]);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/lidar-capture/frame-pictures$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'read_test_renders');
    if ($session === null) {
        return;
    }
    $store = lidarCaptureStore();
    $zipPath = $store->zipPath($session['id']);
    if ($zipPath === null) {
        respondError(404, 'no_lidar_capture', 'No LiDAR capture has been uploaded for this session yet.');
        return;
    }
    $large = ($_GET['size'] ?? '') === 'large';
    $indices = [];
    foreach (explode(',', (string) ($_GET['indices'] ?? '')) as $item) {
        if (preg_match('/^\d{1,7}$/', $item) === 1) {
            $indices[(int) $item] = true;
        }
    }
    $indices = array_keys($indices);
    $limit = $large ? 1 : \VuuroScan\Export\CaptureFrames::MAX_PER_REQUEST;
    if ($indices === [] || count($indices) > $limit) {
        respondError(422, 'bad_frame_indices', 'Ask for 1 to ' . $limit . ' frame numbers, separated by commas.');
        return;
    }
    $cacheDir = $store->cacheDir($session['id']);
    $frames = \VuuroScan\Export\CaptureFrames::list($zipPath, $cacheDir);
    $side = $large ? \VuuroScan\Export\CaptureFrames::LARGE_SIDE : (($_GET['size'] ?? '') === 'small' ? \VuuroScan\Export\CaptureFrames::SMALL_SIDE : \VuuroScan\Export\CaptureFrames::THUMB_SIDE);
    $pictures = [];
    foreach ($indices as $index) {
        $bytes = \VuuroScan\Export\CaptureFrames::picture($zipPath, $cacheDir, $frames, $index, $side);
        $pictures[(string) $index] = $bytes === null ? null : 'data:image/jpeg;base64,' . base64_encode($bytes);
    }
    respond(200, ['pictures' => $pictures]);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/export/lidar-capture\.zip$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'export_lidar_capture');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':' . clientIp() . ':export_lidar_capture', 20, 300)) {
        return;
    }
    $zipPath = lidarCaptureStore()->zipPath($session['id']);
    if ($zipPath === null) {
        respondError(404, 'no_lidar_capture', 'No LiDAR capture has been uploaded for this session yet.');
        return;
    }
    header('Content-Type: application/zip');
    header('Content-Length: ' . (string) filesize($zipPath));
    header('Content-Disposition: attachment; filename="lidar-capture-' . $session['id'] . '.zip"');
    header('Cache-Control: private, no-store');
    readfile($zipPath);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/lidar-plan$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'upload_lidar_model');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':upload_lidar_plan', 30, 300)) {
        return;
    }
    $result = lidarModelStore()->savePlan($session['id'], $rawRequestBody);
    if (!$result['ok']) {
        $repo->logAccess($session['id'], 'upload_lidar_plan', 'rejected_' . $result['code']);
        respondError($result['status'], $result['code'], $result['message']);
        return;
    }
    $repo->logAccess($session['id'], 'upload_lidar_plan', 'stored');
    respond(201, ['lidar_model' => lidarModelInfo($session['id'])]);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/lidar-highlights$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'upload_lidar_model');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':upload_lidar_highlights', 30, 300)) {
        return;
    }
    $result = lidarHighlightStore()->save($session['id'], $rawRequestBody);
    if (!$result['ok']) {
        $repo->logAccess($session['id'], 'upload_lidar_highlights', 'rejected_' . $result['code']);
        respondError($result['status'], $result['code'], $result['message']);
        return;
    }
    $repo->logAccess($session['id'], 'upload_lidar_highlights', 'stored');
    respond(201, ['count' => $result['count']]);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/export/lidar-highlight/([0-9]{1,3})\.jpg$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'export_lidar_model', true);
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':' . clientIp() . ':export_lidar_highlight', 600, 300)) {
        return;
    }
    $photoPath = lidarHighlightStore()->path($session['id'], (int) $m[2]);
    if ($photoPath === null) {
        respondError(404, 'no_lidar_highlight', 'This photo is not on this scan.');
        return;
    }
    header('Content-Type: image/jpeg');
    header('Content-Length: ' . (string) filesize($photoPath));
    header('Cache-Control: private, max-age=86400');
    readfile($photoPath);
    return;
}

if ($method === 'POST' && preg_match('#^/admin/api/builds/([0-9a-f]{32})/attach$#', $path, $m)) {
    require_once __DIR__ . '/../src/local_build_api.php';
    if (!localBuildGuard()) {
        return;
    }
    $buildFolder = localBuildFolder($m[1]);
    if ($buildFolder === null) {
        respondError(404, 'unknown_build', 'This build is not on this computer.');
        return;
    }
    $body = json_body($rawRequestBody);
    $targetId = is_string($body['session_id'] ?? null) ? trim($body['session_id']) : '';
    if ($targetId === '') {
        respondError(422, 'missing_session_id', 'Fill in the ID of the scan to add the 3D scan to.');
        return;
    }
    $buildModel = $buildFolder . DIRECTORY_SEPARATOR . 'photo-model.glb';
    if (!is_file($buildModel)) {
        respondError(409, 'build_not_done', 'This build has no Photo model yet.');
        return;
    }
    if ($repo->find($targetId) === null) {
        respondError(404, 'session_not_found', 'There is no scan with that ID on this server.');
        return;
    }
    $session = authorizeSession($repo, $targetId, 'upload_lidar_model');
    if ($session === null) {
        return;
    }
    $store = lidarModelStore();
    $buildMeta = localBuildReadJson($buildFolder . DIRECTORY_SEPARATOR . 'meta.json') ?? [];
    $result = $store->importModelFile($session['id'], $buildModel, ['capture' => is_string($buildMeta['zip_name'] ?? null) ? $buildMeta['zip_name'] : null]);
    if (!$result['ok']) {
        $repo->logAccess($session['id'], 'upload_lidar_model', 'rejected_' . $result['code']);
        respondError($result['status'], $result['code'], $result['message']);
        return;
    }
    $repo->logAccess($session['id'], 'upload_lidar_model', 'stored_from_build');
    $repo->logAccess($session['id'], 'compress_lidar_model', startLidarModelKtx2($session['id']));
    $buildPlan = $buildFolder . DIRECTORY_SEPARATOR . '3d-plan.glb';
    if (is_file($buildPlan)) {
        $planResult = $store->savePlan($session['id'], (string) file_get_contents($buildPlan));
        if (!$planResult['ok']) {
            $repo->logAccess($session['id'], 'upload_lidar_plan', 'rejected_' . $planResult['code']);
            respondError($planResult['status'], $planResult['code'], 'The Photo model is on the scan, but the 3D plan was not stored: ' . $planResult['message']);
            return;
        }
        $repo->logAccess($session['id'], 'upload_lidar_plan', 'stored_from_build');
    }
    $attached = array_values(array_unique(array_merge(array_filter(is_array($buildMeta['attached_to'] ?? null) ? $buildMeta['attached_to'] : [], 'is_string'), [(string) $session['id']])));
    if (!localBuildWriteMeta($buildFolder, ['attached_to' => $attached])) {
        error_log('VuuroScan could not note which scans use build ' . $m[1]);
    }
    respond(201, ['session_id' => $session['id'], 'lidar_model' => lidarModelInfo($session['id'])]);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/export/lidar-plan\.glb$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'export_lidar_model', true);
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':' . clientIp() . ':export_lidar_plan', 120, 300)) {
        return;
    }
    $planPath = lidarModelStore()->planPath($session['id']);
    if ($planPath === null) {
        respondError(404, 'no_lidar_plan', 'No 3D plan has been uploaded for this session yet.');
        return;
    }
    $planEtag = '"' . (string) hash_file('sha256', $planPath) . '"';
    $clientEtag = $_SERVER['HTTP_IF_NONE_MATCH'] ?? '';
    if (is_string($clientEtag) && trim($clientEtag) === $planEtag) {
        http_response_code(304);
        header('ETag: ' . $planEtag);
        header('Cache-Control: private, no-cache');
        return;
    }
    header('Content-Type: model/gltf-binary');
    header('Content-Length: ' . (string) filesize($planPath));
    header('ETag: ' . $planEtag);
    header('Cache-Control: private, no-cache');
    readfile($planPath);
    return;
}

if ($method === 'DELETE' && preg_match('#^/scan-sessions/([^/]+)/lidar-model$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'delete_lidar_model');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':delete_lidar_model', 20, 300)) {
        return;
    }
    lidarModelStore()->deleteSession($session['id']);
    respond(200, ['deleted' => true]);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/export/lidar-model(\.ktx2|\.lite)?\.glb$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'export_lidar_model', true);
    if ($session === null) {
        return;
    }
    $variant = $m[2] ?? '';
    $compressed = $variant === '.ktx2';
    $lite = $variant === '.lite';
    if (rateLimited($repo, $session['id'] . ':' . clientIp() . ':export_lidar_model' . ($lite ? '_lite' : ''), 120, 300)) {
        return;
    }
    $store = lidarModelStore();
    if ($lite && $store->modelPath($session['id']) !== null && $store->litePath($session['id']) === null) {
        $previousLimit = ini_get('memory_limit');
        if (is_string($previousLimit) && $previousLimit !== '-1' && ini_parse_quantity($previousLimit) < ini_parse_quantity(\VuuroScan\Export\LidarModelLite::MEMORY_LIMIT)) {
            ini_set('memory_limit', \VuuroScan\Export\LidarModelLite::MEMORY_LIMIT);
        }
        $built = $store->buildLite($session['id']);
        if (!$built['ok']) {
            respondError(404, 'no_lidar_model_lite', 'The light version of this 3D scan model could not be made: ' . $built['message'] . '. Use the normal model instead.');
            return;
        }
    }
    $modelPath = $compressed ? $store->ktx2Path($session['id']) : ($lite ? $store->litePath($session['id']) : $store->modelPath($session['id']));
    if ($modelPath === null) {
        if ($compressed && $store->modelPath($session['id']) !== null) {
            respondError(404, 'no_lidar_model_ktx2', 'The compressed photos of this 3D scan model are not ready. Use the normal model instead.');
            return;
        }
        respondError(404, 'no_lidar_model', 'No 3D scan model has been uploaded for this session yet.');
        return;
    }
    $meta = $store->meta($session['id']) ?? [];
    clearstatcache(true, $modelPath);
    $modelEtag = '"' . (string) ($meta['sha256'] ?? md5_file($modelPath)) . ($compressed || $lite ? ($compressed ? '-ktx2-' : '-lite-') . (string) filemtime($modelPath) . '-' . (string) filesize($modelPath) : '') . '"';
    $clientEtag = $_SERVER['HTTP_IF_NONE_MATCH'] ?? '';
    if (is_string($clientEtag) && trim($clientEtag) === $modelEtag) {
        http_response_code(304);
        header('ETag: ' . $modelEtag);
        header('Cache-Control: private, no-cache');
        return;
    }
    header('Content-Type: model/gltf-binary');
    header('Content-Length: ' . (string) filesize($modelPath));
    header('X-Model-Bytes: ' . (string) filesize($modelPath));
    header('ETag: ' . $modelEtag);
    header('Cache-Control: private, no-cache');
    readfile($modelPath);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/export/dollhouse\.glb$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'export_dollhouse', true);
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':export_dollhouse', 30, 300)) {
        return;
    }
    $floorPlan = $repo->findFloorPlan($session['id']);
    if ($floorPlan === null) {
        respondError(404, 'no_floor_plan_yet', 'This session doesn\'t have a captured floor plan yet. Capture at least one room before exporting.');
        return;
    }
    if ($floorPlan['rooms'] === []) {
        respondError(422, 'no_floor_plan_geometry', 'This is a notes-only session, so there is no 3D geometry to draw.');
        return;
    }
    $glbEtag = '"' . md5(DollhouseGltfWriter::VERSION . '|' . $session['id'] . '|' . json_encode($floorPlan['rooms'], JSON_THROW_ON_ERROR)
        . '|' . json_encode($floorPlan['photos_360'] ?? [], JSON_THROW_ON_ERROR)) . '"';
    $clientEtag = $_SERVER['HTTP_IF_NONE_MATCH'] ?? '';
    if (is_string($clientEtag) && trim($clientEtag) === $glbEtag) {
        http_response_code(304);
        header('ETag: ' . $glbEtag);
        header('Cache-Control: private, no-cache');
        return;
    }
    $sessionIdForPhotos = $session['id'];
    $photoLoader = static function (string $url) use ($sessionIdForPhotos): ?string {
        $filePath = ownedPhotoFilePath($sessionIdForPhotos, $url);
        if ($filePath === null) {
            return null;
        }
        $bytes = file_get_contents($filePath);
        return $bytes === false ? null : $bytes;
    };
    $dollhouseWriter = new DollhouseGltfWriter();
    try {
        $glb = $dollhouseWriter->write($floorPlan, $photoLoader);
    } catch (\InvalidArgumentException $e) {
        respondError(422, 'unrenderable_dollhouse', "This floor plan couldn't be drawn in 3D: " . $e->getMessage());
        return;
    } catch (\Throwable $e) {
        error_log("VuuroScan " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
        respondError(500, 'internal_error', 'Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.');
        return;
    }
    if ($dollhouseWriter->lastLod() !== 'full') {
        error_log('VuuroScan dollhouse for session ' . $session['id'] . ' drawn at reduced detail: ' . $dollhouseWriter->lastLod());
    }
    header('X-Dollhouse-Lod: ' . $dollhouseWriter->lastLod());
    header('Content-Type: model/gltf-binary');
    header('ETag: ' . $glbEtag);
    header('Cache-Control: private, no-cache');
    echo $glb;
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/export/floorplan\.pdf$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'export_pdf');
    if ($session === null) {
        return;
    }



    if (rateLimited($repo, $session['id'] . ':export_pdf', 30, 300)) {
        return;
    }

    $floorPlan = $repo->findFloorPlan($session['id']);
    if ($floorPlan === null) {
        respondError(404, 'no_floor_plan_yet', 'This session doesn\'t have a captured floor plan yet. Capture at least one room before exporting.');
        return;
    }

    $layout = $_GET['layout'] ?? 'auto';
    if (!in_array($layout, ['auto', 'tiles'], true)) {
        respondError(422, 'invalid_layout', "'layout' must be 'auto' or 'tiles' if given.");
        return;
    }
    $roomId = isset($_GET['room_id']) ? (string) $_GET['room_id'] : null;
    $unit = $_GET['unit'] ?? \VuuroScan\Export\UnitFormatter::METRIC;
    if (!in_array($unit, \VuuroScan\Export\UnitFormatter::VALID, true)) {
        respondError(422, 'invalid_unit', "'unit' must be 'metric' or 'imperial' if given.");
        return;
    }
    $label = isset($_GET['label']) ? trim((string) $_GET['label']) : null;
    if ($label !== null && mb_strlen($label, 'UTF-8') > 120) {
        respondError(422, 'field_too_long', "'label' is too long. Please keep it to 120 characters or fewer.", ['field' => 'label', 'max_length' => 120]);
        return;
    }
    $planStyle = parseFloorPlanStyleFromQuery($settings->planStyleFor((string) $session['purpose']) === 'full' ? 'default' : 'funda');
    $exportLanguage = exportLanguageFromQuery($settings);

    $photoLoader = static function (string $url) use ($session): ?string {
        $filePath = ownedPhotoFilePath($session['id'], $url);
        return $filePath !== null ? file_get_contents($filePath) : null;
    };

    $changes = null;
    if (compareRequested()) {
        $pair = resolveComparison($repo, $session);
        if ($pair === null) {
            return;
        }
        [$earlier, $later, $earlierPlan, $laterPlan] = $pair;
        if ($later['id'] === $session['id'] && !$planStyle->isFunda && $roomId === null) {
            [$areaChangeM2, $areaChangePercent] = $settings->areaChangeThresholds();
            $changes = [
                'earlier' => comparisonScanSummary($earlier, $earlierPlan),
                ...ScanComparison::compare($earlierPlan, $laterPlan, $areaChangeM2, $areaChangePercent),
            ];
        }
    }

    try {
        $pdf = ExportLanguage::run($exportLanguage, static fn () => (new FloorPlanPdfRenderer())->render($floorPlan, $layout, $roomId, $unit, $label, $photoLoader, $planStyle, $changes));
    } catch (\InvalidArgumentException $e) {
        respondError(422, 'unrenderable_floor_plan', "This floor plan couldn't be rendered: " . $e->getMessage());
        return;
    } catch (\Throwable $e) {
        error_log("VuuroScan " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
        respondError(500, 'internal_error', "Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.");
        return;
    }
    header('Cache-Control: private, no-store');
    header('Content-Type: application/pdf');
    echo $pdf;
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/compare$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'compare');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':compare', 60, 300)) {
        return;
    }
    $pair = resolveComparison($repo, $session);
    if ($pair === null) {
        return;
    }
    [$earlier, $later, $earlierPlan, $laterPlan] = $pair;
    [$areaChangeM2, $areaChangePercent] = $settings->areaChangeThresholds();
    respond(200, [
        'property_id' => $session['property_id'],
        'unit_id' => $session['unit_id'],
        'organisation_id' => $session['organisation_id'],
        'earlier' => comparisonScanSummary($earlier, $earlierPlan),
        'later' => comparisonScanSummary($later, $laterPlan),
        ...ScanComparison::compare($earlierPlan, $laterPlan, $areaChangeM2, $areaChangePercent),
    ]);
    return;
}

const CLIENT_EVENT_KINDS = ['photo_step_summary', 'app_session_report'];
const MAX_CLIENT_EVENT_BYTES = 64 * 1024;

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/client-events$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'client_event');
    if ($session === null) {
        return;
    }
    $sessionId = $session['id'];

    if (rateLimited($repo, $sessionId . ':client_event', 60, 300)) {
        return;
    }

    if (strlen($rawRequestBody) > MAX_CLIENT_EVENT_BYTES) {
        respondError(413, 'client_event_too_large', 'This diagnostics report is too large.', ['max_bytes' => MAX_CLIENT_EVENT_BYTES]);
        return;
    }
    $body = json_body($rawRequestBody);
    $kind = $body['kind'] ?? null;
    if (!is_string($kind) || !in_array($kind, CLIENT_EVENT_KINDS, true)) {
        respondError(422, 'unknown_client_event_kind', "Please send a known 'kind'.", ['allowed' => CLIENT_EVENT_KINDS]);
        return;
    }
    $payload = $body['payload'] ?? null;
    if (!is_array($payload) || ($payload !== [] && array_is_list($payload))) {
        respondError(422, 'client_event_payload_must_be_object', "'payload' must be a JSON object.");
        return;
    }

    respond(201, $repo->addClientEvent($sessionId, $kind, $payload));
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/client-events$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'view_client_events');
    if ($session === null) {
        return;
    }

    if (rateLimited($repo, $session['id'] . ':view_client_events', 120, 300)) {
        return;
    }

    respond(200, ['scan_session_id' => $session['id'], 'client_events' => $repo->clientEvents($session['id'])]);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/access-log$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'view_access_log');
    if ($session === null) {
        return;
    }

    if (rateLimited($repo, $session['id'] . ':view_access_log', 120, 300)) {
        return;
    }

    respond(200, ['scan_session_id' => $session['id'], 'access_log' => $repo->accessLog($session['id'])]);
    return;
}

if ($method === 'DELETE' && preg_match('#^/scan-sessions/([^/]+)$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'delete_session');
    if ($session === null) {
        return;
    }

    if (rateLimited($repo, $session['id'] . ':delete_session', 10, 300)) {
        return;
    }

    $deletedByAdmin = adminAuthorized();
    if ($deletedByAdmin) {
        $repo->logAdminAction('delete_scan', $session, clientIp());
        error_log('VuuroScan admin deleted scan ' . $session['id'] . ' (' . $session['property_id'] . ' / ' . $session['unit_id'] . ' / ' . $session['organisation_id'] . ') from ' . clientIp());
    }
    $repo->deleteSession($session['id']);
    deleteSessionPhotoDir($session['id']);

    respond(200, ['deleted' => true]);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'read');
    if ($session === null) {
        return;
    }

    if (rateLimited($repo, $session['id'] . ':read', 120, 300)) {
        return;
    }

    $floorPlan = $repo->findFloorPlan($session['id']);
    if ($floorPlan === null) {
        respond(200, ['scan_session_id' => $session['id'], 'status' => $session['status'], 'floor_plan' => null]);
        return;
    }

    respond(200, attachTourMetadata($floorPlan, $session, presented_token(), $settings));
    return;
}


if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/publish-to-platform$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'publish_to_platform');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':publish_to_platform', 10, 300)) {
        return;
    }

    $webhookUrl = getenv('SCAN_SERVICE_PLATFORM_WEBHOOK_URL');
    if (!is_string($webhookUrl) || $webhookUrl === '') {
        respondError(503, 'platform_webhook_not_configured', 'Push-to-platform is not configured on this server. Set SCAN_SERVICE_PLATFORM_WEBHOOK_URL to enable it.');
        return;
    }
    if (!preg_match('#^https?://#i', $webhookUrl)) {
        respondError(500, 'invalid_platform_webhook_url', 'The configured platform webhook URL is not a valid HTTP(S) URL.');
        return;
    }

    $floorPlan = $repo->findFloorPlan($session['id']);
    if ($floorPlan === null) {
        respondError(404, 'no_floor_plan_yet', 'This session has no captured floor plan yet - nothing to publish.');
        return;
    }

    $selfBase = publicBaseUrl();

    $payload = [
        'event' => 'scan.published',
        'published_at' => gmdate('c'),
        'scan_service_base_url' => $selfBase,
        'session' => [
            'id' => $session['id'],
            'property_id' => $session['property_id'],
            'unit_id' => $session['unit_id'],
            'organisation_id' => $session['organisation_id'],
            'purpose' => $session['purpose'],
            'created_at' => $session['created_at'],
            'occupied' => (bool) $session['occupied'],
            'consent_obtained' => (bool) $session['consent_obtained'],
        ],
        'floor_plan' => $floorPlan,
        'exports' => [
            'png' => "{$selfBase}/scan-sessions/{$session['id']}/export/floorplan.png",
            'pdf' => "{$selfBase}/scan-sessions/{$session['id']}/export/floorplan.pdf",
            'svg' => "{$selfBase}/scan-sessions/{$session['id']}/export/floorplan.svg",
        ],
        'api' => [
            'get_session' => "{$selfBase}/scan-sessions/{$session['id']}",
            'auth_header' => 'X-Admin-Api-Key',
        ],
    ];

    try {
        $payloadJson = json_encode($payload, JSON_PRESERVE_ZERO_FRACTION | JSON_THROW_ON_ERROR);
    } catch (\JsonException $e) {
        $repo->logAccess($session['id'], 'publish_to_platform', 'failed_encoding');
        respondError(500, 'publish_encoding_failed', 'Could not encode the scan payload for delivery.');
        return;
    }

    $context = stream_context_create([
        'http' => [
            'method' => 'POST',
            'header' => "Content-Type: application/json\r\n" .
                        "X-Vuuro-Scan-Session: {$session['id']}\r\n" .
                        "Content-Length: " . strlen($payloadJson) . "\r\n",
            'content' => $payloadJson,
            'timeout' => 15,
            'ignore_errors' => true,
        ],
    ]);

    $responseBody = @file_get_contents($webhookUrl, false, $context);
    $responseCode = 0;
    if (isset($http_response_header[0]) && preg_match('#^HTTP/\S+\s+(\d+)#', $http_response_header[0], $statusMatch)) {
        $responseCode = (int) $statusMatch[1];
    }

    if ($responseBody === false && $responseCode === 0) {
        $repo->logAccess($session['id'], 'publish_to_platform', 'failed_transport');
        respondError(502, 'platform_unreachable', 'Could not reach the platform webhook URL. Check that the URL is correct and reachable from the Scan Service host.');
        return;
    }

    if ($responseCode < 200 || $responseCode >= 300) {
        $repo->logAccess($session['id'], 'publish_to_platform', 'failed_status_' . $responseCode);
        respondError(502, 'platform_rejected', 'The platform returned HTTP ' . $responseCode . '. The scan was NOT published.', [
            'platform_status' => $responseCode,
            'platform_response' => substr((string) $responseBody, 0, 500),
        ]);
        return;
    }

    $repo->logAccess($session['id'], 'publish_to_platform', 'published');
    respond(200, [
        'published' => true,
        'platform_status' => $responseCode,
        'platform_response' => substr((string) $responseBody, 0, 500),
    ]);
    return;
}

if ($method === 'POST' && preg_match('#^/scan-sessions/([^/]+)/objects/batch$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'update_objects');
    if ($session === null) {
        return;
    }
    $sessionId = $session['id'];

    if (rateLimited($repo, $sessionId . ':update_objects', 60, 300)) {
        return;
    }

    $body = json_body($rawRequestBody);
    if (!isset($body['changes']) || !is_array($body['changes']) || !array_is_list($body['changes'])) {
        respondError(422, 'missing_changes', "Please include a 'changes' array of object updates.");
        return;
    }
    if (count($body['changes']) === 0) {
        respondError(422, 'empty_changes', "The 'changes' array must contain at least one entry.");
        return;
    }
    if (count($body['changes']) > 500) {
        respondError(422, 'too_many_changes', 'A maximum of 500 changes per request is allowed.');
        return;
    }
    foreach ($body['changes'] as $i => $change) {
        if (!is_array($change) || !isset($change['room_id']) || !is_string($change['room_id']) || $change['room_id'] === '') {
            respondError(422, 'invalid_change', "changes[$i].room_id is required and must be a non-empty string.");
            return;
        }
        if (!isset($change['object_id']) || !is_string($change['object_id']) || $change['object_id'] === '') {
            respondError(422, 'invalid_change', "changes[$i].object_id is required and must be a non-empty string.");
            return;
        }
        if (array_key_exists('custom_name', $change) && $change['custom_name'] !== null && !is_string($change['custom_name'])) {
            respondError(422, 'invalid_change', "changes[$i].custom_name must be a string or null.");
            return;
        }
        if (array_key_exists('excluded', $change) && !is_bool($change['excluded'])) {
            respondError(422, 'invalid_change', "changes[$i].excluded must be a boolean.");
            return;
        }
        if (array_key_exists('delete', $change) && !is_bool($change['delete'])) {
            respondError(422, 'invalid_change', "changes[$i].delete must be a boolean.");
            return;
        }
    }

    try {
        $floorPlan = $repo->batchUpdateObjects($sessionId, $body['changes']);
    } catch (\RuntimeException $e) {
        respondError(409, 'no_floor_plan_yet', $e->getMessage());
        return;
    } catch (\InvalidArgumentException $e) {
        respondError(422, 'invalid_object_change', $e->getMessage());
        return;
    } catch (\Throwable $e) {
        error_log("VuuroScan " . get_class($e) . ": " . $e->getMessage() . " at " . $e->getFile() . ":" . $e->getLine());
        respondError(500, 'internal_error', "Something went wrong on our end while handling that request. Please try again in a moment, and if it keeps happening, let us know what you were doing.");
        return;
    }

    respond(200, $floorPlan);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/tour-readiness$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'view_tour_readiness');
    if ($session === null) {
        return;
    }
    $sessionId = $session['id'];

    if (rateLimited($repo, $sessionId . ':view_tour_readiness', 120, 300)) {
        return;
    }

    $floorPlan = $repo->findFloorPlan($sessionId);
    if ($floorPlan === null) {
        respondError(404, 'no_floor_plan_yet', 'This session has no captured rooms yet.');
        return;
    }

    $photosByRoom = [];
    foreach ((new Photo360Repository($db))->serializedForSession($sessionId) as $photo) {
        $photosByRoom[(string) $photo['room_id']][] = $photo;
    }
    $readinessRooms = [];
    foreach ($floorPlan['rooms'] as $roomEntry) {
        $entryCopy = $roomEntry;
        $entryCopy['photos'] = $photosByRoom[(string) $roomEntry['room_id']] ?? [];
        $readinessRooms[] = $entryCopy;
    }
    $standsResult = \VuuroScan\Export\TourStands::compute($readinessRooms);

    respond(200, ['scan_session_id' => $sessionId] + \VuuroScan\Export\TourReadiness::compute($readinessRooms, $standsResult['stands_by_room']));
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/tour\.json$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'read_tour', true);
    if ($session === null) {
        return;
    }
    $sessionId = $session['id'];

    if (rateLimited($repo, $sessionId . ':read_tour', 60, 300)) {
        return;
    }

    $floorPlan = $repo->findFloorPlan($sessionId);
    if ($floorPlan === null) {
        respondError(404, 'no_floor_plan_yet', 'This session has no captured rooms yet.');
        return;
    }

    $photoRepo = new Photo360Repository($db);
    $photos = $photoRepo->serializedForSession($sessionId);
    $photosByRoom = [];
    foreach ($photos as $photo) {
        $photosByRoom[(string) $photo['room_id']][] = $photo;
    }
    $planLayout = tourPlanLayout($floorPlan['rooms']);
    $overlapRoomIds = [];
    $candidatesByGroup = [];
    foreach ($floorPlan['rooms'] as $i => $candidate) {
        if (isset($candidate['structure_origin_m']) && is_array($candidate['structure_origin_m'])) {
            $candidatesByGroup[$planLayout[$i]['group'] ?? ''][$i] = $candidate;
        }
    }
    foreach ($candidatesByGroup as $groupCandidates) {
        $candidateIndex = array_keys($groupCandidates);
        foreach (\VuuroScan\Export\FusionOverlapDetector::detect(array_values($groupCandidates)) as $ci) {
            $orig = $candidateIndex[$ci] ?? null;
            if ($orig !== null && isset($floorPlan['rooms'][$orig]['room_id'])) {
                $overlapRoomIds[(string) $floorPlan['rooms'][$orig]['room_id']] = true;
            }
        }
    }

    $base = publicBaseUrl();
    $tourLang = tourLanguage($settings);
    $planImageUrl = $base . "/scan-sessions/{$sessionId}/export/floorplan.png?style=auto&lang=" . urlencode($tourLang) . "&unit=metric";
    $viewerUrl = $base . '/tour/' . rawurlencode($sessionId) . '?token=' . rawurlencode((string) ($repo->viewToken($session) ?? '')) . '&lang=' . rawurlencode($tourLang);

    $tourRooms = [];
    foreach ($floorPlan['rooms'] as $roomEntry) {
        $entryCopy = $roomEntry;
        $entryCopy['photos'] = $photosByRoom[(string) $roomEntry['room_id']] ?? [];
        $tourRooms[] = $entryCopy;
    }
    $standsResult = \VuuroScan\Export\TourStands::compute($tourRooms);

    $skyboxes = skyboxStore();
    $skyboxPhotoPath = static fn (string $url): ?string => ownedPhotoFilePath($sessionId, $url);
    $skyboxPlan = $skyboxes->plan($sessionId, $standsResult['stands_by_room'], $photosByRoom, $skyboxPhotoPath);
    foreach ($skyboxPlan['ready'] as $skyRoomId => $readyStands) {
        foreach ($readyStands as $standIndex => $sky) {
            $skyBaseUrl = $base . "/scan-sessions/{$sessionId}/skybox/{$sky['key']}/";
            $standsResult['stands_by_room'][$skyRoomId][$standIndex]['skybox'] = [
                'base_url' => $skyBaseUrl,
                'size' => $sky['size'],
            ];
            if ($sky['depth'] !== null) {
                $standsResult['stands_by_room'][$skyRoomId][$standIndex]['skybox']['depth'] = [
                    'url' => $skyBaseUrl . 'depth.bin',
                    'size' => $sky['depth']['size'],
                    'center_m' => $sky['depth']['center_m'],
                ];
            }
        }
    }

    $rooms = [];
    foreach ($floorPlan['rooms'] as $roomIndex => $room) {
        $rooms[] = [
            'room_id' => (string) $room['room_id'],
            'label' => \VuuroScan\RoomType::planName($room),
            'floor' => $room['floor'] ?? null,
            'floor_area_m2' => (float) $room['floor_area_m2'],
            'headroom_area_m2' => isset($room['headroom_area_m2']) && is_numeric($room['headroom_area_m2']) ? (float) $room['headroom_area_m2'] : null,
            'outline_m' => $room['outline_m'],
            'structure_origin_m' => $room['structure_origin_m'] ?? null,
            'heading_deg' => $room['heading_deg'] ?? null,
            'height_m' => isset($room['height_m']) && is_numeric($room['height_m']) && (float) $room['height_m'] > 0 ? (float) $room['height_m'] : null,
            'open_edges' => array_values(array_filter(
                is_array($room['open_edges'] ?? null) ? $room['open_edges'] : [],
                static fn ($edge): bool => is_int($edge) && $edge >= 0 && $edge < count($room['outline_m'])
            )),
            'overlap' => isset($overlapRoomIds[(string) $room['room_id']]),
            'room_type' => is_array($room['room_type'] ?? null) && is_string($room['room_type']['confirmed'] ?? null) && trim($room['room_type']['confirmed']) !== '' ? trim($room['room_type']['confirmed']) : null,
            'openings' => tourOpenings($room['openings'] ?? null),
            'plan_group' => $planLayout[$roomIndex]['group'] ?? '',
            'plan_pose' => $planLayout[$roomIndex]['pose'] ?? null,
            'photos' => $photosByRoom[(string) $room['room_id']] ?? [],
            'stands' => $standsResult['stands_by_room'][(string) $room['room_id']] ?? [],
        ];
    }

    respond(200, [
        'session_id' => $sessionId,
        'property_id' => (string) $session['property_id'],
        'unit_id' => (string) $session['unit_id'],
        'organisation_id' => (string) $session['organisation_id'],
        'viewer_url' => $viewerUrl,
        'plan_image_url' => $planImageUrl,
        'dollhouse_glb_url' => $floorPlan['rooms'] !== [] ? ($base . "/scan-sessions/{$sessionId}/export/dollhouse.glb") : null,
        'lidar_model' => lidarModelInfo($sessionId),
        'lidar_highlights' => lidarHighlightList($sessionId),
        'rooms' => $rooms,
        'features' => ['walkthrough' => $standsResult['walkthrough']],
    ]);
    if ($skyboxPlan['pending'] !== [] && finishResponseEarly()) {
        ignore_user_abort(true);
        set_time_limit(0);
        $skyboxDeadline = microtime(true) + SKYBOX_BACKGROUND_SECONDS;
        foreach ($skyboxPlan['pending'] as $next) {
            if (microtime(true) > $skyboxDeadline || !$skyboxes->build($sessionId, $next['room_id'], $next['stand_id'], $next['key'], $next['photos'], $skyboxPhotoPath, $next['center_m'])) {
                break;
            }
        }
    }
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/skybox/([a-f0-9]{24})/depth\.bin$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'read_photo_upload', true);
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':' . clientIp() . ':read_photo_upload', 600, 300)) {
        return;
    }
    $depthPath = skyboxStore()->depthPath($session['id'], $m[2]);
    if ($depthPath === null) {
        respondError(404, 'skybox_depth_not_found', 'The depth for this 360 view is not ready yet.');
        return;
    }
    header('Content-Type: application/octet-stream');
    header('Cache-Control: private, max-age=86400, immutable');
    header('Vary: Accept-Encoding');
    if (str_contains(strtolower((string) ($_SERVER['HTTP_ACCEPT_ENCODING'] ?? '')), 'gzip')) {
        header('Content-Encoding: gzip');
        header('Content-Length: ' . filesize($depthPath));
        readfile($depthPath);
    } else {
        readgzfile($depthPath);
    }
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/skybox/([a-f0-9]{24})/([a-z])\.jpg$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'read_photo_upload', true);
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':' . clientIp() . ':read_photo_upload', 600, 300)) {
        return;
    }
    $facePath = skyboxStore()->facePath($session['id'], $m[2], $m[3]);
    if ($facePath === null) {
        respondError(404, 'skybox_not_found', 'This 360 view is not ready yet.');
        return;
    }
    header('Content-Type: image/jpeg');
    header('Cache-Control: private, max-age=86400, immutable');
    readfile($facePath);
    return;
}

if ($method === 'GET' && preg_match('#^/scan-sessions/([^/]+)/export/vuuroscan$#', $path, $m)) {
    $session = authorizeSession($repo, $m[1], 'export_vuuroscan');
    if ($session === null) {
        return;
    }
    if (rateLimited($repo, $session['id'] . ':export_vuuroscan', 30, 300)) {
        return;
    }

    $floorPlan = $repo->findFloorPlan($session['id']);
    if ($floorPlan === null) {
        respondError(404, 'no_floor_plan_yet', 'This session doesn\'t have a captured floor plan yet. Capture at least one room before exporting.');
        return;
    }

    $bundleStyle = FloorPlanStyle::from($settings->planStyleFor((string) $session['purpose']) === 'full' ? 'default' : 'funda');
    $pngBytes = null;
    try {
        $pngBytes = ExportLanguage::run(defaultExportLanguage($settings), static fn () => (new FloorPlanImageRenderer())->render($floorPlan, 'auto', null, \VuuroScan\Export\UnitFormatter::METRIC, null, $bundleStyle));
    } catch (\Throwable $e) {
        $pngBytes = null;
    }

    $pdfBytes = null;
    try {
        $photoLoader = static function (string $url) use ($session): ?string {
            $filePath = ownedPhotoFilePath($session['id'], $url);
            return $filePath !== null ? file_get_contents($filePath) : null;
        };
        $pdfBytes = ExportLanguage::run(defaultExportLanguage($settings), static fn () => (new FloorPlanPdfRenderer())->render($floorPlan, 'auto', null, \VuuroScan\Export\UnitFormatter::METRIC, null, $photoLoader, $bundleStyle));
    } catch (\Throwable $e) {
        $pdfBytes = null;
    }

    $maxEmbedBytes = 20 * 1024 * 1024;
    $pngOmitted = false;
    $pdfOmitted = false;
    if ($pngBytes !== null && strlen($pngBytes) > $maxEmbedBytes) {
        $pngBytes = null;
        $pngOmitted = true;
    }
    if ($pdfBytes !== null && strlen($pdfBytes) > $maxEmbedBytes) {
        $pdfBytes = null;
        $pdfOmitted = true;
    }

    $selfBase = publicBaseUrl();

    $payload = [
        'format' => 'vuuroscan/1',
        'exported_at' => gmdate('c'),
        'scan_service_base_url' => $selfBase,
        'session' => [
            'id' => $session['id'],
            'property_id' => $session['property_id'],
            'unit_id' => $session['unit_id'],
            'organisation_id' => $session['organisation_id'],
            'purpose' => $session['purpose'],
            'created_at' => $session['created_at'],
            'occupied' => (bool) $session['occupied'],
            'consent_obtained' => (bool) $session['consent_obtained'],
        ],
        'floor_plan' => $floorPlan,
        'exports' => [
            'png_base64' => $pngBytes !== null ? base64_encode($pngBytes) : null,
            'pdf_base64' => $pdfBytes !== null ? base64_encode($pdfBytes) : null,
            'png_omitted_too_large' => $pngOmitted,
            'pdf_omitted_too_large' => $pdfOmitted,
        ],
    ];

    $secret = getenv('SCAN_SERVICE_EXPORT_SECRET');
    $bundle = $payload;
    if (is_string($secret) && $secret !== '') {
        $canonical = canonicalJson($payload);
        $bundle['signature'] = [
            'algorithm' => 'hmac-sha256',
            'value' => hash_hmac('sha256', $canonical, $secret),
        ];
    } else {
        $bundle['signature'] = null;
        $bundle['signature_note'] = 'No SCAN_SERVICE_EXPORT_SECRET configured on this Scan Service. This bundle is unsigned.';
    }

    $safeProp = preg_replace('/[^A-Za-z0-9_\-]/', '-', (string) $session['property_id']);
    $safeUnit = preg_replace('/[^A-Za-z0-9_\-]/', '-', (string) $session['unit_id']);
    $filename = 'scan-' . $safeProp . '-' . $safeUnit . '.vuuroscan';

    header('Content-Type: application/json; charset=utf-8');
    header('Content-Disposition: attachment; filename="' . $filename . '"');
    echo json_encode($bundle, JSON_PRETTY_PRINT | JSON_PRESERVE_ZERO_FRACTION | JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR);
    return;
}

if ($method === 'POST' && $path === '/imported-scans') {
    if (!adminAuthorized()) {
        if (rateLimited($repo, clientIp() . ':denied_admin_auth:import', 20, 300)) {
            return;
        }
        respondError(401, 'invalid_or_missing_admin_api_key', 'This request needs a valid admin key. Include the X-Admin-Api-Key header.');
        return;
    }
    if (rateLimited($repo, clientIp() . ':admin_import', 30, 300)) {
        return;
    }

    if (!isset($_FILES['file']) || !is_array($_FILES['file'])) {
        respondError(422, 'missing_file', "Please include a 'file' field (multipart/form-data) with the .vuuroscan bundle.");
        return;
    }

    $upload = $_FILES['file'];
    if ($upload['error'] !== UPLOAD_ERR_OK) {
        respondError(422, 'upload_failed', 'The upload failed. Please try again.');
        return;
    }

    $raw = @file_get_contents($upload['tmp_name']);
    if ($raw === false || $raw === '') {
        respondError(422, 'empty_file', 'The uploaded file was empty.');
        return;
    }

    $bundle = json_decode($raw, true);
    if (!is_array($bundle)) {
        respondError(422, 'invalid_json', 'The uploaded file is not valid JSON.');
        return;
    }

    if (($bundle['format'] ?? null) !== 'vuuroscan/1') {
        respondError(422, 'unsupported_format', "Only .vuuroscan bundles with format 'vuuroscan/1' are accepted.");
        return;
    }

    $secret = getenv('SCAN_SERVICE_EXPORT_SECRET');
    $signature = verifyBundleSignature($bundle, is_string($secret) ? $secret : null);

    if ($signature['status'] === 'invalid') {
        respondError(422, 'signature_invalid', "The bundle's HMAC signature does not match. The file may have been tampered with, or it was signed with a different export secret than the one configured on this server.");
        return;
    }

    $sessionBlock = $bundle['session'] ?? null;
    $floorPlan = $bundle['floor_plan'] ?? null;
    if (!is_array($sessionBlock) || !is_array($floorPlan)) {
        respondError(422, 'malformed_bundle', 'The bundle is missing the session or floor_plan section.');
        return;
    }

    foreach (['id', 'property_id', 'unit_id', 'organisation_id', 'purpose'] as $field) {
        $optional = $field === 'unit_id' || $field === 'organisation_id';
        if (!isset($sessionBlock[$field]) || !is_string($sessionBlock[$field]) || (!$optional && $sessionBlock[$field] === '')) {
            respondError(422, 'malformed_bundle', "The bundle's session.$field is missing or invalid.");
            return;
        }
    }

    if (!isset($floorPlan['rooms']) || !is_array($floorPlan['rooms'])) {
        respondError(422, 'malformed_bundle', "The bundle's floor_plan.rooms is missing or invalid.");
        return;
    }

    $importId = \VuuroScan\ScanSessionRepository::uuid();
    $record = [
        'import_id' => $importId,
        'format' => (string) $bundle['format'],
        'exported_at' => is_string($bundle['exported_at'] ?? null) ? $bundle['exported_at'] : gmdate('c'),
        'imported_at' => gmdate('c'),
        'scan_service_base_url' => is_string($bundle['scan_service_base_url'] ?? null) ? $bundle['scan_service_base_url'] : '',
        'session_id' => (string) $sessionBlock['id'],
        'property_id' => (string) $sessionBlock['property_id'],
        'unit_id' => (string) $sessionBlock['unit_id'],
        'organisation_id' => (string) $sessionBlock['organisation_id'],
        'purpose' => (string) $sessionBlock['purpose'],
        'signature_status' => $signature['status'],
        'signature_algorithm' => $signature['algorithm'],
        'payload_json' => json_encode($bundle, JSON_PRESERVE_ZERO_FRACTION | JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR),
    ];

    try {
        $stored = $repo->insertImportedScan($record);
    } catch (\Throwable $e) {
        error_log('Import failed: ' . $e->getMessage() . "\n" . $e->getTraceAsString());
        respondError(500, 'import_failed', 'Could not save the imported scan.');
        return;
    }

    respond(201, $stored);
    return;
}

if ($method === 'GET' && $path === '/imported-scans') {
    if (!adminAuthorized()) {
        if (rateLimited($repo, clientIp() . ':denied_admin_auth:imports_list', 20, 300)) {
            return;
        }
        respondError(401, 'invalid_or_missing_admin_api_key', 'This request needs a valid admin key. Include the X-Admin-Api-Key header.');
        return;
    }
    if (rateLimited($repo, clientIp() . ':admin_imports_list', 60, 300)) {
        return;
    }

    $propertyId = isset($_GET['property_id']) && is_string($_GET['property_id']) && $_GET['property_id'] !== '' ? $_GET['property_id'] : null;
    $unitId = isset($_GET['unit_id']) && is_string($_GET['unit_id']) && $_GET['unit_id'] !== '' ? $_GET['unit_id'] : null;
    $organisationId = isset($_GET['organisation_id']) && is_string($_GET['organisation_id']) && $_GET['organisation_id'] !== '' ? $_GET['organisation_id'] : null;

    respond(200, ['imports' => $repo->findImportedScans($propertyId, $unitId, $organisationId)]);
    return;
}

if ($method === 'GET' && preg_match('#^/imported-scans/([^/]+)$#', $path, $m)) {
    if (!adminAuthorized()) {
        if (rateLimited($repo, clientIp() . ':denied_admin_auth:imports_read', 20, 300)) {
            return;
        }
        respondError(401, 'invalid_or_missing_admin_api_key', 'This request needs a valid admin key. Include the X-Admin-Api-Key header.');
        return;
    }
    if (rateLimited($repo, clientIp() . ':admin_imports_read', 120, 300)) {
        return;
    }

    $import = $repo->findImportedScan($m[1]);
    if ($import === null) {
        respondError(404, 'import_not_found', 'No imported scan with that id exists on this server.');
        return;
    }

    respond(200, $import);
    return;
}

if (($method === 'GET' && $path === '/admin/auto-builds') || ($method === 'POST' && preg_match('#^/admin/auto-builds/([^/]+)/state$#', $path, $buildStateMatch) === 1)) {
    if (!adminAuthorized()) {
        if (rateLimited($repo, clientIp() . ':denied_admin_auth:auto_builds', 20, 300)) {
            return;
        }
        respondError(401, 'invalid_or_missing_admin_api_key', 'This request needs a valid admin key. Include the X-Admin-Api-Key header.');
        return;
    }
    if (rateLimited($repo, clientIp() . ':admin_auto_builds', 120, 300)) {
        return;
    }
    if ($method === 'GET') {
        $onlySession = trim((string) ($_GET['session'] ?? ''));
        $queue = array_values(array_filter(
            autoBuildPending(__DIR__ . '/../data', $onlySession === '' ? null : $onlySession),
            static fn (array $item): bool => $repo->find($item['session_id']) !== null
        ));
        respond(200, ['pending' => $queue]);
        return;
    }
    $buildSession = $repo->find($buildStateMatch[1]);
    if ($buildSession === null) {
        respondError(404, 'session_not_found', 'There is no scan with that ID on this server.');
        return;
    }
    $recorded = autoBuildRecord(__DIR__ . '/../data', (string) $buildSession['id'], json_body($rawRequestBody));
    if (!$recorded['ok']) {
        respondError($recorded['status'], $recorded['code'], $recorded['message']);
        return;
    }
    $repo->logAccess((string) $buildSession['id'], 'auto_build', 'remote_' . (string) $recorded['build']['state']);
    respond(200, ['build' => $recorded['build']]);
    return;
}

if ($method === 'GET' && ($path === '/admin/storage' || preg_match('#^/admin/storage/([^/]+)$#', $path, $storageMatch) === 1)) {
    if (!adminAuthorized()) {
        if (rateLimited($repo, clientIp() . ':denied_admin_auth:storage', 20, 300)) {
            return;
        }
        respondError(401, 'invalid_or_missing_admin_api_key', 'This request needs a valid admin key. Include the X-Admin-Api-Key header.');
        return;
    }
    if (rateLimited($repo, clientIp() . ':admin_storage', 60, 300)) {
        return;
    }
    if ($path === '/admin/storage') {
        $storageSort = isset($_GET['sort']) && is_string($_GET['sort']) && $_GET['sort'] !== '' ? $_GET['sort'] : 'largest';
        if (!in_array($storageSort, STORAGE_SORTS, true)) {
            respondError(422, 'invalid_sort', 'sort must be one of: ' . implode(', ', STORAGE_SORTS) . '.');
            return;
        }
        respond(200, storageOverview($repo, 200, $storageSort));
        return;
    }
    $storageSession = $repo->find($storageMatch[1]);
    if ($storageSession === null) {
        respondError(404, 'session_not_found', 'There is no scan with that ID on this server.');
        return;
    }
    respond(200, ['id' => $storageSession['id']] + sessionStorageBytes((string) $storageSession['id']));
    return;
}

if ($method === 'DELETE' && ($path === '/admin/storage/orphans' || preg_match('#^/admin/storage/([^/]+)/(models|captures)$#', $path, $storageDelete) === 1)) {
    if (!adminAuthorized()) {
        if (rateLimited($repo, clientIp() . ':denied_admin_auth:storage_delete', 20, 300)) {
            return;
        }
        respondError(401, 'invalid_or_missing_admin_api_key', 'This request needs a valid admin key. Include the X-Admin-Api-Key header.');
        return;
    }
    if (rateLimited($repo, clientIp() . ':admin_storage_delete', 30, 300)) {
        return;
    }
    if ($path === '/admin/storage/orphans') {
        $freed = 0;
        $count = 0;
        foreach (storageOrphanFolders($repo) as $folder) {
            if ($repo->find(basename($folder)) !== null) {
                continue;
            }
            $freed += deleteStorageFolder($folder);
            $count++;
            $repo->logAdminAction('delete_orphan_folder', ['id' => basename($folder)], clientIp());
        }
        error_log('VuuroScan admin deleted ' . $count . ' folders that belong to no scan (' . $freed . ' bytes) from ' . clientIp());
        respond(200, ['deleted' => true, 'folders' => $count, 'freed_bytes' => $freed]);
        return;
    }
    $storageSession = $repo->find($storageDelete[1]);
    if ($storageSession === null) {
        respondError(404, 'session_not_found', 'There is no scan with that ID on this server.');
        return;
    }
    $storageId = (string) $storageSession['id'];
    if ((autoBuildState(__DIR__ . '/../data', $storageId)['state'] ?? '') === 'running') {
        respondError(409, 'build_running', 'The computer is building this scan now. Wait until it is done, then delete.');
        return;
    }
    $freed = sessionStorageBytes($storageId)['kinds'][$storageDelete[2]];
    if ($storageDelete[2] === 'models') {
        lidarModelStore()->deleteSession($storageId);
    } else {
        lidarCaptureStore()->deleteSession($storageId);
    }
    $repo->logAdminAction($storageDelete[2] === 'models' ? 'delete_lidar_model' : 'delete_lidar_capture', $storageSession, clientIp());
    error_log('VuuroScan admin deleted the ' . $storageDelete[2] . ' of scan ' . $storageId . ' from ' . clientIp());
    respond(200, ['deleted' => true, 'freed_bytes' => $freed] + sessionStorageBytes($storageId));
    return;
}

if ($method === 'GET' && $path === '/admin/admin-log') {
    if (!adminAuthorized()) {
        if (rateLimited($repo, clientIp() . ':denied_admin_auth:admin_log', 20, 300)) {
            return;
        }
        respondError(401, 'invalid_or_missing_admin_api_key', 'This request needs a valid admin key. Include the X-Admin-Api-Key header.');
        return;
    }
    if (rateLimited($repo, clientIp() . ':admin_log', 30, 300)) {
        return;
    }
    respond(200, ['admin_log' => $repo->adminLog()]);
    return;
}

if ($method === 'GET' && $path === '/admin/recent-identities') {
    if (!adminAuthorized()) {
        if (rateLimited($repo, clientIp() . ':denied_admin_auth:recent_identities', 20, 300)) {
            return;
        }
        respondError(401, 'invalid_or_missing_admin_api_key', 'This request needs a valid admin key. Include the X-Admin-Api-Key header.');
        return;
    }
    if (rateLimited($repo, clientIp() . ':recent_identities', 30, 300)) {
        return;
    }
    respond(200, $repo->findRecentIdentities());
    return;
}

if ($method === 'POST' && $path === '/admin/run-retention') {
    if (!adminAuthorized()) {
        if (rateLimited($repo, clientIp() . ':denied_admin_auth:run_retention', 20, 300)) {
            return;
        }
        respondError(401, 'invalid_or_missing_admin_api_key', 'This request needs a valid admin key. Include the X-Admin-Api-Key header.');
        return;
    }
    if (rateLimited($repo, clientIp() . ':admin_run_retention', 10, 300)) {
        return;
    }

    respond(200, ['purged' => purgeExpiredSessions($repo, $settings, 100)]);
    return;
}

if ($method === 'GET' && $path === '/admin/settings/history') {
    if (!adminAuthorized()) {
        if (rateLimited($repo, clientIp() . ':denied_admin_auth:settings', 20, 300)) {
            return;
        }
        respondError(401, 'invalid_or_missing_admin_api_key', 'This request needs a valid admin key. Include the X-Admin-Api-Key header.');
        return;
    }
    if (rateLimited($repo, clientIp() . ':admin_settings_history', 30, 300)) {
        return;
    }
    respond(200, ['changes' => $settings->history()]);
    return;
}

if (($method === 'GET' || $method === 'POST') && $path === '/admin/settings') {
    if (!adminAuthorized()) {
        if (rateLimited($repo, clientIp() . ':denied_admin_auth:settings', 20, 300)) {
            return;
        }
        respondError(401, 'invalid_or_missing_admin_api_key', 'This request needs a valid admin key. Include the X-Admin-Api-Key header.');
        return;
    }
    if (rateLimited($repo, clientIp() . ':admin_settings', 60, 300)) {
        return;
    }
    if ($method === 'GET') {
        respond(200, $settings->all());
        return;
    }
    $body = json_body($rawRequestBody);
    try {
        respond(200, $settings->update($body, 'admin key ' . substr(hash('sha256', (string) ($_SERVER['HTTP_X_ADMIN_API_KEY'] ?? '')), 0, 8) . ' from ' . clientIp()));
    } catch (\InvalidArgumentException $e) {
        respondError(422, 'invalid_settings', $e->getMessage());
    }
    return;
}

respondError(404, 'not_found', "This endpoint doesn't exist. Check the path and HTTP method against scan-service/README.md's API section.");
