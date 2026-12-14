<?php

declare(strict_types=1);

namespace VuuroScan\Export;

final class TileOrientation
{
    public static function angleFor(array $outlineM): float
    {
        $n = count($outlineM);
        if ($n < 2) {
            return 0.0;
        }
        $longest = 0.0;
        $angle = 0.0;
        for ($i = 0; $i < $n; $i++) {
            [$ax, $az] = $outlineM[$i];
            [$bx, $bz] = $outlineM[($i + 1) % $n];
            $dx = $bx - $ax;
            $dz = $bz - $az;
            $len = sqrt($dx * $dx + $dz * $dz);
            if ($len > $longest) {
                $longest = $len;
                $angle = atan2($dz, $dx);
            }
        }
        return -$angle;
    }

    public static function sizeFor(array $outlineM): ?array
    {
        $n = count($outlineM);
        if ($n < 3) {
            return null;
        }
        $sumX = 0.0;
        $sumY = 0.0;
        for ($i = 0; $i < $n; $i++) {
            [$ax, $az] = $outlineM[$i];
            [$bx, $bz] = $outlineM[($i + 1) % $n];
            $length = hypot($bx - $ax, $bz - $az);
            $angle = atan2($bz - $az, $bx - $ax);
            $sumX += $length * cos(4 * $angle);
            $sumY += $length * sin(4 * $angle);
        }
        $rotation = hypot($sumX, $sumY) > 1e-9 ? -atan2($sumY, $sumX) / 4 : self::angleFor($outlineM);
        $cos = cos($rotation);
        $sin = sin($rotation);
        $xs = [];
        $zs = [];
        foreach ($outlineM as [$x, $z]) {
            $xs[] = $x * $cos - $z * $sin;
            $zs[] = $x * $sin + $z * $cos;
        }
        return [max($xs) - min($xs), max($zs) - min($zs)];
    }
}
