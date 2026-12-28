<?php

declare(strict_types=1);

$failures = [];
$checks = 0;

function mv_check(string $label, bool $pass, string $detail = ''): void
{
    global $failures, $checks;
    $checks++;
    if ($pass) {
        echo "  [PASS] $label\n";
    } else {
        $failures[] = "$label -- $detail";
        echo "  [FAIL] $label -- $detail\n";
    }
}

function mv_hash(string $code, array $children = []): string
{
    return substr($children === [] ? md5($code) : md5(implode(':', array_merge([md5($code)], $children))), 0, 12);
}

$index = str_replace("\r\n", "\n", (string) file_get_contents(__DIR__ . '/../public/index.php'));
$found = preg_match('/^const TOUR_MODULE_IMPORT.*?^function versionTourAssets\(.*?^}\n/ms', $index, $match);
mv_check('index.php has the module import versioning', $found === 1);
if ($found === 1) {
    eval($match[0]);

    $root = sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'tour_mv_' . bin2hex(random_bytes(4));
    mkdir($root . DIRECTORY_SEPARATOR . 'vendor', 0777, true);
    $outside = dirname($root) . DIRECTORY_SEPARATOR . 'outside_' . basename($root) . '.js';
    $files = [
        'a.js' => 'export const a = 1;',
        'vendor/b.js' => 'export const b = 2;',
        'child.js' => 'export const c = 1;',
        'parent.js' => "import { c } from './child.js';",
        'loop_a.js' => "import './loop_b.js';",
        'loop_b.js' => "import './loop_a.js';",
    ];
    foreach ($files as $name => $body) {
        file_put_contents($root . '/' . $name, $body);
    }
    file_put_contents($outside, 'x');
    $tourDir = (string) realpath($root);
    $hashA = mv_hash($files['a.js']);
    $hashB = mv_hash($files['vendor/b.js']);

    $code = "import { a } from './a.js';\nimport * as B from \"./vendor/b.js\";\nimport './a.js';\nconst c = import('./a.js');\nimport { d } from './missing.js';\nimport { e } from '../" . basename($outside) . "';\nconst s = 'from ./a.js';\n";
    $out = versionModuleImports($code, $tourDir, $tourDir);
    mv_check('a named import gets the file hash', str_contains($out, "from './a.js?v=$hashA'"), $out);
    mv_check('a double-quoted import in a folder gets its own hash', str_contains($out, "from \"./vendor/b.js?v=$hashB\""), $out);
    mv_check('a bare import gets the hash', str_contains($out, "import './a.js?v=$hashA'"), $out);
    mv_check('a dynamic import gets the hash', str_contains($out, "import('./a.js?v=$hashA')"), $out);
    mv_check('a missing file is left as it is', str_contains($out, "from './missing.js';"), $out);
    mv_check('a file outside the tour folder is left as it is', str_contains($out, "from '../" . basename($outside) . "';"), $out);
    mv_check('text that only looks like an import is left as it is', str_contains($out, "'from ./a.js'"), $out);

    $nested = versionModuleImports("import { b } from './b.js';", $tourDir . DIRECTORY_SEPARATOR . 'vendor', $tourDir);
    mv_check('an import inside a vendor file resolves from that file', $nested === "import { b } from './b.js?v=$hashB';", $nested);

    $parent = tourAssetHash($tourDir . DIRECTORY_SEPARATOR . 'parent.js', $tourDir);
    mv_check('a parent hash covers the files it imports', $parent === mv_hash($files['parent.js'], [mv_hash($files['child.js'])]), (string) $parent);
    $shell = versionTourAssets('<script type="module" src="/tour/parent.js"></script>', $tourDir);
    mv_check('the page links the parent with that same hash', $shell === '<script type="module" src="/tour/parent.js?v=' . $parent . '"></script>', $shell);
    mv_check('imports that loop back still get a hash', is_string(tourAssetHash($tourDir . DIRECTORY_SEPARATOR . 'loop_a.js', $tourDir)));

    foreach (array_keys($files) as $name) {
        @unlink($root . '/' . $name);
    }
    @rmdir($root . '/vendor');
    @rmdir($root);
    @unlink($outside);

    $tour = (string) realpath(__DIR__ . '/../public/tour');
    $served = versionModuleImports((string) file_get_contents($tour . '/tour-model.js'), $tour, $tour);
    preg_match_all("#from '(\./[^']+)'#", $served, $imports);
    $unversioned = array_filter($imports[1], static fn (string $path): bool => !preg_match('/\?v=[0-9a-f]{12}$/', $path));
    mv_check('every relative import in the served tour-model.js is versioned', $imports[1] !== [] && $unversioned === [], implode(', ', $unversioned));
}

echo "\n$checks checks, " . count($failures) . " failed\n";
exit($failures === [] ? 0 : 1);
