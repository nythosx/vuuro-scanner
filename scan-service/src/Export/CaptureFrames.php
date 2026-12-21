<?php

declare(strict_types=1);

namespace VuuroScan\Export;

final class CaptureFrames
{
    public const MAX_PER_REQUEST = 16;
    public const THUMB_SIDE = 480;
    public const SMALL_SIDE = 240;
    public const LARGE_SIDE = 1600;
    private const INDEX_FILE = 'frames-index.json';
    private const THUMB_DIR = 'frame-thumbs';
    private const MAX_FRAME_JSON_BYTES = 64 * 1024;
    private const MAX_IMAGE_BYTES = 16 * 1024 * 1024;

    public static function list(string $zipPath, string $cacheDir): array
    {
        $stamp = self::stamp($zipPath);
        $cache = $cacheDir . '/' . self::INDEX_FILE;
        $raw = is_file($cache) ? @file_get_contents($cache) : false;
        $cached = is_string($raw) ? json_decode($raw, true) : null;
        if (is_array($cached) && ($cached['stamp'] ?? null) === $stamp && is_array($cached['frames'] ?? null)) {
            return $cached['frames'];
        }
        $frames = self::read($zipPath);
        if (is_dir($cacheDir)) {
            @file_put_contents($cache, json_encode(['stamp' => $stamp, 'frames' => $frames], JSON_UNESCAPED_SLASHES), LOCK_EX);
        }
        return $frames;
    }

    public static function read(string $zipPath): array
    {
        $zip = new \ZipArchive();
        if ($zip->open($zipPath, \ZipArchive::RDONLY) !== true) {
            return [];
        }
        $frames = [];
        for ($i = 0; $i < $zip->numFiles; $i++) {
            $name = (string) $zip->getNameIndex($i);
            $relative = self::relative($name);
            if ($relative === null || !str_starts_with($relative, 'frames/') || !str_ends_with($relative, '.json')) {
                continue;
            }
            $stat = $zip->statIndex($i);
            if (!is_array($stat) || ($stat['size'] ?? 0) > self::MAX_FRAME_JSON_BYTES) {
                continue;
            }
            $meta = json_decode((string) $zip->getFromIndex($i), true);
            $frame = is_array($meta) ? self::frame($meta, dirname($name)) : null;
            if ($frame !== null) {
                $frames[] = $frame;
            }
        }
        $zip->close();
        usort($frames, fn (array $a, array $b): int => $a['index'] <=> $b['index']);
        return $frames;
    }

    public static function frame(array $meta, string $folder): ?array
    {
        $transform = $meta['camera_transform'] ?? null;
        $intrinsics = $meta['intrinsics_fx_fy_cx_cy'] ?? null;
        $image = $meta['image'] ?? null;
        if (!is_array($transform) || count($transform) !== 16 || !is_array($intrinsics) || count($intrinsics) !== 4) {
            return null;
        }
        if (!is_string($image) || preg_match('/^[A-Za-z0-9._-]{1,64}$/', $image) !== 1) {
            return null;
        }
        foreach (array_merge($transform, $intrinsics) as $value) {
            if (!is_int($value) && !is_float($value)) {
                return null;
            }
        }
        $width = $meta['image_width'] ?? null;
        $height = $meta['image_height'] ?? null;
        if (!is_int($width) || !is_int($height) || $width <= 0 || $height <= 0 || $intrinsics[0] <= 0 || $intrinsics[1] <= 0) {
            return null;
        }
        $number = fn (mixed $value): ?float => is_int($value) || is_float($value) ? round((float) $value, 3) : null;
        return [
            'index' => is_int($meta['index'] ?? null) ? $meta['index'] : 0,
            'image' => ($folder === '.' ? '' : $folder . '/') . $image,
            'width' => $width,
            'height' => $height,
            'transform' => array_map('floatval', $transform),
            'intrinsics' => array_map('floatval', $intrinsics),
            'blur_px' => $number($meta['blur_px_estimate'] ?? null),
            'motion_deg_per_s' => $number($meta['motion_deg_per_s'] ?? null),
            'tracking' => is_string($meta['tracking'] ?? null) ? substr($meta['tracking'], 0, 32) : null,
        ];
    }

    public static function relative(string $name): ?string
    {
        if (str_starts_with($name, '__MACOSX/') || str_contains($name, '..')) {
            return null;
        }
        $parts = explode('/', $name);
        $inner = count($parts) > 1 && !in_array($parts[0], ['frames', 'mesh', 'depth_frames', 'mesh_fill'], true) ? array_slice($parts, 1) : $parts;
        return implode('/', $inner);
    }

    public static function picture(string $zipPath, string $cacheDir, array $frames, int $index, int $side): ?string
    {
        $frame = null;
        foreach ($frames as $item) {
            if ($item['index'] === $index) {
                $frame = $item;
                break;
            }
        }
        if ($frame === null) {
            return null;
        }
        $thumbs = $cacheDir . '/' . self::THUMB_DIR;
        $file = $thumbs . '/' . self::stamp($zipPath) . '-' . $index . '-' . $side . '.jpg';
        if (is_file($file)) {
            $bytes = @file_get_contents($file);
            if (is_string($bytes) && $bytes !== '') {
                return $bytes;
            }
        }
        $zip = new \ZipArchive();
        if ($zip->open($zipPath, \ZipArchive::RDONLY) !== true) {
            return null;
        }
        $stat = $zip->statName($frame['image']);
        $raw = is_array($stat) && ($stat['size'] ?? 0) <= self::MAX_IMAGE_BYTES ? $zip->getFromName($frame['image']) : false;
        $zip->close();
        if (!is_string($raw) || $raw === '') {
            return null;
        }
        $bytes = self::shrink($raw, $side);
        if ($bytes === null) {
            return null;
        }
        if (is_dir($cacheDir) && (is_dir($thumbs) || @mkdir($thumbs, 0755, true))) {
            @file_put_contents($file, $bytes, LOCK_EX);
        }
        return $bytes;
    }

    public static function shrink(string $raw, int $side): ?string
    {
        $size = @getimagesizefromstring($raw);
        if (!is_array($size) || $size[0] <= 0 || $size[1] <= 0 || $size[0] * $size[1] > 40_000_000) {
            return null;
        }
        $image = @imagecreatefromstring($raw);
        if ($image === false) {
            return null;
        }
        $width = imagesx($image);
        $height = imagesy($image);
        $scale = min(1, $side / max($width, $height));
        $outWidth = max(1, (int) round($width * $scale));
        $outHeight = max(1, (int) round($height * $scale));
        $out = $scale < 1 ? imagescale($image, $outWidth, $outHeight, IMG_BICUBIC) : $image;
        if ($out === false) {
            imagedestroy($image);
            return null;
        }
        ob_start();
        imagejpeg($out, null, 80);
        $bytes = (string) ob_get_clean();
        if ($out !== $image) {
            imagedestroy($out);
        }
        imagedestroy($image);
        return $bytes === '' ? null : $bytes;
    }

    public static function clearCache(string $cacheDir): void
    {
        @unlink($cacheDir . '/' . self::INDEX_FILE);
        $thumbs = $cacheDir . '/' . self::THUMB_DIR;
        foreach (glob($thumbs . '/*.jpg') ?: [] as $file) {
            @unlink($file);
        }
        if (is_dir($thumbs)) {
            @rmdir($thumbs);
        }
    }

    private static function stamp(string $zipPath): string
    {
        clearstatcache(true, $zipPath);
        return substr(hash('sha256', (string) filesize($zipPath) . ':' . (string) filemtime($zipPath)), 0, 16);
    }
}
