<?php

declare(strict_types=1);

namespace VuuroScan\Export;

use VuuroScan\RoomType;

final class FloorPlanPdfRenderer
{
    private const PAGE_TOP_Y = 740;
    private const PAGE_BOTTOM_MARGIN_Y = 50;
    private const LINE_HEIGHT = 16;
    private const PAGE_WIDTH = 612;
    private const PAGE_HEIGHT = 792;
    private const PAGE_MARGIN_X = 50;
    private const MAX_PAGES = 200;
    private const MAX_EMBEDDED_IMAGE_DIMENSION_PX = 1600;

    private const IMAGE_PAGE_MARGIN = 36;
    private const MAX_ROOM_PAGES = 40;


    private const STYLE_FONTS = [
        'title' => ['F2', 17],
        'label' => ['F2', 12],
        'body' => ['F1', 10],
        'italic' => ['F3', 9],
        'section' => ['F2', 12],
        'room' => ['F2', 11],
        'sub' => ['F1', 10],
        'small' => ['F1', 9],
        'warning' => ['F2', 10],
        'captionBold' => ['F2', 11],
        'captionRegular' => ['F1', 10],
    ];

    private const INK = [39, 39, 41];
    private const INK_MUTED = [135, 135, 138];
    private const DANGER = [214, 69, 62];
    private const ACCENT = [255, 130, 18];
    private const BORDER = [236, 236, 238];


    private const STYLE_COLORS = [
        'body' => self::INK_MUTED,
        'italic' => self::INK_MUTED,
        'sub' => self::INK_MUTED,
        'small' => self::INK_MUTED,
        'warning' => self::DANGER,
        'captionRegular' => self::INK_MUTED,
    ];

    public function render(array $floorPlan, string $layout = 'auto', ?string $roomId = null, string $unit = UnitFormatter::METRIC, ?string $label = null, ?callable $photoLoader = null, FloorPlanStyle|string|null $style = null, ?array $changes = null): string
    {
        $planStyle = $style instanceof FloorPlanStyle ? $style : FloorPlanStyle::from($style ?? 'default');
        if ($roomId !== null) {
            $rooms = array_values(array_filter($floorPlan['rooms'], static fn (array $room) => $room['room_id'] === $roomId));
            if ($rooms === []) {
                throw new \InvalidArgumentException("No room with room_id '{$roomId}' in this floor plan.");
            }
            $floorPlan = [...$floorPlan, 'rooms' => $rooms];
        }
        $imagePages = $this->buildImagePages($floorPlan, $layout, $roomId, $unit, $label, $photoLoader, $planStyle);
        $headerPrinted = $imagePages !== [] && $imagePages[0]['header'] !== [];

        $lines = $this->buildTextLines($floorPlan, $layout, $unit, $label, $planStyle, $headerPrinted);
        if ($changes !== null && !$planStyle->isFunda) {
            $lines = [...$lines, ...$this->changesLines($changes, $unit)];
        }
        $textPages = $this->paginate($lines);

        if (count($textPages) + count($imagePages) > self::MAX_PAGES) {
            throw new \InvalidArgumentException(sprintf(
                'This floor plan would need %d PDF pages, exceeding the %d page sanity bound — refusing to render it.',
                count($textPages) + count($imagePages),
                self::MAX_PAGES
            ));
        }

        $objects = [];
        $objects[1] = null;
        $regularFontObjNum = 3;
        $boldFontObjNum = 4;
        $italicFontObjNum = 5;
        $objects[$regularFontObjNum] = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>";
        $objects[$boldFontObjNum] = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>";
        $objects[$italicFontObjNum] = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Oblique /Encoding /WinAnsiEncoding >>";
        $fontResources = "/F1 {$regularFontObjNum} 0 R /F2 {$boldFontObjNum} 0 R /F3 {$italicFontObjNum} 0 R";

        $pageObjNums = [];
        $nextObjNum = $italicFontObjNum + 1;
        $totalPages = count($imagePages) + count($textPages);
        $footerLabel = implode(' - ', array_filter([(string) $floorPlan['property_id'], (string) $floorPlan['unit_id']], static fn (string $part): bool => trim($part) !== ''));
        $pageIndex = 0;

        foreach ($imagePages as $imagePage) {
            $pageIndex++;
            $imgObjNum = $nextObjNum++;
            $pageObjNum = $nextObjNum++;
            $contentObjNum = $nextObjNum++;
            $pageObjNums[] = $pageObjNum;

            $objects[$imgObjNum] = "<< /Type /XObject /Subtype /Image /Width {$imagePage['width']} /Height {$imagePage['height']} "
                . "/ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length " . strlen($imagePage['jpeg']) . " >>\nstream\n"
                . $imagePage['jpeg'] . "\nendstream";

            $contentStream = $this->buildImagePageContentStream($imagePage, $imgObjNum)
                . "\n" . $this->buildPageChrome($imagePage['pageWidth'], $imagePage['pageHeight'], $footerLabel, $pageIndex, $totalPages);
            $objects[$pageObjNum] = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {$imagePage['pageWidth']} {$imagePage['pageHeight']}] "
                . "/Resources << /Font << {$fontResources} >> /XObject << /Im{$imgObjNum} {$imgObjNum} 0 R >> >> /Contents {$contentObjNum} 0 R >>";
            $objects[$contentObjNum] = "<< /Length " . strlen($contentStream) . " >>\nstream\n" . $contentStream . "\nendstream";
        }

        foreach ($textPages as $pageLines) {
            $pageIndex++;
            $pageObjNum = $nextObjNum++;
            $contentObjNum = $nextObjNum++;
            $pageObjNums[] = $pageObjNum;

            $contentStream = $this->buildContentStream($pageLines)
                . "\n" . $this->buildPageChrome(self::PAGE_WIDTH, self::PAGE_HEIGHT, $footerLabel, $pageIndex, $totalPages);
            $objects[$pageObjNum] = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 " . self::PAGE_WIDTH . ' ' . self::PAGE_HEIGHT . '] '
                . "/Resources << /Font << {$fontResources} >> >> /Contents {$contentObjNum} 0 R >>";
            $objects[$contentObjNum] = "<< /Length " . strlen($contentStream) . " >>\nstream\n" . $contentStream . "\nendstream";
        }

        $kids = implode(' ', array_map(static fn (int $n) => "{$n} 0 R", $pageObjNums));
        $objects[1] = "<< /Type /Catalog /Pages 2 0 R >>";
        $objects[2] = "<< /Type /Pages /Kids [{$kids}] /Count " . count($pageObjNums) . ' >>';
        ksort($objects);

        return $this->assemblePdf($objects);
    }


    private function buildImagePages(array $floorPlan, string $layout, ?string $roomId, string $unit, ?string $label, ?callable $photoLoader, FloorPlanStyle|string|null $style = null): array
    {
        $pages = [];

        $drawings = [[$floorPlan, ExportLanguage::t('Floor plan drawing')]];
        $planGroups = ($roomId === null && $layout !== 'tiles') ? FloorGroups::split($floorPlan['rooms']) : [];
        if (count($planGroups) > 1) {
            $drawings = [];
            foreach (FloorGroups::headings($planGroups) as $groupIndex => $heading) {
                $drawings[] = [[...$floorPlan, 'rooms' => $planGroups[$groupIndex]['rooms']], ExportLanguage::t('Floor plan drawing - %s', $heading)];
            }
        }
        $planStyle = $style instanceof FloorPlanStyle ? $style : FloorPlanStyle::from($style ?? 'default');
        foreach ($drawings as [$drawingPlan, $drawingCaption]) {
            try {
                $floorPlanPng = (new FloorPlanImageRenderer())->render($drawingPlan, $layout, $roomId, $unit, $label, $style);
                $normalized = $this->toEmbeddableJpeg($floorPlanPng);
                if ($normalized === null) {
                    error_log(sprintf(
                        'FloorPlanPdfRenderer: floor plan drawing rendered but could not be re-encoded to JPEG for session %s — GD likely built without JPEG support (see Dockerfile). PDF will ship without the drawing page.',
                        $floorPlan['scan_session_id'] ?? 'unknown'
                    ));
                } else {
                    $pages[] = $this->layoutImagePage(
                        $normalized,
                        [['text' => $drawingCaption, 'style' => 'captionBold']],
                        $pages === [] ? $this->headerLines($floorPlan, $label) : [],
                        $this->drawingDescription($drawingPlan['rooms'], $unit, $roomId === null && count($floorPlan['rooms']) <= self::MAX_ROOM_PAGES, $roomId === null ? $floorPlan['rooms'] : [])
                    );
                }
            } catch (\Throwable $e) {
                error_log(sprintf(
                    'FloorPlanPdfRenderer: floor plan drawing "%s" could not be rendered for session %s (%s: %s). PDF will ship without it.',
                    $drawingCaption,
                    $floorPlan['scan_session_id'] ?? 'unknown',
                    get_class($e),
                    $e->getMessage()
                ));
            }
        }

        $roomCount = count($floorPlan['rooms']);
        if ($pages !== [] && $roomId === null && $roomCount > 1 && $roomCount <= self::MAX_ROOM_PAGES) {
            $floorNames = array_unique(array_map(static fn (array $room) => mb_strtolower(trim((string) ($room['floor'] ?? '')), 'UTF-8'), $floorPlan['rooms']));
            foreach ($floorPlan['rooms'] as $room) {
                try {
                    $roomPng = (new FloorPlanImageRenderer())->render($floorPlan, 'auto', $room['room_id'], $unit, null, $style);
                    $normalized = $this->toEmbeddableJpeg($roomPng);
                } catch (\Throwable $e) {
                    error_log(sprintf(
                        'FloorPlanPdfRenderer: room %s could not be rendered for session %s (%s: %s). Skipping its page.',
                        $room['room_id'] ?? 'unknown',
                        $floorPlan['scan_session_id'] ?? 'unknown',
                        get_class($e),
                        $e->getMessage()
                    ));
                    $normalized = null;
                }
                if ($normalized === null) {
                    continue;
                }
                $pages[] = $this->layoutImagePage(
                    $normalized,
                    [],
                    $this->roomHeaderLines($room, count($floorNames) > 1),
                    $this->roomDescriptionLines($room, $floorPlan, $unit, $planStyle)
                );
            }
        }

        if ($photoLoader !== null) {
            foreach ($floorPlan['photos'] as $photo) {
                $bytes = $photoLoader($photo['url']);
                if ($bytes === null) {
                    continue;
                }
                $normalized = $this->toEmbeddableJpeg($bytes);
                if ($normalized === null) {
                    error_log(sprintf('FloorPlanPdfRenderer: photo %s loaded but could not be decoded/re-encoded (unsupported format for GD — e.g. HEIC), skipping embed.', $photo['photo_id'] ?? 'unknown'));
                    continue;
                }
                $roomLabel = $this->roomLabelFor($floorPlan, $photo['room_id'] ?? null);
                $caption = [];
                if ($roomLabel !== null) {
                    $caption[] = ['text' => $roomLabel, 'style' => 'captionBold'];
                }
                if ($photo['caption'] !== '') {
                    $caption[] = ['text' => $photo['caption'], 'style' => 'captionRegular'];
                }
                $pages[] = $this->layoutImagePage($normalized, $caption);
            }
        }

        return $pages;
    }


    private function layoutImagePage(array $normalized, array $caption, array $header = [], array $description = []): array
    {
        $below = $caption;
        if ($caption !== [] && $description !== []) {
            $below[] = ['text' => '', 'style' => 'body'];
        }
        $maxBelowLines = 18;
        $description = array_slice($description, 0, max(0, $maxBelowLines - count($below)));
        $below = [...$below, ...$description];
        $belowHeight = $below !== [] ? count($below) * self::LINE_HEIGHT + 4 : 0;

        $pageWidth = self::PAGE_WIDTH;
        $pageHeight = self::PAGE_HEIGHT;
        $top = $header !== []
            ? self::PAGE_TOP_Y - (count($header) - 1) * self::LINE_HEIGHT - 18
            : $pageHeight - self::IMAGE_PAGE_MARGIN;
        $bottom = self::IMAGE_PAGE_MARGIN + 10;
        $maxDrawWidth = $pageWidth - 2 * self::IMAGE_PAGE_MARGIN;
        $maxDrawHeight = max(120, $top - $bottom - $belowHeight);

        $aspect = $normalized['width'] / max($normalized['height'], 1);
        $drawWidth = $maxDrawWidth;
        $drawHeight = $drawWidth / $aspect;
        if ($drawHeight > $maxDrawHeight) {
            $drawHeight = $maxDrawHeight;
            $drawWidth = $drawHeight * $aspect;
        }
        $imageX = self::IMAGE_PAGE_MARGIN + max(0, ($maxDrawWidth - $drawWidth) / 2);
        $imageY = $header !== []
            ? $top - $drawHeight
            : $bottom + $belowHeight + max(0, ($maxDrawHeight - $drawHeight) / 2);

        return [
            ...$normalized,
            'header' => $header,
            'below' => $below,
            'drawWidth' => $drawWidth,
            'drawHeight' => $drawHeight,
            'imageX' => $imageX,
            'imageY' => $imageY,
            'pageWidth' => $pageWidth,
            'pageHeight' => $pageHeight,
        ];
    }

    private function headerLines(array $floorPlan, ?string $label): array
    {
        $lines = [['text' => ExportLanguage::t('Vuuro Scan - Floor Plan'), 'style' => 'title']];
        if ($label !== null && $label !== '') {
            $lines[] = ['text' => $label, 'style' => 'label'];
        }
        $lines[] = ['text' => ExportLanguage::t('Property: %s   Unit: %s   Organisation: %s', $floorPlan['property_id'], $floorPlan['unit_id'], $floorPlan['organisation_id']), 'style' => 'body'];
        $lines[] = ['text' => ExportLanguage::t('Purpose: %s   Captured: %s', self::purposeLabel($floorPlan['purpose']), self::formatCapturedDate($floorPlan['captured_at'])), 'style' => 'body'];
        $lines[] = [
            'text' => $floorPlan['measurement_basis'] === 'indicative_nen2580_inspired'
                ? ExportLanguage::t('Indicative, NEN2580-inspired measurements. This is NOT a certified survey.')
                : ExportLanguage::t('Measurement basis: %s', $floorPlan['measurement_basis']),
            'style' => 'italic',
        ];
        return $lines;
    }

    private function drawingDescription(array $rooms, string $unit, bool $roomPagesFollow = true, array $allRooms = []): array
    {
        $total = array_sum(array_column($rooms, 'floor_area_m2'));
        $lines = [[
            'text' => ExportLanguage::t('%d room(s)  -  total indicative area %s', count($rooms), UnitFormatter::area($total, $unit)),
            'style' => 'body',
        ]];
        $floorTotals = FloorGroups::floorTotals($allRooms);
        if (count($floorTotals) > 1 && $rooms !== []) {
            $floorTotal = FloorGroups::floorTotalFor($allRooms, $rooms[0]);
            if ($floorTotal !== null) {
                $lines[] = [
                    'text' => ExportLanguage::t('Total %s: %s   Property: %s', $floorTotal['label'], UnitFormatter::area($floorTotal['area_m2'], $unit), UnitFormatter::area(array_sum(array_column($allRooms, 'floor_area_m2')), $unit)),
                    'style' => 'body',
                ];
            }
        }
        $shown = array_slice($rooms, 0, 12);
        foreach ($shown as $room) {
            $summary = sprintf('%s  -  %s', RoomType::displayLabelForRoom($room), UnitFormatter::area((float) $room['floor_area_m2'], $unit))
                . (($room['headroom_area_m2'] ?? null) !== null ? ExportLanguage::t(' (%s with at least 1.5 m headroom)', UnitFormatter::area((float) $room['headroom_area_m2'], $unit)) : '');
            foreach (RoomLabelFit::lines($summary, 95) as $wrapped) {
                $lines[] = ['text' => $wrapped, 'style' => 'sub'];
            }
        }
        if (count($rooms) > count($shown)) {
            $lines[] = ['text' => ExportLanguage::t($roomPagesFollow ? '+ %d more room(s), each on its own page' : '+ %d more room(s), listed in the metrics table', count($rooms) - count($shown)), 'style' => 'sub'];
        }
        return $lines;
    }

    private function roomHeaderLines(array $room, bool $showFloor): array
    {
        $lines = array_map(static fn (string $line): array => ['text' => $line, 'style' => 'title'], RoomLabelFit::lines(RoomType::displayLabelForRoom($room), 45));
        $floor = trim((string) ($room['floor'] ?? ''));
        if ($showFloor && $floor !== '') {
            $lines[] = ['text' => ExportLanguage::t('Floor: %s', $floor), 'style' => 'body'];
        }
        return $lines;
    }

    private function roomDescriptionLines(array $room, array $floorPlan, string $unit, FloorPlanStyle $planStyle): array
    {
        $lines = [];
        $ownSize = TileOrientation::sizeFor($room['outline_m'] ?? []);
        $width = $ownSize[0] ?? $room['bounding_dimensions_m']['width_m'] ?? null;
        $length = $ownSize[1] ?? $room['bounding_dimensions_m']['length_m'] ?? null;
        $size = ($width !== null && $length !== null)
            ? ExportLanguage::t('   Size: %s x %s', UnitFormatter::length((float) $width, $unit), UnitFormatter::length((float) $length, $unit))
            : '';
        $lines[] = ['text' => ExportLanguage::t('Area: %s   Perimeter: %s%s', UnitFormatter::area((float) $room['floor_area_m2'], $unit), UnitFormatter::length((float) $room['perimeter_m'], $unit), $size), 'style' => 'body'];
        if (($room['headroom_area_m2'] ?? null) !== null) {
            $lines[] = ['text' => ExportLanguage::t('Area with at least 1.5 m headroom: %s', UnitFormatter::area((float) $room['headroom_area_m2'], $unit)), 'style' => 'sub'];
        }
        $heightM = $room['height_m'] ?? null;
        $volumeM3 = $room['volume_m3_indicative'] ?? null;
        if ($heightM !== null) {
            $lines[] = ['text' => $volumeM3 !== null
                ? ExportLanguage::t('Height: %s   Indicative capacity: %s', UnitFormatter::length((float) $heightM, $unit), UnitFormatter::volume((float) $volumeM3, $unit))
                : ExportLanguage::t('Height: %s', UnitFormatter::length((float) $heightM, $unit)), 'style' => 'sub'];
        }
        $openingCounts = [];
        foreach ($room['openings'] ?? [] as $opening) {
            $openingCounts[$opening['category']] = ($openingCounts[$opening['category']] ?? 0) + 1;
        }
        if ($openingCounts !== []) {
            $lines[] = ['text' => ExportLanguage::t('Openings: %s', implode(', ', array_map(
                static fn (string $category, int $count) => ExportLanguage::openingCount($category, $count),
                array_keys($openingCounts),
                array_values($openingCounts)
            ))), 'style' => 'sub'];
        }
        $objectCounts = [];
        foreach ($room['objects'] ?? [] as $object) {
            $objectCounts[$object['category']] = ($objectCounts[$object['category']] ?? 0) + 1;
        }
        if ($objectCounts !== []) {
            $lines[] = ['text' => ExportLanguage::t('Detected objects: %s', implode(', ', array_map(
                static fn (string $category, int $count) => "{$count} " . ExportLanguage::objectName($category),
                array_keys($objectCounts),
                array_values($objectCounts)
            ))), 'style' => 'sub'];
        }
        $lines[] = ['text' => ExportLanguage::t('Scan accuracy: %s', ExportLanguage::t((string) $room['confidence'])), 'style' => 'sub'];
        if ($planStyle->showNotes) {
            foreach ($floorPlan['notes'] ?? [] as $note) {
                if (($note['room_id'] ?? null) !== $room['room_id']) {
                    continue;
                }
                $tags = is_array($note['tags'] ?? null) ? $note['tags'] : [];
                $prefix = in_array('missing_item', $tags, true) ? 'Missing item: %s' : 'Note: %s';
                foreach ($this->wrapTextLines(ExportLanguage::t($prefix, $note['text']), 95) as $wrapped) {
                    $lines[] = ['text' => $wrapped, 'style' => 'sub'];
                }
            }
        }
        $photoCount = count(array_filter($floorPlan['photos'] ?? [], static fn (array $photo) => ($photo['room_id'] ?? null) === $room['room_id']));
        if ($photoCount > 0) {
            $lines[] = ['text' => ExportLanguage::t('Photos: %d (on the photo pages)', $photoCount), 'style' => 'sub'];
        }
        return $lines;
    }


    private function toEmbeddableJpeg(string $imageBytes): ?array
    {
        $info = @getimagesizefromstring($imageBytes);
        if (is_array($info)
            && ($info['mime'] ?? null) === 'image/jpeg'
            && ($info['channels'] ?? 3) === 3
            && (int) $info[0] >= 1 && (int) $info[1] >= 1
            && max((int) $info[0], (int) $info[1]) <= self::MAX_EMBEDDED_IMAGE_DIMENSION_PX) {
            return ['jpeg' => $imageBytes, 'width' => (int) $info[0], 'height' => (int) $info[1]];
        }
        $image = @imagecreatefromstring($imageBytes);
        if ($image === false) {
            return null;
        }
        $width = imagesx($image);
        $height = imagesy($image);
        if ($width < 1 || $height < 1) {
            imagedestroy($image);
            return null;
        }

        $longestEdge = max($width, $height);
        if ($longestEdge > self::MAX_EMBEDDED_IMAGE_DIMENSION_PX) {
            $scale = self::MAX_EMBEDDED_IMAGE_DIMENSION_PX / $longestEdge;
            $scaledWidth = max(1, (int) round($width * $scale));
            $scaledHeight = max(1, (int) round($height * $scale));
            $scaledImage = imagecreatetruecolor($scaledWidth, $scaledHeight);
            imagecopyresampled($scaledImage, $image, 0, 0, 0, 0, $scaledWidth, $scaledHeight, $width, $height);
            imagedestroy($image);
            $image = $scaledImage;
            $width = $scaledWidth;
            $height = $scaledHeight;
        }

        ob_start();
        imagejpeg($image, null, 85);
        $jpeg = (string) ob_get_clean();
        imagedestroy($image);
        return $jpeg === '' ? null : ['jpeg' => $jpeg, 'width' => $width, 'height' => $height];
    }

    private const PURPOSE_LABELS = [
        'listing' => 'Listing',
        'check_in' => 'Move-in inspection',
        'check_out' => 'Move-out inspection',
        'renovation' => 'Renovation',
        'other' => 'Other',
    ];

    private static function purposeLabel(string $purpose): string
    {
        return isset(self::PURPOSE_LABELS[$purpose]) ? ExportLanguage::t(self::PURPOSE_LABELS[$purpose]) : ucfirst(str_replace('_', ' ', $purpose));
    }

    private static function formatCapturedDate(string $capturedAt): string
    {
        return ExportLanguage::date($capturedAt);
    }

    private function buildPageChrome(float $pageWidth, float $pageHeight, string $footerLabel, int $pageIndex, int $totalPages): string
    {
        $footerText = ExportLanguage::t('%s  -  Page %d of %d', $footerLabel, $pageIndex, $totalPages);
        $ascii = $this->toWinAnsi($footerText);
        $escaped = str_replace(['\\', '(', ')'], ['\\\\', '\\(', '\\)'], $ascii);
        $stream = "q\n" . $this->rgOp(self::INK_MUTED) . "\nBT\n/F1 8 Tf\n1 0 0 1 24 16 Tm\n({$escaped}) Tj\nET\nQ\n";

        return rtrim($stream);
    }

    private function roomLabelFor(array $floorPlan, ?string $roomId): ?string
    {
        if ($roomId === null) {
            return ExportLanguage::t('Whole unit');
        }
        foreach ($floorPlan['rooms'] as $room) {
            if ($room['room_id'] === $roomId) {
                return $room['label'];
            }
        }
        return null;
    }

    private function buildImagePageContentStream(array $imagePage, int $imgObjNum): string
    {
        $drawWidth = $imagePage['drawWidth'];
        $drawHeight = $imagePage['drawHeight'];
        $x = $imagePage['imageX'];
        $y = $imagePage['imageY'];

        $stream = '';
        if ($imagePage['header'] !== []) {
            $stream .= $this->textLinesStream($imagePage['header'], self::PAGE_MARGIN_X, self::PAGE_TOP_Y) . "\n";
        }
        $stream .= "q\n{$drawWidth} 0 0 {$drawHeight} {$x} {$y} cm\n/Im{$imgObjNum} Do\nQ\n";
        if ($imagePage['below'] !== []) {
            $stream .= $this->textLinesStream($imagePage['below'], $x, $y - 14);
        }

        return rtrim($stream);
    }


    private function paginate(array $lines): array
    {
        $maxLinesPerPage = intdiv(self::PAGE_TOP_Y - self::PAGE_BOTTOM_MARGIN_Y, self::LINE_HEIGHT) + 1;
        $pages = array_chunk($lines, max($maxLinesPerPage, 1));
        return $pages === [] ? [[]] : $pages;
    }


    private function buildTextLines(array $floorPlan, string $layout = 'auto', string $unit = UnitFormatter::METRIC, ?string $label = null, ?FloorPlanStyle $planStyle = null, bool $headerPrinted = false): array
    {
        $planStyle ??= FloorPlanStyle::from('default');
        $lines = [];
        $add = static function (string $text, string $style = 'body', array $extra = []) use (&$lines): void {
            $lines[] = [...['text' => $text, 'style' => $style], ...$extra];
        };

        if ($headerPrinted) {
            $add(ExportLanguage::t('Floor Plan Metrics'), 'title');
            $add('');
        } else {
            $add(ExportLanguage::t('Vuuro Scan - Floor Plan Metrics'), 'title');
            if ($label !== null && $label !== '') {
                $add($label, 'label');
            }
            $add('');
            $add(ExportLanguage::t('Property: %s   Unit: %s   Organisation: %s', $floorPlan['property_id'], $floorPlan['unit_id'], $floorPlan['organisation_id']));
            $add(ExportLanguage::t('Purpose: %s   Captured: %s', self::purposeLabel($floorPlan['purpose']), self::formatCapturedDate($floorPlan['captured_at'])));
            $add('');
            $add(
                $floorPlan['measurement_basis'] === 'indicative_nen2580_inspired'
                    ? ExportLanguage::t('Indicative, NEN2580-inspired measurements. This is NOT a certified survey.')
                    : ExportLanguage::t('Measurement basis: %s', $floorPlan['measurement_basis']),
                'italic'
            );
            $add('');
        }
        $roomGroups = $layout !== 'tiles' ? FloorGroups::split($floorPlan['rooms']) : [['floor' => null, 'rooms' => $floorPlan['rooms']]];
        $overlapHeadings = [];
        $groupHeadings = FloorGroups::headings($roomGroups);
        foreach ($layout !== 'tiles' ? $roomGroups : [] as $groupIndex => $roomGroup) {
            if (FloorGroups::isFusable($roomGroup['rooms']) && FusionOverlapDetector::detect($roomGroup['rooms']) !== []) {
                $overlapHeadings[] = $groupHeadings[$groupIndex];
            }
        }
        $hasOverlap = $overlapHeadings !== [];
        $orderedRooms = $floorPlan['rooms'];
        $roomHeadings = [];
        if (count($roomGroups) > 1) {
            $orderedRooms = [];
            foreach (FloorGroups::headings($roomGroups) as $groupIndex => $heading) {
                $roomHeadings[count($orderedRooms)] = $heading;
                foreach ($roomGroups[$groupIndex]['rooms'] as $groupRoom) {
                    $orderedRooms[] = $groupRoom;
                }
            }
        }
        if ($hasOverlap) {
            $add(
                count($roomGroups) > 1
                    ? ExportLanguage::t('WARNING: some rooms below overlap in captured position (%s) - verify against the real layout before use.', implode(', ', $overlapHeadings))
                    : ExportLanguage::t('WARNING: some rooms below overlap in captured position - verify against the real layout before use.'),
                'warning'
            );
            $add('');
        }
        $add(ExportLanguage::t('Rooms'), 'section');
        $totalArea = 0.0;
        foreach ($orderedRooms as $roomIndex => $room) {
            if (isset($roomHeadings[$roomIndex])) {
                $add($roomHeadings[$roomIndex], 'label');
            }
            $totalArea += $room['floor_area_m2'];
            $roomType = $room['room_type'] ?? null;
            $roomTypeValue = $roomType !== null ? ($roomType['confirmed'] ?? $roomType['guess'] ?? null) : null;
            $roomLabel = RoomType::displayLabelForRoom($room);
            $bulletHex = FloorPlanPalette::roomAccentFor($roomTypeValue) ?? '#9a958a';
            $nameOnOwnRows = mb_strlen($roomLabel, 'UTF-8') > 20;
            if ($nameOnOwnRows) {
                foreach (RoomLabelFit::lines($roomLabel, 60) as $nameIndex => $nameLine) {
                    $add($nameLine, 'room', $nameIndex === 0 ? ['bullet' => FloorPlanPalette::hexToRgb($bulletHex)] : []);
                }
            }
            $add(
                ExportLanguage::t(
                    '%-20s %12s   %14s   scan accuracy: %s',
                    $nameOnOwnRows ? '' : $roomLabel,
                    UnitFormatter::area($room['floor_area_m2'], $unit),
                    ExportLanguage::t('%s perimeter', UnitFormatter::length($room['perimeter_m'], $unit)),
                    ExportLanguage::t((string) $room['confidence'])
                ),
                'room',
                $nameOnOwnRows ? [] : ['bullet' => FloorPlanPalette::hexToRgb($bulletHex)]
            );
            if ($planStyle->showMetrics) {
            $heightM = $room['height_m'] ?? null;
            $volumeM3 = $room['volume_m3_indicative'] ?? null;
            if ($heightM !== null && $volumeM3 !== null) {
                $add(ExportLanguage::t('             %s height   %s indicative capacity', UnitFormatter::length($heightM, $unit), UnitFormatter::volume($volumeM3, $unit)), 'sub');
            } elseif ($heightM !== null) {
                $add(ExportLanguage::t('             %s height', UnitFormatter::length($heightM, $unit)), 'sub');
            }
            $openings = $room['openings'] ?? [];
            if ($openings !== []) {
                $counts = [];
                foreach ($openings as $opening) {
                    $counts[$opening['category']] = ($counts[$opening['category']] ?? 0) + 1;
                }
                $summary = implode(', ', array_map(
                    static fn (string $category, int $count) => ExportLanguage::openingCount($category, $count),
                    array_keys($counts),
                    array_values($counts)
                ));
                $add("             {$summary}", 'sub');
            }
            $walkPath = $room['walk_path_m'] ?? [];
            if ($planStyle->showWalkPath && count($walkPath) >= 2) {
                $add(ExportLanguage::t('             walk path: %d point(s) recorded', count($walkPath)), 'sub');
            }
            $objects = $room['objects'] ?? [];
            if ($objects !== []) {
                $objectCounts = [];
                foreach ($objects as $object) {
                    $objectCounts[$object['category']] = ($objectCounts[$object['category']] ?? 0) + 1;
                }
                $objectSummary = implode(', ', array_map(
                    static fn (string $category, int $count) => "{$count} " . ExportLanguage::objectName($category),
                    array_keys($objectCounts),
                    array_values($objectCounts)
                ));
                $add(ExportLanguage::t('             detected objects: %s', $objectSummary), 'sub');
                }
            }
            if ($planStyle->showNotes) {
                $roomNotes = array_values(array_filter(
                    $floorPlan['notes'],
                    static fn (array $note) => ($note['room_id'] ?? null) === $room['room_id']
                ));
                foreach ($roomNotes as $note) {
                    $tags = is_array($note['tags'] ?? null) ? $note['tags'] : [];
                    $prefix = ExportLanguage::t(in_array('missing_item', $tags, true) ? 'missing item: ' : 'note: ');
                    foreach ($this->wrapTextLines($note['text'], 85) as $i => $wrapped) {
                        $add($i === 0 ? "             {$prefix}{$wrapped}" : "                   {$wrapped}", 'sub');
                    }
                    if ($tags !== []) {
                        $labels = array_map(
                            static fn (string $tagValue) => \VuuroScan\InspectionTag::labelFor($tagValue),
                            $tags
                        );
                        $add('             ' . ExportLanguage::t('tags:') . ' ' . implode(', ', $labels), 'sub');
                    }
                }
            }
        }
        $add('');
        $floorTotals = FloorGroups::floorTotals($floorPlan['rooms']);
        if (count($floorTotals) > 1) {
            $add(ExportLanguage::t('Totals per floor'), 'section');
            foreach ($floorTotals as $floorTotal) {
                $add(ExportLanguage::t('- %s: %s, %d room(s)', $floorTotal['label'], UnitFormatter::area($floorTotal['area_m2'], $unit), $floorTotal['rooms']), 'sub');
            }
            $add('');
        }
        $add(ExportLanguage::t('Total indicative area: %s across %d room(s)', UnitFormatter::area($totalArea, $unit), count($floorPlan['rooms'])), 'small');

        if ($planStyle->showNotes) {
            $unitNotes = array_values(array_filter(
                $floorPlan['notes'],
                static fn (array $note) => ($note['room_id'] ?? null) === null
            ));
            if ($unitNotes !== []) {
            $add('');
            $add(ExportLanguage::t('Whole-unit notes'), 'section');
            foreach ($unitNotes as $note) {
                foreach ($this->wrapTextLines($note['text'], 90) as $i => $wrapped) {
                    $add($i === 0 ? "- {$wrapped}" : "  {$wrapped}", 'sub');
                }
                $tags = is_array($note['tags'] ?? null) ? $note['tags'] : [];
                if ($tags !== []) {
                    $labels = array_map(
                        static fn (string $tagValue) => \VuuroScan\InspectionTag::labelFor($tagValue),
                        $tags
                    );
                    $add('  ' . ExportLanguage::t('tags:') . ' ' . implode(', ', $labels), 'sub');
                }
            }
        }

        if ($floorPlan['photos'] !== [] || $floorPlan['notes'] !== []) {
            $add('');
            $add(ExportLanguage::t('Photos attached: %d   Notes attached: %d', count($floorPlan['photos']), count($floorPlan['notes'])), 'small');
            }
        }

        return $lines;
    }


    private function changesLines(array $changes, string $unit): array
    {
        $lines = [];
        $add = static function (string $text, string $style = 'body') use (&$lines): void {
            $lines[] = ['text' => $text, 'style' => $style];
        };
        $earlier = $changes['earlier'] ?? [];
        $earlierPurpose = (string) ($earlier['purpose'] ?? '');
        $earlierDate = self::formatCapturedDate((string) ($earlier['captured_at'] ?? $earlier['created_at'] ?? ''));
        $roomName = static fn (array $room): string => RoomType::localizedLabel(trim((string) ($room['label'] ?? $room['room_label'] ?? ''))) . (is_string($room['floor'] ?? null) && trim($room['floor']) !== '' ? ' (' . trim($room['floor']) . ')' : '');
        $thresholds = $changes['thresholds'] ?? [];
        $rooms = $changes['rooms'] ?? [];

        $add('');
        $add(ExportLanguage::t($earlierPurpose === 'check_in' ? 'Changes since check-in' : 'Changes since the earlier scan'), 'section');
        $intro = ExportLanguage::t(
            'Compared with the %s scan of %s. Indicative: both scans are mobile LiDAR captures, so areas can differ slightly without any real change. A room counts as changed above %s or %s%%.',
            strtolower(self::purposeLabel($earlierPurpose)),
            $earlierDate,
            UnitFormatter::area((float) ($thresholds['area_change_m2'] ?? 0.0), $unit),
            preg_replace('/[.,]0$/', '', ExportLanguage::number((float) ($thresholds['area_change_percent'] ?? 0.0), 1))
        );
        foreach ($this->wrapTextLines($intro, 105) as $wrapped) {
            $add($wrapped, 'italic');
        }

        $hasChanges = false;
        if (($rooms['changed'] ?? []) !== []) {
            $hasChanges = true;
            $add('');
            $add(ExportLanguage::t('Rooms with a different indicative area'), 'room');
            foreach ($rooms['changed'] as $room) {
                $percent = $room['area_change_percent'] ?? null;
                $add(sprintf(
                    '- %s: %s -> %s (%s%s%s)',
                    $roomName($room),
                    UnitFormatter::area((float) $room['earlier_area_m2'], $unit),
                    UnitFormatter::area((float) $room['later_area_m2'], $unit),
                    $room['area_change_m2'] > 0 ? '+' : '',
                    UnitFormatter::area((float) $room['area_change_m2'], $unit),
                    $percent === null ? '' : ', ' . ($percent > 0 ? '+' : '') . ExportLanguage::number((float) $percent, 1) . '%'
                ), 'sub');
            }
        }
        if (($rooms['added'] ?? []) !== []) {
            $hasChanges = true;
            $add('');
            $add(ExportLanguage::t('Rooms in this scan only'), 'room');
            foreach ($rooms['added'] as $room) {
                $add(sprintf('- %s: %s', $roomName($room), UnitFormatter::area((float) $room['area_m2'], $unit)), 'sub');
            }
        }
        if (($rooms['not_matched'] ?? []) !== []) {
            $hasChanges = true;
            $add('');
            $add(ExportLanguage::t('Rooms from the earlier scan not matched'), 'room');
            foreach ($this->wrapTextLines(ExportLanguage::t('Not matched means no room with the same name and floor was found. It does not mean the room was removed.'), 105) as $wrapped) {
                $add($wrapped, 'italic');
            }
            foreach ($rooms['not_matched'] as $room) {
                $add(sprintf('- %s: %s', $roomName($room), UnitFormatter::area((float) $room['area_m2'], $unit)), 'sub');
            }
        }
        if (($changes['objects_gone'] ?? []) !== []) {
            $hasChanges = true;
            $add('');
            $add(ExportLanguage::t('Objects from the earlier scan not found again'), 'room');
            foreach ($changes['objects_gone'] as $object) {
                $count = (int) ($object['count'] ?? 1);
                $add(sprintf('- %s: %s%s', $roomName($object), $object['name'], $count > 1 ? " x{$count}" : ''), 'sub');
            }
        }
        $notes = $changes['notes_added'] ?? [];
        $photos = $changes['photos_added'] ?? [];
        if ($notes !== [] || $photos !== []) {
            $hasChanges = true;
            $add('');
            $add(ExportLanguage::t('Notes and photos in this scan'), 'room');
            foreach ($notes as $note) {
                $where = is_string($note['room_label'] ?? null) && $note['room_label'] !== '' ? $note['room_label'] : ExportLanguage::t('Whole unit');
                $tagText = $note['tags'] !== [] ? ' [' . implode(', ', array_map(static fn (string $tag) => \VuuroScan\InspectionTag::labelFor($tag), $note['tags'])) . ']' : '';
                foreach ($this->wrapTextLines("{$where}{$tagText}: {$note['text']}", 90) as $i => $wrapped) {
                    $add($i === 0 ? "- {$wrapped}" : "  {$wrapped}", in_array('damage', $note['tags'], true) ? 'warning' : 'sub');
                }
            }
            if ($photos !== []) {
                $damagePhotos = count(array_filter($photos, static fn (array $photo): bool => in_array('damage', $photo['tags'], true)));
                $add(ExportLanguage::t('Photos: %d (%d tagged damage), on the photo pages', count($photos), $damagePhotos), 'sub');
            }
        }
        if (!$hasChanges) {
            $add('');
            $add(ExportLanguage::t('No room changed above the threshold, and nothing else was added or missing.'), 'sub');
        }
        return $lines;
    }

    private function wrapTextLines(string $text, int $maxChars): array
    {
        return TextWrap::lines($text, $maxChars);
    }

    private function rgOp(array $rgb): string
    {
        return sprintf('%.3f %.3f %.3f rg', $rgb[0] / 255, $rgb[1] / 255, $rgb[2] / 255);
    }

    private function toWinAnsi(string $text): string
    {
        $converted = @iconv('UTF-8', 'Windows-1252//TRANSLIT//IGNORE', $text);
        if ($converted === false) {
            $converted = preg_replace('/[^\x20-\x7E]/', '-', $text) ?? $text;
        }
        return $converted;
    }


    private function buildContentStream(array $lines): string
    {
        return $this->textLinesStream($lines, self::PAGE_MARGIN_X, self::PAGE_TOP_Y);
    }

    private function textLinesStream(array $lines, float $x, float $startY): string
    {
        $stream = '';
        $y = $startY;
        foreach ($lines as $line) {
            if ($line['style'] === 'warning') {
                $stream .= "q\n" . $this->rgOp([250, 214, 212]) . "\n0 " . ($y - 4) . ' ' . self::PAGE_WIDTH . ' ' . self::LINE_HEIGHT . " re\nf\nQ\n";
            }
            if ($line['style'] === 'section') {
                $stream .= "q\n" . $this->rgOp(self::ACCENT) . "\n" . $x . ' ' . ($y - 4) . ' 24 2 re' . "\nf\nQ\n";
            }
            if (isset($line['bullet'])) {
                $stream .= "q\n" . $this->rgOp($line['bullet']) . "\n" . ($x - 14) . ' ' . ($y - 1) . " 8 8 re\nf\n"
                    . $this->rgOp(self::BORDER) . "\n1 w\n" . ($x - 14) . ' ' . ($y - 1) . " 8 8 re\nS\nQ\n";
            }
            if ($line['text'] !== '') {
                [$font, $size] = self::STYLE_FONTS[$line['style']];
                $color = self::STYLE_COLORS[$line['style']] ?? self::INK;




                $ascii = $this->toWinAnsi($line['text']);
                $escaped = str_replace(['\\', '(', ')'], ['\\\\', '\\(', '\\)'], $ascii);
                $stream .= 'q' . "\n" . $this->rgOp($color) . "\nBT\n/{$font} {$size} Tf\n1 0 0 1 {$x} {$y} Tm\n({$escaped}) Tj\nET\nQ\n";
            }
            $y -= self::LINE_HEIGHT;
        }
        return rtrim($stream);
    }


    private function assemblePdf(array $objects): string
    {
        $pdf = "%PDF-1.4\n";
        $offsets = [];

        foreach ($objects as $number => $body) {
            $offsets[$number] = strlen($pdf);
            $pdf .= "{$number} 0 obj\n{$body}\nendobj\n";
        }

        $xrefOffset = strlen($pdf);
        $count = count($objects) + 1;
        $pdf .= "xref\n0 {$count}\n";
        $pdf .= "0000000000 65535 f \n";
        for ($i = 1; $i <= count($objects); $i++) {
            $pdf .= sprintf("%010d 00000 n \n", $offsets[$i]);
        }

        $pdf .= "trailer\n<< /Size {$count} /Root 1 0 R >>\n";
        $pdf .= "startxref\n{$xrefOffset}\n%%EOF";

        return $pdf;
    }
}
