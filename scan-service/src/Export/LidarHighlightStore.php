<?php

declare(strict_types=1);

namespace VuuroScan\Export;

final class LidarHighlightStore
{
    public const MAX_ZIP_BYTES = 40 * 1024 * 1024;
    public const MAX_PHOTOS = 40;
    public const MAX_PHOTO_BYTES = 1024 * 1024;
    private const MANIFEST = 'highlights.json';
    private const NAME = '/^highlight-(\d{3})\.jpg$/';

    public function __construct(private readonly string $root)
    {
    }

    public function save(string $sessionId, string $zipBytes): array
    {
        if (!class_exists(\ZipArchive::class)) {
            return $this->fail(500, 'internal_error', 'This server cannot read zip files.');
        }
        if ($zipBytes === '' || strlen($zipBytes) > self::MAX_ZIP_BYTES) {
            return $this->fail(413, 'highlights_too_large', 'The photo set must be between 1 byte and ' . intdiv(self::MAX_ZIP_BYTES, 1024 * 1024) . ' MB.');
        }
        $dir = $this->dir($sessionId);
        if (!is_dir($dir)) {
            return $this->fail(409, 'no_lidar_model', 'Upload the 3D scan model of this session before its photos.');
        }
        $temp = $dir . '/highlights.part';
        if (file_put_contents($temp, $zipBytes, LOCK_EX) !== strlen($zipBytes)) {
            @unlink($temp);
            return $this->fail(500, 'internal_error', 'Could not save the photos.');
        }
        $zip = new \ZipArchive();
        if ($zip->open($temp, \ZipArchive::RDONLY) !== true) {
            @unlink($temp);
            return $this->fail(422, 'bad_highlights', 'The photo set is not a zip file.');
        }
        $parsed = $this->parse($zip);
        if (!$parsed['ok']) {
            $zip->close();
            @unlink($temp);
            return $parsed;
        }
        $written = [];
        foreach ($parsed['photos'] as $photo) {
            $final = $dir . '/' . $photo['file'];
            $part = $final . '.part';
            if (file_put_contents($part, $photo['bytes'], LOCK_EX) !== strlen($photo['bytes']) || !rename($part, $final)) {
                @unlink($part);
                $zip->close();
                @unlink($temp);
                return $this->fail(500, 'internal_error', 'Could not save a photo.');
            }
            $written[] = $photo['file'];
        }
        $zip->close();
        @unlink($temp);
        $entries = array_map(static function (array $photo): array {
            unset($photo['bytes']);
            return $photo;
        }, $parsed['photos']);
        $manifest = $dir . '/' . self::MANIFEST;
        $json = json_encode(['version' => 1, 'photos' => $entries], JSON_UNESCAPED_SLASHES);
        if ($json === false || file_put_contents($manifest . '.part', $json, LOCK_EX) !== strlen($json) || !rename($manifest . '.part', $manifest)) {
            @unlink($manifest . '.part');
            return $this->fail(500, 'internal_error', 'Could not save the photo list.');
        }
        foreach (glob($dir . '/highlight-*.jpg') ?: [] as $old) {
            if (!in_array(basename($old), $written, true)) {
                @unlink($old);
            }
        }
        return ['ok' => true, 'count' => count($entries)];
    }

    public function items(string $sessionId): array
    {
        $dir = $this->dir($sessionId);
        $raw = @file_get_contents($dir . '/' . self::MANIFEST);
        $data = is_string($raw) ? json_decode($raw, true) : null;
        $photos = is_array($data) && is_array($data['photos'] ?? null) ? $data['photos'] : [];
        $items = [];
        foreach ($photos as $photo) {
            if (!is_array($photo) || !is_string($photo['file'] ?? null) || preg_match(self::NAME, $photo['file'], $match) !== 1 || !is_file($dir . '/' . $photo['file'])) {
                continue;
            }
            $items[] = [
                'n' => (int) $match[1],
                'frame' => (int) ($photo['index'] ?? 0),
                'rank' => (int) ($photo['rank'] ?? 0),
                'position_m' => array_map('floatval', is_array($photo['position_m'] ?? null) ? $photo['position_m'] : []),
                'forward' => array_map('floatval', is_array($photo['forward'] ?? null) ? $photo['forward'] : []),
                'width' => (int) ($photo['width'] ?? 0),
                'height' => (int) ($photo['height'] ?? 0),
            ];
        }
        return $items;
    }

    public function path(string $sessionId, int $number): ?string
    {
        if ($number < 1 || $number > 999) {
            return null;
        }
        $path = $this->dir($sessionId) . '/' . sprintf('highlight-%03d.jpg', $number);
        return is_file($path) ? $path : null;
    }

    private function parse(\ZipArchive $zip): array
    {
        $raw = $zip->getFromName(self::MANIFEST);
        $data = is_string($raw) ? json_decode($raw, true) : null;
        $list = is_array($data) && is_array($data['photos'] ?? null) ? $data['photos'] : null;
        if ($list === null || $list === [] || count($list) > self::MAX_PHOTOS) {
            return $this->fail(422, 'bad_highlights', 'The photo list is missing, empty or too long.');
        }
        $photos = [];
        $seen = [];
        foreach ($list as $entry) {
            $file = is_array($entry) && is_string($entry['file'] ?? null) ? $entry['file'] : '';
            if (preg_match(self::NAME, $file) !== 1 || isset($seen[$file])) {
                return $this->fail(422, 'bad_highlights', 'A photo has a name that is not allowed.');
            }
            $seen[$file] = true;
            $position = $entry['position_m'] ?? null;
            $forward = $entry['forward'] ?? null;
            if (!$this->numbers($position, 3) || !$this->numbers($forward, 2)) {
                return $this->fail(422, 'bad_highlights', 'A photo has no valid position.');
            }
            $stat = $zip->statName($file);
            if ($stat === false || $stat['size'] < 4 || $stat['size'] > self::MAX_PHOTO_BYTES) {
                return $this->fail(422, 'bad_highlights', 'A photo is missing or too large.');
            }
            $bytes = $zip->getFromName($file);
            if (!is_string($bytes) || !str_starts_with($bytes, "\xFF\xD8\xFF")) {
                return $this->fail(422, 'bad_highlights', 'A photo is not a JPEG.');
            }
            $photos[] = [
                'file' => $file,
                'index' => (int) ($entry['index'] ?? 0),
                'rank' => max(0, (int) ($entry['rank'] ?? 0)),
                'position_m' => array_map('floatval', $position),
                'forward' => array_map('floatval', $forward),
                'width' => max(0, (int) ($entry['width'] ?? 0)),
                'height' => max(0, (int) ($entry['height'] ?? 0)),
                'bytes' => $bytes,
            ];
        }
        return ['ok' => true, 'photos' => $photos];
    }

    private function numbers(mixed $value, int $count): bool
    {
        if (!is_array($value) || count($value) !== $count) {
            return false;
        }
        foreach ($value as $number) {
            if ((!is_int($number) && !is_float($number)) || !is_finite((float) $number) || abs((float) $number) > 100000) {
                return false;
            }
        }
        return true;
    }

    private function fail(int $status, string $code, string $message): array
    {
        return ['ok' => false, 'status' => $status, 'code' => $code, 'message' => $message];
    }

    private function dir(string $sessionId): string
    {
        return $this->root . '/' . preg_replace('/[^a-zA-Z0-9\-]/', '', $sessionId);
    }
}
