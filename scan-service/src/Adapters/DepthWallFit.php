<?php

declare(strict_types=1);

namespace VuuroScan\Adapters;

final class DepthWallFit
{
    public const PIXEL_STRIDE = 2;
    public const MIN_DEPTH_M = 0.2;
    public const MAX_DEPTH_M = 4.0;
    public const HIGH_CONFIDENCE = 2;
    public const BAND_M = 0.12;
    public const NEAR_M = 0.8;
    public const SKIP_M = 0.1;
    public const HEIGHT_MARGIN_M = 0.3;
    public const HOLE_MARGIN_M = 0.05;
    public const HOLE_DISTANCE_M = 0.25;
    public const JOIN_M = 0.3;
    public const MAX_SHIFT_M = 0.10;
    public const MAX_CORNER_MOVE_M = 0.15;
    public const MAX_SPREAD_M = 0.03;
    public const MIN_POINTS = 5000;
    public const BIN_M = 0.005;
    public const PEAK_SHARE = 0.25;
    public const LAYER_HALF_WIDTH_M = 0.015;
    public const SAME_WALL_M = 0.03;
    public const MIN_MATCHED_SHARE = 0.8;
    public const MAX_SECONDS = 60.0;

    public static function refine(array $rawCaptures, string $zipPath, ?float $maxSeconds = null): array
    {
        $results = [];
        foreach ($rawCaptures as $key => $raw) {
            $results[$key] = ['raw_capture' => $raw, 'changed' => false, 'walls' => [], 'skipped' => null];
        }
        if (!class_exists(\ZipArchive::class)) {
            return self::skipAll($results, 'this server cannot read zip files');
        }
        $zip = new \ZipArchive();
        if ($zip->open($zipPath, \ZipArchive::RDONLY) !== true) {
            return self::skipAll($results, 'the LiDAR capture is not a readable zip');
        }
        try {
            $names = self::zipNames($zip);
            $boxes = isset($names['roomplan_boxes.json']) ? json_decode((string) $zip->getFromName($names['roomplan_boxes.json']), true) : null;
            $zipWalls = is_array($boxes) ? self::boxWalls($boxes) : [];
            $walls = [];
            foreach ($rawCaptures as $key => $raw) {
                $own = self::walls(is_array($raw) ? $raw : []);
                if (count($own) < 3) {
                    $results[$key]['skipped'] = 'fewer than 3 walls';
                    continue;
                }
                if (!self::sameFrame($own, $zipWalls)) {
                    $results[$key]['skipped'] = 'the walls do not match the LiDAR capture';
                    continue;
                }
                foreach ($own as $wall) {
                    $wall['capture'] = $key;
                    $wall['near'] = [[], []];
                    $walls[] = $wall;
                }
            }
            if ($walls === []) {
                return $results;
            }
            $read = self::collect($zip, $names, $walls, microtime(true) + ($maxSeconds ?? self::MAX_SECONDS));
        } finally {
            $zip->close();
        }

        foreach ($rawCaptures as $key => $raw) {
            if ($results[$key]['skipped'] !== null) {
                continue;
            }
            $own = array_values(array_filter($walls, static fn (array $wall) => $wall['capture'] === $key));
            [$adjusted, $report, $changed] = self::apply($raw, $own);
            $results[$key]['raw_capture'] = $adjusted;
            $results[$key]['walls'] = $report;
            $results[$key]['changed'] = $changed;
            $results[$key]['frames_read'] = $read['frames'];
            $results[$key]['frames_total'] = $read['total'];
        }
        return $results;
    }

    public static function fitOffsets(array $offsets): array
    {
        $count = count($offsets);
        if ($count < self::MIN_POINTS) {
            return [null, 'too few depth points'];
        }
        $bins = (int) round(2 * self::BAND_M / self::BIN_M);
        $hist = array_fill(0, $bins, 0);
        foreach ($offsets as $value) {
            $bin = (int) floor(($value + self::BAND_M) / self::BIN_M);
            if ($bin >= 0 && $bin < $bins) {
                $hist[$bin]++;
            }
        }
        $smooth = [];
        for ($k = 0; $k < $bins; $k++) {
            $smooth[$k] = (($hist[$k - 1] ?? 0) + $hist[$k] + ($hist[$k + 1] ?? 0)) / 3;
        }
        $top = max($smooth);
        $peaks = [];
        for ($k = 1; $k < $bins - 1; $k++) {
            if ($smooth[$k] >= $smooth[$k - 1] && $smooth[$k] >= $smooth[$k + 1] && $smooth[$k] >= self::PEAK_SHARE * $top && $smooth[$k] > 0) {
                if ($peaks !== [] && $k - $peaks[count($peaks) - 1] <= 1) {
                    continue;
                }
                $peaks[] = $k;
            }
        }
        if (count($peaks) !== 1) {
            return [null, count($peaks) === 0 ? 'no clear wall surface' : 'more than one surface (furniture or a door against the wall)'];
        }
        $centre = -self::BAND_M + ($peaks[0] + 0.5) * self::BIN_M;
        $near = array_values(array_filter($offsets, static fn (float $value) => abs($value - $centre) < self::LAYER_HALF_WIDTH_M));
        if ($near === []) {
            return [null, 'no clear wall surface'];
        }
        $median = self::median($near);
        $spread = self::median(array_map(static fn (float $value) => abs($value - $median), $near));
        if ($spread > self::MAX_SPREAD_M) {
            return [null, 'the depth is too noisy'];
        }
        if (abs($median) > self::MAX_SHIFT_M) {
            return [null, 'the depth wall is too far from RoomPlan\'s wall'];
        }
        return [$median, null];
    }

    public static function walls(array $rawCapture): array
    {
        $walls = [];
        $holes = self::holes($rawCapture);
        foreach (is_array($rawCapture['walls'] ?? null) ? $rawCapture['walls'] : [] as $index => $wall) {
            $corners = is_array($wall) && is_array($wall['polygonCorners'] ?? null) ? $wall['polygonCorners'] : [];
            $points = [];
            $ys = [];
            foreach ($corners as $corner) {
                if (is_array($corner) && count($corner) >= 3 && is_numeric($corner[0]) && is_numeric($corner[1]) && is_numeric($corner[2])) {
                    $points[] = [(float) $corner[0], (float) $corner[2]];
                    $ys[] = (float) $corner[1];
                }
            }
            $best = null;
            $count = count($points);
            for ($i = 0; $i < $count; $i++) {
                for ($j = $i + 1; $j < $count; $j++) {
                    $length = self::distance($points[$i], $points[$j]);
                    if ($best === null || $length > $best[0]) {
                        $best = [$length, $points[$i], $points[$j]];
                    }
                }
            }
            if ($best === null || $best[0] < 0.3) {
                continue;
            }
            $walls[] = self::segment($index, $best[1], $best[2], min($ys), max($ys));
        }
        if ($walls === []) {
            return [];
        }
        $centre = [0.0, 0.0];
        foreach ($walls as $wall) {
            $centre[0] += ($wall['s'][0] + $wall['e'][0]) / 2 / count($walls);
            $centre[1] += ($wall['s'][1] + $wall['e'][1]) / 2 / count($walls);
        }
        foreach ($walls as &$wall) {
            $mid = [($wall['s'][0] + $wall['e'][0]) / 2, ($wall['s'][1] + $wall['e'][1]) / 2];
            $wall['out'] = (($centre[0] - $mid[0]) * $wall['n'][0] + ($centre[1] - $mid[1]) * $wall['n'][1]) > 0 ? -1.0 : 1.0;
            foreach ($holes as [$hole, $width]) {
                $dx = $hole[0] - $wall['s'][0];
                $dz = $hole[1] - $wall['s'][1];
                $off = $dx * $wall['n'][0] + $dz * $wall['n'][1];
                $at = $dx * $wall['u'][0] + $dz * $wall['u'][1];
                if (abs($off) < self::HOLE_DISTANCE_M && $at > -$width / 2 && $at < $wall['len'] + $width / 2) {
                    $wall['holes'][] = [$at - $width / 2 - self::HOLE_MARGIN_M, $at + $width / 2 + self::HOLE_MARGIN_M];
                }
            }
        }
        unset($wall);
        return $walls;
    }

    public static function boxWalls(array $boxes): array
    {
        $walls = [];
        foreach ($boxes as $index => $box) {
            if (!is_array($box) || ($box['kind'] ?? null) !== 'wall') {
                continue;
            }
            $t = $box['transform'] ?? null;
            $d = $box['dimensions'] ?? null;
            if (!is_array($t) || count($t) !== 16 || !is_array($d) || count($d) < 2) {
                continue;
            }
            $half = (float) $d[0] / 2;
            $s = [(float) $t[12] - (float) $t[0] * $half, (float) $t[14] - (float) $t[2] * $half];
            $e = [(float) $t[12] + (float) $t[0] * $half, (float) $t[14] + (float) $t[2] * $half];
            $walls[] = [$s, $e];
        }
        return $walls;
    }

    public static function sameFrame(array $walls, array $zipWalls): bool
    {
        if ($zipWalls === []) {
            return false;
        }
        $matched = 0;
        foreach ($walls as $wall) {
            foreach ($zipWalls as [$s, $e]) {
                $same = max(self::distance($wall['s'], $s), self::distance($wall['e'], $e));
                $flipped = max(self::distance($wall['s'], $e), self::distance($wall['e'], $s));
                if (min($same, $flipped) <= self::SAME_WALL_M) {
                    $matched++;
                    break;
                }
            }
        }
        return $matched >= self::MIN_MATCHED_SHARE * count($walls);
    }

    private static function apply(array $raw, array $walls): array
    {
        $fits = [];
        foreach ($walls as $w => $wall) {
            foreach ([0, 1] as $end) {
                [$value, $problem] = self::fitOffsets($wall['near'][$end]);
                $fits[$w][$end] = [$value === null ? 0.0 : $value * $wall['out'], $problem];
            }
        }
        $ends = [];
        $report = [];
        $changed = false;
        foreach ($walls as $w => $wall) {
            $newEnds = [];
            $notes = [];
            foreach ([0, 1] as $end) {
                $point = $end === 0 ? $wall['s'] : $wall['e'];
                [$shift, $problem] = $fits[$w][$end];
                $neighbour = self::neighbour($walls, $w, $point);
                if ($neighbour === null) {
                    $corner = [$point[0] + $wall['n'][0] * $shift, $point[1] + $wall['n'][1] * $shift];
                    $notes[] = $problem ?? sprintf('%+.3f m', $shift);
                } else {
                    [$other, $otherEnd] = $neighbour;
                    [$otherShift, $otherProblem] = $fits[$other][$otherEnd];
                    $corner = self::meet(
                        [$wall['s'][0] + $wall['n'][0] * $shift, $wall['s'][1] + $wall['n'][1] * $shift],
                        $wall['u'],
                        [$walls[$other]['s'][0] + $walls[$other]['n'][0] * $otherShift, $walls[$other]['s'][1] + $walls[$other]['n'][1] * $otherShift],
                        $walls[$other]['u']
                    ) ?? [$point[0] + $wall['n'][0] * $shift, $point[1] + $wall['n'][1] * $shift];
                    $notes[] = ($problem ?? sprintf('%+.3f m', $shift)) . ' / ' . ($otherProblem ?? sprintf('%+.3f m', $otherShift));
                }
                if (self::distance($corner, $point) > self::MAX_CORNER_MOVE_M) {
                    $corner = $point;
                    $notes[count($notes) - 1] .= ' / moved too far, kept';
                }
                $newEnds[] = $corner;
            }
            $ends[$w] = $newEnds;
            $newLength = self::distance($newEnds[0], $newEnds[1]);
            $changed = $changed || max(self::distance($newEnds[0], $wall['s']), self::distance($newEnds[1], $wall['e'])) >= 0.002;
            $report[] = [
                'wall' => $wall['index'],
                'length_m' => round($wall['len'], 3),
                'fitted_length_m' => round($newLength, 3),
                'start' => $notes[0],
                'end' => $notes[1],
            ];
        }
        if (!$changed) {
            return [$raw, $report, false];
        }
        foreach ($walls as $w => $wall) {
            [$newS, $newE] = $ends[$w];
            $length = self::distance($newS, $newE);
            if ($length < 0.3) {
                continue;
            }
            $u = [($newE[0] - $newS[0]) / $length, ($newE[1] - $newS[1]) / $length];
            $n = [-$u[1], $u[0]];
            $corners = $raw['walls'][$wall['index']]['polygonCorners'];
            foreach ($corners as $c => $corner) {
                if (!is_array($corner) || count($corner) < 3 || !is_numeric($corner[0]) || !is_numeric($corner[2])) {
                    continue;
                }
                $dx = (float) $corner[0] - $wall['s'][0];
                $dz = (float) $corner[2] - $wall['s'][1];
                $t = ($dx * $wall['u'][0] + $dz * $wall['u'][1]) / $wall['len'];
                $d = $dx * $wall['n'][0] + $dz * $wall['n'][1];
                $corners[$c][0] = round($newS[0] + $t * ($newE[0] - $newS[0]) + $d * $n[0], 5);
                $corners[$c][2] = round($newS[1] + $t * ($newE[1] - $newS[1]) + $d * $n[1], 5);
            }
            $raw['walls'][$wall['index']]['polygonCorners'] = $corners;
        }
        return [$raw, $report, true];
    }

    private static function collect(\ZipArchive $zip, array $names, array &$walls, float $deadline): array
    {
        $frames = [];
        foreach ($names as $relative => $name) {
            if ((str_starts_with($relative, 'depth_frames/') || str_starts_with($relative, 'frames/')) && str_ends_with($relative, '.json')) {
                $frames[] = $relative;
            }
        }
        sort($frames);
        $prepared = [];
        foreach ($walls as $w => $wall) {
            $prepared[$w] = [$wall['s'][0], $wall['s'][1], $wall['u'][0], $wall['u'][1], $wall['n'][0], $wall['n'][1], $wall['len'], $wall['ylo'] + self::HEIGHT_MARGIN_M, $wall['yhi'] - self::HEIGHT_MARGIN_M, $wall['holes'], $wall['out']];
        }
        $read = 0;
        foreach ($frames as $relative) {
            if (microtime(true) > $deadline) {
                break;
            }
            $meta = json_decode((string) $zip->getFromName($names[$relative]), true);
            if (!is_array($meta) || (($meta['tracking'] ?? 'normal') !== 'normal')) {
                continue;
            }
            $width = (int) ($meta['depth_width'] ?? 0);
            $height = (int) ($meta['depth_height'] ?? 0);
            $intrinsics = $meta['intrinsics_fx_fy_cx_cy'] ?? null;
            $t = $meta['camera_transform'] ?? null;
            $imageWidth = (float) ($meta['image_width'] ?? 0);
            if ($width <= 0 || $height <= 0 || !is_array($intrinsics) || count($intrinsics) !== 4 || !is_array($t) || count($t) !== 16 || $imageWidth <= 0 || !is_string($meta['depth'] ?? null) || !is_string($meta['confidence'] ?? null)) {
                continue;
            }
            $folder = substr($relative, 0, (int) strrpos($relative, '/') + 1);
            $depthName = $names[$folder . $meta['depth']] ?? null;
            $confidenceName = $names[$folder . $meta['confidence']] ?? null;
            if ($depthName === null || $confidenceName === null) {
                continue;
            }
            $depth = $zip->getFromName($depthName);
            $confidence = $zip->getFromName($confidenceName);
            if (!is_string($depth) || !is_string($confidence) || strlen($depth) !== 2 * $width * $height || strlen($confidence) !== $width * $height) {
                continue;
            }
            $scale = $width / $imageWidth;
            $fx = (float) $intrinsics[0] * $scale;
            $fy = (float) $intrinsics[1] * $scale;
            $cx = (float) $intrinsics[2] * $scale;
            $cy = (float) $intrinsics[3] * $scale;
            $t = array_map('floatval', $t);
            $read++;
            for ($v = 0; $v < $height; $v += self::PIXEL_STRIDE) {
                $row = $v * $width;
                $py = -($v - $cy) / $fy;
                for ($u = 0; $u < $width; $u += self::PIXEL_STRIDE) {
                    $i = $row + $u;
                    if (ord($confidence[$i]) < self::HIGH_CONFIDENCE) {
                        continue;
                    }
                    $z = (ord($depth[2 * $i]) | (ord($depth[2 * $i + 1]) << 8)) / 1000;
                    if ($z < self::MIN_DEPTH_M || $z > self::MAX_DEPTH_M) {
                        continue;
                    }
                    $x = ($u - $cx) / $fx * $z;
                    $y = $py * $z;
                    $wx = $t[0] * $x + $t[4] * $y - $t[8] * $z + $t[12];
                    $wy = $t[1] * $x + $t[5] * $y - $t[9] * $z + $t[13];
                    $wz = $t[2] * $x + $t[6] * $y - $t[10] * $z + $t[14];
                    foreach ($prepared as $w => [$sx, $sz, $ux, $uz, $nx, $nz, $len, $ylo, $yhi, $holes, $out]) {
                        if ($wy < $ylo || $wy > $yhi) {
                            continue;
                        }
                        $dx = $wx - $sx;
                        $dz = $wz - $sz;
                        $off = $dx * $nx + $dz * $nz;
                        if ($off > self::BAND_M || $off < -self::BAND_M) {
                            continue;
                        }
                        $along = $dx * $ux + $dz * $uz;
                        $atStart = $along > self::SKIP_M && $along < self::NEAR_M;
                        $atEnd = $len - $along > self::SKIP_M && $len - $along < self::NEAR_M;
                        if (!$atStart && !$atEnd) {
                            continue;
                        }
                        foreach ($holes as [$lo, $hi]) {
                            if ($along > $lo && $along < $hi) {
                                continue 2;
                            }
                        }
                        if ($atStart) {
                            $walls[$w]['near'][0][] = $off * $out;
                        }
                        if ($atEnd) {
                            $walls[$w]['near'][1][] = $off * $out;
                        }
                    }
                }
            }
        }
        return ['frames' => $read, 'total' => count($frames)];
    }

    private static function zipNames(\ZipArchive $zip): array
    {
        $names = [];
        for ($i = 0; $i < $zip->numFiles; $i++) {
            $name = (string) $zip->getNameIndex($i);
            if (str_starts_with($name, '__MACOSX/') || str_ends_with($name, '/')) {
                continue;
            }
            $parts = explode('/', $name);
            $inner = count($parts) > 1 && !in_array($parts[0], ['frames', 'mesh', 'depth_frames'], true) ? array_slice($parts, 1) : $parts;
            $names[implode('/', $inner)] = $name;
        }
        return $names;
    }

    private static function holes(array $rawCapture): array
    {
        $holes = [];
        foreach (['doors', 'windows', 'openings'] as $group) {
            foreach (is_array($rawCapture[$group] ?? null) ? $rawCapture[$group] : [] as $item) {
                $points = [];
                foreach (is_array($item) && is_array($item['polygonCorners'] ?? null) ? $item['polygonCorners'] : [] as $corner) {
                    if (is_array($corner) && count($corner) >= 3 && is_numeric($corner[0]) && is_numeric($corner[2])) {
                        $points[] = [(float) $corner[0], (float) $corner[2]];
                    }
                }
                if ($points === []) {
                    continue;
                }
                $width = 0.0;
                foreach ($points as $a) {
                    foreach ($points as $b) {
                        $width = max($width, self::distance($a, $b));
                    }
                }
                $centre = [array_sum(array_column($points, 0)) / count($points), array_sum(array_column($points, 1)) / count($points)];
                $holes[] = [$centre, $width];
            }
        }
        return $holes;
    }

    private static function segment(int|string $index, array $s, array $e, float $ylo, float $yhi): array
    {
        $length = self::distance($s, $e);
        $u = [($e[0] - $s[0]) / $length, ($e[1] - $s[1]) / $length];
        return ['index' => $index, 's' => $s, 'e' => $e, 'len' => $length, 'u' => $u, 'n' => [-$u[1], $u[0]], 'ylo' => $ylo, 'yhi' => $yhi, 'holes' => [], 'out' => 1.0];
    }

    private static function neighbour(array $walls, int $self, array $point): ?array
    {
        $best = null;
        foreach ($walls as $w => $wall) {
            if ($w === $self) {
                continue;
            }
            foreach ([0 => $wall['s'], 1 => $wall['e']] as $end => $candidate) {
                $distance = self::distance($candidate, $point);
                if ($distance < self::JOIN_M && ($best === null || $distance < $best[0])) {
                    $best = [$distance, $w, $end];
                }
            }
        }
        return $best === null ? null : [$best[1], $best[2]];
    }

    private static function meet(array $p, array $d, array $q, array $r): ?array
    {
        $det = $d[0] * (-$r[1]) - (-$r[0]) * $d[1];
        if (abs($det) < 1e-6) {
            return null;
        }
        $bx = $q[0] - $p[0];
        $bz = $q[1] - $p[1];
        $t = ($bx * (-$r[1]) - (-$r[0]) * $bz) / $det;
        return [$p[0] + $d[0] * $t, $p[1] + $d[1] * $t];
    }

    private static function median(array $values): float
    {
        sort($values);
        $count = count($values);
        $mid = intdiv($count, 2);
        return $count % 2 === 1 ? (float) $values[$mid] : ((float) $values[$mid - 1] + (float) $values[$mid]) / 2;
    }

    private static function distance(array $a, array $b): float
    {
        return sqrt(($a[0] - $b[0]) ** 2 + ($a[1] - $b[1]) ** 2);
    }

    private static function skipAll(array $results, string $reason): array
    {
        foreach ($results as &$result) {
            $result['skipped'] = $reason;
        }
        return $results;
    }
}
