<?php

declare(strict_types=1);

require_once __DIR__ . '/../src/autoload.php';

use VuuroScan\Export\LidarModelKtx2;
use VuuroScan\Export\LidarModelStore;

$sessionId = $argv[1] ?? '';
if (!is_string($sessionId) || preg_match('/^[a-zA-Z0-9\-]{1,80}$/', $sessionId) !== 1) {
    fwrite(STDERR, "Usage: php tools/encode-lidar-ktx2.php <session id>\n");
    exit(2);
}
$root = getenv('SCAN_SERVICE_LIDAR_MODEL_DIR');
$store = new LidarModelStore(is_string($root) && $root !== '' ? $root : __DIR__ . '/../data/lidar-model');
$liteLimit = ini_get('memory_limit');
if (is_string($liteLimit) && $liteLimit !== '-1' && ini_parse_quantity($liteLimit) < ini_parse_quantity(\VuuroScan\Export\LidarModelLite::MEMORY_LIMIT)) {
    ini_set('memory_limit', \VuuroScan\Export\LidarModelLite::MEMORY_LIMIT);
}
$lite = $store->buildLite($sessionId);
if ($lite['ok']) {
    echo "Light model for $sessionId: {$lite['photos']} photos, {$lite['bytes']} bytes, {$lite['seconds']} s\n";
} else {
    fwrite(STDERR, "Light model for $sessionId failed: {$lite['message']}\n");
}
$toktx = LidarModelKtx2::encoder();
if ($toktx === null) {
    fwrite(STDERR, "toktx is not installed, so the photos stay JPEG.\n");
    exit(1);
}
$result = $store->buildKtx2($sessionId, $toktx);
if (!$result['ok']) {
    fwrite(STDERR, "KTX2 for $sessionId failed: {$result['message']}\n");
    exit(1);
}
echo "KTX2 for $sessionId: {$result['photos']} photos, {$result['bytes']} bytes, {$result['seconds']} s\n";
