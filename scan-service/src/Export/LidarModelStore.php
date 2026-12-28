<?php

declare(strict_types=1);

namespace VuuroScan\Export;

final class LidarModelStore
{
    public const MAX_BYTES = 120 * 1024 * 1024;
    public const MAX_CHUNK_BYTES = 6 * 1024 * 1024;
    public const MAX_PLAN_BYTES = 8 * 1024 * 1024;
    private const PLAN = 'plan.glb';
    private const PLAN_PART = 'plan.part';
    private const MODEL = 'model.glb';
    private const PART = 'model.part';
    private const META = 'model.json';
    private const KTX2 = 'model-ktx2.glb';
    private const KTX2_PART = 'model-ktx2.part';
    private const KTX2_STATUS = 'model-ktx2.json';
    private const KTX2_LOCK = 'model-ktx2.lock';
    private const LITE = 'model-lite.glb';
    private const LITE_PART = 'model-lite.part';
    private const LITE_STATUS = 'model-lite.json';
    private const LITE_LOCK = 'model-lite.lock';
    public const LITE_RETRY_SECONDS = 300;
    public const LITE_MAX_CRASHES = 2;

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
            return ['ok' => false, 'status' => 413, 'code' => 'lidar_model_too_large', 'message' => 'The 3D model must be between 1 byte and ' . intdiv(self::MAX_BYTES, 1024 * 1024) . ' MB.'];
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
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not create storage for the 3D model.'];
        }
        $handle = @fopen($dir . '/' . self::PART, 'c');
        if ($handle === false || !flock($handle, LOCK_EX)) {
            if ($handle !== false) {
                fclose($handle);
            }
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not open storage for this part of the 3D model.'];
        }
        $size = (int) fstat($handle)['size'];
        if ($offset !== 0 && $size !== $offset) {
            flock($handle, LOCK_UN);
            fclose($handle);
            return ['ok' => false, 'status' => 409, 'code' => 'offset_mismatch', 'message' => "The server has $size bytes of this upload, not $offset.", 'received_bytes' => $size];
        }
        $ok = ($offset !== 0 || ftruncate($handle, 0)) && fseek($handle, $offset) === 0;
        $written = $ok ? fwrite($handle, $bytes) : false;
        $ok = $written === strlen($bytes) && fflush($handle);
        flock($handle, LOCK_UN);
        fclose($handle);
        if (!$ok) {
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not save this part of the 3D model.'];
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
            return ['ok' => false, 'status' => 422, 'code' => 'checksum_mismatch', 'message' => 'The uploaded 3D model does not match its checksum. Send it again.'];
        }
        $problem = self::glbProblem($part);
        if ($problem !== null) {
            @unlink($part);
            return ['ok' => false, 'status' => 422, 'code' => 'invalid_glb', 'message' => 'The uploaded file is not a usable 3D model: ' . $problem . '.'];
        }
        $model = $this->dir($sessionId) . '/' . self::MODEL;
        $liteLock = @fopen($this->dir($sessionId) . '/' . self::LITE_LOCK, 'c');
        if ($liteLock !== false && !flock($liteLock, LOCK_EX | LOCK_NB)) {
            fclose($liteLock);
            $liteLock = false;
        }
        $this->forgetKtx2($sessionId);
        $moved = rename($part, $model);
        if ($liteLock !== false) {
            flock($liteLock, LOCK_UN);
            fclose($liteLock);
        }
        if (!$moved) {
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not store the 3D model.'];
        }
        $meta = [
            'bytes' => $total,
            'sha256' => $actual,
            'uploaded_at' => gmdate('c'),
            'triangles' => isset($info['triangles']) && is_int($info['triangles']) && $info['triangles'] >= 0 ? $info['triangles'] : null,
            'photos' => isset($info['photos']) && is_int($info['photos']) && $info['photos'] >= 0 ? $info['photos'] : null,
            'capture' => isset($info['capture']) && is_string($info['capture']) ? substr($info['capture'], 0, 64) : null,
        ];
        if (file_put_contents($this->dir($sessionId) . '/' . self::META, json_encode($meta, JSON_UNESCAPED_SLASHES), LOCK_EX) === false) {
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not store the 3D model details.'];
        }
        return ['ok' => true, 'meta' => $meta];
    }

    public function importModelFile(string $sessionId, string $path, array $info): array
    {
        if (!is_file($path)) {
            return ['ok' => false, 'status' => 404, 'code' => 'no_model_file', 'message' => 'The built 3D model file is missing.'];
        }
        $total = (int) filesize($path);
        if ($total <= 0 || $total > self::MAX_BYTES) {
            return ['ok' => false, 'status' => 413, 'code' => 'lidar_model_too_large', 'message' => 'The 3D model must be between 1 byte and ' . intdiv(self::MAX_BYTES, 1024 * 1024) . ' MB.'];
        }
        $dir = $this->dir($sessionId);
        if (!is_dir($dir) && !mkdir($dir, 0755, true) && !is_dir($dir)) {
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not create storage for the 3D model.'];
        }
        if (!copy($path, $dir . '/' . self::PART)) {
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not copy the 3D model.'];
        }
        return $this->complete($sessionId, $total, (string) hash_file('sha256', $path), $info);
    }

    public function savePlan(string $sessionId, string $bytes): array
    {
        if ($this->modelPath($sessionId) === null) {
            return ['ok' => false, 'status' => 409, 'code' => 'no_lidar_model', 'message' => 'Upload the 3D scan model of this session before its 3D plan.'];
        }
        if ($bytes === '' || strlen($bytes) > self::MAX_PLAN_BYTES) {
            return ['ok' => false, 'status' => 413, 'code' => 'lidar_plan_too_large', 'message' => 'The 3D plan must be between 1 byte and ' . intdiv(self::MAX_PLAN_BYTES, 1024 * 1024) . ' MB.'];
        }
        $dir = $this->dir($sessionId);
        $part = $dir . '/' . self::PLAN_PART;
        if (file_put_contents($part, $bytes, LOCK_EX) !== strlen($bytes)) {
            @unlink($part);
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not save the 3D plan.'];
        }
        $problem = self::glbProblem($part);
        if ($problem !== null) {
            @unlink($part);
            return ['ok' => false, 'status' => 422, 'code' => 'invalid_glb', 'message' => 'The uploaded file is not a usable 3D plan: ' . $problem . '.'];
        }
        if (!rename($part, $dir . '/' . self::PLAN)) {
            @unlink($part);
            return ['ok' => false, 'status' => 500, 'code' => 'internal_error', 'message' => 'Could not store the 3D plan.'];
        }
        return ['ok' => true, 'bytes' => strlen($bytes), 'sha256' => hash('sha256', $bytes)];
    }

    public function planPath(string $sessionId): ?string
    {
        $path = $this->dir($sessionId) . '/' . self::PLAN;
        clearstatcache(true, $path);
        return is_file($path) && $this->modelPath($sessionId) !== null ? $path : null;
    }

    public function modelPath(string $sessionId): ?string
    {
        $model = $this->dir($sessionId) . '/' . self::MODEL;
        return is_file($model) ? $model : null;
    }

    public function meta(string $sessionId): ?array
    {
        if ($this->modelPath($sessionId) === null) {
            return null;
        }
        $raw = @file_get_contents($this->dir($sessionId) . '/' . self::META);
        $meta = is_string($raw) ? json_decode($raw, true) : null;
        return is_array($meta) ? $meta : null;
    }

    public function ktx2Path(string $sessionId): ?string
    {
        $path = $this->dir($sessionId) . '/' . self::KTX2;
        clearstatcache(true, $path);
        return is_file($path) && $this->modelPath($sessionId) !== null ? $path : null;
    }

    public function ktx2Status(string $sessionId): ?array
    {
        $raw = @file_get_contents($this->dir($sessionId) . '/' . self::KTX2_STATUS);
        $status = is_string($raw) ? json_decode($raw, true) : null;
        return is_array($status) ? $status : null;
    }

    public function buildKtx2(string $sessionId, string $toktx, ?callable $encode = null): array
    {
        $dir = $this->dir($sessionId);
        $model = $this->modelPath($sessionId);
        if ($model === null) {
            return ['ok' => false, 'message' => 'no 3D model is stored for this session'];
        }
        $lock = @fopen($dir . '/' . self::KTX2_LOCK, 'c');
        if ($lock === false) {
            return ['ok' => false, 'message' => 'the compression lock could not be opened'];
        }
        if (!flock($lock, LOCK_EX)) {
            fclose($lock);
            return ['ok' => false, 'message' => 'the compression lock could not be taken'];
        }
        $started = microtime(true);
        $sha = hash_file('sha256', $model);
        $previous = $this->ktx2Status($sessionId);
        if ($this->ktx2Path($sessionId) !== null && ($previous['state'] ?? '') === 'done' && ($previous['source_sha256'] ?? '') === $sha) {
            flock($lock, LOCK_UN);
            fclose($lock);
            return ['ok' => true, 'bytes' => (int) ($previous['bytes'] ?? 0), 'photos' => (int) ($previous['photos'] ?? 0), 'seconds' => 0.0];
        }
        $this->writeKtx2Status($sessionId, ['state' => 'running', 'source_sha256' => $sha, 'started_at' => gmdate('c')]);
        $glb = @file_get_contents($model);
        $result = is_string($glb)
            ? LidarModelKtx2::rewrite($glb, $encode ?? fn (string $bytes): array => LidarModelKtx2::encodeImage($toktx, $bytes, $dir))
            : ['ok' => false, 'message' => 'the stored 3D model could not be read'];
        if ($result['ok'] && strlen($result['data']) > self::MAX_BYTES) {
            $result = ['ok' => false, 'message' => 'the compressed model is larger than ' . intdiv(self::MAX_BYTES, 1024 * 1024) . ' MB'];
        }
        if ($result['ok'] && hash_file('sha256', $model) !== $sha) {
            $result = ['ok' => false, 'message' => 'a newer 3D model arrived while compressing'];
        }
        if ($result['ok']) {
            $part = $dir . '/' . self::KTX2_PART;
            if (file_put_contents($part, $result['data'], LOCK_EX) !== strlen($result['data']) || !rename($part, $dir . '/' . self::KTX2)) {
                @unlink($part);
                $result = ['ok' => false, 'message' => 'the compressed model could not be saved'];
            }
        }
        $seconds = round(microtime(true) - $started, 1);
        $this->writeKtx2Status($sessionId, $result['ok']
            ? ['state' => 'done', 'source_sha256' => $sha, 'bytes' => strlen($result['data']), 'photos' => $result['images'], 'seconds' => $seconds, 'finished_at' => gmdate('c')]
            : ['state' => 'failed', 'source_sha256' => $sha, 'message' => $result['message'], 'seconds' => $seconds, 'finished_at' => gmdate('c')]);
        flock($lock, LOCK_UN);
        fclose($lock);
        return $result['ok'] ? ['ok' => true, 'bytes' => strlen($result['data']), 'photos' => $result['images'], 'seconds' => $seconds] : ['ok' => false, 'message' => $result['message']];
    }

    private function forgetKtx2(string $sessionId): void
    {
        foreach (glob($this->dir($sessionId) . '/highlight*') ?: [] as $stale) {
            if (is_file($stale)) {
                @unlink($stale);
            }
        }
        foreach ([self::KTX2, self::KTX2_PART, self::KTX2_STATUS, self::LITE, self::LITE_PART, self::LITE_STATUS] as $name) {
            $path = $this->dir($sessionId) . '/' . $name;
            if (is_file($path)) {
                @unlink($path);
            }
        }
    }

    private function writeKtx2Status(string $sessionId, array $status): void
    {
        file_put_contents($this->dir($sessionId) . '/' . self::KTX2_STATUS, json_encode($status, JSON_UNESCAPED_SLASHES), LOCK_EX);
    }

    public function litePath(string $sessionId): ?string
    {
        $path = $this->dir($sessionId) . '/' . self::LITE;
        clearstatcache(true, $path);
        if (!is_file($path) || $this->modelPath($sessionId) === null) {
            return null;
        }
        $status = $this->liteStatus($sessionId);
        $meta = $this->meta($sessionId);
        $source = (string) ($status['source_sha256'] ?? '');
        return ($status['state'] ?? '') === 'done' && $source !== '' && $source === (string) ($meta['sha256'] ?? '') ? $path : null;
    }

    public function liteStatus(string $sessionId): ?array
    {
        $raw = @file_get_contents($this->dir($sessionId) . '/' . self::LITE_STATUS);
        $status = is_string($raw) ? json_decode($raw, true) : null;
        return is_array($status) ? $status : null;
    }

    public function liteRefused(string $sessionId): bool
    {
        $status = $this->liteStatus($sessionId);
        return ($status['state'] ?? '') === 'failed' && !empty($status['permanent']);
    }

    public function buildLite(string $sessionId, ?callable $shrink = null): array
    {
        $dir = $this->dir($sessionId);
        $model = $this->modelPath($sessionId);
        if ($model === null) {
            return ['ok' => false, 'message' => 'no 3D model is stored for this session'];
        }
        $lock = @fopen($dir . '/' . self::LITE_LOCK, 'c');
        if ($lock === false) {
            return ['ok' => false, 'message' => 'the light model lock could not be opened'];
        }
        if (!flock($lock, LOCK_EX)) {
            fclose($lock);
            return ['ok' => false, 'message' => 'the light model lock could not be taken'];
        }
        $started = microtime(true);
        $sha = hash_file('sha256', $model);
        $previous = $this->liteStatus($sessionId);
        $sameModel = ($previous['source_sha256'] ?? '') === $sha;
        $crashes = $sameModel ? (int) ($previous['crashes'] ?? 0) : 0;
        if ($sameModel && ($previous['state'] ?? '') === 'building') {
            $crashes++;
            $previous = ['state' => 'failed', 'source_sha256' => $sha, 'permanent' => $crashes >= self::LITE_MAX_CRASHES, 'crashes' => $crashes, 'message' => 'the light model build stopped before it finished, likely out of memory', 'finished_at' => gmdate('c')];
            file_put_contents($dir . '/' . self::LITE_STATUS, json_encode($previous, JSON_UNESCAPED_SLASHES), LOCK_EX);
        }
        $failedAt = strtotime((string) ($previous['finished_at'] ?? '')) ?: 0;
        $retryLater = ($previous['state'] ?? '') === 'failed' && empty($previous['permanent']) && time() - $failedAt < self::LITE_RETRY_SECONDS;
        if ($sameModel && (($previous['state'] ?? '') === 'done' || !empty($previous['permanent']) || $retryLater)) {
            $done = ($previous['state'] ?? '') === 'done' && $this->litePath($sessionId) !== null;
            flock($lock, LOCK_UN);
            fclose($lock);
            return $done
                ? ['ok' => true, 'bytes' => (int) ($previous['bytes'] ?? 0), 'photos' => (int) ($previous['photos'] ?? 0), 'seconds' => 0.0]
                : ['ok' => false, 'message' => (string) ($previous['message'] ?? 'the light model failed before')];
        }
        file_put_contents($dir . '/' . self::LITE_STATUS, json_encode(['state' => 'building', 'source_sha256' => $sha, 'crashes' => $crashes, 'started_at' => gmdate('c')], JSON_UNESCAPED_SLASHES), LOCK_EX);
        $permanent = true;
        $glb = @file_get_contents($model);
        if (is_string($glb)) {
            $result = LidarModelLite::rewrite($glb, $shrink);
            if (!$result['ok'] && str_contains((string) $result['message'], LidarModelLite::GD_MISSING)) {
                $permanent = false;
            }
        } else {
            $result = ['ok' => false, 'message' => 'the stored 3D model could not be read'];
            $permanent = false;
        }
        $modelBytes = is_string($glb) ? strlen($glb) : 0;
        unset($glb);
        if ($result['ok'] && strlen($result['data']) > $modelBytes * LidarModelLite::MAX_SHARE) {
            $result = ['ok' => false, 'message' => 'the light model would not be much smaller than the full model'];
        }
        if ($result['ok'] && hash_file('sha256', $model) !== $sha) {
            $result = ['ok' => false, 'message' => 'a newer 3D model arrived while making the light model'];
            $permanent = false;
        }
        if ($result['ok']) {
            $part = $dir . '/' . self::LITE_PART;
            if (file_put_contents($part, $result['data'], LOCK_EX) !== strlen($result['data']) || !rename($part, $dir . '/' . self::LITE)) {
                @unlink($part);
                $result = ['ok' => false, 'message' => 'the light model could not be saved'];
                $permanent = false;
            }
        }
        $seconds = round(microtime(true) - $started, 1);
        file_put_contents($dir . '/' . self::LITE_STATUS, json_encode($result['ok']
            ? ['state' => 'done', 'source_sha256' => $sha, 'bytes' => strlen($result['data']), 'photos' => $result['images'], 'seconds' => $seconds, 'finished_at' => gmdate('c')]
            : ['state' => 'failed', 'source_sha256' => $sha, 'permanent' => $permanent, 'message' => $result['message'], 'seconds' => $seconds, 'finished_at' => gmdate('c')], JSON_UNESCAPED_SLASHES), LOCK_EX);
        flock($lock, LOCK_UN);
        fclose($lock);
        return $result['ok'] ? ['ok' => true, 'bytes' => strlen($result['data']), 'photos' => $result['images'], 'seconds' => $seconds] : ['ok' => false, 'message' => $result['message']];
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

    public static function glbProblem(string $path): ?string
    {
        $handle = @fopen($path, 'rb');
        if ($handle === false) {
            return 'it could not be opened';
        }
        $header = fread($handle, 20);
        if (!is_string($header) || strlen($header) < 20) {
            fclose($handle);
            return 'it is too short';
        }
        $fields = unpack('Vmagic/Vversion/Vlength/VjsonLength/VjsonType', $header);
        if ($fields['magic'] !== 0x46546C67) {
            fclose($handle);
            return 'it is not a GLB file';
        }
        if ($fields['version'] !== 2) {
            fclose($handle);
            return 'it is not glTF 2.0';
        }
        clearstatcache(true, $path);
        if ($fields['length'] !== (int) filesize($path)) {
            fclose($handle);
            return 'its length field does not match the file size';
        }
        if ($fields['jsonType'] !== 0x4E4F534A || $fields['jsonLength'] <= 0 || $fields['jsonLength'] > 8 * 1024 * 1024 || 20 + $fields['jsonLength'] > $fields['length']) {
            fclose($handle);
            return 'its JSON chunk is missing';
        }
        $json = fread($handle, $fields['jsonLength']);
        fclose($handle);
        $gltf = is_string($json) ? json_decode($json, true) : null;
        if (!is_array($gltf)) {
            return 'its JSON chunk does not parse';
        }
        if (!is_array($gltf['meshes'] ?? null) || $gltf['meshes'] === []) {
            return 'it has no meshes';
        }
        if (!is_array($gltf['accessors'] ?? null) || !is_array($gltf['bufferViews'] ?? null)) {
            return 'it has no accessors';
        }
        return null;
    }

    private function dir(string $sessionId): string
    {
        return $this->root . '/' . preg_replace('/[^a-zA-Z0-9\-]/', '', $sessionId);
    }
}
