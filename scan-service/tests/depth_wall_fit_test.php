<?php

declare(strict_types=1);

require __DIR__ . '/../src/autoload.php';

use VuuroScan\Adapters\DepthWallFit;
use VuuroScan\Adapters\RoomPlanSimulatorAdapter;
use VuuroScan\Export\RawCaptureStore;
use VuuroScan\ScanSessionRepository;
use VuuroScan\Storage\Database;

$failures = [];
$checks = 0;

function dw_check(string $label, bool $pass, string $detail = ''): void
{
    global $failures, $checks;
    $checks++;
    if ($pass) {
        echo "  [PASS] $label\n";
    } else {
        $failures[] = "$label — $detail";
        echo "  [FAIL] $label — $detail\n";
    }
}

const DW_HALF = 1.5;
const DW_HEIGHT = 2.5;
const DW_W = 256;
const DW_H = 192;
const DW_F = 180.0;

function dw_wall(array $s, array $e): array
{
    return ['polygonCorners' => [
        [$s[0], 0.0, $s[1]], [$e[0], 0.0, $e[1]], [$e[0], DW_HEIGHT, $e[1]], [$s[0], DW_HEIGHT, $s[1]],
    ]];
}

function dw_raw(float $shift = 0.0): array
{
    $h = DW_HALF;
    $corners = [[-$h + $shift, -$h], [$h + $shift, -$h], [$h + $shift, $h], [-$h + $shift, $h]];
    $walls = [];
    for ($i = 0; $i < 4; $i++) {
        $walls[] = dw_wall($corners[$i], $corners[($i + 1) % 4]);
    }
    return [
        'walls' => $walls,
        'floors' => [['identifier' => 'f0', 'confidence' => 'high', 'polygonCorners' => array_map(static fn (array $c) => [$c[0], 0.0, $c[1]], $corners)]],
        'doors' => [], 'windows' => [], 'openings' => [],
    ];
}

function dw_boxes(array $raw): array
{
    $boxes = [];
    foreach ($raw['walls'] as $wall) {
        [$s, $e] = [$wall['polygonCorners'][0], $wall['polygonCorners'][1]];
        $length = hypot($e[0] - $s[0], $e[2] - $s[2]);
        $ux = ($e[0] - $s[0]) / $length;
        $uz = ($e[2] - $s[2]) / $length;
        $boxes[] = ['kind' => 'wall', 'category' => 'wall', 'room' => 0, 'dimensions' => [$length, DW_HEIGHT, 0],
            'transform' => [$ux, 0, $uz, 0, 0, 1, 0, 0, -$uz, 0, $ux, 0, ($s[0] + $e[0]) / 2, DW_HEIGHT / 2, ($s[2] + $e[2]) / 2, 1]];
    }
    return $boxes;
}

function dw_depth(array $position, float $yaw, array $planes, ?array $box): string
{
    [$c, $s] = [cos($yaw), sin($yaw)];
    $bytes = '';
    for ($v = 0; $v < DW_H; $v++) {
        for ($u = 0; $u < DW_W; $u++) {
            $dx = ($u - DW_W / 2) / DW_F;
            $dy = -($v - DW_H / 2) / DW_F;
            $wx = $c * $dx - $s;
            $wy = $dy;
            $wz = -$s * $dx - $c;
            $best = INF;
            foreach ($planes as [$axis, $value]) {
                $d = [$wx, $wy, $wz][$axis];
                if (abs($d) < 1e-9) {
                    continue;
                }
                $t = ($value - $position[$axis]) / $d;
                if ($t > 0 && $t < $best) {
                    $best = $t;
                }
            }
            if ($box !== null) {
                foreach ([[0, $box[0]], [2, $box[1]]] as [$axis, $value]) {
                    $d = [$wx, $wy, $wz][$axis];
                    $t = abs($d) < 1e-9 ? -1 : ($value - $position[$axis]) / $d;
                    if ($t <= 0 || $t >= $best) {
                        continue;
                    }
                    $hit = [$position[0] + $wx * $t, $position[1] + $wy * $t, $position[2] + $wz * $t];
                    $other = $axis === 0 ? 2 : 0;
                    if ($hit[1] < $box[2] && $hit[$other] > $box[3] && $hit[$other] < $box[4]) {
                        $best = $t;
                    }
                }
            }
            $bytes .= pack('v', (int) round(min($best, 60.0) * 1000));
        }
    }
    return $bytes;
}

function dw_zip(array $raw, float $eastWallX, ?array $box = null): string
{
    $path = tempnam(sys_get_temp_dir(), 'dwfit') . '.zip';
    $zip = new ZipArchive();
    $zip->open($path, ZipArchive::CREATE | ZipArchive::OVERWRITE);
    $zip->addFromString('capture-1/capture.json', '{}');
    $zip->addFromString('capture-1/roomplan_boxes.json', json_encode(dw_boxes($raw)));
    $planes = [[0, $eastWallX], [0, -DW_HALF], [2, DW_HALF], [2, -DW_HALF], [1, 0.0], [1, DW_HEIGHT]];
    $confidence = str_repeat(chr(2), DW_W * DW_H);
    $index = 0;
    foreach ([M_PI / 4, 3 * M_PI / 4, 5 * M_PI / 4, 7 * M_PI / 4] as $yaw) {
        foreach ([[0.0, 1.2, 0.0], [0.2, 1.4, -0.1], [-0.15, 1.0, 0.15]] as $position) {
            $index++;
            $name = sprintf('%06d', $index);
            $c = cos($yaw);
            $s = sin($yaw);
            $meta = [
                'camera_transform' => [$c, 0, -$s, 0, 0, 1, 0, 0, $s, 0, $c, 0, $position[0], $position[1], $position[2], 1],
                'confidence' => "$name.conf", 'depth' => "$name.depth", 'depth_width' => DW_W, 'depth_height' => DW_H,
                'image_width' => DW_W, 'image_height' => DW_H, 'intrinsics_fx_fy_cx_cy' => [DW_F, DW_F, DW_W / 2, DW_H / 2], 'tracking' => 'normal',
            ];
            $zip->addFromString("capture-1/depth_frames/$name.json", json_encode($meta));
            $zip->addFromString("capture-1/depth_frames/$name.depth", dw_depth($position, $yaw, $planes, $box));
            $zip->addFromString("capture-1/depth_frames/$name.conf", $confidence);
        }
    }
    $zip->close();
    return $path;
}

function dw_corner_x(array $raw, int $wall): array
{
    return array_map(static fn (array $c) => round($c[0], 3), $raw['walls'][$wall]['polygonCorners']);
}

echo "== A wall RoomPlan placed 4 cm too far in moves out to the depth ==\n";
$raw = dw_raw();
$zipPath = dw_zip($raw, DW_HALF + 0.04);
$result = DepthWallFit::refine(['room' => $raw], $zipPath)['room'];
dw_check('the capture is fitted', $result['skipped'] === null && $result['changed'] === true, json_encode([$result['skipped'], $result['changed']]));
$east = dw_corner_x($result['raw_capture'], 1);
dw_check('the east wall moves to x = 1.54', abs($east[0] - 1.54) <= 0.005 && abs($east[1] - 1.54) <= 0.005, json_encode($east));
$south = $result['raw_capture']['walls'][0]['polygonCorners'];
dw_check('the wall next to it grows to meet it', abs(hypot($south[1][0] - $south[0][0], $south[1][2] - $south[0][2]) - 3.04) <= 0.006, json_encode($south));
$west = dw_corner_x($result['raw_capture'], 3);
dw_check('the opposite wall stays where it was', abs($west[0] + 1.5) <= 0.005 && abs($west[1] + 1.5) <= 0.005, json_encode($west));
dw_check('heights are kept', $result['raw_capture']['walls'][1]['polygonCorners'][2][1] === DW_HEIGHT);
$lengths = array_column($result['walls'], 'fitted_length_m');
dw_check('the report lists every wall with its new length', count($lengths) === 4 && abs($lengths[0] - 3.04) <= 0.006, json_encode($lengths));

$room = (new RoomPlanSimulatorAdapter())->adapt($raw, ['scan_session_id' => 's', 'property_id' => 'p', 'unit_id' => 'u', 'organisation_id' => 'o', 'purpose' => 'listing', 'floor' => 'Ground'])['rooms'][0];
$room['height_m'] = 2.5;
$room['label'] = 'Kitchen';
$refit = RoomPlanSimulatorAdapter::refitOutline($room, $raw, $result['raw_capture'], 0);
dw_check('the plan outline follows the moved wall', $refit !== null && abs($refit['floor_area_m2'] - 9.12) <= 0.02, json_encode($refit['floor_area_m2'] ?? null));
dw_check('the plan keeps the room name and recomputes the volume', ($refit['label'] ?? null) === 'Kitchen' && abs(($refit['volume_m3_indicative'] ?? 0) - 22.8) <= 0.06, json_encode([$refit['label'] ?? null, $refit['volume_m3_indicative'] ?? null]));
$placed = \VuuroScan\GroupPlacement::transformRoom(array_merge($room, ['structure_origin_m' => [-1.5, -1.5]]), 90.0, 2.0, 1.0);
dw_check('a room moved on the plan after the scan is left alone', RoomPlanSimulatorAdapter::refitOutline($placed, $raw, $result['raw_capture'], 0) === null);
dw_check('the outline keeps the same origin as the first plan', ($refit['outline_m'][0] ?? null) === $room['outline_m'][0], json_encode([$refit['outline_m'][0] ?? null, $room['outline_m'][0]]));

echo "== Walls already on the depth are not moved ==\n";
$flatZip = dw_zip($raw, DW_HALF);
$flat = DepthWallFit::refine(['room' => $raw], $flatZip)['room'];
dw_check('nothing changes', $flat['changed'] === false && $flat['raw_capture'] === $raw, json_encode($flat['walls']));

echo "== A depth wall too far from RoomPlan's wall is not used ==\n";
$farZip = dw_zip($raw, DW_HALF + 0.2);
$far = DepthWallFit::refine(['room' => $raw], $farZip)['room'];
$farEast = dw_corner_x($far['raw_capture'], 1);
dw_check('the east wall stays', abs($farEast[0] - 1.5) <= 0.005, json_encode($farEast));

echo "== Furniture against a wall keeps RoomPlan's corner ==\n";
$cabinetZip = dw_zip($raw, DW_HALF + 0.04, [DW_HALF - 0.03, DW_HALF - 0.03, 1.2, -1.5, 1.5]);
$cabinet = DepthWallFit::refine(['room' => $raw], $cabinetZip)['room'];
$cabinetEast = dw_corner_x($cabinet['raw_capture'], 1);
dw_check('the corners with two surfaces are kept', abs($cabinetEast[1] - 1.5) <= 0.005, json_encode([$cabinetEast, $cabinet['walls']]));

echo "== A LiDAR capture from another scan is not used ==\n";
$moved = dw_raw(1.0);
$other = DepthWallFit::refine(['room' => $moved], $zipPath)['room'];
dw_check('the walls do not match, so the capture is skipped', $other['skipped'] !== null && $other['raw_capture'] === $moved, (string) $other['skipped']);
$broken = DepthWallFit::refine(['room' => $raw], __FILE__)['room'];
dw_check('a file that is not a zip is skipped', $broken['skipped'] !== null && $broken['raw_capture'] === $raw, (string) $broken['skipped']);
$fewWalls = $raw;
$fewWalls['walls'] = array_slice($raw['walls'], 0, 2);
dw_check('a capture with fewer than 3 walls is skipped', DepthWallFit::refine(['room' => $fewWalls], $zipPath)['room']['skipped'] !== null);

echo "== Fitting one wall end ==\n";
$tight = [];
for ($i = 0; $i < 6000; $i++) {
    $tight[] = 0.03 + (($i % 7) - 3) * 0.002;
}
[$value] = DepthWallFit::fitOffsets($tight);
dw_check('one clear surface gives its offset', $value !== null && abs($value - 0.03) <= 0.002, json_encode($value));
$layers = [];
for ($i = 0; $i < 6000; $i++) {
    $layers[] = $i % 2 === 0 ? -0.06 + (($i % 5) - 2) * 0.001 : 0.04 + (($i % 5) - 2) * 0.001;
}
[$layered, $why] = DepthWallFit::fitOffsets($layers);
dw_check('two surfaces give no offset', $layered === null && str_contains((string) $why, 'more than one'), (string) $why);
[$few] = DepthWallFit::fitOffsets(array_slice($tight, 0, 100));
dw_check('too few points give no offset', $few === null);

echo "== The RoomPlan capture is kept per session ==\n";
$root = sys_get_temp_dir() . '/dwfit-store-' . bin2hex(random_bytes(4));
$store = new RawCaptureStore($root);
dw_check('saving works', $store->save('sess-1', ['room-01-a'], $raw));
dw_check('saving the same room again replaces it', $store->save('sess-1', ['room-01-a'], $moved) && count($store->all('sess-1')) === 1 && array_values($store->all('sess-1'))[0]['raw_capture'] === $moved);
dw_check('another room is kept next to it', $store->save('sess-1', ['room-02-b'], $raw) && count($store->all('sess-1')) === 2);
dw_check('a capture without rooms is not saved', !$store->save('sess-1', [], $raw));
for ($i = 0; $i < RawCaptureStore::MAX_FILES + 5; $i++) {
    $store->save('sess-cap', ["room-$i"], ['walls' => []]);
}
$capped = $store->all('sess-cap');
dw_check('the newest captures are kept when there are too many', count($capped) === RawCaptureStore::MAX_FILES && in_array(['room-' . (RawCaptureStore::MAX_FILES + 4)], array_column($capped, 'room_ids'), true), (string) count($capped));
$store->deleteSession('sess-cap');
$store->deleteSession('sess-1');
dw_check('deleting the session removes them', $store->all('sess-1') === [] && !is_dir("$root/sess-1"));

echo "== The saved plan only changes where the outline moved ==\n";
$repo = new ScanSessionRepository(Database::connect(':memory:'));
$session = $repo->create('prop-dw', 'unit-dw', 'org-dw', 'listing', false, false);
$plan = (new RoomPlanSimulatorAdapter())->adapt($raw, ['scan_session_id' => $session['id'], 'property_id' => 'prop-dw', 'unit_id' => 'unit-dw', 'organisation_id' => 'org-dw', 'purpose' => 'listing', 'floor' => 'Ground']);
$repo->appendCapture($session['id'], $plan);
$roomId = $plan['rooms'][0]['room_id'];
$repo->updateRoomLabel($session['id'], $roomId, 'Kitchen');
$change = $repo->refitRoom($session['id'], $roomId, static fn (array $r) => RoomPlanSimulatorAdapter::refitOutline($r, $raw, $result['raw_capture'], 0));
$saved = $repo->findFloorPlan($session['id'])['rooms'][0];
dw_check('the saved room gets the new area and keeps its name', $change !== null && abs($saved['floor_area_m2'] - 9.12) <= 0.02 && $saved['label'] === 'Kitchen', json_encode([$saved['floor_area_m2'], $saved['label']]));
dw_check('running it again changes nothing', $repo->refitRoom($session['id'], $roomId, static fn (array $r) => RoomPlanSimulatorAdapter::refitOutline($r, $raw, $result['raw_capture'], 0)) === null);
dw_check('an unknown room is left alone', $repo->refitRoom($session['id'], 'room-99-x', static fn (array $r) => $r) === null);

foreach ([$zipPath, $flatZip, $farZip, $cabinetZip] as $file) {
    @unlink($file);
    @unlink(substr($file, 0, -4));
}
@rmdir($root);

echo "\n$checks checks, " . count($failures) . " failures\n";
exit($failures === [] ? 0 : 1);
