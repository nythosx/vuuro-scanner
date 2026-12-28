<?php

declare(strict_types=1);

namespace VuuroScan\Export;

final class LidarModelLite
{
    public const LONG_SIDE = 1024;
    public const JPEG_QUALITY = 70;
    public const MEMORY_LIMIT = '768M';
    public const MAX_SHARE = 0.6;
    public const GD_MISSING = 'the GD image module is missing';
    public const UV_SLACK = 0.0005;
    private const FLOAT = 5126;
    private const UNSIGNED_BYTE = 5121;
    private const UNSIGNED_SHORT = 5123;
    private const CHUNK_FLOATS = 65536;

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
        $accessors = is_array($gltf['accessors'] ?? null) ? $gltf['accessors'] : [];
        foreach (self::slimAttributes($gltf, $accessors, $views, $bin, $replaced) as $index => $slim) {
            $replaced[$slim['view']] = $slim['data'];
            $accessors[$index] = $slim['accessor'];
            unset($views[$slim['view']]['byteStride']);
        }
        if ($accessors !== []) {
            $gltf['accessors'] = $accessors;
        }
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

    private static function slimAttributes(array $gltf, array $accessors, array $views, string $bin, array $taken): array
    {
        $semantics = [];
        foreach ((array) ($gltf['meshes'] ?? []) as $mesh) {
            foreach ((array) ($mesh['primitives'] ?? []) as $primitive) {
                foreach ((array) ($primitive['attributes'] ?? []) as $name => $index) {
                    if (is_int($index)) {
                        $semantics[$index][(string) $name] = true;
                    }
                }
                if (is_int($primitive['indices'] ?? null)) {
                    $semantics[$primitive['indices']]['indices'] = true;
                }
                foreach ((array) ($primitive['targets'] ?? []) as $target) {
                    foreach ((array) $target as $index) {
                        if (is_int($index)) {
                            $semantics[$index]['target'] = true;
                        }
                    }
                }
            }
        }
        $viewUsers = [];
        foreach ($accessors as $index => $accessor) {
            if (is_int($accessor['bufferView'] ?? null)) {
                $viewUsers[$accessor['bufferView']] = ($viewUsers[$accessor['bufferView']] ?? 0) + 1;
            }
            foreach ((array) ($accessor['sparse'] ?? []) as $part) {
                if (is_array($part) && is_int($part['bufferView'] ?? null)) {
                    $viewUsers[$part['bufferView']] = ($viewUsers[$part['bufferView']] ?? 0) + 2;
                }
            }
        }
        $slim = [];
        foreach ($accessors as $index => $accessor) {
            $names = array_keys($semantics[$index] ?? []);
            if (count($names) !== 1) {
                continue;
            }
            $name = $names[0];
            $isColour = $name === 'COLOR_0' && in_array($accessor['type'] ?? '', ['VEC3', 'VEC4'], true);
            $isUv = preg_match('/^TEXCOORD_\d+$/', $name) === 1 && ($accessor['type'] ?? '') === 'VEC2';
            $view = $accessor['bufferView'] ?? null;
            $count = $accessor['count'] ?? null;
            if ((!$isColour && !$isUv) || !is_int($view) || !isset($views[$view]) || isset($taken[$view]) || ($viewUsers[$view] ?? 0) !== 1
                || ($accessor['componentType'] ?? null) !== self::FLOAT || !empty($accessor['normalized']) || isset($accessor['sparse'])
                || !is_int($count) || $count <= 0) {
                continue;
            }
            $width = $isUv ? 2 : ($accessor['type'] === 'VEC4' ? 4 : 3);
            $stride = $views[$view]['byteStride'] ?? null;
            if ($stride !== null && $stride !== $width * 4) {
                continue;
            }
            $start = (int) ($views[$view]['byteOffset'] ?? 0) + (int) ($accessor['byteOffset'] ?? 0);
            $length = $count * $width * 4;
            if ($start < 0 || $start + $length > (int) ($views[$view]['byteOffset'] ?? 0) + (int) ($views[$view]['byteLength'] ?? 0) || $start + $length > strlen($bin)) {
                continue;
            }
            $data = $isUv ? self::uvShorts($bin, $start, $count * 2) : self::colourBytes($bin, $start, $count, $width);
            if ($data === null) {
                continue;
            }
            $next = $accessor;
            unset($next['min'], $next['max'], $next['byteOffset']);
            $next['componentType'] = $isUv ? self::UNSIGNED_SHORT : self::UNSIGNED_BYTE;
            $next['normalized'] = true;
            $next['type'] = $isUv ? 'VEC2' : 'VEC4';
            $slim[$index] = ['view' => $view, 'data' => $data, 'accessor' => $next];
        }
        return $slim;
    }

    private static function uvShorts(string $bin, int $start, int $floats): ?string
    {
        $out = '';
        for ($done = 0; $done < $floats; $done += self::CHUNK_FLOATS) {
            $take = min(self::CHUNK_FLOATS, $floats - $done);
            $values = self::unitValues(unpack('g' . $take, $bin, $start + $done * 4));
            if ($values === null) {
                return null;
            }
            $shorts = [];
            foreach ($values as $value) {
                $shorts[] = (int) ($value * 65535 + 0.5);
            }
            $out .= pack('v*', ...$shorts);
        }
        return $out;
    }

    private static function colourBytes(string $bin, int $start, int $count, int $width): ?string
    {
        $out = '';
        $perChunk = intdiv(self::CHUNK_FLOATS, $width);
        for ($done = 0; $done < $count; $done += $perChunk) {
            $take = min($perChunk, $count - $done);
            $values = self::unitValues(unpack('g' . ($take * $width), $bin, $start + $done * $width * 4));
            if ($values === null) {
                return null;
            }
            $bytes = [];
            if ($width === 4) {
                foreach ($values as $value) {
                    $bytes[] = (int) ($value * 255 + 0.5);
                }
            } else {
                $c = 0;
                foreach ($values as $value) {
                    $bytes[] = (int) ($value * 255 + 0.5);
                    if (++$c === 3) {
                        $bytes[] = 255;
                        $c = 0;
                    }
                }
            }
            $out .= pack('C*', ...$bytes);
        }
        return $out;
    }

    private static function unitValues(array|false $values): ?array
    {
        if ($values === false || $values === []) {
            return null;
        }
        $low = min($values);
        $high = max($values);
        if (!is_finite($low) || !is_finite($high) || is_nan($low) || is_nan($high) || $low < -self::UV_SLACK || $high > 1 + self::UV_SLACK) {
            return null;
        }
        foreach ($values as $value) {
            if (is_nan($value)) {
                return null;
            }
        }
        if ($low < 0 || $high > 1) {
            foreach ($values as $key => $value) {
                $values[$key] = $value < 0 ? 0.0 : ($value > 1 ? 1.0 : $value);
            }
        }
        return $values;
    }

    public static function shrinkImage(string $bytes, string $mime): array
    {
        if (!function_exists('imagecreatefromstring')) {
            return ['ok' => false, 'message' => self::GD_MISSING];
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
