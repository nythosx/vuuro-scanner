<?php

declare(strict_types=1);

namespace VuuroScan\Adapters;

final class WallSnap
{
    public const MAX_OFFSET_M = 0.15;
    public const MAX_ANGLE_DEG = 5.0;
    public const MIN_EDGE_M = 0.3;
    public const MIN_OVERLAP = 0.5;
    public const MAX_MOVE_M = 0.2;
    public const MAX_AREA_CHANGE = 0.1;
    public const CORNER_MIN_DEG = 20.0;
    public const SAME_POINT_M = 0.005;

    public static function snap(array $outline, array $rawCapture, string $where = 'floor'): array
    {
        $count = count($outline);
        $segments = WallPockets::wallSegments($rawCapture['walls'] ?? []);
        if ($count < 3 || $segments === []) {
            return $outline;
        }

        $lines = [];
        $snapped = 0;
        $moved = 0;
        $largestShift = 0.0;
        for ($k = 0; $k < $count; $k++) {
            $a = $outline[$k];
            $b = $outline[($k + 1) % $count];
            $length = self::distance($a, $b);
            if ($length < 1e-9) {
                return $outline;
            }
            $line = [$a, [($b[0] - $a[0]) / $length, ($b[1] - $a[1]) / $length]];
            $wall = self::matchingWall($a, $b, $segments);
            if ($wall !== null) {
                $largestShift = max($largestShift, $wall[1]);
                $moved += $wall[1] >= self::SAME_POINT_M ? 1 : 0;
                $line = $wall[0];
                $snapped++;
            }
            $lines[] = $line;
        }
        if ($snapped === 0 || $largestShift < self::SAME_POINT_M) {
            return $outline;
        }

        $result = [];
        for ($k = 0; $k < $count; $k++) {
            $before = $lines[($k - 1 + $count) % $count];
            $after = $lines[$k];
            $corner = self::intersection($before, $after);
            $placed = $corner !== null
                ? [$corner]
                : [self::project($outline[$k], $before), self::project($outline[$k], $after)];
            foreach ($placed as $point) {
                if (self::distance($point, $outline[$k]) > self::MAX_MOVE_M) {
                    return $outline;
                }
                if ($result === [] || self::distance($point, $result[count($result) - 1]) > self::SAME_POINT_M) {
                    $result[] = $point;
                }
            }
        }
        if (count($result) > 1 && self::distance($result[0], $result[count($result) - 1]) <= self::SAME_POINT_M) {
            array_pop($result);
        }
        if (count($result) < 3 || self::selfIntersects($result)) {
            return $outline;
        }
        $before = abs(self::signedArea($outline));
        $after = abs(self::signedArea($result));
        if ($before <= 0 || abs($after - $before) > self::MAX_AREA_CHANGE * $before) {
            return $outline;
        }

        error_log(sprintf(
            'VuuroScan INFO: %s: %d of %d floor edges moved onto RoomPlan walls, up to %.3f m, floor %.2f m2 to %.2f m2',
            $where,
            $moved,
            $count,
            $largestShift,
            $before,
            $after
        ));
        return $result;
    }

    private static function matchingWall(array $a, array $b, array $segments): ?array
    {
        $length = self::distance($a, $b);
        if ($length < self::MIN_EDGE_M) {
            return null;
        }
        $edge = [($b[0] - $a[0]) / $length, ($b[1] - $a[1]) / $length];
        $middle = [($a[0] + $b[0]) / 2, ($a[1] + $b[1]) / 2];
        $maxSin = sin(deg2rad(self::MAX_ANGLE_DEG));
        $best = null;
        foreach ($segments as [$p, $q]) {
            $wallLength = self::distance($p, $q);
            if ($wallLength < 1e-9) {
                continue;
            }
            $dir = [($q[0] - $p[0]) / $wallLength, ($q[1] - $p[1]) / $wallLength];
            if (abs($edge[0] * $dir[1] - $edge[1] * $dir[0]) > $maxSin) {
                continue;
            }
            $offset = abs(($middle[0] - $p[0]) * $dir[1] - ($middle[1] - $p[1]) * $dir[0]);
            if ($offset > self::MAX_OFFSET_M) {
                continue;
            }
            $ta = ($a[0] - $p[0]) * $dir[0] + ($a[1] - $p[1]) * $dir[1];
            $tb = ($b[0] - $p[0]) * $dir[0] + ($b[1] - $p[1]) * $dir[1];
            $overlap = min(max($ta, $tb), $wallLength) - max(min($ta, $tb), 0.0);
            if ($overlap < self::MIN_OVERLAP * min($length, $wallLength)) {
                continue;
            }
            if ($best === null || $offset < $best[1]) {
                $sign = $edge[0] * $dir[0] + $edge[1] * $dir[1] >= 0 ? 1.0 : -1.0;
                $best = [[$p, [$dir[0] * $sign, $dir[1] * $sign]], $offset];
            }
        }
        return $best;
    }

    private static function intersection(array $first, array $second): ?array
    {
        [$p, $u] = $first;
        [$q, $v] = $second;
        $cross = $u[0] * $v[1] - $u[1] * $v[0];
        if (abs($cross) < sin(deg2rad(self::CORNER_MIN_DEG))) {
            return null;
        }
        $t = (($q[0] - $p[0]) * $v[1] - ($q[1] - $p[1]) * $v[0]) / $cross;
        return [$p[0] + $u[0] * $t, $p[1] + $u[1] * $t];
    }

    private static function project(array $point, array $line): array
    {
        [$p, $u] = $line;
        $t = ($point[0] - $p[0]) * $u[0] + ($point[1] - $p[1]) * $u[1];
        return [$p[0] + $u[0] * $t, $p[1] + $u[1] * $t];
    }

    private static function selfIntersects(array $points): bool
    {
        $count = count($points);
        for ($i = 0; $i < $count; $i++) {
            $a = $points[$i];
            $b = $points[($i + 1) % $count];
            for ($j = $i + 1; $j < $count; $j++) {
                if ($j === $i || ($j + 1) % $count === $i || ($i + 1) % $count === $j) {
                    continue;
                }
                $c = $points[$j];
                $d = $points[($j + 1) % $count];
                $o1 = self::orientation($a, $b, $c);
                $o2 = self::orientation($a, $b, $d);
                $o3 = self::orientation($c, $d, $a);
                $o4 = self::orientation($c, $d, $b);
                if ($o1 * $o2 < 0 && $o3 * $o4 < 0) {
                    return true;
                }
            }
        }
        return false;
    }

    private static function orientation(array $a, array $b, array $c): float
    {
        return ($b[0] - $a[0]) * ($c[1] - $a[1]) - ($b[1] - $a[1]) * ($c[0] - $a[0]);
    }

    private static function signedArea(array $points): float
    {
        $sum = 0.0;
        $count = count($points);
        for ($i = 0; $i < $count; $i++) {
            $a = $points[$i];
            $b = $points[($i + 1) % $count];
            $sum += $a[0] * $b[1] - $b[0] * $a[1];
        }
        return $sum / 2;
    }

    private static function distance(array $a, array $b): float
    {
        return sqrt(($a[0] - $b[0]) ** 2 + ($a[1] - $b[1]) ** 2);
    }
}
