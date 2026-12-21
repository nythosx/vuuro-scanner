<?php

declare(strict_types=1);

namespace VuuroScan\Export;

final class LidarCaptureStore
{
    public const MAX_BYTES = 600 * 1024 * 1024;
    public const MAX_CHUNK_BYTES = 6 * 1024 * 1024;
    private const ZIP = 'capture.zip';
    private const PART = 'capture.part';
    private const META = 'capture.json';

    public function __construct(private readonly string $root)
    {
    }

    public function receivedBytes(string $sessionId): int
    {
        $part = $this->dir($sessionId) . '/' . self::PART;
        clearstatcache(true, $part);
        return is_file($part) ? (int) filesize($part) : 0;
    }

    public function appendChunk(string $sessionId, int $offset, int $total, string $bytes): array
    {
        if ($total <= 0 || $total > self::MAX_BYTES) {
            return ['ok' => false, 'status' => 413, 'code' => 'lidar_capture_too_large', 'message' => 'The LiDAR capture must be between 1 byte and ' . intdiv(self::MAX_BYTES, 1024 * 1024) . ' MB.'];
        }
        if ($bytes === '' || strlen($bytes) > self::MAX_CHUNK_BYTES) {
            return ['ok' => false, 'status' => 422, 'code' => 'bad_chunk', 'message' => 'Each chunk must hold 1 byte to ' . intdiv(self::MAX_CHUNK_BYTES, 1024 * 1024) . ' MB.'];
        }
        $received = $offset === 0 ? 0 : $this->receivedBytes($sessionId);
        if ($offset !== $received) {
            return ['ok' => false, 'status' => 409, 'code' => 'offset_mismatch', 'message' => "The server has $received bytes of this upload, not $offset.", 'received_bytes' => $received];
        }
        if ($offset + strlen($bytes) > $total) {
            return ['ok' => false, 'status' => 422, 'code' => 'chunk_past_total', 'message' => 'This chunk goes past the total size of the upload.'];
        }
        $dir = $this->dir($sessionId);
        if (!is_dir($dir) && !mkdir($dir, 0755, true) && !is_dir($dir)) {
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not create storage for the LiDAR capture.'];
        }
        $written = file_put_contents($dir . '/' . self::PART, $bytes, $offset === 0 ? LOCK_EX : FILE_APPEND | LOCK_EX);
        if ($written !== strlen($bytes)) {
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not save this part of the LiDAR capture.'];
        }
        return ['ok' => true, 'received_bytes' => $offset + $written];
    }

    public function complete(string $sessionId, int $total, string $sha256, array $info): array
    {
        $part = $this->dir($sessionId) . '/' . self::PART;
        $received = $this->receivedBytes($sessionId);
        if ($received !== $total) {
            return ['ok' => false, 'status' => 409, 'code' => 'upload_incomplete', 'message' => "The server has $received of $total bytes.", 'received_bytes' => $received];
        }
        $actual = hash_file('sha256', $part);
        if (!is_string($actual) || !hash_equals($actual, strtolower($sha256))) {
            @unlink($part);
            return ['ok' => false, 'status' => 422, 'code' => 'checksum_mismatch', 'message' => 'The uploaded LiDAR capture does not match its checksum. Send it again.'];
        }
        $contents = self::zipContents($part);
        if (!$contents['ok']) {
            @unlink($part);
            return ['ok' => false, 'status' => 422, 'code' => 'invalid_capture_zip', 'message' => 'The uploaded file is not a usable LiDAR capture: ' . $contents['problem'] . '.'];
        }
        CaptureFrames::clearCache($this->dir($sessionId));
        if (!rename($part, $this->dir($sessionId) . '/' . self::ZIP)) {
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not store the LiDAR capture.'];
        }
        $meta = [
            'bytes' => $total,
            'sha256' => $actual,
            'uploaded_at' => gmdate('c'),
            'frames' => $contents['frames'],
            'has_mesh' => $contents['has_mesh'],
            'capture' => isset($info['capture']) && is_string($info['capture']) ? substr($info['capture'], 0, 64) : null,
        ];
        if (file_put_contents($this->dir($sessionId) . '/' . self::META, json_encode($meta, JSON_UNESCAPED_SLASHES), LOCK_EX) === false) {
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not store the LiDAR capture details.'];
        }
        return ['ok' => true, 'meta' => $meta];
    }

    public function zipPath(string $sessionId): ?string
    {
        $path = $this->dir($sessionId) . '/' . self::ZIP;
        clearstatcache(true, $path);
        return is_file($path) ? $path : null;
    }

    public function cacheDir(string $sessionId): string
    {
        return $this->dir($sessionId);
    }

    public function meta(string $sessionId): ?array
    {
        if ($this->zipPath($sessionId) === null) {
            return null;
        }
        $raw = @file_get_contents($this->dir($sessionId) . '/' . self::META);
        $meta = is_string($raw) ? json_decode($raw, true) : null;
        return is_array($meta) ? $meta : null;
    }

    public function deleteSession(string $sessionId): void
    {
        $dir = $this->dir($sessionId);
        if (!is_dir($dir)) {
            return;
        }
        CaptureFrames::clearCache($dir);
        foreach (glob($dir . '/*') ?: [] as $file) {
            if (is_file($file)) {
                unlink($file);
            }
        }
        rmdir($dir);
    }

    public static function zipContents(string $path): array
    {
        if (!class_exists(\ZipArchive::class)) {
            return ['ok' => false, 'problem' => 'this server cannot read zip files'];
        }
        $zip = new \ZipArchive();
        if ($zip->open($path, \ZipArchive::RDONLY) !== true) {
            return ['ok' => false, 'problem' => 'it is not a zip file'];
        }
        $hasCapture = false;
        $hasMesh = false;
        $frames = 0;
        for ($i = 0; $i < $zip->numFiles; $i++) {
            $name = (string) $zip->getNameIndex($i);
            if (str_starts_with($name, '__MACOSX/')) {
                continue;
            }
            $parts = explode('/', $name);
            $inner = count($parts) > 1 && !in_array($parts[0], ['frames', 'mesh'], true) ? array_slice($parts, 1) : $parts;
            $relative = implode('/', $inner);
            if ($relative === 'capture.json') {
                $hasCapture = true;
            } elseif ($relative === 'mesh/anchors.json') {
                $hasMesh = true;
            } elseif (str_starts_with($relative, 'frames/') && str_ends_with($relative, '.json')) {
                $frames++;
            }
        }
        $zip->close();
        if (!$hasCapture) {
            return ['ok' => false, 'problem' => 'it has no capture.json'];
        }
        return ['ok' => true, 'frames' => $frames, 'has_mesh' => $hasMesh];
    }

    private function dir(string $sessionId): string
    {
        return $this->root . '/' . preg_replace('/[^a-zA-Z0-9\-]/', '', $sessionId);
    }
}
