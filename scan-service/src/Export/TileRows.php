<?php

declare(strict_types=1);

namespace VuuroScan\Export;

final class TileRows
{
    public const MAX_ROW_WIDTH_PX = 3200;

    public static function layout(array $widths, array $heights, int $gap, int $maxRowWidth = self::MAX_ROW_WIDTH_PX): array
    {
        $positions = [];
        $x = 0;
        $y = 0;
        $rowHeight = 0;
        $width = 0;
        foreach (array_values($widths) as $i => $tileWidth) {
            $tileHeight = (int) (array_values($heights)[$i] ?? 0);
            if ($x > 0 && $x + $tileWidth > $maxRowWidth) {
                $y += $rowHeight + $gap;
                $x = 0;
                $rowHeight = 0;
            }
            $positions[] = [$x, $y];
            $width = max($width, $x + (int) $tileWidth);
            $rowHeight = max($rowHeight, $tileHeight);
            $x += (int) $tileWidth + $gap;
        }
        return ['positions' => $positions, 'width' => $width, 'height' => $y + $rowHeight];
    }
}
