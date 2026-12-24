<?php

declare(strict_types=1);

namespace VuuroScan\Export;

final class LidarModelLite
{
    public const LONG_SIDE = 1024;
    public const JPEG_QUALITY = 70;
    public const MEMORY_LIMIT = '768M';
    public const MAX_SHARE = 0.6;

    public static function rewrite(string $glb, ?callable $shrink = null): array
    {
        $parsed = LidarModelKtx2::parse($glb);
        if (isset($parsed['error'])) {
            return ['ok' => false, 'message' => $parsed['error']];
        }
        $gltf = $parsed['json'];
        $bin = $parsed['bin'];
        $images = is_array($gltf['images'] ?? null) ? $gltf['images'] : [];
        $views = is_array($gltf['bufferViews'] ?? null) ? $gltf['bufferViews'] : [];
        if ($images === []) {
            return ['ok' => false, 'message' => 'the model has no photos to make smaller'];
        }
        $shrink ??= fn (string $bytes, string $mime): array => self::shrinkImage($bytes, $mime);
        $replaced = [];
        foreach ($images as $index => $image) {
            $view = $image['bufferView'] ?? null;
            $mime = $image['mimeType'] ?? '';
            if (!is_int($view) || !isset($views[$view]) || !in_array($mime, ['image/jpeg', 'image/png'], true)) {
                return ['ok' => false, 'message' => "photo $index is not a JPEG or PNG inside the model"];
            }
            $offset = (int) ($views[$view]['byteOffset'] ?? 0);
            $length = (int) ($views[$view]['byteLength'] ?? 0);
            if ($length <= 0 || $offset < 0 || $offset + $length > strlen($bin)) {
                return ['ok' => false, 'message' => "photo $index runs past the model data"];
            }
            $smaller = $shrink(substr($bin, $offset, $length), $mime);
            if (!is_array($smaller) || !($smaller['ok'] ?? false) || !is_string($smaller['data'] ?? null) || $smaller['data'] === '') {
                $reason = is_array($smaller) && is_string($smaller['message'] ?? null) ? $smaller['message'] : 'nothing came back';
                return ['ok' => false, 'message' => "photo $index could not be made smaller: $reason"];
            }
            $replaced[$view] = $smaller['data'];
        }
        unset($glb, $parsed);
        $newBin = '';
        foreach ($views as $index => $view) {
            $bytes = $replaced[$index] ?? substr($bin, (int) ($view['byteOffset'] ?? 0), (int) ($view['byteLength'] ?? 0));
            $newBin .= str_repeat("\0", (4 - strlen($newBin) % 4) % 4);
            $views[$index]['byteOffset'] = strlen($newBin);
            $views[$index]['byteLength'] = strlen($bytes);
            $views[$index]['buffer'] = 0;
            $newBin .= $bytes;
        }
        $gltf['bufferViews'] = $views;
        $gltf['buffers'] = [['byteLength' => strlen($newBin)]];
        $json = json_encode($gltf, JSON_UNESCAPED_SLASHES);
        if (!is_string($json)) {
            return ['ok' => false, 'message' => 'the model description could not be written again'];
        }
        return ['ok' => true, 'data' => LidarModelKtx2::pack($json, $newBin), 'images' => count($images)];
    }

    public static function shrinkImage(string $bytes, string $mime): array
    {
        if (!function_exists('imagecreatefromstring')) {
            return ['ok' => false, 'message' => 'the GD image module is missing'];
        }
        $size = @getimagesizefromstring($bytes);
        if ($size === false) {
            return ['ok' => false, 'message' => 'the photo could not be read'];
        }
        [$width, $height] = $size;
        $long = max($width, $height);
        if ($long <= self::LONG_SIDE && $mime === 'image/jpeg') {
            return ['ok' => true, 'data' => $bytes];
        }
        $image = @imagecreatefromstring($bytes);
        if ($image === false) {
            return ['ok' => false, 'message' => 'the photo could not be read'];
        }
        $scale = min(1.0, self::LONG_SIDE / max(1, $long));
        $fitWidth = max(1, (int) round($width * $scale));
        $fitHeight = max(1, (int) round($height * $scale));
        if ($fitWidth !== $width || $fitHeight !== $height) {
            $scaled = imagescale($image, $fitWidth, $fitHeight, IMG_BILINEAR_FIXED);
            unset($image);
            if ($scaled === false) {
                return ['ok' => false, 'message' => 'the photo could not be resized'];
            }
            $image = $scaled;
        }
        ob_start();
        if ($mime === 'image/png') {
            imagealphablending($image, false);
            imagesavealpha($image, true);
            $written = imagepng($image, null, 6);
        } else {
            $written = imagejpeg($image, null, self::JPEG_QUALITY);
        }
        $data = (string) ob_get_clean();
        unset($image);
        if (!$written || $data === '') {
            return ['ok' => false, 'message' => 'the smaller photo could not be written'];
        }
        return ['ok' => true, 'data' => $data];
    }
}
