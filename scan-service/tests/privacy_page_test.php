<?php

declare(strict_types=1);

$failures = [];
$checks = 0;

function pp_check(string $label, bool $pass, string $detail = ''): void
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

$swiftPath = __DIR__ . '/../../ios-app/Sources/Legal/LegalContent.swift';
$pagePath = __DIR__ . '/../public/home/privacy.html';
pp_check('LegalContent.swift exists', is_file($swiftPath));
pp_check('privacy.html exists', is_file($pagePath));
$swift = (string) file_get_contents($swiftPath);
$page = (string) file_get_contents($pagePath);

preg_match('/currentVersion = "([^"]+)"/', $swift, $version);
preg_match('/effectiveDate = "([^"]+)"/', $swift, $date);
pp_check('the page shows the app policy version and date', isset($version[1], $date[1]) && str_contains($page, 'Version ' . $version[1] . ', effective ' . $date[1] . '.'), ($version[1] ?? '?') . ' ' . ($date[1] ?? '?'));

$start = strpos($swift, 'static let privacyPolicy');
$block = $start === false ? '' : substr($swift, $start);
preg_match_all('/heading: "((?:[^"\\\\]|\\\\.)*)",\s*body: "((?:[^"\\\\]|\\\\.)*)"/', $block, $sections, PREG_SET_ORDER);
pp_check('the app policy has sections', count($sections) >= 5, (string) count($sections));

preg_match_all('#<h2>(.*?)</h2>\s*<p>(.*?)</p>#s', $page, $shown, PREG_SET_ORDER);
pp_check('the page has one section per app section', count($shown) === count($sections), count($shown) . ' vs ' . count($sections));

foreach ($sections as $index => $section) {
    $heading = str_replace('\\"', '"', $section[1]);
    $body = str_replace('\\"', '"', $section[2]);
    $onPage = $shown[$index] ?? null;
    pp_check("section $heading matches the app", $onPage !== null
        && html_entity_decode($onPage[1], ENT_QUOTES | ENT_HTML5, 'UTF-8') === $heading
        && html_entity_decode($onPage[2], ENT_QUOTES | ENT_HTML5, 'UTF-8') === $body);
}

$index = (string) file_get_contents(__DIR__ . '/../public/index.php');
pp_check('the server answers /privacy with the page', str_contains($index, "'/privacy' => 'privacy.html'"));
pp_check('the home page links to the policy', str_contains((string) file_get_contents(__DIR__ . '/../public/home/index.html'), 'href="/privacy"'));

echo "\n$checks checks, " . count($failures) . " failed\n";
exit($failures === [] ? 0 : 1);
