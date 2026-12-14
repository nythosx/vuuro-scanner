<?php

declare(strict_types=1);

namespace VuuroScan\Export;

final class DimensionLayout
{
    public const AXIS_DEG = 8.0;
    public const MERGE_M = 0.25;
    public const SAME_CORNER_M = 0.005;
    public const MIN_SPAN_M = 0.3;
    public const COLLINEAR_DEG = 10.0;

    public static function lines(array $outlines, float $minLineM = 0.0): array
    {
        $axisTolerance = tan(deg2rad(self::AXIS_DEG));
        $sides = ['minZ' => [], 'maxZ' => [], 'minX' => [], 'maxX' => []];
        $diagonals = [];
        $bounds = ['minX' => INF, 'minZ' => INF, 'maxX' => -INF, 'maxZ' => -INF];
        foreach ($outlines as $outline) {
            $points = array_values(array_map(static fn ($p): array => [(float) $p[0], (float) $p[1]], $outline['points'] ?? []));
            $n = count($points);
            if ($n < 3) {
                continue;
            }
            foreach ($points as [$x, $z]) {
                $bounds['minX'] = min($bounds['minX'], $x);
                $bounds['maxX'] = max($bounds['maxX'], $x);
                $bounds['minZ'] = min($bounds['minZ'], $z);
                $bounds['maxZ'] = max($bounds['maxZ'], $z);
            }
            $inwardSign = self::signedArea($points) >= 0 ? 1.0 : -1.0;
            foreach (self::straightEdges($points, $outline['skip'] ?? []) as [$a, $b, $skipped]) {
                if ($skipped) {
                    continue;
                }
                $length = hypot($b[0] - $a[0], $b[1] - $a[1]);
                $u = [($b[0] - $a[0]) / $length, ($b[1] - $a[1]) / $length];
                $outward = [$u[1] * $inwardSign, -$u[0] * $inwardSign];
                if (abs($u[1]) <= $axisTolerance * abs($u[0])) {
                    $sides[$outward[1] < 0 ? 'minZ' : 'maxZ'][] = [$a[0], $b[0]];
                } elseif (abs($u[0]) <= $axisTolerance * abs($u[1])) {
                    $sides[$outward[0] < 0 ? 'minX' : 'maxX'][] = [$a[1], $b[1]];
                } else {
                    $diagonals[] = ['a' => $a, 'b' => $b, 'length' => $length, 'outward' => $outward];
                }
            }
        }
        if (!is_finite($bounds['minX'])) {
            return [];
        }

        $specs = [
            'minZ' => ['point' => static fn (float $v): array => [$v, $bounds['minZ']], 'normal' => [0.0, -1.0], 'axis' => 'width'],
            'maxZ' => ['point' => static fn (float $v): array => [$v, $bounds['maxZ']], 'normal' => [0.0, 1.0], 'axis' => 'width'],
            'minX' => ['point' => static fn (float $v): array => [$bounds['minX'], $v], 'normal' => [-1.0, 0.0], 'axis' => 'depth'],
            'maxX' => ['point' => static fn (float $v): array => [$bounds['maxX'], $v], 'normal' => [1.0, 0.0], 'axis' => 'depth'],
        ];
        $lines = [];
        foreach ($specs as $key => $spec) {
            $spans = $sides[$key];
            $values = array_merge(...array_map(static fn (array $pair): array => $pair, $spans ?: [[]]));
            $breakpoints = self::mergeBreakpoints($values);
            if (count($breakpoints) < 2) {
                continue;
            }
            $drawn = [];
            $sideLines = [];
            for ($i = 0; $i < count($breakpoints) - 1; $i++) {
                $span = $breakpoints[$i + 1] - $breakpoints[$i];
                $middle = ($breakpoints[$i] + $breakpoints[$i + 1]) / 2;
                if ($span < self::MIN_SPAN_M || $span < $minLineM || !self::covered($spans, $middle)) {
                    continue;
                }
                $sideLines[] = self::line(($spec['point'])($breakpoints[$i]), ($spec['point'])($breakpoints[$i + 1]), $spec['normal'], 0, $span, null);
                $drawn[] = [$breakpoints[$i], $breakpoints[$i + 1]];
            }
            $last = count($sideLines) - 1;
            foreach ($sideLines as $index => $sideLine) {
                $sideLine['place'] = $last === 0 ? 'only' : ($index === 0 ? 'first' : ($index === $last ? 'last' : 'middle'));
                $lines[] = $sideLine;
            }
            $start = min($values);
            $end = max($values);
            if ($drawn === [] || (count($drawn) === 1 && abs(($end - $start) - ($drawn[0][1] - $drawn[0][0])) < self::MERGE_M)) {
                continue;
            }
            $lines[] = self::line(($spec['point'])($start), ($spec['point'])($end), $spec['normal'], 1, $end - $start, $spec['axis']);
        }
        foreach ($diagonals as $wall) {
            if ($wall['length'] < self::MIN_SPAN_M || $wall['length'] < $minLineM) {
                continue;
            }
            $lines[] = self::line($wall['a'], $wall['b'], $wall['outward'], 0, $wall['length'], null);
        }
        return $lines;
    }

    public static function fused(array $rooms, array $poses, array $edgeTiers, float $minLineM = 0.0): array
    {
        $outlines = [];
        foreach ($rooms as $i => $room) {
            $pose = $poses[$i] ?? ['originX' => 0.0, 'originZ' => 0.0, 'rotationRad' => 0.0];
            $world = [];
            foreach ($room['outline_m'] ?? [] as $p) {
                $world[] = RoomFusionSolver::transformPoint($pose, (float) $p[0], (float) $p[1]);
            }
            $outlines[] = ['points' => $world, 'skip' => array_flip($room['open_edges'] ?? []) + ($edgeTiers[$i] ?? [])];
        }
        return self::lines($outlines, $minLineM);
    }

    public static function outerTiers(array $lines): int
    {
        $tiers = 0;
        foreach ($lines as $line) {
            $tiers = max($tiers, $line['tier'] + 1);
        }
        return $tiers;
    }

    private static function straightEdges(array $points, array $skip): array
    {
        $n = count($points);
        $edges = [];
        for ($k = 0; $k < $n; $k++) {
            $a = $points[$k];
            $b = $points[($k + 1) % $n];
            if (hypot($b[0] - $a[0], $b[1] - $a[1]) >= 1e-6) {
                $edges[] = [$a, $b, isset($skip[$k])];
            }
        }
        $count = count($edges);
        if ($count < 2) {
            return $edges;
        }
        $joins = static function (array $first, array $next): bool {
            if ($first[2] || $next[2]) {
                return false;
            }
            $d1 = [$first[1][0] - $first[0][0], $first[1][1] - $first[0][1]];
            $d2 = [$next[1][0] - $next[0][0], $next[1][1] - $next[0][1]];
            $dot = ($d1[0] * $d2[0] + $d1[1] * $d2[1]) / (hypot($d1[0], $d1[1]) * hypot($d2[0], $d2[1]));
            return $dot >= cos(deg2rad(self::COLLINEAR_DEG));
        };
        $start = 0;
        for ($k = 0; $k < $count; $k++) {
            if (!$joins($edges[($k - 1 + $count) % $count], $edges[$k])) {
                $start = $k;
                break;
            }
        }
        $merged = [];
        for ($step = 0; $step < $count; $step++) {
            $edge = $edges[($start + $step) % $count];
            $last = count($merged) - 1;
            if ($last >= 0 && $joins($merged[$last], $edge)) {
                $merged[$last][1] = $edge[1];
            } else {
                $merged[] = $edge;
            }
        }
        return $merged;
    }

    private static function line(array $a, array $b, array $normal, int $tier, float $meters, ?string $totalAxis): array
    {
        return ['a' => $a, 'b' => $b, 'normal' => $normal, 'tier' => $tier, 'meters' => $meters, 'total' => $totalAxis, 'place' => 'only'];
    }

    private static function covered(array $spans, float $middle): bool
    {
        foreach ($spans as $pair) {
            if ($middle > min($pair[0], $pair[1]) && $middle < max($pair[0], $pair[1])) {
                return true;
            }
        }
        return false;
    }

    private static function mergeBreakpoints(array $values): array
    {
        $values = array_values(array_filter($values, static fn ($v): bool => is_finite((float) $v)));
        sort($values);
        $merged = [];
        foreach ($values as $v) {
            if ($merged === [] || $v - end($merged) > self::SAME_CORNER_M) {
                $merged[] = (float) $v;
            }
        }
        return $merged;
    }

    private static function signedArea(array $points): float
    {
        $sum = 0.0;
        $n = count($points);
        for ($i = 0; $i < $n; $i++) {
            $a = $points[$i];
            $b = $points[($i + 1) % $n];
            $sum += $a[0] * $b[1] - $b[0] * $a[1];
        }
        return $sum / 2;
    }
}
