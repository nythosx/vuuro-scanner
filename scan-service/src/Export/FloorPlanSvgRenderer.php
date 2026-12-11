<?php

declare(strict_types=1);

namespace VuuroScan\Export;

use VuuroScan\RoomType;

final class FloorPlanSvgRenderer
{
    private const WALL_GAP_MERGE_M = 0.35;
    private const TILE_BREAKPOINT_MERGE_M = 0.15;
    private const SEAM_OVERLAP_M = 0.015;
    private const MAX_OPENING_WALL_DISTANCE_M = 0.6;
    private const PX_PER_M = 60.0;
    private const MAX_CANVAS_DIMENSION_PX = 4000;
    private const DOOR_LEAF_M = 0.8;
    private const WINDOW_WIDTH_M = 1.0;
    private const OPENING_WIDTH_M = 0.7;

    private const TILE_PADDING = 34;
    private const LABEL_HEIGHT = 60;
    private const TILE_GAP = 32;
    private const MARGIN = 24;
    private const HEADER_HEIGHT = 84;
    private const NOTE_LINE_HEIGHT = 15;
    private const GRID_STEP = 60.0;

    private const CANVAS = '#f2f1ec';
    private const GRID_LINE = '#e7e6e0';
    private const WALL = '#000000';
    private const OPENING_FILL = '#ffffff';
    private const TEXT = '#272729';
    private const SUBTEXT = '#87878a';
    private const DOOR_COLOR = '#ff8212';
    private const WINDOW_COLOR = '#2ec3ff';
    private const WALK_PATH = '#9656be';
    private const OBJECT = '#5c5c5c';
    private const WARN_FILL = '#fadad7';
    private const WARN_BORDER = '#d6453e';
    private const FUNDA_GRID_STEP = 20.0;
    private const FUNDA_GRID_LINE = '#e4e4e4';
    private const FUNDA_INK = '#111111';
    private const FONT = "'Open Sans', Arial, Helvetica, sans-serif";
    private const FOOTER_TEXT = 'Indicative measurements, NEN2580-inspired, not certified. No rights can be derived from this plan.';

    private const FALLBACK_FILLS = ['#ffe5d0', '#e6f4c8', '#e1f5ff', '#f0e7f7', '#e0f4f0'];

    private static function roomHeadingDeg(array $room): ?float
    {
        $heading = $room['heading_deg'] ?? null;
        if (!is_int($heading) && !is_float($heading)) {
            return null;
        }
        $heading = (float) $heading;
        return is_finite($heading) ? $heading : null;
    }

    private static function roomTypeValue(array $room): ?string
    {
        $roomType = $room['room_type'] ?? null;
        if ($roomType === null) {
            return null;
        }
        return $roomType['confirmed'] ?? $roomType['guess'] ?? null;
    }

    private function roomFill(array $room, int $fallbackIndex): string
    {
        if ($this->planStyle->isFunda) {
            return FloorPlanPalette::fundaFillFor(self::roomTypeValue($room), (string) ($room['room_id'] ?? ''));
        }
        if ($this->planStyle->roomFill === 'white') {
            return '#ffffff';
        }
        $fill = FloorPlanPalette::roomFillFor(self::roomTypeValue($room));
        return $fill ?? self::FALLBACK_FILLS[$fallbackIndex % count(self::FALLBACK_FILLS)];
    }

    private function doorColorHex(): string
    {
        return sprintf('#%02x%02x%02x', $this->planStyle->doorColor[0], $this->planStyle->doorColor[1], $this->planStyle->doorColor[2]);
    }

    private function titleBlockSvg(int $width, int $y): string
    {
        $title = $this->resolvedTitle;
        if ($title === null || $title === '') {
            return '';
        }
        return '<text x="' . (int) ($width / 2) . '" y="' . $y . '" font-family="' . self::FONT . '" font-size="15" font-weight="600" fill="#111111" text-anchor="middle">'
            . $this->esc($title) . '</text>';
    }

    private function displayLabel(array $room): string
    {
        return RoomType::displayLabelForRoom($room);
    }

    private function esc(string $s): string
    {
        return htmlspecialchars($s, ENT_QUOTES | ENT_XML1, 'UTF-8');
    }

    private FloorPlanStyle $planStyle;
    private ?string $resolvedTitle = null;
    private ?string $fundaFloorName = null;
    private string $fundaPlaceLine = '';

    public function __construct()
    {
        $this->planStyle = FloorPlanStyle::from('default');
    }

    public function render(array $floorPlan, string $layout = 'auto', ?string $roomId = null, string $unit = UnitFormatter::METRIC, ?string $label = null, FloorPlanStyle|string|null $style = null): string
    {
        $this->planStyle = $style instanceof FloorPlanStyle ? $style : FloorPlanStyle::from($style ?? 'default');
        $this->resolvedTitle = $this->planStyle->resolvedTitle($floorPlan);
        $this->fundaFloorName = self::singleFloorName($floorPlan['rooms'] ?? []);
        $this->fundaPlaceLine = implode(" \u{00B7} ", array_values(array_filter([
            trim((string) ($floorPlan['property_id'] ?? '')),
            trim((string) ($floorPlan['unit_id'] ?? '')),
        ], static fn (string $part): bool => $part !== '')));
        $rooms = $floorPlan['rooms'];
        $notes = $floorPlan['notes'] ?? [];
        if ($roomId !== null) {
            $rooms = array_values(array_filter($rooms, static fn (array $room) => $room['room_id'] === $roomId));
            if ($rooms === []) {
                throw new \InvalidArgumentException("No room with room_id '{$roomId}' in this floor plan.");
            }
        }
        if ($rooms === []) {
            throw new \InvalidArgumentException('Cannot render a floor plan sheet with zero rooms.');
        }
        foreach ($rooms as $room) {
            if (!isset($room['outline_m'], $room['bounding_dimensions_m']['width_m'], $room['bounding_dimensions_m']['length_m'])) {
                throw new \InvalidArgumentException("Cannot render a floor plan sheet: room '{$room['label']}' is missing outline_m/bounding_dimensions_m.");
            }
        }

        if ($layout !== 'tiles' && $roomId === null) {
            $groups = FloorGroups::split($rooms);
            if (count($groups) > 1) {
                return $this->renderGroups($floorPlan, $groups, $layout, $unit, $label, $style);
            }
        }

        $isFused = $layout !== 'tiles' && $roomId === null && count($rooms) > 1 && array_reduce(
            $rooms,
            fn (bool $carry, array $room) => $carry && isset($room['structure_origin_m']),
            true
        );

        return $isFused
            ? $this->renderFused($rooms, $unit, $label, $notes)
            : $this->renderTiles($rooms, $unit, $label, $notes);
    }

    private static function singleFloorName(array $rooms): ?string
    {
        $floors = [];
        foreach ($rooms as $room) {
            $floor = $room['floor'] ?? null;
            if (is_string($floor) && trim($floor) !== '') {
                $floors[trim($floor)] = true;
            }
        }
        return count($floors) === 1 ? (string) array_key_first($floors) : null;
    }

    private static function fundaArea(float $m2, string $unit): string
    {
        return $unit === UnitFormatter::IMPERIAL
            ? ExportLanguage::number($m2 * 10.7639104167, 0) . ' sq ft'
            : ExportLanguage::number($m2, 1) . " m\u{00B2}";
    }

    private function fundaTitleBlockSvg(int $width, int $y, float $totalAreaM2, string $unit): string
    {
        $title = $this->resolvedTitle;
        $explicitTitle = trim((string) $this->planStyle->titleLine);
        $heading = $this->fundaFloorName ?? (($title === null || $title === '') ? ExportLanguage::t('Floor plan') : $title);
        $parts = [];
        if ($this->fundaFloorName !== null) {
            $placeLine = $explicitTitle !== '' ? $explicitTitle : $this->fundaPlaceLine;
            if ($placeLine !== '') {
                $parts[] = $placeLine;
            }
        }
        $parts[] = ExportLanguage::t('Total floor area %s (indicative)', self::fundaArea($totalAreaM2, $unit));
        $x = (int) ($width / 2);
        return '<text x="' . $x . '" y="' . $y . '" font-size="20" font-weight="700" fill="' . self::FUNDA_INK . '" text-anchor="middle">' . $this->esc($heading) . '</text>'
            . '<text x="' . $x . '" y="' . ($y + 20) . '" font-size="11" fill="' . self::FUNDA_INK . '" text-anchor="middle">' . $this->esc(implode("  \u{00B7}  ", $parts)) . '</text>';
    }

    private function areaCentroidM(array $outlineM): array
    {
        $n = count($outlineM);
        $twiceArea = 0.0;
        $cx = 0.0;
        $cz = 0.0;
        for ($i = 0; $i < $n; $i++) {
            [$x0, $z0] = $outlineM[$i];
            [$x1, $z1] = $outlineM[($i + 1) % $n];
            $cross = $x0 * $z1 - $x1 * $z0;
            $twiceArea += $cross;
            $cx += ($x0 + $x1) * $cross;
            $cz += ($z0 + $z1) * $cross;
        }
        if (abs($twiceArea) < 1e-9) {
            return $this->centroidM($outlineM);
        }
        return [$cx / (3 * $twiceArea), $cz / (3 * $twiceArea)];
    }

    private function fundaRoomLabelSvg(array $room, float $x, float $y, string $unit, float $maxWidthPx, float $maxHeightPx = INF): string
    {
        $small = ((float) ($room['floor_area_m2'] ?? 0)) < 4.0;
        $areaSize = $small ? 10 : 12;
        $sizes = $small ? [11, 10, 9] : [16, 14, 12, 11, 10];
        $maxLines = RoomLabelFit::linesThatFit($maxHeightPx, $sizes[0] * 1.15, $areaSize + 3);
        $fit = RoomLabelFit::fit(RoomType::planName($room), $maxWidthPx, $sizes, RoomLabelFit::estimatedWidth(...), "\u{2026}", $maxLines);
        $size = $fit['size'];
        $areaText = self::fundaArea((float) ($room['floor_area_m2'] ?? 0), $unit);
        $lineHeight = $size * 1.15;
        $firstY = $y + $size * 0.35 - (count($fit['lines']) - 1) * $lineHeight / 2;
        $out = '';
        foreach ($fit['lines'] as $i => $line) {
            $out .= '<text x="' . $this->num($x) . '" y="' . $this->num($firstY + $i * $lineHeight) . '" font-size="' . $size . '" font-weight="700" fill="' . self::FUNDA_INK . '" text-anchor="middle">' . $this->esc($line) . '</text>';
        }
        $lastY = $firstY + (count($fit['lines']) - 1) * $lineHeight;
        return $out . '<text x="' . $this->num($x) . '" y="' . $this->num($lastY + $areaSize + 3) . '" font-size="' . $areaSize . '" fill="' . self::FUNDA_INK . '" text-anchor="middle">' . $this->esc($areaText) . '</text>';
    }

    private function roomLabelSvg(string $name, float $x, float $y, float $maxWidthPx, float $maxHeightPx = INF): string
    {
        $fit = RoomLabelFit::fit($name, $maxWidthPx, [12, 11, 10, 9], RoomLabelFit::estimatedWidth(...), "\u{2026}", RoomLabelFit::linesThatFit($maxHeightPx, 12 * 1.15, 0));
        $lineHeight = $fit['size'] * 1.15;
        $firstY = $y - (count($fit['lines']) - 1) * $lineHeight / 2;
        $out = '';
        foreach ($fit['lines'] as $i => $line) {
            $out .= '<text x="' . $this->num($x) . '" y="' . $this->num($firstY + $i * $lineHeight) . '" font-size="' . $fit['size'] . '" font-weight="600" fill="' . self::TEXT . '" text-anchor="middle">' . $this->esc($line) . '</text>';
        }
        return $out;
    }

    private function defs(): string
    {
        $gridStep = $this->planStyle->isFunda ? self::FUNDA_GRID_STEP : self::GRID_STEP;
        $gridLine = $this->planStyle->isFunda ? self::FUNDA_GRID_LINE : self::GRID_LINE;
        $gridWidth = $this->planStyle->isFunda ? '0.6' : '1';
        $wallShadow = $this->planStyle->isFunda
            ? '<filter id="wall-shadow" x="-5%" y="-5%" width="115%" height="115%"><feDropShadow dx="1" dy="2" stdDeviation="1.5" flood-color="#000000" flood-opacity="0.25"/></filter>'
            : '';
        return <<<SVG
<defs>
  <pattern id="grid" width="{$this->num($gridStep)}" height="{$this->num($gridStep)}" patternUnits="userSpaceOnUse">
    <path d="M {$this->num($gridStep)} 0 L 0 0 0 {$this->num($gridStep)}" fill="none" stroke="{$this->esc($gridLine)}" stroke-width="{$gridWidth}"/>
  </pattern>
  {$wallShadow}
  <marker id="ar-s" markerWidth="7" markerHeight="7" refX="0.5" refY="3.5" orient="auto">
    <path d="M 7 0.6 L 0.5 3.5 L 7 6.4 Z" fill="{$this->esc(self::TEXT)}"/>
  </marker>
  <marker id="ar-e" markerWidth="7" markerHeight="7" refX="6.5" refY="3.5" orient="auto">
    <path d="M 0 0.6 L 6.5 3.5 L 0 6.4 Z" fill="{$this->esc(self::TEXT)}"/>
  </marker>
</defs>
SVG;
    }

    private function num(float $n): string
    {
        return rtrim(rtrim(sprintf('%.2f', $n), '0'), '.') ?: '0';
    }

    private function renderGroups(array $floorPlan, array $groups, string $layout, string $unit, ?string $label, FloorPlanStyle|string|null $style): string
    {
        $headings = FloorGroups::headings($groups);
        $bandHeight = 40;
        $body = '';
        $width = 0;
        $y = 8;
        foreach ($groups as $index => $group) {
            $svg = (new self())->render([...$floorPlan, 'rooms' => $group['rooms']], $layout, null, $unit, $label, $style);
            if (preg_match('/viewBox="0 0 (\d+) (\d+)"/', $svg, $size) !== 1) {
                throw new \RuntimeException('Could not compose the per-floor plan drawings.');
            }
            $blockWidth = (int) $size[1];
            $blockHeight = (int) $size[2];
            $suffix = '-s' . ($index + 1);
            $svg = preg_replace('/\bid="([^"]+)"/', 'id="$1' . $suffix . '"', $svg);
            $svg = preg_replace('/url\(#([^)]+)\)/', 'url(#$1' . $suffix . ')', $svg);
            $svg = preg_replace('/href="#([^"]+)"/', 'href="#$1' . $suffix . '"', $svg);
            $nested = preg_replace('/width="100%" height="100%"/', 'x="0" y="' . ($y + $bandHeight) . '" width="' . $blockWidth . '" height="' . $blockHeight . '"', $svg, 1);
            $body .= '<text x="' . self::MARGIN . '" y="' . ($y + 26) . '" font-size="16" font-weight="700" fill="' . self::TEXT . '">' . $this->esc($headings[$index]) . '</text>';
            $body .= $nested;
            $width = max($width, $blockWidth);
            $y += $bandHeight + $blockHeight;
        }

        return $this->wrapSvg($width, $y, $body);
    }

    private function wrapSvg(int $width, int $height, string $body): string
    {
        $canvas = $this->planStyle->isFunda ? '#ffffff' : self::CANVAS;
        return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' . $width . ' ' . $height . '" '
            . 'preserveAspectRatio="xMidYMid meet" width="100%" height="100%" font-family="' . self::FONT . '">'
            . '<rect x="0" y="0" width="' . $width . '" height="' . $height . '" fill="' . $canvas . '"/>'
            . $this->defs()
            . ($this->planStyle->isFunda ? '<rect x="0" y="0" width="' . $width . '" height="' . $height . '" fill="url(#grid)"/>' : '')
            . $body
            . '</svg>';
    }

    private function headerSvg(string $title, array $subLines, int $width): string
    {
        $out = '<g id="header" fill="' . self::TEXT . '">';
        $out .= '<text x="' . self::MARGIN . '" y="22" font-size="16" font-weight="600">' . $this->esc($title) . '</text>';
        $y = 40;
        $out .= '<g fill="' . self::SUBTEXT . '" font-size="11">';
        foreach ($subLines as $line) {
            $out .= '<text x="' . self::MARGIN . '" y="' . $y . '">' . $this->esc($line) . '</text>';
            $y += 15;
        }
        $out .= '</g></g>';
        return $out;
    }

    private function footerSvg(int $width, int $y): string
    {
        return '<text x="' . (int) ($width / 2) . '" y="' . $y . '" font-size="9" fill="' . self::SUBTEXT . '" text-anchor="middle">'
            . $this->esc(ExportLanguage::t(self::FOOTER_TEXT)) . '</text>';
    }

    private function notesSvg(array $lines, int $x, int $y): string
    {
        if ($lines === []) {
            return '';
        }
        $out = '<g id="notes" fill="' . self::TEXT . '" font-size="11">';
        foreach ($lines as $line) {
            $out .= '<text x="' . $x . '" y="' . $y . '" xml:space="preserve">' . $this->esc($line) . '</text>';
            $y += self::NOTE_LINE_HEIGHT;
        }
        $out .= '</g>';
        return $out;
    }

    private function buildNotesLines(array $rooms, array $notes): array
    {
        if ($notes === []) {
            return [];
        }
        $byRoom = [];
        $unitNotes = [];
        foreach ($notes as $note) {
            $roomId = $note['room_id'] ?? null;
            if ($roomId === null) {
                $unitNotes[] = $note;
            } else {
                $byRoom[$roomId][] = $note;
            }
        }

        $lines = [ExportLanguage::t('Notes:')];
        foreach ($rooms as $room) {
            foreach ($byRoom[$room['room_id']] ?? [] as $note) {
                foreach ($this->wrapTextLines($note['text'], 100) as $i => $wrapped) {
                    $lines[] = $i === 0 ? '  [' . RoomType::localizedLabel((string) $room['label']) . "] {$wrapped}" : '        ' . $wrapped;
                }
                $tags = is_array($note['tags'] ?? null) ? $note['tags'] : [];
                if ($tags !== []) {
                    $labels = array_map(
                        static fn (string $tagValue) => \VuuroScan\InspectionTag::labelFor($tagValue),
                        $tags
                    );
                    $lines[] = '        ' . ExportLanguage::t('tags:') . ' ' . implode(', ', $labels);
                }
            }
        }
        foreach ($unitNotes as $note) {
            foreach ($this->wrapTextLines($note['text'], 100) as $i => $wrapped) {
                $lines[] = $i === 0 ? '  [' . ExportLanguage::t('Whole unit') . "] {$wrapped}" : '        ' . $wrapped;
            }
            $tags = is_array($note['tags'] ?? null) ? $note['tags'] : [];
            if ($tags !== []) {
                $labels = array_map(
                    static fn (string $tagValue) => \VuuroScan\InspectionTag::labelFor($tagValue),
                    $tags
                );
                $lines[] = '        ' . ExportLanguage::t('tags:') . ' ' . implode(', ', $labels);
            }
        }
        return count($lines) > 1 ? $lines : [];
    }

    private function centroidM(array $outlineM): array
    {
        $n = count($outlineM);
        if ($n === 0) {
            return [0.0, 0.0];
        }
        return [array_sum(array_column($outlineM, 0)) / $n, array_sum(array_column($outlineM, 1)) / $n];
    }

    private function roomSummaryLines(array $rooms, string $unit): array
    {
        $lines = [ExportLanguage::t('Room summary:')];
        foreach ($rooms as $room) {
            $parts = [ExportLanguage::t('%s floor area', UnitFormatter::area($room['floor_area_m2'], $unit))];
            if (($room['headroom_area_m2'] ?? null) !== null) {
                $parts[] = ExportLanguage::t('%s with at least 1.5 m headroom', UnitFormatter::area((float) $room['headroom_area_m2'], $unit));
            }
            $parts[] = ExportLanguage::t('%s perimeter', UnitFormatter::length($room['perimeter_m'], $unit));
            if (($room['height_m'] ?? null) !== null) {
                $parts[] = ExportLanguage::t('%s height', UnitFormatter::length($room['height_m'], $unit));
            }
            if (($room['volume_m3_indicative'] ?? null) !== null) {
                $parts[] = ExportLanguage::t('%s indicative', UnitFormatter::volume($room['volume_m3_indicative'], $unit));
            }
            $parts[] = ExportLanguage::t('scan accuracy %s', ExportLanguage::t((string) $room['confidence']));
            $lines[] = "  [{$this->displayLabel($room)}] " . implode(' · ', $parts);
        }
        return $lines;
    }

    private function wrapTextLines(string $text, int $maxChars): array
    {
        return TextWrap::lines($text, $maxChars);
    }

    private function roomTypeLegendSvg(array $rooms, int $x, int $y): string
    {
        if (!$this->planStyle->showRoomTypeLegend) {
            return '';
        }
        if (count($rooms) < 2) {
            return '';
        }
        $typesPresent = [];
        foreach ($rooms as $room) {
            $type = self::roomTypeValue($room);
            if ($type !== null && !in_array($type, $typesPresent, true)) {
                $typesPresent[] = $type;
            }
        }
        if ($typesPresent === []) {
            return '';
        }
        $out = '<g id="legend" font-size="10">';
        foreach ($typesPresent as $type) {
            $fill = FloorPlanPalette::roomFillFor($type) ?? self::FALLBACK_FILLS[0];
            $labelText = RoomType::labelFor($type);
            $out .= '<rect x="' . $x . '" y="' . ($y - 9) . '" width="12" height="12" fill="' . $fill . '" stroke="' . self::WALL . '" stroke-width="0.75"/>';
            $out .= '<text x="' . ($x + 17) . '" y="' . $y . '" fill="' . self::TEXT . '">' . $this->esc($labelText) . '</text>';
            $x += 22 + (int) (strlen($labelText) * 6) + 14;
        }
        $out .= '</g>';
        return $out;
    }

    private function nearestWallOrientation(array $outlineM, float $x, float $z, float $centroidX, float $centroidZ): array
    {
        $n = count($outlineM);
        $bestDist = INF;
        $wallDx = 1.0;
        $wallDz = 0.0;
        $bestEdgeIndex = 0;
        for ($i = 0; $i < $n; $i++) {
            [$ax, $az] = $outlineM[$i];
            [$bx, $bz] = $outlineM[($i + 1) % $n];
            $edgeDx = $bx - $ax;
            $edgeDz = $bz - $az;
            $lengthSq = $edgeDx ** 2 + $edgeDz ** 2;
            if ($lengthSq < 1e-9) {
                continue;
            }
            $t = max(0.0, min(1.0, (($x - $ax) * $edgeDx + ($z - $az) * $edgeDz) / $lengthSq));
            $projX = $ax + $t * $edgeDx;
            $projZ = $az + $t * $edgeDz;
            $dist = sqrt(($x - $projX) ** 2 + ($z - $projZ) ** 2);
            if ($dist < $bestDist) {
                $bestDist = $dist;
                $edgeLength = sqrt($lengthSq);
                $wallDx = $edgeDx / $edgeLength;
                $wallDz = $edgeDz / $edgeLength;
                $bestEdgeIndex = $i;
            }
        }
        $normalDx = -$wallDz;
        $normalDz = $wallDx;
        $towardCentroidX = $centroidX - $x;
        $towardCentroidZ = $centroidZ - $z;
        if ($normalDx * $towardCentroidX + $normalDz * $towardCentroidZ < 0) {
            $normalDx = -$normalDx;
            $normalDz = -$normalDz;
        }
        return [$wallDx, $wallDz, $normalDx, $normalDz, $bestEdgeIndex, $bestDist];
    }

    private function edgeThicknessM(array $roomEdgeTiers, int $edgeIndex): float
    {
        return FloorPlanPalette::wallThicknessM($this->planStyle->isFunda, isset($roomEdgeTiers[$edgeIndex]));
    }

    private function insetTowardCentroid(float $x, float $z, float $centroidX, float $centroidZ, float $insetM): array
    {
        $dx = $centroidX - $x;
        $dz = $centroidZ - $z;
        $dist = sqrt($dx ** 2 + $dz ** 2);
        if ($dist < 0.001) {
            return [$x, $z];
        }
        return [$x + ($dx / $dist) * $insetM, $z + ($dz / $dist) * $insetM];
    }

    private function polygonPointsSvg(array $outlineM, array $pose, callable $toPx): string
    {
        $pts = [];
        foreach ($outlineM as [$mx, $mz]) {
            [$wx, $wz] = RoomFusionSolver::transformPoint($pose, $mx, $mz);
            [$px, $py] = $toPx($wx, $wz);
            $pts[] = $this->num($px) . ',' . $this->num($py);
        }
        return implode(' ', $pts);
    }

    private function roomFillSvg(array $outlineM, array $pose, callable $toPx, string $fill, ?string $roomId = null): string
    {
        $points = $this->polygonPointsSvg($outlineM, $pose, $toPx);
        $id = $roomId === null ? '' : ' data-room-id="' . $this->esc($roomId) . '"';
        return '<polygon class="room-fill" points="' . $points . '" fill="' . $fill . '"' . $id . '/>';
    }

    private function roomWallsSvg(array $outlineM, array $pose, callable $toPx, array $roomEdgeTiers): string
    {
        $n = count($outlineM);
        $out = '';
        $twiceArea = 0.0;
        for ($i = 0; $i < $n; $i++) {
            [$ax, $az] = $outlineM[$i];
            [$bx, $bz] = $outlineM[($i + 1) % $n];
            $twiceArea += $ax * $bz - $bx * $az;
        }
        $inward = $twiceArea >= 0 ? 1.0 : -1.0;
        for ($i = 0; $i < $n; $i++) {
            [$ax, $az] = $outlineM[$i];
            [$bx, $bz] = $outlineM[($i + 1) % $n];
            $dx = $bx - $ax;
            $dz = $bz - $az;
            $len = sqrt($dx ** 2 + $dz ** 2);
            if ($len < 1e-6) {
                continue;
            }
            if (FloorPlanPalette::isOpenEdge($roomEdgeTiers, $i)) {
                [$awx, $awz] = RoomFusionSolver::transformPoint($pose, $ax, $az);
                [$bwx, $bwz] = RoomFusionSolver::transformPoint($pose, $bx, $bz);
                [$apx, $apy] = $toPx($awx, $awz);
                [$bpx, $bpy] = $toPx($bwx, $bwz);
                $out .= '<line class="open-edge" x1="' . $this->num($apx) . '" y1="' . $this->num($apy) . '" x2="' . $this->num($bpx) . '" y2="' . $this->num($bpy) . '" stroke="#8a8a8a" stroke-width="1" stroke-dasharray="4,3"/>';
                continue;
            }
            $ux = $dx / $len;
            $uz = $dz / $len;
            $nx = -$uz * $inward;
            $nz = $ux * $inward;
            $half = $this->edgeThicknessM($roomEdgeTiers, $i) / 2;
            $seamGap = $roomEdgeTiers[$i] ?? null;
            $outer = is_float($seamGap) ? max($half, $seamGap / 2 + self::SEAM_OVERLAP_M) : $half;

            $eax = $ax - $ux * $half;
            $eaz = $az - $uz * $half;
            $ebx = $bx + $ux * $half;
            $ebz = $bz + $uz * $half;
            $corners = [
                [$eax - $nx * $outer, $eaz - $nz * $outer],
                [$ebx - $nx * $outer, $ebz - $nz * $outer],
                [$ebx + $nx * $half, $ebz + $nz * $half],
                [$eax + $nx * $half, $eaz + $nz * $half],
            ];
            $pts = [];
            foreach ($corners as [$cx, $cz]) {
                [$wx, $wz] = RoomFusionSolver::transformPoint($pose, $cx, $cz);
                [$px, $py] = $toPx($wx, $wz);
                $pts[] = $this->num($px) . ',' . $this->num($py);
            }
            $out .= '<polygon points="' . implode(' ', $pts) . '" fill="' . self::WALL . '"/>';
        }
        return $out === '' ? '' : '<g>' . $out . '</g>';
    }

    private function wallLengthLabelsSvg(array $outlineM, array $pose, callable $toPx, string $unit, array $roomEdgeTiers): string
    {
        $n = count($outlineM);
        if ($n === 0) {
            return '';
        }
        $centroidX = array_sum(array_column($outlineM, 0)) / $n;
        $centroidZ = array_sum(array_column($outlineM, 1)) / $n;
        $out = '<g font-size="9" fill="' . self::SUBTEXT . '" text-anchor="middle">';
        foreach (DimensionRuns::straightWalls($outlineM, $roomEdgeTiers) as $wall) {
            [$ax, $az] = $wall['a'];
            [$bx, $bz] = $wall['b'];
            $lengthM = $wall['length'];
            $midX = ($ax + $bx) / 2;
            $midZ = ($az + $bz) / 2;
            [$midX, $midZ] = $this->insetTowardCentroid($midX, $midZ, $centroidX, $centroidZ, -0.4);
            [$wx, $wz] = RoomFusionSolver::transformPoint($pose, $midX, $midZ);
            [$px, $py] = $toPx($wx, $wz);
            $out .= '<text x="' . $this->num($px) . '" y="' . $this->num($py) . '">' . $this->esc(UnitFormatter::length($lengthM, $unit)) . '</text>';
        }
        $out .= '</g>';
        return $out;
    }

    private function jambSquaresSvg(array $pose, callable $toPx, float $mx, float $mz, float $wallDx, float $wallDz, float $half): string
    {
        $jamb = 3;
        $out = '';
        foreach ([-1, 1] as $side) {
            $jx = $mx + $wallDx * $side * $half;
            $jz = $mz + $wallDz * $side * $half;
            [$jwx, $jwz] = RoomFusionSolver::transformPoint($pose, $jx, $jz);
            [$jpx, $jpy] = $toPx($jwx, $jwz);
            $out .= '<rect x="' . $this->num($jpx - $jamb / 2) . '" y="' . $this->num($jpy - $jamb / 2) . '" width="' . $jamb . '" height="' . $jamb . '" fill="' . self::WALL . '"/>';
        }
        return $out;
    }

    private static function openingWidthM(array $opening): float
    {
        $category = $opening['category'] ?? 'opening';
        $measured = $opening['width_m'] ?? null;
        if (is_int($measured) || is_float($measured)) {
            $measured = (float) $measured;
            return $category === 'door' ? max(0.6, min(1.2, $measured)) : $measured;
        }
        return match ($category) {
            'door' => self::DOOR_LEAF_M,
            'window' => self::WINDOW_WIDTH_M,
            default => self::OPENING_WIDTH_M,
        };
    }

    private function openingsSvg(array $room, array $pose, callable $toPx, array $roomEdgeTiers): string
    {
        $outline = $room['outline_m'] ?? [];
        $n = count($outline);
        $centroidX = $n > 0 ? array_sum(array_column($outline, 0)) / $n : 0.0;
        $centroidZ = $n > 0 ? array_sum(array_column($outline, 1)) / $n : 0.0;

        $out = '<g class="openings">';
        foreach ($room['openings'] ?? [] as $opening) {
            [$mx, $mz] = $opening['position_m'];
            $category = $opening['category'];
            [$wallDx, $wallDz, $normalDx, $normalDz, $edgeIndex, $wallDistance] = $this->nearestWallOrientation($outline, $mx, $mz, $centroidX, $centroidZ);
            if ($n >= 3 && $wallDistance > self::MAX_OPENING_WALL_DISTANCE_M) {
                continue;
            }
            if (isset($outline[$edgeIndex])) {
                [$edgeAx, $edgeAz] = $outline[$edgeIndex];
                $along = ($mx - $edgeAx) * $wallDx + ($mz - $edgeAz) * $wallDz;
                $mx = $edgeAx + $wallDx * $along;
                $mz = $edgeAz + $wallDz * $along;
            }
            $wallHalfM = $this->edgeThicknessM($roomEdgeTiers, $edgeIndex) / 2;
            $seamGap = $roomEdgeTiers[$edgeIndex] ?? null;
            $outerHalfM = is_float($seamGap) ? $wallHalfM + $seamGap + self::SEAM_OVERLAP_M : $wallHalfM;

            $widthM = self::openingWidthM($opening);
            $half = $widthM / 2;
            $corner = static fn (float $alongSign, float $acrossSign): array => [
                $mx + $wallDx * $alongSign * $half + $normalDx * $acrossSign * ($acrossSign > 0 ? $wallHalfM : $outerHalfM),
                $mz + $wallDz * $alongSign * $half + $normalDz * $acrossSign * ($acrossSign > 0 ? $wallHalfM : $outerHalfM),
            ];
            $corners = [$corner(-1, -1), $corner(1, -1), $corner(1, 1), $corner(-1, 1)];
            $pts = [];
            foreach ($corners as [$cx, $cz]) {
                [$wx, $wz] = RoomFusionSolver::transformPoint($pose, $cx, $cz);
                [$px, $py] = $toPx($wx, $wz);
                $pts[] = $this->num($px) . ',' . $this->num($py);
            }
            $out .= '<polygon class="opening-punch" data-opening-id="' . $this->esc((string) ($opening['opening_id'] ?? '')) . '" data-category="' . $this->esc($category) . '" points="' . implode(' ', $pts) . '" fill="' . self::OPENING_FILL . '"/>';

            if ($category === 'door') {
                $hingeX = $mx - $wallDx * $half;
                $hingeZ = $mz - $wallDz * $half;
                $tipX = $hingeX + $wallDx * $widthM;
                $tipZ = $hingeZ + $wallDz * $widthM;
                $swingX = $hingeX + $normalDx * $widthM;
                $swingZ = $hingeZ + $normalDz * $widthM;
                [$hingeWx, $hingeWz] = RoomFusionSolver::transformPoint($pose, $hingeX, $hingeZ);
                [$hingePx, $hingePy] = $toPx($hingeWx, $hingeWz);
                [$tipWx, $tipWz] = RoomFusionSolver::transformPoint($pose, $tipX, $tipZ);
                [$tipPx, $tipPy] = $toPx($tipWx, $tipWz);
                [$swingWx, $swingWz] = RoomFusionSolver::transformPoint($pose, $swingX, $swingZ);
                [$swingPx, $swingPy] = $toPx($swingWx, $swingWz);
                $radiusPx = $widthM * self::PX_PER_M;
                $cross = ($tipX - $hingeX) * ($swingZ - $hingeZ) - ($tipZ - $hingeZ) * ($swingX - $hingeX);
                $sweep = $cross > 0 ? 1 : 0;
                $out .= '<g fill="none" stroke="' . $this->doorColorHex() . '" stroke-width="1.2">'
                    . '<line x1="' . $this->num($hingePx) . '" y1="' . $this->num($hingePy) . '" x2="' . $this->num($swingPx) . '" y2="' . $this->num($swingPy) . '"/>'
                    . '<path d="M ' . $this->num($tipPx) . ' ' . $this->num($tipPy) . ' A ' . $this->num($radiusPx) . ' ' . $this->num($radiusPx) . ' 0 0 ' . $sweep . ' ' . $this->num($swingPx) . ' ' . $this->num($swingPy) . '"/>'
                    . '</g>';
                $out .= $this->jambSquaresSvg($pose, $toPx, $mx, $mz, $wallDx, $wallDz, $half);
            } elseif ($category === 'window' && $this->planStyle->isFunda) {
                [$aWx, $aWz] = RoomFusionSolver::transformPoint($pose, $mx - $wallDx * $half, $mz - $wallDz * $half);
                [$aPx, $aPy] = $toPx($aWx, $aWz);
                [$bWx, $bWz] = RoomFusionSolver::transformPoint($pose, $mx + $wallDx * $half, $mz + $wallDz * $half);
                [$bPx, $bPy] = $toPx($bWx, $bWz);
                $out .= '<line x1="' . $this->num($aPx) . '" y1="' . $this->num($aPy) . '" x2="' . $this->num($bPx) . '" y2="' . $this->num($bPy) . '" stroke="' . self::WALL . '" stroke-width="1.5"/>';
            } elseif ($category === 'window') {
                $endAX = $mx - $wallDx * $half;
                $endAZ = $mz - $wallDz * $half;
                $endBX = $mx + $wallDx * $half;
                $endBZ = $mz + $wallDz * $half;
                [$aWx, $aWz] = RoomFusionSolver::transformPoint($pose, $endAX, $endAZ);
                [$aPx, $aPy] = $toPx($aWx, $aWz);
                [$bWx, $bWz] = RoomFusionSolver::transformPoint($pose, $endBX, $endBZ);
                [$bPx, $bPy] = $toPx($bWx, $bWz);
                $tickLenPx = $wallHalfM * self::PX_PER_M;
                $out .= '<g stroke="' . self::WINDOW_COLOR . '" stroke-width="1">'
                    . '<line x1="' . $this->num($aPx) . '" y1="' . $this->num($aPy) . '" x2="' . $this->num($bPx) . '" y2="' . $this->num($bPy) . '"/>';
                foreach ([[$aPx, $aPy], [$bPx, $bPy]] as [$ex, $ey]) {
                    $out .= '<line x1="' . $this->num($ex - $normalDx * $tickLenPx) . '" y1="' . $this->num($ey - $normalDz * $tickLenPx) . '" x2="' . $this->num($ex + $normalDx * $tickLenPx) . '" y2="' . $this->num($ey + $normalDz * $tickLenPx) . '"/>';
                }
                $out .= '</g>';
            } else {
                $out .= $this->jambSquaresSvg($pose, $toPx, $mx, $mz, $wallDx, $wallDz, $half);
            }
        }
        $out .= '</g>';
        return $out;
    }

    private function walkPathSvg(array $room, array $pose, callable $toPx): string
    {
        if (!$this->planStyle->showWalkPath) {
            return '';
        }
        $points = $room['walk_path_m'] ?? [];
        if (count($points) < 2) {
            return '';
        }
        $pts = [];
        foreach ($points as [$mx, $mz]) {
            [$wx, $wz] = RoomFusionSolver::transformPoint($pose, $mx, $mz);
            [$px, $py] = $toPx($wx, $wz);
            $pts[] = $this->num($px) . ',' . $this->num($py);
        }
        return '<polyline points="' . implode(' ', $pts) . '" fill="none" stroke="' . self::WALK_PATH . '" stroke-width="1.5" stroke-dasharray="6,5"/>';
    }

    private function dimensionChainBreakpoints(array $rooms, array $poses, int $axis): array
    {
        $values = [];
        foreach ($rooms as $i => $room) {
            $pose = $poses[$i];
            $min = INF;
            $max = -INF;
            foreach ($room['outline_m'] as [$mx, $mz]) {
                [$wx, $wz] = RoomFusionSolver::transformPoint($pose, $mx, $mz);
                $v = $axis === 0 ? $wx : $wz;
                $min = min($min, $v);
                $max = max($max, $v);
            }
            $values[] = $min;
            $values[] = $max;
        }
        sort($values);
        $breakpoints = [];
        foreach ($values as $v) {
            if ($breakpoints === [] || $v - end($breakpoints) > self::WALL_GAP_MERGE_M) {
                $breakpoints[] = $v;
            }
        }
        return $breakpoints;
    }

    private function horizontalDimensionChainSvg(array $breakpoints, float $y, callable $toPx, string $unit, bool $labelBelow = false): string
    {
        $out = '<g stroke="' . self::TEXT . '" stroke-width="0.9" fill="none">';
        $text = '';
        for ($i = 0; $i < count($breakpoints) - 1; $i++) {
            $spanM = $breakpoints[$i + 1] - $breakpoints[$i];
            if ($spanM < 0.1) {
                continue;
            }
            [$x1] = $toPx($breakpoints[$i], 0.0);
            [$x2] = $toPx($breakpoints[$i + 1], 0.0);
            $out .= '<line x1="' . $this->num($x1) . '" y1="' . $this->num($y) . '" x2="' . $this->num($x2) . '" y2="' . $this->num($y) . '" marker-start="url(#ar-s)" marker-end="url(#ar-e)"/>'
                . ($this->planStyle->isFunda ? '' : '<line x1="' . $this->num($x1) . '" y1="' . $this->num($y - 5) . '" x2="' . $this->num($x1) . '" y2="' . $this->num($y + 5) . '"/>'
                . '<line x1="' . $this->num($x2) . '" y1="' . $this->num($y - 5) . '" x2="' . $this->num($x2) . '" y2="' . $this->num($y + 5) . '"/>');
            $text .= '<text x="' . $this->num(($x1 + $x2) / 2) . '" y="' . $this->num($labelBelow ? $y + 14 : $y - 6) . '" font-size="10" fill="' . self::TEXT . '" text-anchor="middle">' . $this->esc(UnitFormatter::length($spanM, $unit)) . '</text>';
        }
        $out .= '</g>' . $text;
        return $out;
    }

    private function verticalDimensionChainSvg(array $breakpoints, float $x, callable $toPx, string $unit, bool $labelRight = false): string
    {
        $out = '<g stroke="' . self::TEXT . '" stroke-width="0.9" fill="none">';
        $text = '';
        for ($i = 0; $i < count($breakpoints) - 1; $i++) {
            $spanM = $breakpoints[$i + 1] - $breakpoints[$i];
            if ($spanM < 0.1) {
                continue;
            }
            [, $y1] = $toPx(0.0, $breakpoints[$i]);
            [, $y2] = $toPx(0.0, $breakpoints[$i + 1]);
            $out .= '<line x1="' . $this->num($x) . '" y1="' . $this->num($y1) . '" x2="' . $this->num($x) . '" y2="' . $this->num($y2) . '" marker-start="url(#ar-s)" marker-end="url(#ar-e)"/>'
                . ($this->planStyle->isFunda ? '' : '<line x1="' . $this->num($x - 5) . '" y1="' . $this->num($y1) . '" x2="' . $this->num($x + 5) . '" y2="' . $this->num($y1) . '"/>'
                . '<line x1="' . $this->num($x - 5) . '" y1="' . $this->num($y2) . '" x2="' . $this->num($x + 5) . '" y2="' . $this->num($y2) . '"/>');
            $midY = ($y1 + $y2) / 2;
            $labelX = $labelRight ? $x + 14 : $x - 6;
            $text .= '<text x="' . $this->num($labelX) . '" y="' . $this->num($midY) . '" font-size="10" fill="' . self::TEXT . '" text-anchor="middle" transform="rotate(-90 ' . $this->num($labelX) . ' ' . $this->num($midY) . ')">' . $this->esc(UnitFormatter::length($spanM, $unit)) . '</text>';
        }
        $out .= '</g>' . $text;
        return $out;
    }

    private function compassArrowSvg(float $headingDeg, float $cx, float $cy): string
    {
        $rotation = fmod(720.0 - $headingDeg, 360.0);
        return '<g transform="translate(' . $this->num($cx) . ' ' . $this->num($cy) . ') rotate(' . $this->num($rotation) . ')">'
            . '<polygon points="0,-16 -5,4 5,4" fill="' . self::TEXT . '"/>'
            . '<line x1="0" y1="4" x2="0" y2="14" stroke="' . self::TEXT . '" stroke-width="1.5"/>'
            . '<text x="0" y="-20" font-size="10" font-weight="600" fill="' . self::TEXT . '" text-anchor="middle">N</text>'
            . '</g>';
    }

    private function localRectPolygon(array $pose, callable $toPx, float $cx, float $cz, float $halfW, float $halfD): string
    {
        $corners = [[$cx - $halfW, $cz - $halfD], [$cx + $halfW, $cz - $halfD], [$cx + $halfW, $cz + $halfD], [$cx - $halfW, $cz + $halfD]];
        $pts = [];
        foreach ($corners as [$lx, $lz]) {
            [$wx, $wz] = RoomFusionSolver::transformPoint($pose, $lx, $lz);
            [$px, $py] = $toPx($wx, $wz);
            $pts[] = $this->num($px) . ',' . $this->num($py);
        }
        return implode(' ', $pts);
    }

    private function objectIconSvg(array $pose, callable $toPx, string $category, float $mx, float $mz, float $halfW, float $halfD): ?string
    {
        $rotationDeg = rad2deg($pose['rotationRad']);
        [$cwx, $cwz] = RoomFusionSolver::transformPoint($pose, $mx, $mz);
        [$cx, $cy] = $toPx($cwx, $cwz);
        $bodyRect = fn (float $hw, float $hd, string $fill, string $stroke) => '<polygon points="' . $this->localRectPolygon($pose, $toPx, $mx, $mz, $hw, $hd) . '" fill="' . $fill . '" stroke="' . $stroke . '" stroke-width="0.9"/>';
        $ellipse = fn (float $rw, float $rd, string $fill, string $stroke) => '<ellipse cx="' . $this->num($cx) . '" cy="' . $this->num($cy) . '" rx="' . $this->num($rw * self::PX_PER_M) . '" ry="' . $this->num($rd * self::PX_PER_M) . '" fill="' . $fill . '" stroke="' . $stroke . '" stroke-width="0.9" transform="rotate(' . $this->num($rotationDeg) . ' ' . $this->num($cx) . ' ' . $this->num($cy) . ')"/>';

        $bodyRectAt = fn (float $ox, float $oz, float $hw, float $hd, string $fill, string $stroke) => '<polygon points="' . $this->localRectPolygon($pose, $toPx, $mx + $ox, $mz + $oz, $hw, $hd) . '" fill="' . $fill . '" stroke="' . $stroke . '" stroke-width="0.9"/>';

        return match ($category) {
            'sink' => $bodyRect($halfW, $halfD, FloorPlanPalette::FIXTURE_LIGHT, FloorPlanPalette::FIXTURE_LINE)
                . $ellipse(min($halfW, $halfD) * 0.6, min($halfW, $halfD) * 0.6, self::OPENING_FILL, FloorPlanPalette::FIXTURE_LINE),
            'toilet' => $bodyRect($halfW, $halfD, FloorPlanPalette::FIXTURE_LIGHT, FloorPlanPalette::FIXTURE_LINE)
                . $ellipse($halfW * 0.65, $halfD * 0.55, self::OPENING_FILL, FloorPlanPalette::FIXTURE_LINE),
            'bathtub' => $bodyRect($halfW, $halfD, self::OPENING_FILL, FloorPlanPalette::FIXTURE_LINE)
                . $bodyRect(max($halfW - 0.05, $halfW * 0.85), max($halfD - 0.05, $halfD * 0.85), FloorPlanPalette::FIXTURE_LIGHT, FloorPlanPalette::FIXTURE_LINE),
            'stove', 'oven' => $bodyRect($halfW, $halfD, FloorPlanPalette::FIXTURE_FILL, FloorPlanPalette::FIXTURE_LINE)
                . $bodyRectAt(-$halfW * 0.5, -$halfD * 0.5, $halfW * 0.28, $halfD * 0.28, FloorPlanPalette::FIXTURE_LIGHT, FloorPlanPalette::FIXTURE_LINE)
                . $bodyRectAt($halfW * 0.5, -$halfD * 0.5, $halfW * 0.28, $halfD * 0.28, FloorPlanPalette::FIXTURE_LIGHT, FloorPlanPalette::FIXTURE_LINE)
                . $bodyRectAt(-$halfW * 0.5, $halfD * 0.5, $halfW * 0.28, $halfD * 0.28, FloorPlanPalette::FIXTURE_LIGHT, FloorPlanPalette::FIXTURE_LINE)
                . $bodyRectAt($halfW * 0.5, $halfD * 0.5, $halfW * 0.28, $halfD * 0.28, FloorPlanPalette::FIXTURE_LIGHT, FloorPlanPalette::FIXTURE_LINE),
            'refrigerator', 'dishwasher', 'storage' => $bodyRect($halfW, $halfD, FloorPlanPalette::FIXTURE_FILL, FloorPlanPalette::FIXTURE_LINE)
                . $bodyRectAt(0, 0, $halfW * 0.85, $halfD * 0.15, FloorPlanPalette::FIXTURE_LINE, FloorPlanPalette::FIXTURE_LINE),
            'washerdryer', 'washer_dryer' => $bodyRect($halfW, $halfD, FloorPlanPalette::FIXTURE_FILL, FloorPlanPalette::FIXTURE_LINE)
                . $ellipse(min($halfW, $halfD) * 0.55, min($halfW, $halfD) * 0.55, FloorPlanPalette::FIXTURE_LIGHT, FloorPlanPalette::FIXTURE_LINE),
            'bed' => $bodyRect($halfW, $halfD, FloorPlanPalette::BED_FRAME_FILL, FloorPlanPalette::FIXTURE_LINE)
                . $bodyRectAt(0, $halfD * 0.60, $halfW * 0.95, $halfD * 0.38, self::OPENING_FILL, FloorPlanPalette::FIXTURE_LINE),
            'sofa' => $bodyRect($halfW, $halfD, FloorPlanPalette::FIXTURE_LIGHT, FloorPlanPalette::FIXTURE_LINE)
                . $bodyRectAt(0, -$halfD + $halfD * 0.15, $halfW * 0.95, $halfD * 0.22, FloorPlanPalette::FIXTURE_FILL, FloorPlanPalette::FIXTURE_LINE),
            'chair' => $bodyRect($halfW, $halfD, self::OPENING_FILL, FloorPlanPalette::FIXTURE_LINE)
                . $bodyRectAt(0, -$halfD + $halfD * 0.12, $halfW * 0.95, $halfD * 0.18, FloorPlanPalette::FIXTURE_FILL, FloorPlanPalette::FIXTURE_LINE),
            'table' => $bodyRect($halfW, $halfD, self::OPENING_FILL, FloorPlanPalette::FIXTURE_LINE)
                . $ellipse(min($halfW, $halfD) * 0.30, min($halfW, $halfD) * 0.30, FloorPlanPalette::FIXTURE_LIGHT, FloorPlanPalette::FIXTURE_LINE),
            'television' => $bodyRect($halfW, $halfD, FloorPlanPalette::HEARTH_FILL, FloorPlanPalette::FIXTURE_LINE)
                . $bodyRectAt(0, 0, $halfW * 0.85, max($halfD * 0.40, 0.02), self::OPENING_FILL, FloorPlanPalette::FIXTURE_LINE),
            'fireplace' => $bodyRect($halfW, $halfD, FloorPlanPalette::HEARTH_FILL, FloorPlanPalette::FIXTURE_LINE)
                . $bodyRectAt(0, $halfD * 0.5, $halfW * 0.7, $halfD * 0.25, FloorPlanPalette::FIXTURE_FILL, FloorPlanPalette::FIXTURE_LINE),
            'stairs' => $this->stairsIconSvg($pose, $toPx, $mx, $mz, $halfW, $halfD),
            default => null,
        };
    }

    private function stairsIconSvg(array $pose, callable $toPx, float $mx, float $mz, float $halfW, float $halfD): string
    {
        $out = '<polygon points="' . $this->localRectPolygon($pose, $toPx, $mx, $mz, $halfW, $halfD) . '" fill="' . self::OPENING_FILL . '" stroke="' . self::WALL . '" stroke-width="0.9"/>';
        $steps = 6;
        for ($s = 1; $s < $steps; $s++) {
            $lz = -$halfD + ($s / $steps) * (2 * $halfD);
            [$ax, $az] = RoomFusionSolver::transformPoint($pose, $mx - $halfW, $mz + $lz);
            [$bx, $bz] = RoomFusionSolver::transformPoint($pose, $mx + $halfW, $mz + $lz);
            [$apx, $apy] = $toPx($ax, $az);
            [$bpx, $bpy] = $toPx($bx, $bz);
            $out .= '<line x1="' . $this->num($apx) . '" y1="' . $this->num($apy) . '" x2="' . $this->num($bpx) . '" y2="' . $this->num($bpy) . '" stroke="' . self::WALL . '" stroke-width="0.9"/>';
        }
        return $out;
    }

    private function objectsSvg(array $room, array $pose, callable $toPx, string &$labels): string
    {
        if ($this->planStyle->furnitureCategories === []) {
            return '';
        }
        $out = '<g id="objects" stroke="' . self::OBJECT . '" fill="none" font-size="8">';
        $drawn = 0;
        foreach ($room['objects'] ?? [] as $object) {
            if (!empty($object['excluded'])) {
                continue;
            }
            if (!$this->planStyle->shouldDrawFurniture((string) ($object['category'] ?? ''))) {
                continue;
            }
            $drawn++;
            [$mx, $mz, $halfWidth, $halfDepth, $frameRad] = ObjectFootprint::fit($room, $object, FloorPlanPalette::wallThicknessM($this->planStyle->isFunda, false) / 2);
            $objectPose = ObjectFootprint::objectPose($pose, $mx, $mz, $frameRad);
            $category = strtolower((string) $object['category']);
            $icon = $this->objectIconSvg($objectPose, $toPx, $category, $mx, $mz, $halfWidth, $halfDepth);
            if ($icon !== null) {
                $out .= $icon;
                continue;
            }
            $pts = $this->localRectPolygon($objectPose, $toPx, $mx, $mz, $halfWidth, $halfDepth);
            $out .= '<polygon points="' . $pts . '" fill="none" stroke="' . self::OBJECT . '" stroke-width="0.9"/>';
            $labelText = isset($object['custom_name']) && is_string($object['custom_name']) && $object['custom_name'] !== ''
                ? $object['custom_name']
                : ExportLanguage::objectName((string) $object['category']);
            [$wx, $wz] = RoomFusionSolver::transformPoint($pose, $mx, $mz);
            [$labelX, $labelY] = $toPx($wx, $wz);
            $labels .= '<text x="' . $this->num($labelX - $halfWidth * self::PX_PER_M) . '" y="' . $this->num($labelY - $halfDepth * self::PX_PER_M - 3) . '" fill="' . self::SUBTEXT . '" stroke="none">' . $this->esc($labelText) . '</text>';
        }
        if ($drawn === 0) {
            return '';
        }
        $out .= '</g>';
        return $out;
    }

    private function tileGeometry(array $room, string $orientation = 'as_captured'): array
    {
        if ($orientation === 'longest_horizontal' && count($room['outline_m']) >= 2) {
            $rotation = TileOrientation::angleFor($room['outline_m']);
            $cosR = cos($rotation);
            $sinR = sin($rotation);
            $xs = [];
            $zs = [];
            foreach ($room['outline_m'] as [$mx, $mz]) {
                $xs[] = $mx * $cosR - $mz * $sinR;
                $zs[] = $mx * $sinR + $mz * $cosR;
            }
            $width = max($xs) - min($xs);
            $height = max($zs) - min($zs);
        } else {
            $width = $room['bounding_dimensions_m']['width_m'];
            $height = $room['bounding_dimensions_m']['length_m'];
        }
        $w = (int) round($width * self::PX_PER_M) + self::TILE_PADDING * 2;
        $h = (int) round($height * self::PX_PER_M) + self::TILE_PADDING * 2 + self::LABEL_HEIGHT;
        return ['width' => max($w, 160), 'height' => max($h, 160)];
    }

    private function renderTiles(array $rooms, string $unit, ?string $label, array $notes): string
    {
        $tiles = array_map(fn (array $room) => $this->tileGeometry($room, $this->planStyle->orientation), $rooms);
        $notesLines = $this->buildNotesLines($rooms, $notes);

        $tilesWidth = self::MARGIN * 2 + array_sum(array_column($tiles, 'width')) + self::TILE_GAP * (count($tiles) - 1);
        $canvasWidth = max($tilesWidth, 560);
        $tilesHeight = (int) max(array_column($tiles, 'height'));

        $totalAreaM2 = array_sum(array_column($rooms, 'floor_area_m2'));
        $subLines = [ExportLanguage::t('Room shapes accurate individually; rooms are not laid out relative to each other.')];
        if ($label !== null && $label !== '') {
            $subLines[] = $label;
        }
        $subLines[] = ExportLanguage::t('Total indicative area: %s across %d room(s)', UnitFormatter::area($totalAreaM2, $unit), count($rooms));

        $isFunda = $this->planStyle->isFunda;
        $headerHeight = $isFunda ? 24 : self::HEADER_HEIGHT + (count($subLines) - 1) * 15;
        $y = $headerHeight;
        $canvasHeight = $y + $tilesHeight + 20 + ($this->planStyle->showNotes ? count($notesLines) * self::NOTE_LINE_HEIGHT : 0) + ($isFunda ? 90 : 66);

        if ($canvasWidth > self::MAX_CANVAS_DIMENSION_PX || $canvasHeight > self::MAX_CANVAS_DIMENSION_PX) {
            throw new \InvalidArgumentException(sprintf(
                'Floor plan sheet would be %dx%d px, exceeding the %d px sanity bound. Refusing to render it.',
                $canvasWidth,
                $canvasHeight,
                self::MAX_CANVAS_DIMENSION_PX
            ));
        }

        $body = $isFunda ? '' : $this->headerSvg(ExportLanguage::t('Vuuro Scan: indicative per-room floor plan sheet'), $subLines, $canvasWidth);

        $x = self::MARGIN;
        foreach ($rooms as $i => $room) {
            $tile = $tiles[$i];
            $body .= '<g transform="translate(' . $x . ',' . $y . ')">' . $this->roomTileSvg($room, $tile, $unit, $i) . '</g>';
            $x += $tile['width'] + self::TILE_GAP;
        }

        $notesY = $y + $tilesHeight + 24;
        if ($this->planStyle->showNotes) {
            $body .= $this->notesSvg($notesLines, self::MARGIN, $notesY);
        }
        $body .= $isFunda
            ? $this->fundaTitleBlockSvg($canvasWidth, $canvasHeight - 62, $totalAreaM2, $unit)
            : $this->titleBlockSvg($canvasWidth, $canvasHeight - 40);
        $body .= $this->footerSvg($canvasWidth, $canvasHeight - 14);

        return $this->wrapSvg($canvasWidth, $canvasHeight, $body);
    }

    private function dedupValues(array $vals): array
    {
        sort($vals);
        $out = [];
        foreach ($vals as $v) {
            if ($out === [] || abs($v - end($out)) > self::TILE_BREAKPOINT_MERGE_M) {
                $out[] = $v;
            }
        }
        return $out;
    }

    private function tileDimensionChainsSvg(array $room, array $tile, float $rotation, string $unit): string
    {
        $cosR = cos($rotation);
        $sinR = sin($rotation);
        $rotated = [];
        foreach ($room['outline_m'] as [$mx, $mz]) {
            $rotated[] = [$mx * $cosR - $mz * $sinR, $mx * $sinR + $mz * $cosR];
        }
        $xs = array_column($rotated, 0);
        $zs = array_column($rotated, 1);
        if ($xs === [] || $zs === []) return '';
        $minLocalX = min($xs);
        $minLocalZ = min($zs);
        $openEdges = $room['open_edges'] ?? [];
        $xBreak = $this->dedupValues(DimensionRuns::forOutline($rotated, 0, $openEdges, 'min'));
        $xBreakBottom = $this->dedupValues(DimensionRuns::forOutline($rotated, 0, $openEdges, 'max'));
        $zBreak = $this->dedupValues(DimensionRuns::forOutline($rotated, 1, $openEdges, 'min'));
        $zBreakRight = $this->dedupValues(DimensionRuns::forOutline($rotated, 1, $openEdges, 'max'));
        if (count($xBreak) < 2 || count($zBreak) < 2 || count($xBreakBottom) < 2 || count($zBreakRight) < 2) return '';

        $toPx = fn (float $rx, float $rz): array => [
            self::TILE_PADDING + (int) round(($rx - $minLocalX) * self::PX_PER_M),
            self::TILE_PADDING + (int) round(($rz - $minLocalZ) * self::PX_PER_M),
        ];
        $chainOffset = 14;
        $topY = self::TILE_PADDING - $chainOffset;
        $bottomY = $tile['height'] - self::LABEL_HEIGHT - self::TILE_PADDING + $chainOffset;
        $leftX = self::TILE_PADDING - $chainOffset;
        $rightX = $tile['width'] - self::TILE_PADDING + $chainOffset;

        $out = '<g stroke="#1a1a1a" stroke-width="0.9" fill="none">';
        $labels = '';

        $prev = null;
        foreach ($xBreak as $xv) {
            [$px] = $toPx($xv, $zBreak[0]);
            if ($prev !== null) {
                $out .= '<line x1="' . $prev[0] . '" y1="' . $topY . '" x2="' . $px . '" y2="' . $topY . '" marker-start="url(#ar-s)" marker-end="url(#ar-e)"/>';
                $labels .= '<text x="' . intval(($prev[0] + $px) / 2) . '" y="' . ($topY - 4) . '" font-size="9" fill="#1a1a1a" text-anchor="middle">' . $this->esc(UnitFormatter::length($xv - $prev[1], $unit)) . '</text>';
            }
            $out .= '<line x1="' . $px . '" y1="' . ($topY - 5) . '" x2="' . $px . '" y2="' . ($topY + 5) . '"/>';
            $prev = [$px, $xv];
        }

        $prev = null;
        foreach ($xBreakBottom as $xv) {
            [$px] = $toPx($xv, $zBreak[0]);
            if ($prev !== null) {
                $out .= '<line x1="' . $prev[0] . '" y1="' . $bottomY . '" x2="' . $px . '" y2="' . $bottomY . '" marker-start="url(#ar-s)" marker-end="url(#ar-e)"/>';
                $labels .= '<text x="' . intval(($prev[0] + $px) / 2) . '" y="' . ($bottomY + 11) . '" font-size="9" fill="#1a1a1a" text-anchor="middle">' . $this->esc(UnitFormatter::length($xv - $prev[1], $unit)) . '</text>';
            }
            $out .= '<line x1="' . $px . '" y1="' . ($bottomY - 5) . '" x2="' . $px . '" y2="' . ($bottomY + 5) . '"/>';
            $prev = [$px, $xv];
        }

        $prev = null;
        foreach ($zBreak as $zv) {
            [, $py] = $toPx($xBreak[0], $zv);
            if ($prev !== null) {
                $out .= '<line x1="' . $leftX . '" y1="' . $prev[0] . '" x2="' . $leftX . '" y2="' . $py . '" marker-start="url(#ar-s)" marker-end="url(#ar-e)"/>';
                $midY = intval(($prev[0] + $py) / 2);
                $labels .= '<text x="' . ($leftX - 2) . '" y="' . $midY . '" font-size="9" fill="#1a1a1a" text-anchor="middle" transform="rotate(-90 ' . ($leftX - 2) . ' ' . $midY . ')">' . $this->esc(UnitFormatter::length($zv - $prev[1], $unit)) . '</text>';
            }
            $out .= '<line x1="' . ($leftX - 5) . '" y1="' . $py . '" x2="' . ($leftX + 5) . '" y2="' . $py . '"/>';
            $prev = [$py, $zv];
        }

        $prev = null;
        foreach ($zBreakRight as $zv) {
            [, $py] = $toPx($xBreak[0], $zv);
            if ($prev !== null) {
                $out .= '<line x1="' . $rightX . '" y1="' . $prev[0] . '" x2="' . $rightX . '" y2="' . $py . '" marker-start="url(#ar-s)" marker-end="url(#ar-e)"/>';
                $midY = intval(($prev[0] + $py) / 2);
                $labels .= '<text x="' . ($rightX + 2) . '" y="' . $midY . '" font-size="9" fill="#1a1a1a" text-anchor="middle" transform="rotate(-90 ' . ($rightX + 2) . ' ' . $midY . ')">' . $this->esc(UnitFormatter::length($zv - $prev[1], $unit)) . '</text>';
            }
            $out .= '<line x1="' . ($rightX - 5) . '" y1="' . $py . '" x2="' . ($rightX + 5) . '" y2="' . $py . '"/>';
            $prev = [$py, $zv];
        }

        $out .= '</g>';
        return $out . $labels;
    }

    private function roomTileSvg(array $room, array $tile, string $unit, int $fallbackIndex): string
    {
        $rotation = 0.0;
        if ($this->planStyle->orientation === 'longest_horizontal' && count($room['outline_m']) >= 2) {
            $rotation = TileOrientation::angleFor($room['outline_m']);
        }
        $cosR = cos($rotation);
        $sinR = sin($rotation);
        $xs = [];
        $zs = [];
        foreach ($room['outline_m'] as [$mx, $mz]) {
            $xs[] = $mx * $cosR - $mz * $sinR;
            $zs[] = $mx * $sinR + $mz * $cosR;
        }
        $minLocalX = $xs === [] ? 0.0 : min($xs);
        $minLocalZ = $zs === [] ? 0.0 : min($zs);
        $toPx = function (float $mx, float $mz) use ($cosR, $sinR, $minLocalX, $minLocalZ): array {
            $rx = $mx * $cosR - $mz * $sinR - $minLocalX;
            $rz = $mx * $sinR + $mz * $cosR - $minLocalZ;
            return [
                self::TILE_PADDING + $rx * self::PX_PER_M,
                self::TILE_PADDING + $rz * self::PX_PER_M,
            ];
        };
        $fill = $this->roomFill($room, $fallbackIndex);
        $identityPose = ['originX' => 0.0, 'originZ' => 0.0, 'rotationRad' => 0.0];

        $labels = '';
        $out = $this->planStyle->isFunda ? '' : '<rect x="0" y="0" width="' . $tile['width'] . '" height="' . ($tile['height'] - self::LABEL_HEIGHT) . '" fill="url(#grid)"/>';
        $out .= $this->roomFillSvg($room['outline_m'], $identityPose, $toPx, $fill, $room['room_id'] ?? null);
        $out .= $this->objectsSvg($room, $identityPose, $toPx, $labels);
        $walls = $this->roomWallsSvg($room['outline_m'], $identityPose, $toPx, FloorPlanPalette::withOpenEdges([], $room));
        $out .= $this->planStyle->isFunda && $walls !== '' ? '<g filter="url(#wall-shadow)">' . $walls . '</g>' : $walls;
        $out .= $this->walkPathSvg($room, $identityPose, $toPx);
        $out .= $this->openingsSvg($room, $identityPose, $toPx, []);
        $headingDeg = self::roomHeadingDeg($room);
        if ($headingDeg !== null) {
            $out .= $this->compassArrowSvg($headingDeg - rad2deg($rotation), $tile['width'] - 26, 26);
        }

        if ($this->planStyle->isFunda) {
            $out .= $this->tileDimensionChainsSvg($room, $tile, $rotation, $unit);
        } else {
            $out .= $this->wallLengthLabelsSvg($room['outline_m'], $identityPose, $toPx, $unit, FloorPlanPalette::withOpenEdges([], $room));
        }
        $out .= $labels;

        if ($this->planStyle->isFunda) {
            [$cx, $cz] = $this->areaCentroidM($room['outline_m']);
            [$labelPx, $labelPy] = $toPx($cx, $cz);
            return $out . $this->fundaRoomLabelSvg($room, $labelPx, $labelPy, $unit, RoomLabelFit::roomWidthPx($room['outline_m'], $identityPose, $toPx), RoomLabelFit::roomHeightPx($room['outline_m'], $identityPose, $toPx));
        }

        $labelY = $tile['height'] - self::LABEL_HEIGHT + 20;
        $out .= '<text x="0" y="' . $labelY . '" font-size="13" font-weight="600" fill="' . self::TEXT . '">' . $this->esc($this->displayLabel($room)) . '</text>';
        if (!$this->planStyle->showMetrics) {
            return $out;
        }
        $metrics = ExportLanguage::t('%s · %s perimeter · scan accuracy %s', UnitFormatter::area($room['floor_area_m2'], $unit), UnitFormatter::length($room['perimeter_m'], $unit), ExportLanguage::t((string) $room['confidence']));
        $out .= '<text x="0" y="' . ($labelY + 16) . '" font-size="10" fill="' . self::SUBTEXT . '">' . $this->esc($metrics) . '</text>';
        $lineY = $labelY + 32;
        if (($room['height_m'] ?? null) !== null) {
            $out .= '<text x="0" y="' . $lineY . '" font-size="10" fill="' . self::SUBTEXT . '">' . $this->esc(ExportLanguage::t('%s height', UnitFormatter::length($room['height_m'], $unit))) . '</text>';
            $lineY += 13;
        }
        if (($room['headroom_area_m2'] ?? null) !== null) {
            $out .= '<text x="0" y="' . $lineY . '" font-size="10" fill="' . self::SUBTEXT . '">' . $this->esc(ExportLanguage::t('%s with at least 1.5 m headroom', UnitFormatter::area((float) $room['headroom_area_m2'], $unit))) . '</text>';
        } elseif (($room['volume_m3_indicative'] ?? null) !== null) {
            $out .= '<text x="0" y="' . $lineY . '" font-size="10" fill="' . self::SUBTEXT . '">' . $this->esc(ExportLanguage::t('%s indicative', UnitFormatter::volume($room['volume_m3_indicative'], $unit))) . '</text>';
        }
        return $out;
    }

    private function renderFused(array $rooms, string $unit, ?string $label, array $notes): string
    {
        $minX = INF;
        $minZ = INF;
        $maxX = -INF;
        $maxZ = -INF;
        $fusion = RoomFusionSolver::solve($rooms);
        $overlapping = $fusion['overlapping'];
        $poses = $fusion['poses'];
        $oriented = FusionOrientation::apply($rooms, $poses, $this->planStyle->orientation);
        $poses = $oriented['poses'];
        foreach ($rooms as $i => $room) {
            $pose = $poses[$i];
            foreach ($room['outline_m'] as [$mx, $mz]) {
                [$wx, $wz] = RoomFusionSolver::transformPoint($pose, $mx, $mz);
                $minX = min($minX, $wx);
                $minZ = min($minZ, $wz);
                $maxX = max($maxX, $wx);
                $maxZ = max($maxZ, $wz);
            }
        }
        $notesLines = $this->buildNotesLines($rooms, $notes);
        $summaryLines = $this->roomSummaryLines($rooms, $unit);

        $subLines = [ExportLanguage::t('Room positions relative to each other, not independently verified beyond this capture.')];
        if ($overlapping !== []) {
            $subLines[] = ExportLanguage::t('WARNING: rooms below overlap in captured position. Verify against the real layout before use.');
        }
        if ($label !== null && $label !== '') {
            $subLines[] = $label;
        }
        $totalAreaM2 = array_sum(array_column($rooms, 'floor_area_m2'));
        $subLines[] = ExportLanguage::t('Total indicative area: %s across %d room(s)', UnitFormatter::area($totalAreaM2, $unit), count($rooms));

        $isFunda = $this->planStyle->isFunda;
        $headerHeight = $isFunda ? 20 : self::HEADER_HEIGHT + (count($subLines) - 1) * 15;
        $dimGutter = 34;
        $topGutter = $headerHeight + $dimGutter;
        $drawingWidth = (int) round(($maxX - $minX) * self::PX_PER_M);
        $drawingHeight = (int) round(($maxZ - $minZ) * self::PX_PER_M);
        $maxLabelWidth = 0;
        foreach ($rooms as $labelRoom) {
            $labelText = $isFunda ? RoomType::planName($labelRoom) : $this->displayLabel($labelRoom);
            $labelFontSize = $isFunda ? (((float) ($labelRoom['floor_area_m2'] ?? 0)) < 4.0 ? 11 : 16) : 12;
            $estimatedPx = (int) ceil(mb_strlen($labelText, 'UTF-8') * $labelFontSize * 0.7) + 12;
            $maxLabelWidth = max($maxLabelWidth, $estimatedPx);
        }
        $labelPadding = (int) ceil($maxLabelWidth / 2) + 8;
        $planBlockWidth = $dimGutter + $labelPadding + $drawingWidth + $labelPadding + $dimGutter;
        $canvasWidth = max(self::MARGIN * 2 + $planBlockWidth, 560);
        $canvasHeight = $topGutter + $drawingHeight + $dimGutter + 40
            + ($this->planStyle->showNotes ? count($notesLines) * self::NOTE_LINE_HEIGHT : 0)
            + ($this->planStyle->showMetrics ? count($summaryLines) * self::NOTE_LINE_HEIGHT : 0)
            + ($isFunda ? 70 : 30);

        if ($canvasWidth > self::MAX_CANVAS_DIMENSION_PX || $canvasHeight > self::MAX_CANVAS_DIMENSION_PX) {
            throw new \InvalidArgumentException(sprintf(
                'Fused floor plan would be %dx%d px, exceeding the %d px sanity bound. Refusing to render it.',
                $canvasWidth,
                $canvasHeight,
                self::MAX_CANVAS_DIMENSION_PX
            ));
        }

        $planLeft = max(self::MARGIN, (int) round(($canvasWidth - $planBlockWidth) / 2));
        $originPxX = $planLeft + $dimGutter + $labelPadding;
        $originPxY = $topGutter;
        $toPx = fn (float $worldX, float $worldZ): array => [
            $originPxX + ($worldX - $minX) * self::PX_PER_M,
            $originPxY + ($worldZ - $minZ) * self::PX_PER_M,
        ];

        $body = '';
        if (!$isFunda) {
            $body .= $this->headerSvg(ExportLanguage::t('Vuuro Scan: fused floor plan (rooms captured together)'), $subLines, $canvasWidth);
            $body .= '<rect x="' . $originPxX . '" y="' . $originPxY . '" width="' . $drawingWidth . '" height="' . $drawingHeight . '" fill="url(#grid)"/>';
        }

        $dimY = $headerHeight + 14;
        $xBreakpoints = DimensionRuns::forFusedSide($rooms, $poses, $fusion['edgeTiers'], 0, 'min');
        if (count($xBreakpoints) < 2) { $xBreakpoints = $this->dimensionChainBreakpoints($rooms, $poses, 0); }
        $body .= $this->horizontalDimensionChainSvg($xBreakpoints, $dimY, $toPx, $unit);

        $dimX = $planLeft + 14;
        $zBreakpoints = DimensionRuns::forFusedSide($rooms, $poses, $fusion['edgeTiers'], 1, 'min');
        if (count($zBreakpoints) < 2) { $zBreakpoints = $this->dimensionChainBreakpoints($rooms, $poses, 1); }
        $body .= $this->verticalDimensionChainSvg($zBreakpoints, $dimX, $toPx, $unit);

        $xBreakpointsBottom = DimensionRuns::forFusedSide($rooms, $poses, $fusion['edgeTiers'], 0, 'max');
        if (count($xBreakpointsBottom) < 2) { $xBreakpointsBottom = $xBreakpoints; }
        $body .= $this->horizontalDimensionChainSvg($xBreakpointsBottom, $originPxY + $drawingHeight + $dimGutter - 14, $toPx, $unit, true);
        $zBreakpointsRight = DimensionRuns::forFusedSide($rooms, $poses, $fusion['edgeTiers'], 1, 'max');
        if (count($zBreakpointsRight) < 2) { $zBreakpointsRight = $zBreakpoints; }
        $body .= $this->verticalDimensionChainSvg($zBreakpointsRight, $originPxX + $drawingWidth + $labelPadding + $dimGutter - 14, $toPx, $unit, true);

        $edgeTiers = $fusion['edgeTiers'];

        $body .= '<g id="room-fills">';
        foreach ($rooms as $i => $room) {
            $pose = $poses[$i];
            $fill = in_array($i, $overlapping, true) ? self::WARN_FILL : $this->roomFill($room, $i);
            $body .= $this->roomFillSvg($room['outline_m'], $pose, $toPx, $fill, $room['room_id'] ?? null);
        }
        $body .= '</g>';

        $objectLabels = '';
        $body .= '<g id="objects">';
        foreach ($rooms as $i => $room) {
            $body .= $this->objectsSvg($room, $poses[$i], $toPx, $objectLabels);
        }
        $body .= '</g>';

        $body .= $isFunda ? '<g id="walls" filter="url(#wall-shadow)">' : '<g id="walls">';
        foreach ($rooms as $i => $room) {
            $pose = $poses[$i];
            if (in_array($i, $overlapping, true)) {
                $points = $this->polygonPointsSvg($room['outline_m'], $pose, $toPx);
                $strokePx = FloorPlanPalette::EXTERIOR_WALL_THICKNESS_M * self::PX_PER_M;
                $body .= '<polygon points="' . $points . '" fill="none" stroke="' . self::WARN_BORDER . '" stroke-width="' . $this->num($strokePx) . '"/>';
            } else {
                $body .= $this->roomWallsSvg($room['outline_m'], $pose, $toPx, FloorPlanPalette::withOpenEdges($edgeTiers[$i] ?? [], $room));
            }
        }
        $body .= '</g>';

        foreach ($rooms as $i => $room) {
            $body .= $this->walkPathSvg($room, $poses[$i], $toPx);
        }
        foreach (OpeningDedup::filter($rooms, $poses) as $i => $room) {
            $body .= $this->openingsSvg($room, $poses[$i], $toPx, $edgeTiers[$i] ?? []);
        }

        $labels = $objectLabels;
        foreach ($rooms as $i => $room) {
            $pose = $poses[$i];
            if ($isFunda) {
                [$cx, $cz] = $this->areaCentroidM($room['outline_m']);
                [$wx, $wz] = RoomFusionSolver::transformPoint($pose, $cx, $cz);
                [$labelX, $labelY] = $toPx($wx, $wz);
                $labels .= $this->fundaRoomLabelSvg($room, $labelX, $labelY, $unit, RoomLabelFit::roomWidthPx($room['outline_m'], $pose, $toPx), RoomLabelFit::roomHeightPx($room['outline_m'], $pose, $toPx));
                continue;
            }
            [$cx, $cz] = $this->centroidM($room['outline_m']);
            [$wx, $wz] = RoomFusionSolver::transformPoint($pose, $cx, $cz);
            [$labelX, $labelY] = $toPx($wx, $wz);
            $labels .= $this->roomLabelSvg($this->displayLabel($room), $labelX, $labelY, RoomLabelFit::roomWidthPx($room['outline_m'], $pose, $toPx), RoomLabelFit::roomHeightPx($room['outline_m'], $pose, $toPx));
        }
        $body .= $labels;

        $fusedHeadingDeg = null;
        foreach ($rooms as $i => $room) {
            $fusedHeadingDeg = self::roomHeadingDeg($room);
            if ($fusedHeadingDeg !== null) {
                $fusedHeadingDeg -= rad2deg($poses[$i]['rotationRad']);
                break;
            }
        }
        if ($fusedHeadingDeg !== null) {
            $body .= $this->compassArrowSvg($fusedHeadingDeg, $originPxX + $drawingWidth - 26, $originPxY + 26);
        }

        $drawingBottomY = $originPxY + $drawingHeight + $dimGutter;
        $notesY = $drawingBottomY + 20;
        if ($this->planStyle->showNotes) {
            $body .= $this->notesSvg($notesLines, self::MARGIN, $notesY);
        }

        $summaryY = $notesY + count($notesLines) * self::NOTE_LINE_HEIGHT;
        if ($this->planStyle->showMetrics) {
            $body .= $this->notesSvg($summaryLines, self::MARGIN, $summaryY);
        }

        $legendY = $canvasHeight - 30;
        if (!$this->planStyle->isFunda) {
            $body .= '<g font-size="9" fill="' . self::TEXT . '">'
                . '<circle cx="' . (self::MARGIN + 4) . '" cy="' . $legendY . '" r="4" fill="' . $this->doorColorHex() . '"/><text x="' . (self::MARGIN + 12) . '" y="' . ($legendY + 3) . '">' . $this->esc(ExportLanguage::t('door')) . '</text>'
                . '<rect x="' . (self::MARGIN + 60) . '" y="' . ($legendY - 4) . '" width="10" height="6" fill="' . self::OPENING_FILL . '" stroke="' . self::WINDOW_COLOR . '"/><text x="' . (self::MARGIN + 74) . '" y="' . ($legendY + 3) . '">' . $this->esc(ExportLanguage::t('window')) . '</text>'
                . '<line x1="' . (self::MARGIN + 130) . '" y1="' . $legendY . '" x2="' . (self::MARGIN + 146) . '" y2="' . $legendY . '" stroke="' . self::WALK_PATH . '" stroke-width="1.5" stroke-dasharray="6,5"/><text x="' . (self::MARGIN + 150) . '" y="' . ($legendY + 3) . '">' . $this->esc(ExportLanguage::t('walk path')) . '</text>'
                . '<rect x="' . (self::MARGIN + 220) . '" y="' . ($legendY - 5) . '" width="8" height="8" fill="none" stroke="' . self::OBJECT . '"/><text x="' . (self::MARGIN + 232) . '" y="' . ($legendY + 3) . '">' . $this->esc(ExportLanguage::t('detected object')) . '</text>'
                . '</g>';
            $body .= $this->roomTypeLegendSvg($rooms, self::MARGIN, $legendY - 16);
        }
        $body .= $isFunda
            ? $this->fundaTitleBlockSvg($canvasWidth, $canvasHeight - 62, $totalAreaM2, $unit)
            : $this->titleBlockSvg($canvasWidth, $canvasHeight - 42);
        $body .= $this->footerSvg($canvasWidth, $canvasHeight - 12);

        return $this->wrapSvg($canvasWidth, $canvasHeight, $body);
    }
}
