<?php

declare(strict_types=1);

require_once __DIR__ . '/../src/auto_build.php';

$failures = [];
function ab_check(string $label, bool $pass): void
{
    global $failures;
    echo ($pass ? '  [PASS] ' : '  [FAIL] ') . $label . "\n";
    if (!$pass) {
        $failures[] = $label;
    }
}

$root = sys_get_temp_dir() . '/auto_build_test_' . bin2hex(random_bytes(4));
mkdir($root . '/lidar-capture/s1', 0777, true);

ab_check('no state before a build starts', autoBuildState($root, 's1') === null);

file_put_contents($root . '/lidar-capture/s1/auto-build.json', json_encode(['state' => 'running', 'attempts' => 1, 'error' => null, 'finished' => null]));
$running = autoBuildState($root, 's1');
ab_check('a running build is reported', $running !== null && $running['state'] === 'running' && $running['finished_at'] === null);

file_put_contents($root . '/lidar-capture/s1/auto-build.json', json_encode(['state' => 'failed', 'attempts' => 2, 'error' => 'no floor', 'finished' => 1796577166]));
$failed = autoBuildState($root, 's1');
ab_check('a failed build keeps its error and time', $failed !== null && $failed['error'] === 'no floor' && $failed['attempts'] === 2 && is_string($failed['finished_at']));

file_put_contents($root . '/lidar-capture/s1/auto-build.json', 'not json');
ab_check('a damaged state file is ignored', autoBuildState($root, 's1') === null);

putenv('SCAN_SERVICE_AUTO_BUILD');
ab_check('the auto build is off by default', !autoBuildEnabled());
putenv('SCAN_SERVICE_AUTO_BUILD=1');
ab_check('the auto build turns on with 1', autoBuildEnabled());
putenv('SCAN_SERVICE_AUTO_BUILD=yes');
ab_check('only 1 turns the auto build on', !autoBuildEnabled());
putenv('SCAN_SERVICE_AUTO_BUILD');
putenv('SCAN_SERVICE_AUTO_BUILD=1');
putenv('SCAN_SERVICE_ENV=production');
putenv('SCAN_SERVICE_AUTO_BUILD_ALLOW_PRODUCTION');
ab_check('the auto build stays off in production even when it is switched on', !autoBuildEnabled());
putenv('SCAN_SERVICE_AUTO_BUILD_ALLOW_PRODUCTION=1');
ab_check('production runs the auto build only with the extra production switch', autoBuildEnabled());
putenv('SCAN_SERVICE_AUTO_BUILD');
ab_check('the production switch alone does not turn the auto build on', !autoBuildEnabled());
putenv('SCAN_SERVICE_AUTO_BUILD_ALLOW_PRODUCTION');
putenv('SCAN_SERVICE_ENV');

putenv('SCAN_SERVICE_AUTO_BUILD_SERVER');
putenv('SCAN_SERVICE_PUBLIC_BASE_URL');
$_SERVER['HTTP_HOST'] = 'evil.example';
$_SERVER['SERVER_PORT'] = '8089';
ab_check('the build never calls the Host header address', autoBuildOrigin() === 'http://127.0.0.1:8089');
$_SERVER['SERVER_PORT'] = 'x';
ab_check('a bad port falls back to 8089', autoBuildOrigin() === 'http://127.0.0.1:8089');
putenv('SCAN_SERVICE_PUBLIC_BASE_URL=https://scan.example.com/');
ab_check('the public base URL is used when set', autoBuildOrigin() === 'https://scan.example.com');
putenv('SCAN_SERVICE_AUTO_BUILD_SERVER=http://127.0.0.1:9000');
ab_check('the build server setting wins', autoBuildOrigin() === 'http://127.0.0.1:9000');
putenv('SCAN_SERVICE_AUTO_BUILD_SERVER=javascript:alert(1)');
putenv('SCAN_SERVICE_PUBLIC_BASE_URL');
ab_check('an address that is not http is not used', autoBuildOrigin() === 'http://127.0.0.1:8089');

$queueRoot = sys_get_temp_dir() . '/auto_build_queue_' . bin2hex(random_bytes(4));
$shaA = str_repeat('a', 64);
$shaB = str_repeat('b', 64);
function ab_capture(string $root, string $name, string $sha, ?array $state = null, int $mtime = 1000): void
{
    $folder = $root . '/lidar-capture/' . $name;
    mkdir($folder, 0777, true);
    file_put_contents($folder . '/capture.zip', 'zip');
    touch($folder . '/capture.zip', $mtime);
    file_put_contents($folder . '/capture.json', json_encode(['sha256' => $sha]));
    if ($state !== null) {
        file_put_contents($folder . '/auto-build.json', json_encode($state));
    }
}
$now = 2000000000;
ab_capture($queueRoot, 'new', $shaA, null, 3000);
ab_capture($queueRoot, 'older', $shaA, null, 2000);
ab_capture($queueRoot, 'done', $shaA, ['state' => 'done', 'sha256' => $shaA, 'attempts' => 1]);
ab_capture($queueRoot, 'changed', $shaB, ['state' => 'done', 'sha256' => $shaA, 'attempts' => 1], 4000);
ab_capture($queueRoot, 'gaveup', $shaA, ['state' => 'failed', 'sha256' => $shaA, 'attempts' => 2]);
ab_capture($queueRoot, 'busy', $shaA, ['state' => 'running', 'sha256' => $shaA, 'attempts' => 1, 'started' => $now - 60]);
ab_capture($queueRoot, 'stale', $shaA, ['state' => 'running', 'sha256' => $shaA, 'attempts' => 1, 'started' => $now - 7 * 3600], 5000);
mkdir($queueRoot . '/lidar-capture/nozip', 0777, true);
$names = array_column(autoBuildPending($queueRoot, null, 50, $now), 'session_id');
ab_check('the queue lists new, changed and stale captures oldest first', $names === ['older', 'new', 'changed', 'stale']);
ab_check('the queue can be limited to one scan, also after the attempt limit', array_column(autoBuildPending($queueRoot, 'gaveup', 50, $now), 'session_id') === ['gaveup']);
ab_check('the queue gives the sha256 and size of each capture', (autoBuildPending($queueRoot, 'new', 50, $now)[0] ?? []) === ['session_id' => 'new', 'sha256' => $shaA, 'bytes' => 3, 'attempts' => 0]);

$bad = autoBuildRecord($queueRoot, 'new', ['state' => 'started', 'sha256' => $shaA], $now);
ab_check('an unknown build state is refused', !$bad['ok'] && $bad['status'] === 422);
$outdated = autoBuildRecord($queueRoot, 'new', ['state' => 'running', 'sha256' => $shaB], $now);
ab_check('a build of an older capture is refused', !$outdated['ok'] && $outdated['status'] === 409);
$missing = autoBuildRecord($queueRoot, 'nozip', ['state' => 'running', 'sha256' => $shaA], $now);
ab_check('a scan without a capture is refused', !$missing['ok'] && $missing['status'] === 404);
$escape = autoBuildRecord($queueRoot, '../new', ['state' => 'running', 'sha256' => $shaA], $now);
ab_check('a scan id with a path is refused', !$escape['ok'] && $escape['status'] === 404);
$started = autoBuildRecord($queueRoot, 'new', ['state' => 'running', 'sha256' => $shaA], $now);
ab_check('a remote build start is stored with its first attempt', $started['ok'] && $started['build']['state'] === 'running' && $started['build']['attempts'] === 1);
ab_check('a running remote build leaves the queue', !in_array('new', array_column(autoBuildPending($queueRoot, null, 50, $now), 'session_id'), true));
$failedRemote = autoBuildRecord($queueRoot, 'new', ['state' => 'failed', 'sha256' => $shaA, 'error' => str_repeat('x', 900)], $now + 10);
ab_check('a remote failure keeps a short error and its time', $failedRemote['ok'] && strlen((string) $failedRemote['build']['error']) === 500 && $failedRemote['build']['attempts'] === 1 && is_string($failedRemote['build']['finished_at']));
autoBuildRecord($queueRoot, 'new', ['state' => 'running', 'sha256' => $shaA], $now + 20);
$doneRemote = autoBuildRecord($queueRoot, 'new', ['state' => 'done', 'sha256' => $shaA, 'error' => 'ignored'], $now + 30);
ab_check('a second attempt that finishes is done without an error', $doneRemote['ok'] && $doneRemote['build']['state'] === 'done' && $doneRemote['build']['attempts'] === 2 && $doneRemote['build']['error'] === null);
ab_check('a done remote build leaves the queue', !in_array('new', array_column(autoBuildPending($queueRoot, null, 50, $now + 30), 'session_id'), true));
$restarted = autoBuildRecord($queueRoot, 'changed', ['state' => 'running', 'sha256' => $shaB], $now);
ab_check('a new capture starts counting attempts again', $restarted['ok'] && $restarted['build']['attempts'] === 1);

$removeTree = static function (string $dir) use (&$removeTree): void {
    foreach (scandir($dir) ?: [] as $entry) {
        if ($entry === '.' || $entry === '..') {
            continue;
        }
        is_dir($dir . '/' . $entry) ? $removeTree($dir . '/' . $entry) : unlink($dir . '/' . $entry);
    }
    rmdir($dir);
};
$removeTree($queueRoot);

$doneRoot = sys_get_temp_dir() . '/auto_build_done_' . bin2hex(random_bytes(4));
$doneDir = $doneRoot . '/lidar-capture/d1';
mkdir($doneDir, 0777, true);
$shaA = str_repeat('a', 64);
$shaB = str_repeat('b', 64);
ab_check('no capture means no computer model', !autoBuildModelDone($doneRoot, 'd1'));
file_put_contents($doneDir . '/capture.zip', 'zip');
file_put_contents($doneDir . '/capture.json', json_encode(['sha256' => $shaA]));
ab_check('a capture that was not built yet has no computer model', !autoBuildModelDone($doneRoot, 'd1'));
file_put_contents($doneDir . '/auto-build.json', json_encode(['state' => 'running', 'sha256' => $shaA]));
ab_check('a running build does not count as built', !autoBuildModelDone($doneRoot, 'd1'));
file_put_contents($doneDir . '/auto-build.json', json_encode(['state' => 'failed', 'sha256' => $shaA]));
ab_check('a failed build does not count as built', !autoBuildModelDone($doneRoot, 'd1'));
file_put_contents($doneDir . '/auto-build.json', json_encode(['state' => 'done', 'sha256' => strtoupper($shaA)]));
ab_check('a finished build of this capture counts as built', autoBuildModelDone($doneRoot, 'd1'));
file_put_contents($doneDir . '/capture.json', json_encode(['sha256' => $shaB]));
ab_check('a finished build of an older capture does not count', !autoBuildModelDone($doneRoot, 'd1'));
ab_check('a session id with a path in it is refused', !autoBuildModelDone($doneRoot, '../d1'));
$removeTree($doneRoot);

ab_check('the phone model upload is refused at the first chunk and at complete when the computer model is built', substr_count((string) file_get_contents(__DIR__ . '/../public/index.php'), 'refusePhoneModelOverComputerModel($repo, $session)') === 2);

unlink($root . '/lidar-capture/s1/auto-build.json');
rmdir($root . '/lidar-capture/s1');
rmdir($root . '/lidar-capture');
rmdir($root);

if ($failures !== []) {
    echo "\n" . count($failures) . " failure(s)\n";
    exit(1);
}
$logRoot = sys_get_temp_dir() . '/auto_build_log_' . bin2hex(random_bytes(4));
mkdir($logRoot, 0777, true);
$logFile = $logRoot . '/worker.log';
file_put_contents($logFile, str_repeat('a', 10));
ab_check('a small worker log is left alone', !autoBuildRotateLog($logFile, 100) && filesize($logFile) === 10);
file_put_contents($logFile, str_repeat('b', 200));
ab_check('a worker log over the limit is moved aside', autoBuildRotateLog($logFile, 100) && !is_file($logFile) && filesize($logFile . '.1') === 200);
file_put_contents($logFile, str_repeat('c', 300));
ab_check('the next rotation replaces the old copy', autoBuildRotateLog($logFile, 100) && filesize($logFile . '.1') === 300);
ab_check('a missing worker log is not an error', !autoBuildRotateLog($logRoot . '/none.log', 100));
@unlink($logFile . '.1');
@rmdir($logRoot);

$indexSource = (string) file_get_contents(__DIR__ . '/../public/index.php');
ab_check('admin model uploads have their own limit', str_contains($indexSource, "\$isModelUpload ? 'admin_model_upload'") && preg_match('/const ADMIN_MODEL_UPLOAD_LIMIT = (\d+);/', $indexSource, $limit) === 1 && (int) $limit[1] >= 120);

echo "\nAll auto build checks passed.\n";
