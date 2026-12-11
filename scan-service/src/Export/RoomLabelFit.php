<?php

declare(strict_types=1);

namespace VuuroScan\Export;

final class RoomLabelFit
{
    public const MAX_LINES = 2;
    public const MIN_WIDTH_PX = 60.0;
    public const ROOM_SHARE = 0.85;

    public static function fit(string $name, float $maxWidth, array $sizes, callable $width, string $ellipsis = "\u{2026}", int $maxLines = self::MAX_LINES): array
    {
        $maxLines = max(1, min(self::MAX_LINES, $maxLines));
        $name = trim(preg_replace('/\s+/u', ' ', $name) ?? $name);
        $sizes = $sizes === [] ? [12] : array_values($sizes);
        $maxWidth = max(self::MIN_WIDTH_PX, $maxWidth);
        if ($name === '') {
            return ['size' => $sizes[0], 'lines' => ['']];
        }
        foreach ($sizes as $size) {
            $lines = self::wrap($name, $maxWidth, $size, $width);
            if (count($lines) <= $maxLines) {
                return ['size' => $size, 'lines' => $lines];
            }
        }
        $size = $sizes[count($sizes) - 1];
        $lines = array_slice(self::wrap($name, $maxWidth, $size, $width), 0, $maxLines);
        $last = $lines[$maxLines - 1];
        while ($last !== '' && $width($size, $last . $ellipsis) > $maxWidth) {
            $last = mb_substr($last, 0, -1, 'UTF-8');
        }
        $lines[$maxLines - 1] = rtrim($last) . $ellipsis;
        return ['size' => $size, 'lines' => $lines];
    }

    public static function roomWidthPx(array $outline, array $pose, callable $toPx): float
    {
        return self::roomSpanPx($outline, $pose, $toPx, 0);
    }

    public static function roomHeightPx(array $outline, array $pose, callable $toPx): float
    {
        return self::roomSpanPx($outline, $pose, $toPx, 1);
    }

    public static function linesThatFit(float $roomHeightPx, float $lineHeightPx, float $belowPx): int
    {
        return $roomHeightPx >= 2 * $lineHeightPx + $belowPx ? self::MAX_LINES : 1;
    }

    private static function roomSpanPx(array $outline, array $pose, callable $toPx, int $axis): float
    {
        $values = [];
        foreach ($outline as $point) {
            [$wx, $wz] = RoomFusionSolver::transformPoint($pose, (float) $point[0], (float) $point[1]);
            $values[] = (float) $toPx($wx, $wz)[$axis];
        }
        return $values === [] ? self::MIN_WIDTH_PX : (max($values) - min($values)) * self::ROOM_SHARE;
    }

    public static function lines(string $name, int $maxChars): array
    {
        return self::joinersAtStart(TextWrap::lines($name, $maxChars));
    }

    public static function joinersAtStart(array $lines): array
    {
        $count = count($lines);
        for ($i = 0; $i < $count - 1; $i++) {
            $trimmed = rtrim($lines[$i]);
            if ($trimmed !== '+' && str_ends_with($trimmed, ' +')) {
                $lines[$i] = rtrim(mb_substr($trimmed, 0, -2, 'UTF-8'));
                $lines[$i + 1] = '+ ' . ltrim($lines[$i + 1]);
            }
        }
        return $lines;
    }

    public static function estimatedWidth(float $size, string $text): float
    {
        return mb_strlen($text, 'UTF-8') * $size * 0.6;
    }

    private static function wrap(string $name, float $maxWidth, $size, callable $width): array
    {
        for ($chars = mb_strlen($name, 'UTF-8'); $chars >= 1; $chars--) {
            $lines = self::lines($name, $chars);
            $widest = 0.0;
            foreach ($lines as $line) {
                $widest = max($widest, (float) $width($size, $line));
            }
            if ($widest <= $maxWidth) {
                return $lines;
            }
        }
        return self::lines($name, 1);
    }
}
