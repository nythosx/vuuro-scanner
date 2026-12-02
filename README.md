# Golden response: verified findings for Claude Code

I re-read the compiled source and traced every claim from all five AI responses against the actual code. Below are only the findings I could verify. Each claim I could not verify is listed at the end so you know what not to re-report.

---

## 1. Bugs to fix before shipping

### B1. Two CI jobs fail before running any test

**Files:** `.github/workflows/scan-service-ci.yml`, `.gitlab-ci.yml`

Both run `php tests/tour_stand_strings_test.php`. **That file does not exist** — the compiled source contains `scan-service/tests/tour_strings_test.php` but not `tour_stand_strings_test.php`. Both jobs fail with "Could not open input file" before any test runs. `tests/tour_strings_test.php` and `tests/wall_texture_projection_test.php` exist but neither is run in either CI.

**Fix:** Add `scan-service/tests/tour_stand_strings_test.php` (same shape as `tour_strings_test.php`, reading `tour-stand-strings.js`), or remove the line from both configs. Add `php tests/tour_strings_test.php` and `php tests/wall_texture_projection_test.php` to both jobs.

### B2. Dollhouse painter paints walls on open-plan edges

**File:** `scan-service/public/tour/tour-dollhouse-paint.js` — `wallEdges()`, `roomJobs()`

`wallEdges()` creates an edge for every outline edge and `roomJobs()` paints all of them. `room.open_edges` is never read. The GLB omits those walls (split/trim rooms); the browser paints a solid wall in the gap.

**Fix:** Filter open edges:

```js
const open = new Set(room.open_edges || []);
const roomEdges = edges.filter(
  (e) => e.roomIndex === roomIndex && !open.has(e.index),
);
```

### B3. Dollhouse painter paints over door and window holes

**File:** `scan-service/public/tour/tour-dollhouse-paint.js` — `paintWall()`

`paintWall()` paints the full rectangle `[a, 0] … [b, height]` with no opening split. The server's GLB has real door/window holes at that inner-face position (`DollhouseGltfWriter::openingSpans`). The painted wall is drawn with negative `polygonOffset(-1.0, -2.0)` (`tour-dollhouse.js`, `renderPart`), so it sits in front and covers the hole. On any room with a door or window, the tenant sees a solid painted wall.

**Fix:** Pass `room.openings` into `paintWall()` and split the edge into solid spans the same way `DollhouseGltfWriter::openingSpans()` does, painting only those spans.

### B4. `enableDepthIfAvailable` drops the world map on “continue this scan”

**File:** `ios-app/Sources/Capture/PhotoTour/RoomPhotoCaptureCoordinator.swift` — `init`, `enableDepthIfAvailable()`

`MultiRoomCaptureCoordinator.startRelocalizing(with:)` runs `ARWorldTrackingConfiguration` with `initialWorldMap = map`. The depth re-run then runs a **fresh** `ARWorldTrackingConfiguration` with no `initialWorldMap`. `RoomPhotoCaptureCoordinator.init` doesn't accept a map and no caller passes one (`beginPhotoStepOrContinue` and `beginPhotoStep` both pass `structureOriginM` only). ARKit consumes `initialWorldMap` at `run` time; the next `run` starts without one, so the relocalized map is lost and the spot photos can be written in a different frame from the fused plan. This is the exact violation of hard rule 1 on the continue path.

**Fix:** Add `initialWorldMap: ARWorldMap?` to `RoomPhotoCaptureCoordinator.init`, thread `MultiRoomCaptureCoordinator.loadedWorldMap` through `beginPhotoStepOrContinue`, and in `enableDepthIfAvailable`:

```swift
if let map = initialWorldMap { configuration.initialWorldMap = map }
```

Note: `ARFrame.worldMap` is not a standard property; use `arSession.getCurrentWorldMap` (async) or the stored `ARWorldMap` — do not use the reviewer's `arSession.currentFrame?.worldMap` snippet.

**Device-only for the jump magnitude; the missing map is a concrete code gap.**

### B5. Photo step waits up to 5 s on a compass that may not arrive, showing no UI

**File:** `ios-app/Sources/Capture/MultiRoomCaptureFlowView.swift` — `beginPhotoStepOrContinue()`; also `RoomCaptureFlowStep.beginPhotoStep(for:)`

`beginPhotoStepOrContinue()` awaits `headingProvider.currentHeadingDeg()` **before** creating `RoomPhotoCaptureCoordinator`. `HeadingProvider` has a 5 s timeout. During that await `photoCaptureContext` is `nil` and `coordinator.state == .roomFinished`, so `showsMultiCaptureChrome` is false and `multiCaptureOverlay` is not shown. The AR feed is visible (session still running) but nothing indicates a transition.

**Fix:** Show a `ProgressView` overlay while awaiting, or start the photo step immediately and rely on the existing `headingDeg(compassHeadingDeg: nil, …)` fallback for the first photo. Apply the same change to `RoomCaptureFlowStep`.

### B6. RoomPlan view stays mounted through the photo step

**File:** `ios-app/Sources/Capture/MultiRoomCaptureFlowView.swift` — `captureScreen`

Inside `captureScreen`, `MultiRoomCaptureScreen(coordinator: coordinator)` sits in the `ZStack`, and `if let photoCaptureContext { RoomPhotoCaptureOverlay(...) }` is added as a **sibling** (`@ViewBuilder` at the end of `captureScreen`, same level as the `.onAppear` modifiers). The RoomPlan view is never removed, so `RoomCaptureHostView.dismantle` never fires and `tearDownIfDetached` never runs. `LiveCameraPreview` (`ARSCNView`) and the still-mounted `RoomCaptureView` both render the same AR session.

**Fix:** Gate the screen on `photoCaptureContext == nil`:

```swift
if photoCaptureContext == nil {
    MultiRoomCaptureScreen(coordinator: coordinator).ignoresSafeArea(edges: .top)
}
```

The single-room `RoomCaptureFlowStep` already does this by swapping the whole body.

### B7. Manual shutter is enabled during automatic 360-spot capture

**File:** `ios-app/Sources/Capture/PhotoTour/RoomPhotoCaptureView.swift` — `shutterButton`

```swift
.disabled(coordinator.isCapturing || coordinator.isMaximumReached)
```

`isCapturingStand` is not in the list. Tapping during auto-capture calls `capturePhoto()` with the current `standId`, adding a photo to the stand that does not fill any cell (`captureStandSectorIfNew` only inserts after `capturePhoto()` returns, and only inside the loop). The photo is counted in `standPhotoCount` and uploaded, but the sector rings do not advance.

**Fix:** Add `|| coordinator.isCapturingStand` to the disabled condition. If manual “capture now” is wanted, expose a method that only captures a new cell and inserts it.

### B8. Deleting a photo during an active 360 spot leaves the sector marked as captured

**File:** `ios-app/Sources/Capture/PhotoTour/RoomPhotoCaptureCoordinator.swift` — `deletePhoto`, `captureStandSectorIfNew`

`deletePhoto` removes the photo, calls `rebuildCoverage()`, updates `photoCount` and `coveragePercent`, and touches nothing else. `capturedStandSectors` is untouched, so the auto-capture loop will never retake that direction, and the rings still show it as filled. The gallery is reachable during capture: `photoStack` (in `RoomPhotoCaptureView`) has no `isCapturingStand` gate, and `photoPreviewSheet` exposes a delete button that calls `coordinator.deletePhoto`. The tenant can finish a spot with a real hole.

**Fix (smallest safe):** Block deletion of a photo whose `standId == currentStandId` while `isCapturingStand`. Alternatively, remove the corresponding cell from `capturedStandSectors` and refresh `standSectorCount`. Also call `refreshStandSuggestion()` after any stand photo deletion — `standPositionsLocal` / `suggestedStandPositionLocal` are currently stale.

### B9. Deleting a 360 photo leaves its depth file

**File:** `ios-app/Sources/Capture/PhotoTour/RoomPhotoStore.swift` — `deletePhoto`

```swift
let photoURL = dir.appendingPathComponent("\(localId).jpg")
try? fileManager.removeItem(at: photoURL)
// manifest update only
```

`\(localId).depth` is never removed. Every deleted 360 photo leaves its depth file until the whole capture group is cleared.

**Fix:**

```swift
try? fileManager.removeItem(at: dir.appendingPathComponent("\(localId).depth"))
```

### B10. Stacked floors are treated as one floor when deciding exterior vs interior

**File:** `scan-service/public/tour/tour-dollhouse-paint.js` — `wallEdges`

The shared-edge test compares only 2D segments:

```js
if (
  segmentDistance(mx, mz, other.ax, other.az, other.bx, other.bz) <
  SHARED_EDGE_M
) {
  edge.exterior = false;
  return;
}
```

No `baseY` check. `pose.y` exists on every edge but is never consulted. Two rooms on different floors with the same footprint mark each other's walls as interior, so `fadesFor` in `tour-dollhouse.js` skips them (it does `if (!edge || !edge.exterior) continue;`) and the interior inset is used.

**Fix:** Compare `edge.baseY` (or the floor key) and skip across floors:

```js
if (Math.abs((edge.baseY||0) - (other.baseY||0)) > 0.01) continue;
```

Attach `baseY` from `pose.y` when building edges.

### B11. “Too close to a wall for a 360 spot” warning fires during ordinary wall-photo capture

**File:** `ios-app/Sources/Capture/PhotoTour/RoomPhotoCaptureCoordinator.swift` — `updateCaptureWarnings()`

```swift
if walkthroughEnabled, let position = livePositionLocal(), outlineLocal.count >= 3,
   Self.distanceToOutline(position, outline: outlineLocal) < Self.standWallClearanceM {
    warnings.append(.nearWall)
}
```

No gate on `isCapturingStand` or `currentStandId`. `sampleWalkPosition()` calls `updateCaptureWarnings()` every 500 ms during normal wall-photo capture too, so a user holding the phone near a wall sees a message that only makes sense for a 360 spot.

**Fix:** Add `isCapturingStand` (or `currentStandId != nil`) to the guard.

### B12. `renderStandView` silently exits walkthrough on a single-photo stand

**File:** `scan-service/public/tour/tour.js` — `renderStandView()`

When `currentStand.photo_ids.length <= 1`, the code sets `state.mode = 'photos'`, `state.walkthroughMode = 'photos'`, and `render()` before ever calling `TourStands.render`. A valid neighbour with one photo (old data or a partial capture) kicks the tenant out of walkthrough. `TourStands.render`’s `renderSinglePhotoFallback()` is therefore unreachable through this path.

**Fix:** Remove the short-circuit and let `TourStands.render` handle the fallback, or exclude single-photo stands from `neighbours` in `TourStands` and from the strip.

### B13. `.gitlab-ci.yml` mixes a Docker `image` with a Windows shell runner

**File:** `.gitlab-ci.yml` — `scan-service-net`, `scan-service-docker-build`

Both jobs declare `image: php:8.3-cli` but also `tags: [windows-shell]`, and the scripts use PowerShell (`Get-Process`, `$projectRoot`, `\`). A shell runner ignores `image`; PHP must already be on the Windows runner. The two keys are mutually exclusive in a working GitLab definition.

**Fix:** Pick one — Docker executor with POSIX shell and `image: php:8.3-cli`, or Windows shell runner with PHP 8.3 on `PATH` and no `image` key.

---

## 2. Spec / design inconsistencies to resolve

### S1. `features.walkthrough` disagrees with the brief

**File:** `scan-service/src/Export/TourStands.php` — `compute()`

Code: `$walkthrough = $capturedPhotoCounts !== [] && max($capturedPhotoCounts) >= 2` — i.e. **any single stand has ≥ 2 photos**.
Brief: _“true when at least one room has 2 or more spots.”_
Two-photo stand in one room: code true, brief false. Two single-photo stands in one room: code false, brief true.

`tests/tour_stands_test.php` asserts the code’s meaning, so this is spec/code drift, not a test failure. Decide and update the loser.

### S2. Old clustered multi-photo stands never enable walkthrough

**File:** `scan-service/src/Export/TourStands.php` — `compute()` (`$capturedPhotoCounts` block)

`$capturedPhotoCounts` is populated only from photos with a stored `stand_id`. Old wall photos cluster in `buildStands()`, but their clustered stands never contribute to `$walkthrough`. A session that only has an old clustered stand with 2 photos therefore shows the stand but leaves `features.walkthrough` false. If walkthrough is meant to work on old data, derive `$walkthrough` from `$standsByRoom` after clustering.

### S3. Unstored photos never join stored stands

**File:** `scan-service/src/Export/TourStands.php` — `buildStands()`

```php
foreach ($stands as $index => $stand) {
    if ($stand['stand_id'] !== null) {
        continue;
    }
    ...
}
```

A wall photo 0.5 m from a 360 spot cannot join it; it becomes its own one-photo stand. The test `Captured stands do not link to wall-photo stands` asserts this, so it may be deliberate — but nothing in the code documents that. Either merge (two-pass clustering: seed stored stands, then assign every unstored photo to its nearest stand within `STAND_RADIUS_M`) or add a comment making the intent explicit.

### S4. `?embed=1&view=all` is a no-op

**Files:** `scan-service/public/tour/tour.js` — `readStartView()`, `applyStartView()`, `onLoaded`

`readStartView()` returns `'all'` when no `view` is set, but `applyStartView()` has no `all` branch and `onLoaded` sets `state.mode = 'plan'`. The toolbar does expose walkthrough when `features.walkthrough` is true, but the tenant lands on plan, not on a stand.

**Fix (smallest reuse):** In `applyStartView`, if `view === 'all'` and `features.walkthrough === true`, call `firstStandFromCurrent()` and switch to stand mode. Otherwise stay on plan. This makes `?embed=1&view=all` a real single-viewer embed with the existing toolbar. No new renderer needed.

### S5. Route `#/stand/<id>/<photoIndex>` ignores `photoIndex`

**Files:** `scan-service/public/tour/tour-route.js` (parses it), `tour.js` `applyParsedUrl` (drops it), `TourStands.render` (never receives it)

Either use `photoIndex` to set the initial view rotation in `TourStands.render`, or remove it from the format. Leaving it parsed-but-ignored is a silent contract that a later change will assume is honoured.

### S6. Dutch UI is inconsistent

**File:** `scan-service/public/tour/tour-strings.js` (`menu_dollhouse: 'Dollhouse'`, `dollhouse_unavailable: 'Dollhouse …'`, `dollhouse_load_failed: '… dollhouse …'`) vs `tour-stand-strings.js` (`embed_tab_dollhouse: 'Poppenhuis'`)

Use `Poppenhuis` consistently in Dutch, or leave `Dollhouse` everywhere and change `embed_tab_dollhouse`. Pick one.

---

## 3. Device-only verification (do not close from the simulator)

- **R1 (world origin after the depth re-run on a continued scan).** The missing `initialWorldMap` is a concrete code gap (B4). Even after fixing, confirm on a real iPhone with a continued/relocalized scan that the spot photos stay aligned to the RoomPlan outline.
- **R2 (camera height).** `tour-dollhouse-paint.js` hard-codes `EYE_HEIGHT_M = 1.4`; `tour-stands.js` uses `m[13]` with a 0.6–2.4 m plausibility window (better, but `m[13]` is ARKit world height, not height above the floor). Neither viewer has a floor-relative value to use. Store `frame.camera.transform.columns.3.y − room.floors.first.transform.columns.3.y` per photo or export `floor_y_m` per room in `tour.json`; only a real capture quantifies the error.
- **R3 (photo orientation / ARKit axes).** `.right`/`.left`/`.up`/`.down` branches in `photoPose` and `cameraFor` match iOS `imageOrientation()`. Verify on a real iPhone held in portrait, both landscape directions, and upside down, and open one on-disk JPEG to confirm EXIF orientation 1.
- **R4 (depth format).** `extractDepthData` assumes `kCVPixelFormatType_DepthFloat32` and `kCVPixelFormatType_OneComponent8`; it checks width/height but not `CVPixelBufferGetPixelFormatType`. The little-endian `UInt16` millimetres, stride, and high-confidence filter look correct for those formats. Confirm on device; add the pixel-format checks.

---

## 4. Smaller improvements (real, but not blocking)

- **B14. `enableDepthIfAvailable` and the single-room flow.** `RoomCaptureFlowStep.beginPhotoStep(for:)` also runs before the depth re-run and takes the same `initialWorldMap` gap; apply the same fix.
- **B15. `deletePhoto` and `refreshStandSuggestion`.** Deleting any stand photo leaves `standPositionsLocal` / `suggestedStandPositionLocal` stale. Call `refreshStandSuggestion()` after `photos.removeAll`.
- **B16. Server accepts a depth file without dimensions.** `public/index.php` moves the depth file and sets `depth_url`, but `depth_width`/`depth_height` stay `0`. `Photo360Repository::serialize` then emits `depth_width: null` with `has_depth: true`. Add:
  ```php
  $hasDepthFile = isset($_FILES['depth']) && is_array($_FILES['depth']) && $_FILES['depth']['error'] === UPLOAD_ERR_OK;
  if ($hasDepthFile && (!isset($_POST['depth_width']) || !isset($_POST['depth_height']))) {
      respondError(422, 'invalid_depth_size', "'depth_width' and 'depth_height' are required with a depth file.");
      return;
  }
  ```
- **B17. `Viewer.stop()` leaks the background program and buffer.** `tour-dollhouse.js` deletes `this.program` but not `g.bg.prog` / `g.bg.buf` created in `initGl()`. Add the matching `deleteProgram` / `deleteBuffer`.
- **B18. No `webglcontextrestored` handler.** `tour-stands.js` only binds `webglcontextlost`. A transient loss permanently downgrades to the CSS fallback until the view is rebuilt. Add a restore handler that re-runs `initGl` and re-uploads textures.
- **B19. Resize in photos mode is a no-op.** `tour.js`’s resize listener handles plan and stand, not photos. Add `else if (state.mode === 'photos') { renderViewport(); }`.
- **B20. `renderSinglePhotoFallback()` is unreachable** through the current `tour.js` (B12). Either remove it or use it as the fallback.
- **B21. Stand-view minimap is drawn but CSS hides it.** `renderChrome` sets `els.minimap.hidden = false` and calls `renderMinimapStands` in stand mode, but `.tour-app.is-stand .tour-minimap { display: none; }` in `tour.css` forces it hidden. Either remove the CSS rule (adjust for overlap with the stand toolbar) or stop calling `renderMinimapStands` in stand mode. One source of truth.
- **B22. Painting can block the main thread.** `tour-dollhouse-paint.js` `paint()` uses `setTimeout(step, 0)` **between** parts, not inside. Each wall/floor is one synchronous job. Chunk rows (e.g. 16–32 rows per `setTimeout`), lower `TEXELS_PER_M`/`MAX_TEXTURE_EDGE`, or move to a Worker. Also consider lowering `MAX_TEXTURE_EDGE` to 768 for walls and releasing canvases after `textureForCanvas`.
- **B23. No total texture budget.** `MAX_TEXTURE_EDGE = 1024` per surface; a large home can allocate a lot of GPU memory. Add a cap and fall back to untextured walls when exceeded.
- **B24. `EXTERIOR_INSET_M` / `INTERIOR_INSET_M` are hand-copied** from `FloorPlanPalette::wallThicknessM`. Painter uses 0.077 / 0.032; server textured path uses 0.075 / 0.030 (deliberate 2 mm offset). Export the inset per mesh in GLB `extras`, or return `wall_insets` in `tour.json`.
- **B25. `photoPose` validates 12 of 16 transform elements.** `tour-stands.js` loops `i < 12`; `tour-dollhouse-paint.js` `cameraFor` loops `i < 16`. The spot viewer’s `photoPose` doesn’t return `m[12]`/`m[14]` (contrary to one reviewer’s claim), so there is no NaN propagation — but the two viewers disagree on how to handle a corrupt transform. Make them agree (16).
- **B26. Cutaway `wallEdges` shared test is midpoint-only.** Even with the floor check (B10), two same-floor rooms that touch only partially or at an angle misclassify. Use a collinear-overlap test similar to `RoomMeshBuilder::collinearOverlap` on the server, not just `segmentDistance` from the midpoint.
- **B27. Old-scan clustering produces one-photo spots.** `STAND_RADIUS_M = 0.75`; wall photos from the room centre are each their own stand. Consider raising to 1.2 m and merging one-photo stands into the nearest neighbour within 2 m. Pure server-side, covered by `tests/tour_stands_test.php`.
- **B28. Mixed session can default to a wall-photo cluster.** `TourStands::compute` unsets `captured` from the output, and `firstStandFromCurrent` picks any stand with `photo_ids.length > 1`. In a session with one real 360 spot and one 2-photo wall cluster, the wall cluster may be picked first. Either keep `captured` in `tour.json` and prefer captured stands in `firstStandFromCurrent`, or require ≥2 photos **with a camera transform** per stand for walkthrough-capable stands.
- **B29. Fused photos orphaned by pre-merge vs post-merge origin.** `beginPhotoStepOrContinue` saves the pre-merge min-X/Z of the raw room floor; `CapturedStructureExporter::structureOriginM` computes the post-`StructureBuilder` min-X/Z. `RoomPhotoUploader::originToleranceM = 0.01`. If `StructureBuilder` shifts the floor >1 cm, `pairByStructureOrigin` fails and `pairWithMethod` does not fall back to `capture_order` (server rooms have non-nil `structureOriginM`). Carry a stable room key (`CapturedRoom.identifier`) through `capture_room_id` and pair by it first; keep origin as a fallback with a looser tolerance. **Needs a real multi-room merge to confirm whether `StructureBuilder` actually shifts.**

---
