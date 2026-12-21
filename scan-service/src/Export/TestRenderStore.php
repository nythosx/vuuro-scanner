<?php

declare(strict_types=1);

namespace VuuroScan\Export;

final class TestRenderStore
{
    public const MAX_KEEP = 10;
    public const MAX_STATS = 60;
    public const MAX_TEXT = 200;
    public const MAX_LOG_BYTES = 512 * 1024;
    public const PARTIAL_MAX_AGE_S = 3600;
    public const MAX_PARTIALS = 2;
    private const MODEL = 'model.glb';
    private const PART = 'model.part';
    private const META = 'meta.json';
    private const LOG = 'log.txt';

    public function __construct(private readonly string $root)
    {
    }

    public static function validId(string $renderId): bool
    {
        return preg_match('/^[a-zA-Z0-9\-]{8,64}$/', $renderId) === 1;
    }

    public function receivedBytes(string $sessionId, string $renderId): int
    {
        $part = $this->dir($sessionId, $renderId) . '/' . self::PART;
        clearstatcache(true, $part);
        return is_file($part) ? (int) filesize($part) : 0;
    }

    public function appendChunk(string $sessionId, string $renderId, int $offset, int $total, string $bytes): array
    {
        if ($total <= 0 || $total > LidarModelStore::MAX_BYTES) {
            return ['ok' => false, 'status' => 413, 'code' => 'test_render_too_large', 'message' => 'The test render must be between 1 byte and ' . intdiv(LidarModelStore::MAX_BYTES, 1024 * 1024) . ' MB.'];
        }
        if ($bytes === '' || strlen($bytes) > LidarModelStore::MAX_CHUNK_BYTES) {
            return ['ok' => false, 'status' => 422, 'code' => 'bad_chunk', 'message' => 'Each chunk must hold 1 byte to ' . intdiv(LidarModelStore::MAX_CHUNK_BYTES, 1024 * 1024) . ' MB.'];
        }
        $received = $offset === 0 ? 0 : $this->receivedBytes($sessionId, $renderId);
        if ($offset !== $received) {
            return ['ok' => false, 'status' => 409, 'code' => 'offset_mismatch', 'message' => "The server has $received bytes of this upload, not $offset.", 'received_bytes' => $received];
        }
        if ($offset + strlen($bytes) > $total) {
            return ['ok' => false, 'status' => 422, 'code' => 'chunk_past_total', 'message' => 'This chunk goes past the total size of the upload.'];
        }
        $dir = $this->dir($sessionId, $renderId);
        if ($offset === 0) {
            $this->sweepPartials($sessionId, $renderId);
        }
        if (!is_dir($dir) && !mkdir($dir, 0755, true) && !is_dir($dir)) {
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not create storage for the test render.'];
        }
        $written = file_put_contents($dir . '/' . self::PART, $bytes, $offset === 0 ? LOCK_EX : FILE_APPEND | LOCK_EX);
        if ($written !== strlen($bytes)) {
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not save this part of the test render.'];
        }
        return ['ok' => true, 'received_bytes' => $offset + $written];
    }

    public function complete(string $sessionId, string $renderId, int $total, string $sha256, array $info): array
    {
        $dir = $this->dir($sessionId, $renderId);
        $part = $dir . '/' . self::PART;
        $received = $this->receivedBytes($sessionId, $renderId);
        if ($received !== $total) {
            return ['ok' => false, 'status' => 409, 'code' => 'upload_incomplete', 'message' => "The server has $received of $total bytes.", 'received_bytes' => $received];
        }
        $actual = hash_file('sha256', $part);
        if (!is_string($actual) || !hash_equals($actual, strtolower($sha256))) {
            unlink($part);
            return ['ok' => false, 'status' => 422, 'code' => 'checksum_mismatch', 'message' => 'The uploaded test render does not match its checksum. Send it again.'];
        }
        $problem = LidarModelStore::glbProblem($part);
        if ($problem !== null) {
            unlink($part);
            return ['ok' => false, 'status' => 422, 'code' => 'invalid_glb', 'message' => 'The uploaded file is not a usable 3D model: ' . $problem . '.'];
        }
        if (!rename($part, $dir . '/' . self::MODEL)) {
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not store the test render.'];
        }
        $log = self::log($info['log'] ?? null);
        if ($log !== null && file_put_contents($dir . '/' . self::LOG, $log, LOCK_EX) === false) {
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not store the app log of the test render.'];
        }
        $meta = [
            'render_id' => $renderId,
            'bytes' => $total,
            'sha256' => $actual,
            'uploaded_at' => gmdate('c'),
            'label' => self::text($info['label'] ?? null),
            'app_build' => self::text($info['app_build'] ?? null),
            'capture' => self::text($info['capture'] ?? null),
            'triangles' => isset($info['triangles']) && is_int($info['triangles']) && $info['triangles'] >= 0 ? $info['triangles'] : null,
            'photos' => isset($info['photos']) && is_int($info['photos']) && $info['photos'] >= 0 ? $info['photos'] : null,
            'stats' => self::stats($info['stats'] ?? null),
            'log_lines' => $log === null ? 0 : substr_count($log, "\n") + 1,
        ];
        if (file_put_contents($dir . '/' . self::META, json_encode($meta, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE), LOCK_EX) === false) {
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not store the test render details.'];
        }
        $this->prune($sessionId);
        return ['ok' => true, 'meta' => $meta];
    }

    public function list(string $sessionId): array
    {
        $base = $this->sessionDir($sessionId);
        $renders = [];
        foreach (is_dir($base) ? (scandir($base) ?: []) : [] as $entry) {
            if (!self::validId($entry) || !is_file($base . '/' . $entry . '/' . self::MODEL) || !is_file($base . '/' . $entry . '/' . self::META)) {
                continue;
            }
            $raw = file_get_contents($base . '/' . $entry . '/' . self::META);
            $meta = is_string($raw) ? json_decode($raw, true) : null;
            if (is_array($meta)) {
                $renders[] = $meta;
            }
        }
        usort($renders, static fn (array $a, array $b): int => strcmp((string) ($b['uploaded_at'] ?? ''), (string) ($a['uploaded_at'] ?? '')));
        return $renders;
    }

    public function modelPath(string $sessionId, string $renderId): ?string
    {
        if (!self::validId($renderId)) {
            return null;
        }
        $path = $this->dir($sessionId, $renderId) . '/' . self::MODEL;
        return is_file($path) ? $path : null;
    }

    public function logPath(string $sessionId, string $renderId): ?string
    {
        if (!self::validId($renderId)) {
            return null;
        }
        $path = $this->dir($sessionId, $renderId) . '/' . self::LOG;
        return is_file($path) ? $path : null;
    }

    public function delete(string $sessionId, string $renderId): bool
    {
        if (!self::validId($renderId)) {
            return false;
        }
        return self::removeTree($this->dir($sessionId, $renderId));
    }

    public function deleteSession(string $sessionId): void
    {
        self::removeTree($this->sessionDir($sessionId));
    }

    public function sweepPartials(string $sessionId, string $keepRenderId = '', ?int $now = null): int
    {
        $base = $this->sessionDir($sessionId);
        $now ??= time();
        $partials = [];
        foreach (is_dir($base) ? (scandir($base) ?: []) : [] as $entry) {
            if (!self::validId($entry) || $entry === $keepRenderId || !is_dir($base . '/' . $entry)) {
                continue;
            }
            if (is_file($base . '/' . $entry . '/' . self::MODEL) && is_file($base . '/' . $entry . '/' . self::META)) {
                continue;
            }
            $part = $base . '/' . $entry . '/' . self::PART;
            clearstatcache(true, $part);
            $touched = is_file($part) ? (int) filemtime($part) : (int) filemtime($base . '/' . $entry);
            $partials[$entry] = $touched;
        }
        arsort($partials);
        $removed = 0;
        $kept = 0;
        foreach ($partials as $entry => $touched) {
            if ($now - $touched < self::PARTIAL_MAX_AGE_S && $kept < self::MAX_PARTIALS) {
                $kept++;
                continue;
            }
            if (self::removeTree($base . '/' . $entry)) {
                $removed++;
            }
        }
        return $removed;
    }

    private function prune(string $sessionId): void
    {
        foreach (array_slice($this->list($sessionId), self::MAX_KEEP) as $old) {
            $this->delete($sessionId, (string) ($old['render_id'] ?? ''));
        }
    }

    private static function text(mixed $value): ?string
    {
        if (!is_string($value)) {
            return null;
        }
        $clean = trim((string) preg_replace('/[\x00-\x1F\x7F]/u', ' ', $value));
        return $clean === '' ? null : mb_substr($clean, 0, self::MAX_TEXT);
    }

    private static function log(mixed $value): ?string
    {
        if (!is_string($value) || trim($value) === '') {
            return null;
        }
        $clean = preg_replace('/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/u', ' ', $value);
        if (!is_string($clean) || trim($clean) === '') {
            return null;
        }
        if (strlen($clean) > self::MAX_LOG_BYTES) {
            $clean = mb_strcut($clean, strlen($clean) - self::MAX_LOG_BYTES);
        }
        return rtrim($clean);
    }

    private static function stats(mixed $value): array
    {
        if (!is_array($value)) {
            return [];
        }
        $clean = [];
        foreach ($value as $key => $item) {
            if (count($clean) >= self::MAX_STATS || !is_string($key) || preg_match('/^[a-zA-Z0-9_ .%\-]{1,64}$/', $key) !== 1) {
                continue;
            }
            if (is_int($item) || is_float($item) || is_bool($item)) {
                $clean[$key] = $item;
            } elseif (is_string($item)) {
                $clean[$key] = mb_substr($item, 0, self::MAX_TEXT);
            }
        }
        return $clean;
    }

    private static function removeTree(string $path): bool
    {
        if (!is_dir($path)) {
            return false;
        }
        $items = new \RecursiveIteratorIterator(new \RecursiveDirectoryIterator($path, \FilesystemIterator::SKIP_DOTS), \RecursiveIteratorIterator::CHILD_FIRST);
        foreach ($items as $item) {
            if ($item->isDir() && !$item->isLink()) {
                rmdir($item->getPathname());
            } else {
                unlink($item->getPathname());
            }
        }
        return rmdir($path);
    }

    private function sessionDir(string $sessionId): string
    {
        return $this->root . '/' . preg_replace('/[^a-zA-Z0-9\-]/', '', $sessionId);
    }

    private function dir(string $sessionId, string $renderId): string
    {
        return $this->sessionDir($sessionId) . '/' . preg_replace('/[^a-zA-Z0-9\-]/', '', $renderId);
    }
}
