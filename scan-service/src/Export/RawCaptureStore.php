<?php

declare(strict_types=1);

namespace VuuroScan\Export;

final class RawCaptureStore
{
    public const MAX_FILES = 60;

    public function __construct(private readonly string $root)
    {
    }

    public function save(string $sessionId, array $roomIds, array $rawCapture): bool
    {
        $roomIds = array_values(array_map('strval', $roomIds));
        if ($roomIds === []) {
            return false;
        }
        $dir = $this->dir($sessionId);
        if (!is_dir($dir) && !mkdir($dir, 0755, true) && !is_dir($dir)) {
            return false;
        }
        $json = json_encode(['room_ids' => $roomIds, 'raw_capture' => $rawCapture], JSON_UNESCAPED_SLASHES | JSON_PRESERVE_ZERO_FRACTION);
        if (!is_string($json)) {
            return false;
        }
        $path = $dir . '/' . substr(hash('sha256', implode("\n", $roomIds)), 0, 24) . '.json';
        $existing = glob($dir . '/*.json') ?: [];
        if (!is_file($path) && count($existing) >= self::MAX_FILES) {
            usort($existing, static fn (string $a, string $b) => (int) filemtime($a) <=> (int) filemtime($b));
            foreach (array_slice($existing, 0, count($existing) - self::MAX_FILES + 1) as $old) {
                unlink($old);
            }
        }
        return file_put_contents($path, $json, LOCK_EX) !== false;
    }

    public function all(string $sessionId): array
    {
        $entries = [];
        $files = glob($this->dir($sessionId) . '/*.json') ?: [];
        sort($files);
        foreach ($files as $file) {
            $raw = @file_get_contents($file);
            $decoded = is_string($raw) ? json_decode($raw, true) : null;
            if (!is_array($decoded) || !is_array($decoded['room_ids'] ?? null) || !is_array($decoded['raw_capture'] ?? null)) {
                continue;
            }
            $entries[basename($file, '.json')] = $decoded;
        }
        return $entries;
    }

    public function deleteSession(string $sessionId): void
    {
        $dir = $this->dir($sessionId);
        if (!is_dir($dir)) {
            return;
        }
        foreach (glob($dir . '/*') ?: [] as $file) {
            if (is_file($file)) {
                unlink($file);
            }
        }
        rmdir($dir);
    }

    private function dir(string $sessionId): string
    {
        return $this->root . '/' . preg_replace('/[^a-zA-Z0-9\-]/', '', $sessionId);
    }
}
