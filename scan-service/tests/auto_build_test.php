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

unlink($root . '/lidar-capture/s1/auto-build.json');
rmdir($root . '/lidar-capture/s1');
rmdir($root . '/lidar-capture');
rmdir($root);

if ($failures !== []) {
    echo "\n" . count($failures) . " failure(s)\n";
    exit(1);
}
echo "\nAll auto build checks passed.\n";
