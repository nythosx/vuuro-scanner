<?php

declare(strict_types=1);

namespace VuuroScan\Adapters;

final class WallPockets
{
    public const MAX_DEPTH_M = 0.6;
    public const JOIN_M = 0.06;
    public const MAX_SHARE = 0.1;
    public const MAX_WALLS = 4;
    public const OPENING_CLEARANCE_M = 0.3;
    public const STRAIGHT_TOLERANCE_M = 0.03;

    public static function close(array $outline, array $rawCapture, string $where = 'floor'): array
    {
        $scanned = $outline;
        $segments = self::wallSegments($rawCapture['walls'] ?? []);
        if ($segments === [] || count($outline) < 3) {
            return $outline;
        }
        $openings = self::openingCentres($rawCapture);
        $changed = false;
        for ($round = 0; $round < self::MAX_WALLS; $round++) {
            $best = null;
            foreach (self::wallChains($segments, $outline) as $chain) {
                $found = self::pocketFromChain($outline, $chain, $openings);
                if ($found !== null && ($best === null || $found[1] < $best[1])) {
                    $best = $found;
                }
            }
            if ($best === null) {
                break;
            }
            $closed = self::cleanOutline($best[0]);
            if (count($closed) < 3) {
                break;
            }
            $outline = $closed;
            $changed = true;
        }
        if (!$changed) {
            return $outline;
        }
        $outline = self::dropStraightCorners($outline);
        error_log(sprintf(
            'VuuroScan INFO: %s: %.2f m2 of thin space closed off by walls was left out of the floor',
            $where,
            abs(self::signedArea($scanned)) - abs(self::signedArea($outline))
        ));
        return $outline;
    }

    private static function dropStraightCorners(array $outline): array
    {
        $removed = true;
        while ($removed && count($outline) > 3) {
            $removed = false;
            $count = count($outline);
            for ($k = 0; $k < $count; $k++) {
                $previous = $outline[($k - 1 + $count) % $count];
                $next = $outline[($k + 1) % $count];
                if (self::polylineDistance($outline[$k], [$previous, $next]) <= self::STRAIGHT_TOLERANCE_M) {
                    array_splice($outline, $k, 1);
                    $removed = true;
                    break;
                }
            }
        }
        return $outline;
    }

    public static function wallSegments(mixed $walls): array
    {
        $segments = [];
        foreach (is_array($walls) ? $walls : [] as $wall) {
            if (!is_array($wall)) {
                continue;
            }
            $points = self::points2d($wall['polygonCorners'] ?? null);
            if (count($points) < 2) {
                continue;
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
            if ($best !== null && $best[0] >= 0.05) {
                $segments[] = [$best[1], $best[2]];
            }
        }
        return $segments;
    }

    private static function openingCentres(array $rawCapture): array
    {
        $centres = [];
        foreach (['doors', 'windows', 'openings'] as $group) {
            foreach (is_array($rawCapture[$group] ?? null) ? $rawCapture[$group] : [] as $item) {
                if (!is_array($item)) {
                    continue;
                }
                $points = self::points2d($item['polygonCorners'] ?? null);
                if ($points === []) {
                    continue;
                }
                $centres[] = [
                    array_sum(array_column($points, 0)) / count($points),
                    array_sum(array_column($points, 1)) / count($points),
                ];
            }
        }
        return $centres;
    }

    private static function points2d(mixed $corners): array
    {
        $points = [];
        foreach (is_array($corners) ? $corners : [] as $corner) {
            if (!is_array($corner) || !isset($corner[0], $corner[2]) || !is_numeric($corner[0]) || !is_numeric($corner[2])) {
                continue;
            }
            $x = (float) $corner[0];
            $z = (float) $corner[2];
            if (is_finite($x) && is_finite($z)) {
                $points[] = [$x, $z];
            }
        }
        return $points;
    }

    private static function wallChains(array $segments, array $outline): array
    {
        $touches = static fn (array $point): bool => self::outlinePlace($point, $outline)[0] <= self::JOIN_M;
        $loose = [];
        foreach ($segments as [$a, $b]) {
            if (!($touches($a) && $touches($b) && $touches(self::midpoint($a, $b)))) {
                $loose[] = [$a, $b];
            }
        }
        $chains = [];
        $walk = static function (array $points, array $used) use (&$walk, &$chains, $loose, $touches): void {
            if (count($points) >= 2 && $touches($points[count($points) - 1])) {
                $chains[] = $points;
                return;
            }
            if (count($used) >= self::MAX_WALLS) {
                return;
            }
            $last = $points[count($points) - 1];
            foreach ($loose as $index => [$a, $b]) {
                if (isset($used[$index])) {
                    continue;
                }
                foreach ([[$a, $b], [$b, $a]] as [$near, $far]) {
                    if (self::distance($near, $last) <= self::JOIN_M) {
                        $walk([...$points, $far], $used + [$index => true]);
                    }
                }
            }
        };
        foreach ($loose as $index => [$a, $b]) {
            foreach ([[$a, $b], [$b, $a]] as [$near, $far]) {
                if ($touches($near)) {
                    $walk([$near, $far], [$index => true]);
                }
            }
        }
        return $chains;
    }

    private static function pocketFromChain(array $outline, array $chain, array $openings): ?array
    {
        $first = $chain[0];
        $last = $chain[count($chain) - 1];
        $start = self::outlinePlace($first, $outline)[1];
        $end = self::outlinePlace($last, $outline)[1];
        $path = [$first, ...self::verticesBetween($outline, $start, $end), $last];
        $pocket = [...$path, ...array_reverse(array_slice($chain, 1, count($chain) - 2))];
        $area = abs(self::signedArea($pocket));
        if ($area < 0.01 || $area > self::MAX_SHARE * abs(self::signedArea($outline))) {
            return null;
        }
        foreach ($path as $point) {
            if (self::polylineDistance($point, $chain) > self::MAX_DEPTH_M) {
                return null;
            }
        }
        foreach ($chain as $point) {
            if (self::polylineDistance($point, $path) > self::MAX_DEPTH_M) {
                return null;
            }
        }
        for ($i = 0; $i < count($chain) - 1; $i++) {
            if (!self::pointInPolygon(self::midpoint($chain[$i], $chain[$i + 1]), $outline)) {
                return null;
            }
        }
        foreach ($openings as $centre) {
            if (min(self::polylineDistance($centre, $chain), self::polylineDistance($centre, $path)) <= self::OPENING_CLEARANCE_M) {
                return null;
            }
        }
        return [[...$chain, ...self::verticesBetween($outline, $end, $start)], $area];
    }

    public static function outlinePlace(array $point, array $outline): array
    {
        $best = null;
        $count = count($outline);
        $start = 0.0;
        for ($k = 0; $k < $count; $k++) {
            $a = $outline[$k];
            $b = $outline[($k + 1) % $count];
            $length = self::distance($a, $b);
            if ($length > 1e-9) {
                $t = (($point[0] - $a[0]) * ($b[0] - $a[0]) + ($point[1] - $a[1]) * ($b[1] - $a[1])) / $length;
                $t = max(0.0, min($length, $t));
                $on = [$a[0] + ($b[0] - $a[0]) / $length * $t, $a[1] + ($b[1] - $a[1]) / $length * $t];
                $distance = self::distance($on, $point);
                if ($best === null || $distance < $best[0]) {
                    $best = [$distance, $start + $t];
                }
            }
            $start += $length;
        }
        return $best ?? [INF, 0.0];
    }

    private static function verticesBetween(array $outline, float $start, float $end): array
    {
        $count = count($outline);
        $places = [];
        $total = 0.0;
        for ($k = 0; $k < $count; $k++) {
            $places[] = $total;
            $total += self::distance($outline[$k], $outline[($k + 1) % $count]);
        }
        if ($total <= 0) {
            return [];
        }
        $span = fmod(fmod($end - $start, $total) + $total, $total);
        $picked = [];
        foreach ($places as $k => $place) {
            $offset = fmod(fmod($place - $start, $total) + $total, $total);
            if ($offset > 1e-6 && $offset < $span - 1e-6) {
                $picked[] = [$offset, $k];
            }
        }
        usort($picked, static fn (array $l, array $r): int => $l[0] <=> $r[0]);
        return array_map(static fn (array $entry): array => $outline[$entry[1]], $picked);
    }

    private static function polylineDistance(array $point, array $line): float
    {
        $best = INF;
        for ($i = 0; $i < count($line) - 1; $i++) {
            $a = $line[$i];
            $b = $line[$i + 1];
            $length = self::distance($a, $b);
            if ($length < 1e-9) {
                $best = min($best, self::distance($a, $point));
                continue;
            }
            $t = (($point[0] - $a[0]) * ($b[0] - $a[0]) + ($point[1] - $a[1]) * ($b[1] - $a[1])) / $length;
            $t = max(0.0, min($length, $t));
            $best = min($best, self::distance([$a[0] + ($b[0] - $a[0]) / $length * $t, $a[1] + ($b[1] - $a[1]) / $length * $t], $point));
        }
        return $best;
    }

    private static function pointInPolygon(array $point, array $polygon): bool
    {
        [$x, $y] = $point;
        $inside = false;
        $count = count($polygon);
        for ($i = 0; $i < $count; $i++) {
            [$x0, $y0] = $polygon[$i];
            [$x1, $y1] = $polygon[($i + 1) % $count];
            if (($y0 > $y) !== ($y1 > $y) && $x < $x0 + ($y - $y0) * ($x1 - $x0) / ($y1 - $y0)) {
                $inside = !$inside;
            }
        }
        return $inside;
    }

    private static function cleanOutline(array $corners): array
    {
        $points = [];
        foreach ($corners as $point) {
            if ($points === [] || self::distance($point, $points[count($points) - 1]) > 0.02) {
                $points[] = $point;
            }
        }
        if (count($points) > 1 && self::distance($points[0], $points[count($points) - 1]) <= 0.02) {
            array_pop($points);
        }
        return $points;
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

    private static function midpoint(array $a, array $b): array
    {
        return [($a[0] + $b[0]) / 2, ($a[1] + $b[1]) / 2];
    }

    private static function distance(array $a, array $b): float
    {
        return sqrt(($a[0] - $b[0]) ** 2 + ($a[1] - $b[1]) ** 2);
    }
}
