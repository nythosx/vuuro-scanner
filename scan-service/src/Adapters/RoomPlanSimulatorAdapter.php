<?php

declare(strict_types=1);

namespace VuuroScan\Adapters;

use VuuroScan\RoomType;

final class RoomPlanSimulatorAdapter
{
    private const MAX_FLOORS = 50;
    private const MAX_SURFACES_PER_GROUP = 500;
    private const MAX_POLYGON_POINTS = 1000;
    private const MAX_COORDINATE_METERS = 1000.0;

    private const MIN_POLYGON_AREA_M2 = 0.25;
    private const MIN_OPENING_HEIGHT_M = 0.2;
    private const MAX_OPENING_HEIGHT_M = 4.0;
    private const MAX_OPENING_BOTTOM_M = 3.5;
    private const OPENING_FLOOR_SLACK_M = 0.15;

    public function adapt(array $rawCapture, array $identity, int $roomIndexOffset = 0): array
    {
        if (empty($rawCapture['floors']) || !is_array($rawCapture['floors'])) {
            throw new \InvalidArgumentException('RoomPlan capture has no floors[]. Cannot derive a room.');
        }

        self::validateRawCapture($rawCapture);

        $coverage = self::computeCoverage($rawCapture);

        $rooms = [];
        foreach ($rawCapture['floors'] as $index => $floor) {
            $corners = $floor['polygonCorners'] ?? null;
            if (!is_array($corners) || count($corners) < 3) {
                throw new \InvalidArgumentException("floors[$index] has fewer than 3 polygonCorners. Not a closed room outline.");
            }

            if (isset($floor['identifier']) && !is_string($floor['identifier'])) {
                throw new \InvalidArgumentException("floors[$index].identifier must be a plain string.");
            }

            foreach ($corners as $cornerIndex => $corner) {
                if (!is_array($corner)) {
                    throw new \InvalidArgumentException("floors[$index].polygonCorners[$cornerIndex] is not a [x, y, z] point. Each corner must be an array of coordinates.");
                }
            }

            $scanned2d = array_map(static fn (array $p) => [(float) ($p[0] ?? 0), (float) ($p[2] ?? 0)], $corners);
            $points2d = WallSnap::snap(
                WallPockets::close($scanned2d, $rawCapture, "floors[$index]"),
                $rawCapture,
                "floors[$index]"
            );

            if (self::polygonSelfIntersects($points2d)) {
                error_log(sprintf(
                    'VuuroScan WARNING: floors[%d] has a self-intersecting outline. Area may be unreliable, but the capture is accepted.',
                    $index
                ));
            }

            $area = self::polygonArea($points2d);
            $perimeter = self::polygonPerimeter($points2d);
            [$width, $length] = self::boundingDimensions($points2d);

            if ($area < self::MIN_POLYGON_AREA_M2) {
                throw new \InvalidArgumentException(sprintf(
                    'floors[%d] resolves to a %.4f m2 outline. Too small/degenerate (duplicate or collinear polygonCorners?) to be a real room capture.',
                    $index,
                    $area
                ));
            }

            [$minX, $minZ] = self::minXZ($scanned2d);

            $height = self::computeHeight($rawCapture);
            $volume = $height !== null ? round($area * $height, 2) : null;

            $globalIndex = $roomIndexOffset + $index;
            $rooms[] = [
                'room_id' => self::replacesRoomId($rawCapture) ?? sprintf('room-%02d-%s', $globalIndex + 1, (string) ($floor['identifier'] ?? ('floor-' . $index))),
                'label' => self::roomLabel($rawCapture) ?? 'Room ' . ($globalIndex + 1),
                'floor_area_m2' => round($area, 2),
                'perimeter_m' => round($perimeter, 2),
                'bounding_dimensions_m' => [
                    'width_m' => round($width, 2),
                    'length_m' => round($length, 2),
                ],
                'confidence' => self::mapConfidence($floor['confidence'] ?? null),
                'outline_m' => self::roomLocalOutline($points2d, $minX, $minZ),
                'coverage' => $coverage,
                'openings' => self::mapOpenings($rawCapture, $minX, $minZ, self::floorLevelY($corners)),
                'height_m' => $height,
                'volume_m3_indicative' => $volume,
                'objects' => self::mapObjects($rawCapture, $minX, $minZ),
                'structure_origin_m' => self::structureOriginM($rawCapture),
                'capture_group_id' => self::captureGroupId($rawCapture),
                'joined_to_group_id' => self::joinedToGroupId($rawCapture),
                'story' => self::story($rawCapture),
                'floor' => self::normalizeFloor($identity['floor'] ?? null),
                'heading_deg' => self::headingDeg($rawCapture),
                'room_type' => self::mapRoomType($rawCapture),
                'walk_path_m' => self::mapWalkPath($rawCapture, $minX, $minZ),
                'entry_doorway_m' => self::mapEntryDoorway($rawCapture, $minX, $minZ),
                'sections' => self::mapSections($rawCapture, $minX, $minZ),
                'headroom_1_5m_share' => self::headroomShare($rawCapture),
                'headroom_area_m2' => self::headroomAreaM2($area, self::headroomShare($rawCapture)),
                'headroom_grid' => self::mapHeadroomGrid($rawCapture, $minX, $minZ),
            ];
        }

        return [
            'scan_session_id' => $identity['scan_session_id'],
            'property_id' => $identity['property_id'],
            'unit_id' => $identity['unit_id'],
            'organisation_id' => $identity['organisation_id'],
            'capture_provider' => $identity['capture_provider'] ?? 'roomplan_simulator_fixture',
            'captured_at' => $identity['captured_at'] ?? gmdate('c'),
            'measurement_basis' => 'indicative_nen2580_inspired',
            'purpose' => $identity['purpose'],
            'rooms' => $rooms,
            'photos' => [],
            'notes' => [],
            'capture_location' => self::normalizeCaptureLocation($identity['capture_location'] ?? null),
        ];
    }


    private static function polygonArea(array $points): float
    {
        $n = count($points);
        $sum = 0.0;
        for ($i = 0; $i < $n; $i++) {
            [$x1, $y1] = $points[$i];
            [$x2, $y2] = $points[($i + 1) % $n];
            $sum += ($x1 * $y2) - ($x2 * $y1);
        }
        return abs($sum) / 2.0;
    }


    private static function polygonPerimeter(array $points): float
    {
        $n = count($points);
        $sum = 0.0;
        for ($i = 0; $i < $n; $i++) {
            [$x1, $y1] = $points[$i];
            [$x2, $y2] = $points[($i + 1) % $n];
            $sum += sqrt((($x2 - $x1) ** 2) + (($y2 - $y1) ** 2));
        }
        return $sum;
    }


    private static function boundingDimensions(array $points): array
    {
        $xs = array_column($points, 0);
        $ys = array_column($points, 1);
        return [max($xs) - min($xs), max($ys) - min($ys)];
    }


    private static function roomLocalOutline(array $points, float $minX, float $minZ): array
    {
        $local = array_map(
            static fn (array $p) => [round($p[0] - $minX, 3), round($p[1] - $minZ, 3)],
            $points
        );
        $kept = [];
        foreach ($local as $point) {
            if ($kept === [] || $point !== $kept[count($kept) - 1]) {
                $kept[] = $point;
            }
        }
        if (count($kept) > 1 && $kept[0] === $kept[count($kept) - 1]) {
            array_pop($kept);
        }
        return count($kept) >= 3 ? $kept : $local;
    }


    private static function minXZ(array $points): array
    {
        return [min(array_column($points, 0)), min(array_column($points, 1))];
    }


    public static function openingWarning(array $rawCapture, array $capturedFloorPlan): ?string
    {
        $count = static fn (string $group): int => is_array($rawCapture[$group] ?? null) ? count($rawCapture[$group]) : 0;
        $walls = $count('walls');
        $raw = $count('doors') + $count('windows') + $count('openings');
        $kept = 0;
        foreach ($capturedFloorPlan['rooms'] ?? [] as $room) {
            $kept += count($room['openings'] ?? []);
        }
        if ($raw > $kept) {
            return sprintf('%d of %d doors, windows and openings from the capture were dropped (%d walls)', $raw - $kept, $raw, $walls);
        }
        if ($walls > 0 && $raw === 0) {
            return sprintf('capture has %d walls but no doors, windows or openings', $walls);
        }
        return null;
    }

    private static function floorLevelY(array $corners): ?float
    {
        $ys = [];
        foreach ($corners as $corner) {
            if (is_array($corner) && isset($corner[1]) && (is_int($corner[1]) || is_float($corner[1])) && is_finite((float) $corner[1])) {
                $ys[] = (float) $corner[1];
            }
        }
        if ($ys === []) {
            return null;
        }
        sort($ys);
        return $ys[intdiv(count($ys), 2)];
    }

    private static function openingHeights(array $corners, ?float $floorY): ?array
    {
        if ($floorY === null) {
            return null;
        }
        $ys = [];
        foreach ($corners as $corner) {
            if (is_array($corner) && isset($corner[1]) && (is_int($corner[1]) || is_float($corner[1])) && is_finite((float) $corner[1])) {
                $ys[] = (float) $corner[1];
            }
        }
        if (count($ys) < 2) {
            return null;
        }
        $bottom = min($ys) - $floorY;
        $height = max($ys) - min($ys);
        if ($height < self::MIN_OPENING_HEIGHT_M || $height > self::MAX_OPENING_HEIGHT_M || $bottom < -self::OPENING_FLOOR_SLACK_M || $bottom > self::MAX_OPENING_BOTTOM_M) {
            return null;
        }
        return [round(max(0.0, $bottom), 2), round($height, 2)];
    }

    private static function mapOpenings(array $rawCapture, float $minX, float $minZ, ?float $floorY = null): array
    {
        $openings = [];
        foreach (['doors' => 'door', 'windows' => 'window', 'openings' => 'opening'] as $group => $category) {
            $items = $rawCapture[$group] ?? [];
            if (!is_array($items)) {
                continue;
            }
            foreach ($items as $item) {
                if (!is_array($item)) {
                    continue;
                }
                $corners = $item['polygonCorners'] ?? null;
                $points2d = [];
                foreach (is_array($corners) ? $corners : [] as $corner) {
                    if (is_array($corner)) {
                        $points2d[] = [(float) ($corner[0] ?? 0), (float) ($corner[2] ?? 0)];
                    }
                }
                if (empty($points2d)) {
                    $position = $item['position'] ?? null;
                    if (!is_array($position) || count($position) < 3 || !is_numeric($position[0]) || !is_numeric($position[2])) {
                        continue;
                    }
                    $points2d[] = [(float) $position[0], (float) $position[2]];
                }
                if (empty($points2d)) {
                    continue;
                }
                $centroidX = array_sum(array_column($points2d, 0)) / count($points2d);
                $centroidZ = array_sum(array_column($points2d, 1)) / count($points2d);
                $opening = [
                    'opening_id' => (string) ($item['identifier'] ?? ($category . '-' . count($openings))),
                    'category' => $category,
                    'position_m' => [round($centroidX - $minX, 3), round($centroidZ - $minZ, 3)],
                    'confidence' => self::mapConfidence($item['confidence'] ?? null),
                ];
                $widthM = self::openingWidthM($item, $points2d);
                if ($widthM !== null) {
                    $opening['width_m'] = $widthM;
                }
                $heights = self::openingHeights(is_array($corners) ? $corners : [], $floorY);
                if ($heights !== null) {
                    [$opening['bottom_m'], $opening['height_m']] = $heights;
                }
                $transform = self::rawTransform($item['transform'] ?? null);
                if ($transform !== null) {
                    $opening['transform_raw'] = $transform;
                }
                if (isset($item['curve']) && is_string($item['curve']) && $item['curve'] !== '') {
                    $opening['curve'] = mb_substr($item['curve'], 0, 200);
                }
                $openings[] = $opening;
            }
        }
        return $openings;
    }

    private static function mapSections(array $rawCapture, float $minX, float $minZ): array
    {
        $sections = $rawCapture['sections'] ?? [];
        if (!is_array($sections)) {
            return [];
        }
        $mapped = [];
        foreach ($sections as $section) {
            if (!is_array($section)) {
                continue;
            }
            $center = $section['center'] ?? null;
            if (!is_array($center) || count($center) < 3) {
                continue;
            }
            [$x, $y, $z] = [$center[0] ?? null, $center[1] ?? null, $center[2] ?? null];
            if (!self::isFiniteNumber($x) || !self::isFiniteNumber($y) || !self::isFiniteNumber($z)) {
                continue;
            }
            $label = $section['label'] ?? null;
            $story = $section['story'] ?? null;
            $mapped[] = [
                'label' => is_string($label) && $label !== '' ? mb_substr($label, 0, 40) : 'unidentified',
                'center_m' => [round((float) $x - $minX, 3), round((float) $z - $minZ, 3)],
                'center_height_m' => round((float) $y, 3),
                'story' => is_int($story) ? $story : null,
            ];
        }
        return $mapped;
    }

    private static function rawTransform(mixed $raw): ?array
    {
        if (!is_array($raw) || count($raw) !== 16 || !array_is_list($raw)) {
            return null;
        }
        $values = [];
        foreach ($raw as $value) {
            if (!self::isFiniteNumber($value)) {
                return null;
            }
            $values[] = round((float) $value, 6);
        }
        return $values;
    }

    private static function isFiniteNumber(mixed $value): bool
    {
        return (is_int($value) || is_float($value)) && is_finite((float) $value);
    }

    private static function openingWidthM(array $item, array $points2d): ?float
    {
        $dims = $item['dimensions'] ?? null;
        $width = is_array($dims) && isset($dims[0]) && (is_int($dims[0]) || is_float($dims[0])) ? (float) $dims[0] : null;
        if ($width === null || !is_finite($width) || $width <= 0) {
            $width = 0.0;
            $count = count($points2d);
            for ($i = 0; $i < $count; $i++) {
                for ($j = $i + 1; $j < $count; $j++) {
                    $width = max($width, sqrt(($points2d[$i][0] - $points2d[$j][0]) ** 2 + ($points2d[$i][1] - $points2d[$j][1]) ** 2));
                }
            }
        }
        if ($width < 0.2 || $width > 6.0) {
            return null;
        }
        return round($width, 2);
    }

    private static function mapEntryDoorway(array $rawCapture, float $minX, float $minZ): ?array
    {
        $point = $rawCapture['entry_doorway'] ?? null;
        if (!is_array($point) || !isset($point[0], $point[2]) || !is_numeric($point[0]) || !is_numeric($point[2])) {
            return null;
        }
        return [round((float) $point[0] - $minX, 3), round((float) $point[2] - $minZ, 3)];
    }

    private static function mapWalkPath(array $rawCapture, float $minX, float $minZ): array
    {
        $walkPath = $rawCapture['walk_path'] ?? [];
        if (!is_array($walkPath)) {
            return [];
        }
        $points = [];
        foreach ($walkPath as $point) {
            if (!is_array($point) || !isset($point[0], $point[2])) {
                continue;
            }
            if (!is_numeric($point[0]) || !is_numeric($point[2])) {
                continue;
            }
            $points[] = [round((float) $point[0] - $minX, 3), round((float) $point[2] - $minZ, 3)];
        }
        return $points;
    }

    public const MAX_HEADROOM_CELLS = 12000;

    private static function mapHeadroomGrid(array $rawCapture, float $minX, float $minZ): ?array
    {
        $grid = $rawCapture['headroom_grid_1_5m'] ?? null;
        if (!is_array($grid) || !isset($grid['cell_m'], $grid['cells']) || !is_array($grid['cells']) || !is_numeric($grid['cell_m'])) {
            return null;
        }
        $cell = (float) $grid['cell_m'];
        if (!is_finite($cell) || $cell < 0.05 || $cell > 1.0) {
            return null;
        }
        if (count($grid['cells']) > self::MAX_HEADROOM_CELLS) {
            return null;
        }
        $cells = [];
        foreach ($grid['cells'] as $item) {
            if (!is_array($item) || count($item) < 3 || !is_numeric($item[0]) || !is_numeric($item[1]) || !is_numeric($item[2])) {
                continue;
            }
            $cells[] = [round(((float) $item[0] + 0.5) * $cell - $minX, 3), round(((float) $item[1] + 0.5) * $cell - $minZ, 3), (int) $item[2] > 0 ? 1 : 0];
        }
        return $cells === [] ? null : ['cell_m' => round($cell, 3), 'cells' => $cells];
    }

    private static function computeHeight(array $rawCapture): ?float
    {
        $walls = $rawCapture['walls'] ?? [];
        if (!is_array($walls)) {
            return null;
        }
        $heights = [];
        foreach ($walls as $wall) {
            if (!is_array($wall)) {
                continue;
            }
            $dims = $wall['dimensions'] ?? null;
            if (!is_array($dims) || !isset($dims[1]) || (!is_int($dims[1]) && !is_float($dims[1]))) {
                continue;
            }
            $height = (float) $dims[1];
            if (is_finite($height) && $height > 0) {
                $heights[] = $height;
            }
        }
        return empty($heights) ? null : max($heights);
    }


    private static function mapObjects(array $rawCapture, float $minX, float $minZ): array
    {
        $items = $rawCapture['objects'] ?? [];
        if (!is_array($items)) {
            return [];
        }
        $objects = [];
        foreach ($items as $item) {
            if (!is_array($item)) {
                continue;
            }
            $position = $item['position'] ?? null;
            if (!is_array($position) || count($position) < 3) {
                continue;
            }
            $dims = $item['dimensions'] ?? null;
            if (!is_array($dims) || count($dims) < 3) {
                continue;
            }
            $dimensions = [(float) $dims[0], (float) $dims[1], (float) $dims[2]];
            $object = [
                'object_id' => (string) ($item['identifier'] ?? ('object-' . count($objects))),
                'category' => is_string($item['category'] ?? null) ? $item['category'] : 'object',
                'position_m' => [round(((float) ($position[0] ?? 0)) - $minX, 3), round(((float) ($position[2] ?? 0)) - $minZ, 3)],
                'dimensions_m' => $dimensions,
                'confidence' => self::mapConfidence($item['confidence'] ?? null),
            ];
            $yaw = $item['yawDeg'] ?? null;
            if ((is_int($yaw) || is_float($yaw)) && is_finite((float) $yaw)) {
                $object['yaw_deg'] = round(fmod(fmod((float) $yaw, 360.0) + 360.0, 360.0), 1);
            }
            $transform = self::rawTransform($item['transform'] ?? null);
            if ($transform !== null) {
                $object['transform_raw'] = $transform;
            }
            if (isset($item['attributes']) && is_array($item['attributes'])) {
                $attributes = [];
                foreach ($item['attributes'] as $attribute) {
                    if (is_string($attribute) && $attribute !== '' && count($attributes) < 20) {
                        $attributes[] = mb_substr($attribute, 0, 80);
                    }
                }
                if ($attributes !== []) {
                    $object['attributes'] = $attributes;
                }
            }
            $objects[] = $object;
        }
        return $objects;
    }

    private static function normalizeFloor(mixed $floor): ?string
    {
        if (!is_string($floor)) {
            return null;
        }
        $trimmed = trim(mb_convert_encoding($floor, 'UTF-8', 'UTF-8'));
        if ($trimmed === '') {
            return null;
        }
        if (mb_strlen($trimmed, 'UTF-8') > 60) {
            throw new \InvalidArgumentException("floor must be 60 characters or fewer, got " . mb_strlen($trimmed, 'UTF-8') . '.');
        }
        if (preg_match('/[\x00-\x1f\x7f]/', $trimmed) === 1) {
            throw new \InvalidArgumentException('floor must not contain control characters.');
        }
        return $trimmed;
    }

    private static function normalizeCaptureLocation(?array $loc): ?array
    {
        if ($loc === null) {
            return null;
        }
        return [
            'lat' => (float) $loc['lat'],
            'lon' => (float) $loc['lon'],
            'accuracy_m' => (float) $loc['accuracy_m'],
            'captured_at' => isset($loc['captured_at']) ? (string) $loc['captured_at'] : null,
        ];
    }

    private static function roomLabel(array $rawCapture): ?string
    {
        $label = $rawCapture['room_label'] ?? null;
        if (!is_string($label)) {
            return null;
        }
        $label = mb_convert_encoding($label, 'UTF-8', 'UTF-8');
        $label = trim(preg_replace('/[\x00-\x1f\x7f]/', '', $label) ?? '');
        if ($label === '') {
            return null;
        }
        return mb_substr($label, 0, 60, 'UTF-8');
    }

    private static function captureGroupId(array $rawCapture): ?string
    {
        $group = $rawCapture['capture_group_id'] ?? null;
        return is_string($group) && $group !== '' ? $group : null;
    }


    public const SLOPED_HEADROOM_SHARE = 0.98;

    public static function headroomShare(array $rawCapture): ?float
    {
        $share = $rawCapture['headroom_1_5m_share'] ?? null;
        if (!is_int($share) && !is_float($share)) {
            return null;
        }
        $share = (float) $share;
        return is_finite($share) && $share >= 0.0 && $share <= 1.0 ? round($share, 3) : null;
    }

    public static function refitOutline(array $room, array $originalCapture, array $fittedCapture, int $floorIndex): ?array
    {
        $original = self::outlineFromCapture($room, $originalCapture, $floorIndex);
        $current = $room['outline_m'] ?? null;
        if ($original === null || !is_array($current) || count($current) !== count($original['outline_m'])) {
            return null;
        }
        foreach ($original['outline_m'] as $i => $point) {
            if (!is_array($current[$i] ?? null) || abs((float) ($current[$i][0] ?? 0) - $point[0]) > 0.002 || abs((float) ($current[$i][1] ?? 0) - $point[1]) > 0.002) {
                return null;
            }
        }
        return self::outlineFromCapture($room, $fittedCapture, $floorIndex);
    }

    private static function outlineFromCapture(array $room, array $rawCapture, int $floorIndex): ?array
    {
        $corners = $rawCapture['floors'][$floorIndex]['polygonCorners'] ?? null;
        if (!is_array($corners) || count($corners) < 3) {
            return null;
        }
        foreach ($corners as $corner) {
            if (!is_array($corner)) {
                return null;
            }
        }
        $scanned2d = array_map(static fn (array $p) => [(float) ($p[0] ?? 0), (float) ($p[2] ?? 0)], $corners);
        $points2d = WallSnap::snap(
            WallPockets::close($scanned2d, $rawCapture, "floors[$floorIndex]"),
            $rawCapture,
            "floors[$floorIndex]"
        );
        $area = self::polygonArea($points2d);
        if ($area < self::MIN_POLYGON_AREA_M2) {
            return null;
        }
        [$minX, $minZ] = self::minXZ($scanned2d);
        [$width, $length] = self::boundingDimensions($points2d);
        $room['outline_m'] = self::roomLocalOutline($points2d, $minX, $minZ);
        $room['floor_area_m2'] = round($area, 2);
        $room['perimeter_m'] = round(self::polygonPerimeter($points2d), 2);
        $room['bounding_dimensions_m'] = ['width_m' => round($width, 2), 'length_m' => round($length, 2)];
        $height = $room['height_m'] ?? null;
        if (is_int($height) || is_float($height)) {
            $room['volume_m3_indicative'] = round($area * (float) $height, 2);
        }
        $share = $room['headroom_1_5m_share'] ?? null;
        $room['headroom_area_m2'] = self::headroomAreaM2($area, is_int($share) || is_float($share) ? (float) $share : null);
        return $room;
    }

    public static function headroomAreaM2(float $areaM2, ?float $share): ?float
    {
        if ($share === null || $share >= self::SLOPED_HEADROOM_SHARE) {
            return null;
        }
        return round($areaM2 * $share, 2);
    }

    public static function replacesRoomId(array $rawCapture): ?string
    {
        $roomId = $rawCapture['replaces_room_id'] ?? null;
        return is_string($roomId) && $roomId !== '' ? $roomId : null;
    }

    private static function joinedToGroupId(array $rawCapture): ?string
    {
        $group = $rawCapture['joined_to_group_id'] ?? null;
        return is_string($group) && $group !== '' ? $group : null;
    }
    private static function story(array $rawCapture): ?int
    {
        $story = $rawCapture['story'] ?? null;
        return is_int($story) ? $story : null;
    }

    private static function structureOriginM(array $rawCapture): ?array
    {
        $origin = $rawCapture['structure_origin_m'] ?? null;
        if (!is_array($origin) || count($origin) < 2) {
            return null;
        }
        return [(float) $origin[0], (float) $origin[1]];
    }

    private static function headingDeg(array $rawCapture): ?float
    {
        $heading = $rawCapture['heading_deg'] ?? null;
        if (!is_int($heading) && !is_float($heading)) {
            return null;
        }
        return (float) $heading;
    }

    private static function mapRoomType(array $rawCapture): ?array
    {
        $roomType = $rawCapture['room_type'] ?? null;
        if (!is_array($roomType)) {
            return null;
        }
        $guess = $roomType['guess'] ?? null;
        $guessSource = $roomType['guess_source'] ?? null;
        $confirmed = $roomType['confirmed'] ?? null;
        if ($confirmed !== null) {
            $confirmed = is_string($confirmed) && RoomType::isValidConfirmedValue($confirmed) ? trim($confirmed) : null;
        }
        if (!is_string($guess) || !in_array($guess, RoomType::VALUES, true)
            || !is_string($guessSource) || !in_array($guessSource, RoomType::GUESS_SOURCES, true)) {
            return $confirmed === null ? null : ['confirmed' => $confirmed];
        }
        return [
            'guess' => $guess,
            'guess_source' => $guessSource,
            'confirmed' => $confirmed,
        ];
    }

    private static function validateRawCapture(array $rawCapture): void
    {
        $floors = $rawCapture['floors'];

        if (!array_is_list($floors)) {
            throw new \InvalidArgumentException('floors[] must be a JSON array (e.g. [...]), not an object with named keys.');
        }

        if (count($floors) > 1) {
            $hasAmbiguousData = isset($rawCapture['structure_origin_m']) || isset($rawCapture['room_type']);
            foreach (['walls', 'doors', 'windows', 'openings', 'objects'] as $group) {
                $items = $rawCapture[$group] ?? [];
                if (is_array($items) && !empty($items)) {
                    $hasAmbiguousData = true;
                    break;
                }
            }
            if ($hasAmbiguousData) {
                throw new \InvalidArgumentException(
                    'This capture reported more than one room along with wall, door, window, or furniture data. Only one room per scan is supported when that data is present right now.'
                );
            }
        }

        if (count($floors) > self::MAX_FLOORS) {
            throw new \InvalidArgumentException(sprintf(
                'floors[] has %d entries, exceeding the %d-per-capture-call sanity limit.',
                count($floors),
                self::MAX_FLOORS
            ));
        }

        foreach (['walls', 'doors', 'windows', 'openings'] as $group) {
            $items = $rawCapture[$group] ?? [];
            if (is_array($items) && count($items) > self::MAX_SURFACES_PER_GROUP) {
                throw new \InvalidArgumentException(sprintf(
                    '%s[] has %d entries, exceeding the %d-surface sanity limit.',
                    $group,
                    count($items),
                    self::MAX_SURFACES_PER_GROUP
                ));
            }
        }

        foreach ($floors as $index => $floor) {
            $corners = $floor['polygonCorners'] ?? null;
            if (!is_array($corners)) {
                continue;
            }
            if (count($corners) > self::MAX_POLYGON_POINTS) {
                throw new \InvalidArgumentException(sprintf(
                    'floors[%d] has %d polygonCorners, exceeding the %d-point sanity limit.',
                    $index,
                    count($corners),
                    self::MAX_POLYGON_POINTS
                ));
            }
            self::validatePoints("floors[$index].polygonCorners", $corners);
        }

        foreach (['doors', 'windows', 'openings'] as $group) {
            $items = $rawCapture[$group] ?? [];
            if (!is_array($items)) {
                continue;
            }
            foreach ($items as $itemIndex => $item) {
                if (!is_array($item)) {
                    continue;
                }
                $position = $item['position'] ?? null;
                if (is_array($position)) {
                    self::validatePoints("{$group}[{$itemIndex}].position", [$position]);
                }
                $corners = $item['polygonCorners'] ?? null;
                if (!is_array($corners)) {
                    continue;
                }
                if (count($corners) > self::MAX_POLYGON_POINTS) {
                    throw new \InvalidArgumentException(sprintf(
                        '%s[%d].polygonCorners has %d entries, exceeding the %d-point sanity limit.',
                        $group,
                        $itemIndex,
                        count($corners),
                        self::MAX_POLYGON_POINTS
                    ));
                }
                self::validatePoints("{$group}[{$itemIndex}].polygonCorners", $corners);
            }
        }

        $walkPath = $rawCapture['walk_path'] ?? null;
        if (is_array($walkPath)) {
            if (count($walkPath) > self::MAX_POLYGON_POINTS) {
                throw new \InvalidArgumentException(sprintf(
                    'walk_path[] has %d entries, exceeding the %d-point sanity limit.',
                    count($walkPath),
                    self::MAX_POLYGON_POINTS
                ));
            }
            self::validatePoints('walk_path', $walkPath);
        }

        $entryDoorway = $rawCapture['entry_doorway'] ?? null;
        if ($entryDoorway !== null) {
            if (!is_array($entryDoorway) || count($entryDoorway) !== 3) {
                throw new \InvalidArgumentException('entry_doorway must be an [x, y, z] point when given.');
            }
            self::validatePoints('entry_doorway', [$entryDoorway]);
        }

        $objects = $rawCapture['objects'] ?? [];
        if (is_array($objects)) {
            if (count($objects) > self::MAX_SURFACES_PER_GROUP) {
                throw new \InvalidArgumentException(sprintf(
                    'objects[] has %d entries, exceeding the %d-surface sanity limit.',
                    count($objects),
                    self::MAX_SURFACES_PER_GROUP
                ));
            }
            foreach ($objects as $objectIndex => $object) {
                if (!is_array($object)) {
                    continue;
                }
                $position = $object['position'] ?? null;
                if (is_array($position)) {
                    self::validatePoints("objects[$objectIndex].position", [$position]);
                }

                $dimensions = $object['dimensions'] ?? null;
                if (is_array($dimensions)) {
                    self::validatePoints("objects[$objectIndex].dimensions", [$dimensions]);
                }
            }
        }

        $structureOrigin = $rawCapture['structure_origin_m'] ?? null;
        if (is_array($structureOrigin)) {
            self::validatePoints('structure_origin_m', [$structureOrigin]);
        }

        $captureGroup = $rawCapture['capture_group_id'] ?? null;
        if ($captureGroup !== null && (!is_string($captureGroup) || preg_match('/^[A-Za-z0-9-]{1,64}$/', $captureGroup) !== 1)) {
            throw new \InvalidArgumentException('capture_group_id must be 1-64 letters, digits or dashes.');
        }

        $joinedGroup = $rawCapture['joined_to_group_id'] ?? null;
        if ($joinedGroup !== null && (!is_string($joinedGroup) || preg_match('/^[A-Za-z0-9-]{1,64}$/', $joinedGroup) !== 1)) {
            throw new \InvalidArgumentException('joined_to_group_id must be 1-64 letters, digits or dashes.');
        }

        $replacesRoom = $rawCapture['replaces_room_id'] ?? null;
        if ($replacesRoom !== null && (!is_string($replacesRoom) || preg_match('/^[A-Za-z0-9._:-]{1,128}$/', $replacesRoom) !== 1)) {
            throw new \InvalidArgumentException('replaces_room_id must be an existing room id.');
        }


        $story = $rawCapture['story'] ?? null;
        if ($story !== null && (!is_int($story) || $story < -20 || $story > 200)) {
            throw new \InvalidArgumentException('story must be a whole number between -20 and 200.');
        }

        $heading = $rawCapture['heading_deg'] ?? null;
        if ($heading !== null) {
            if (!is_int($heading) && !is_float($heading)) {
                throw new \InvalidArgumentException('heading_deg must be a number or null, not ' . get_debug_type($heading) . '.');
            }
            if (!is_finite((float) $heading)) {
                throw new \InvalidArgumentException('heading_deg must be a finite number, not NaN/Infinity.');
            }
            if ($heading < 0 || $heading >= 360) {
                throw new \InvalidArgumentException("heading_deg must be within [0, 360), got {$heading}.");
            }
        }

        $walls = $rawCapture['walls'] ?? [];
        if (is_array($walls)) {
            foreach ($walls as $wallIndex => $wall) {
                if (!is_array($wall)) {
                    continue;
                }
                $dimensions = $wall['dimensions'] ?? null;
                if (is_array($dimensions)) {
                    self::validatePoints("walls[$wallIndex].dimensions", [$dimensions]);
                }
            }
        }
    }


    private static function validatePoints(string $label, array $points): void
    {
        foreach ($points as $point) {
            if (!is_array($point)) {
                continue;
            }
            foreach (array_slice($point, 0, 3) as $value) {
                if ($value === null) {
                    continue;
                }
                if (!is_int($value) && !is_float($value)) {
                    throw new \InvalidArgumentException(sprintf(
                        '%s contains a non-numeric coordinate (%s). Real capture geometry is always numeric.',
                        $label,
                        get_debug_type($value)
                    ));
                }
                $value = (float) $value;
                if (!is_finite($value)) {
                    throw new \InvalidArgumentException(
                        "$label contains a non-finite coordinate (NaN/Infinity). Real capture geometry is always finite."
                    );
                }
                if (abs($value) > self::MAX_COORDINATE_METERS) {
                    throw new \InvalidArgumentException(sprintf(
                        '%s has a coordinate of %.0f, exceeding the %.0f-metre sanity bound.',
                        $label,
                        $value,
                        self::MAX_COORDINATE_METERS
                    ));
                }
            }
        }
    }

    private static function polygonSelfIntersects(array $points): bool
    {
        $n = count($points);
        if ($n < 4) {
            return false;
        }
        for ($i = 0; $i < $n; $i++) {
            $a1 = $points[$i];
            $a2 = $points[($i + 1) % $n];
            for ($j = $i + 1; $j < $n; $j++) {
                if ($j === $i) {
                    continue;
                }
                if ($j === ($i + 1) % $n) {
                    continue;
                }
                if ($i === ($j + 1) % $n) {
                    continue;
                }
                $b1 = $points[$j];
                $b2 = $points[($j + 1) % $n];
                if (self::segmentsProperlyIntersect($a1, $a2, $b1, $b2)) {
                    return true;
                }
            }
        }
        return false;
    }

    private static function segmentsProperlyIntersect(array $p1, array $p2, array $p3, array $p4): bool
    {
        $d1 = self::orientation($p3, $p4, $p1);
        $d2 = self::orientation($p3, $p4, $p2);
        $d3 = self::orientation($p1, $p2, $p3);
        $d4 = self::orientation($p1, $p2, $p4);
        return (($d1 > 0 && $d2 < 0) || ($d1 < 0 && $d2 > 0))
            && (($d3 > 0 && $d4 < 0) || ($d3 < 0 && $d4 > 0));
    }

    private static function orientation(array $a, array $b, array $c): float
    {
        return ($b[0] - $a[0]) * ($c[1] - $a[1]) - ($b[1] - $a[1]) * ($c[0] - $a[0]);
    }

    private static function mapConfidence(mixed $raw): string
    {
        return match ($raw) {
            'high' => 'high',
            'medium' => 'medium',
            'low' => 'low',
            default => 'low',
        };
    }

    private static function computeCoverage(array $rawCapture): array
    {
        $surfaces = array_merge(
            $rawCapture['floors'] ?? [],
            is_array($rawCapture['walls'] ?? null) ? $rawCapture['walls'] : [],
            is_array($rawCapture['doors'] ?? null) ? $rawCapture['doors'] : [],
            is_array($rawCapture['windows'] ?? null) ? $rawCapture['windows'] : [],
            is_array($rawCapture['openings'] ?? null) ? $rawCapture['openings'] : []
        );

        $counts = ['high' => 0, 'medium' => 0, 'low' => 0];
        $weightSum = 0;
        foreach ($surfaces as $surface) {
            $confidence = self::mapConfidence($surface['confidence'] ?? null);
            $counts[$confidence]++;
            $weightSum += match ($confidence) {
                'high' => 100,
                'medium' => 60,
                'low' => 20,
            };
        }

        $surfaceCount = count($surfaces);
        $score = $surfaceCount > 0 ? (int) round($weightSum / $surfaceCount) : 0;
        $usable = $score >= 70;

        return [
            'score' => $score,
            'confidence_counts' => $counts,
            'usable' => $usable,
            'message' => $usable
                ? null
                : sprintf(
                    'Low scan confidence (%d/100) across %d surface(s). Consider rescanning this room before leaving the unit.',
                    $score,
                    $surfaceCount
                ),
        ];
    }
}
