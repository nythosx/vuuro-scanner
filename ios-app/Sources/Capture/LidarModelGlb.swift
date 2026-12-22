import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

enum LidarModelGlb {
    static let skippedClasses: Set<UInt8> = [9]
    static let ceilingClass: UInt8 = 3
    static let floorClass: UInt8 = 2
    static let jpegQuality: CGFloat = 0.9
    static let maxBytes = 120 * 1_048_576
    static let webPixelBudget = 52 * 1024 * 768

    struct Part {
        let output: MeshPhotoTexturer.PartOutput
        let transform: simd_float4x4
    }

    struct StartView: Equatable {
        let position: SIMD3<Float>
        let target: SIMD3<Float>
    }

    struct RoomMark: Equatable {
        let center: SIMD3<Float>
        let areaM2: Float
        let widthM: Float
        let lengthM: Float
    }

    static let minimumRoomAreaM2: Float = 0.25
    static let minimumStartDistanceM: Float = 0.5

    struct Encoded {
        let data: Data
        let triangles: Int
        let photos: Int
    }

    private struct VertexKey: Hashable {
        let x: UInt32
        let y: UInt32
        let z: UInt32
        let u: UInt32
        let v: UInt32
        let red: UInt8
        let green: UInt8
        let blue: UInt8
    }

    private struct Builder {
        var bin = Data()
        var bufferViews: [[String: Any]] = []
        var accessors: [[String: Any]] = []

        mutating func view(_ bytes: Data, target: Int?) -> Int {
            pad()
            var view: [String: Any] = ["buffer": 0, "byteOffset": bin.count, "byteLength": bytes.count]
            if let target { view["target"] = target }
            bin.append(bytes)
            bufferViews.append(view)
            return bufferViews.count - 1
        }

        mutating func accessor(_ bytes: Data, componentType: Int, count: Int, type: String, target: Int = 34962, normalized: Bool = false, min: [Double]? = nil, max: [Double]? = nil) -> Int {
            var accessor: [String: Any] = ["bufferView": view(bytes, target: target), "componentType": componentType, "count": count, "type": type]
            if normalized { accessor["normalized"] = true }
            if let min { accessor["min"] = min }
            if let max { accessor["max"] = max }
            accessors.append(accessor)
            return accessors.count - 1
        }

        mutating func pad() {
            while bin.count % 4 != 0 { bin.append(0) }
        }
    }

    private struct PositionKey: Hashable {
        let x: UInt32
        let y: UInt32
        let z: UInt32
    }

    static func ceilingLevels(_ parts: [Part]) -> CeilingLine.Levels? {
        var points: [SIMD3<Float>] = []
        var floorHeights: [Float] = []
        for part in parts {
            let positions = floats(part.output.positions)
            guard positions.count == part.output.vertexCount * 3 else { continue }
            for group in part.output.groups where (group.classId == ceilingClass || group.classId == floorClass) && group.count >= 3 {
                let end = min(group.start + group.count, part.output.vertexCount)
                var vertex = group.start
                while vertex < end {
                    let moved = part.transform * SIMD4<Float>(positions[vertex * 3], positions[vertex * 3 + 1], positions[vertex * 3 + 2], 1)
                    if group.classId == ceilingClass {
                        points.append(SIMD3<Float>(moved.x, moved.y, moved.z))
                    } else {
                        floorHeights.append(moved.y)
                    }
                    vertex += 1
                }
            }
        }
        return CeilingLine.levels(ceilingPoints: points, floorHeights: floorHeights)
    }

    struct Cleanup {
        var world: [Float]
        var slots: [[Int32]]
        var dropped: [[Bool]]
        var ceiling = CeilingLine.Report()
        var fragments = MeshFragmentFilter.Report()
        var cut = CeilingCut.Report()

        func position(part: Int, vertex: Int) -> SIMD3<Float>? {
            guard slots.indices.contains(part), slots[part].indices.contains(vertex) else { return nil }
            let slot = slots[part][vertex]
            guard slot >= 0 else { return nil }
            let at = Int(slot) * 3
            return SIMD3<Float>(world[at], world[at + 1], world[at + 2])
        }

        func isDropped(part: Int, vertex: Int) -> Bool {
            dropped.indices.contains(part) && dropped[part].indices.contains(vertex) && dropped[part][vertex]
        }
    }

    static func trimmedHeights(_ parts: [Part]) -> (heights: [[Float]], report: CeilingLine.Report)? {
        guard ceilingLevels(parts) != nil, let cleaned = cleanup(parts, clean: false) else { return nil }
        let heights = cleaned.slots.map { slot in
            slot.map { $0 < 0 ? Float.nan : cleaned.world[Int($0) * 3 + 1] }
        }
        return (heights, cleaned.ceiling)
    }

    static func cleanup(_ parts: [Part], clean: Bool = true) -> Cleanup? {
        let levels = ceilingLevels(parts)
        var world: [Float] = []
        var starts: [(part: Int, vertex: Int)] = []
        var indices: [UInt32] = []
        var slots: [[Int32]] = []
        var weld: [PositionKey: Int32] = [:]
        for (partIndex, part) in parts.enumerated() {
            let positions = floats(part.output.positions)
            var slot = [Int32](repeating: -1, count: part.output.vertexCount)
            if positions.count == part.output.vertexCount * 3 {
                for group in part.output.groups where !skippedClasses.contains(group.classId) && group.classId != ceilingClass && group.count >= 3 {
                    let end = min(group.start + group.count - group.count % 3, part.output.vertexCount)
                    var vertex = group.start
                    while vertex < end {
                        if (vertex - group.start) % 3 == 0 {
                            starts.append((partIndex, vertex))
                        }
                        if slot[vertex] < 0 {
                            let moved = part.transform * SIMD4<Float>(positions[vertex * 3], positions[vertex * 3 + 1], positions[vertex * 3 + 2], 1)
                            let key = PositionKey(x: moved.x.bitPattern, y: moved.y.bitPattern, z: moved.z.bitPattern)
                            if let existing = weld[key] {
                                slot[vertex] = existing
                            } else {
                                let next = Int32(world.count / 3)
                                weld[key] = next
                                slot[vertex] = next
                                world.append(contentsOf: [moved.x, moved.y, moved.z])
                            }
                        }
                        indices.append(UInt32(slot[vertex]))
                        vertex += 1
                    }
                }
            }
            slots.append(slot)
        }
        weld = [:]
        guard !indices.isEmpty else { return nil }
        let faceCount = indices.count / 3
        var alive = [Bool](repeating: true, count: faceCount)
        var cutReport = CeilingCut.Report()
        var fragmentReport = MeshFragmentFilter.Report()
        if clean {
            if let levels {
                let beyond = CeilingCut.beyondCeiling(world: world, triangles: indices, alive: alive, levels: levels)
                for face in 0..<faceCount where beyond[face] {
                    alive[face] = false
                    cutReport.facesCut += 1
                }
            }
            let filtered = MeshFragmentFilter.keep(world: world, triangles: indices, alive: alive)
            fragmentReport = filtered.report
            alive = filtered.keep
        }
        var ceilingReport = CeilingLine.Report()
        if let levels {
            var kept: [UInt32] = []
            kept.reserveCapacity(indices.count)
            for face in 0..<faceCount where alive[face] {
                kept.append(contentsOf: indices[(face * 3)..<(face * 3 + 3)])
            }
            ceilingReport = CeilingLine.trim(world: &world, indices: kept, levels: levels)
        }
        var dropped = parts.map { [Bool](repeating: false, count: $0.output.vertexCount) }
        for (face, start) in starts.enumerated() where face < faceCount && !alive[face] {
            dropped[start.part][start.vertex] = true
        }
        var result = Cleanup(world: world, slots: slots, dropped: dropped)
        result.ceiling = ceilingReport
        result.fragments = fragmentReport
        result.cut = cutReport
        return result
    }

    static func encode(parts: [Part], images: [CGImage?], startView: StartView? = nil, rooms: [RoomMark] = [], ceilingColour: SIMD3<Float>? = nil, removeFragments: Bool = false) -> Result<Encoded, Error> {
        encode(parts: parts, photoCount: images.count, size: { slot in images[slot].map { ($0.width, $0.height) } }, image: { images[$0] }, startView: startView, rooms: rooms, ceilingColour: ceilingColour, removeFragments: removeFragments)
    }

    static func encode(parts: [Part], sources: [MeshPhotoTexturer.PhotoSource?], startView: StartView? = nil, rooms: [RoomMark] = [], ceilingColour: SIMD3<Float>? = nil, removeFragments: Bool = false) -> Result<Encoded, Error> {
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        return encode(
            parts: parts,
            photoCount: sources.count,
            size: { slot in sources[slot].flatMap { MeshPhotoTexturer.photoSize($0) } },
            image: { slot in sources[slot].flatMap { MeshPhotoTexturer.decodePhoto($0, context: context) } },
            startView: startView,
            rooms: rooms,
            ceilingColour: ceilingColour,
            removeFragments: removeFragments
        )
    }

    private static func encode(parts: [Part], photoCount: Int, size: (Int) -> (width: Int, height: Int)?, image load: (Int) -> CGImage?, startView: StartView?, rooms: [RoomMark], ceilingColour: SIMD3<Float>?, removeFragments: Bool) -> Result<Encoded, Error> {
        var builder = Builder()
        var materials: [[String: Any]] = []
        var materialIndex: [Int: Int] = [:]
        var textureIndex: [Int: Int] = [:]
        var imageEntries: [[String: Any]] = []
        var primitives: [[String: Any]] = []
        var triangles = 0
        let photoSlots = Set(parts.flatMap { part in part.output.groups.filter { !skippedClasses.contains($0.classId) && $0.count >= 3 && $0.slot >= 0 }.map(\.slot) })
        var usedRects: [Int: UVRect] = [:]
        for part in parts {
            let uvs = floats(part.output.uvs)
            guard uvs.count == part.output.vertexCount * 2 else { continue }
            for group in part.output.groups where !skippedClasses.contains(group.classId) && group.count >= 3 && group.slot >= 0 {
                let end = min(group.start + group.count - group.count % 3, part.output.vertexCount)
                var rect = usedRects[group.slot] ?? UVRect.empty
                for vertex in group.start..<max(group.start, end) {
                    rect.include(u: uvs[vertex * 2], v: uvs[vertex * 2 + 1])
                }
                usedRects[group.slot] = rect
            }
        }
        var wanted: [Int: UVRect] = [:]
        var photoPixels = 0
        for slot in photoSlots.sorted() {
            guard slot < photoCount, let dimensions = size(slot), let rect = usedRects[slot]?.padded(), rect.isValid else { continue }
            wanted[slot] = rect
            photoPixels += max(1, Int((Double(dimensions.width * dimensions.height) * Double(rect.area)).rounded()))
        }
        let scale = webScale(totalPixels: photoPixels)
        var shown: [Int: UVRect] = [:]
        for slot in wanted.keys.sorted() {
            guard let rect = wanted[slot] else { continue }
            let piece: (data: Data, rect: UVRect)? = autoreleasepool { () -> (data: Data, rect: UVRect)? in
                guard let full = load(slot) else { return nil }
                let area = rect.pixelArea(width: full.width, height: full.height)
                guard let part = full.cropping(to: area.crop), let data = jpeg(part, scale: scale) else { return nil }
                return (data, area.rect)
            }
            if let piece {
                imageEntries.append(["bufferView": builder.view(piece.data, target: nil), "mimeType": "image/jpeg"])
                textureIndex[slot] = imageEntries.count - 1
                shown[slot] = piece.rect
            }
        }
        let cleaned = cleanup(parts, clean: removeFragments)

        for (partIndex, part) in parts.enumerated() {
            let positions = floats(part.output.positions)
            let uvs = floats(part.output.uvs)
            let shades = part.output.colors.count == part.output.vertexCount * 12 ? floats(part.output.colors) : []
            guard positions.count == part.output.vertexCount * 3, uvs.count == part.output.vertexCount * 2 else {
                return .failure(PlainError(message: "The photo model has a part with mismatched points and photo positions."))
            }
            for group in part.output.groups where !skippedClasses.contains(group.classId) && group.count >= 3 {
                let range = group.start..<(group.start + group.count - group.count % 3)
                guard range.upperBound <= part.output.vertexCount else {
                    return .failure(PlainError(message: "The photo model has a group that runs past its points."))
                }
                var world: [Float] = []
                world.reserveCapacity(range.count * 3)
                var lower = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
                var upper = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
                var groupUVs: [Float] = []
                groupUVs.reserveCapacity(range.count * 2)
                var colors: [UInt8] = []
                colors.reserveCapacity(range.count * 4)
                var indices: [UInt32] = []
                indices.reserveCapacity(range.count)
                var lookup: [VertexKey: UInt32] = [:]
                lookup.reserveCapacity(range.count / 2)
                for vertex in range {
                    let first = range.lowerBound + (vertex - range.lowerBound) / 3 * 3
                    if let cleaned, cleaned.isDropped(part: partIndex, vertex: first) {
                        continue
                    }
                    let local = SIMD4<Float>(positions[vertex * 3], positions[vertex * 3 + 1], positions[vertex * 3 + 2], 1)
                    let moved = part.transform * local
                    var point = SIMD3<Float>(moved.x, moved.y, moved.z)
                    if let cleaned, let cleanedPoint = cleaned.position(part: partIndex, vertex: vertex) {
                        point = cleanedPoint
                    }
                    guard point.x.isFinite, point.y.isFinite, point.z.isFinite else {
                        return .failure(PlainError(message: "The photo model has a point that is not a number."))
                    }
                    let rawU = uvs[vertex * 2]
                    let rawV = uvs[vertex * 2 + 1]
                    let u: Float = rawU.isFinite ? rawU : 0
                    let v: Float = rawV.isFinite ? rawV : 0
                    let red = shadeByte(shades.isEmpty ? 1 : shades[vertex * 3])
                    let green = shadeByte(shades.isEmpty ? 1 : shades[vertex * 3 + 1])
                    let blue = shadeByte(shades.isEmpty ? 1 : shades[vertex * 3 + 2])
                    let key = VertexKey(x: point.x.bitPattern, y: point.y.bitPattern, z: point.z.bitPattern, u: u.bitPattern, v: v.bitPattern, red: red, green: green, blue: blue)
                    if let existing = lookup[key] {
                        indices.append(existing)
                        continue
                    }
                    let next = UInt32(world.count / 3)
                    lookup[key] = next
                    indices.append(next)
                    lower = simd_min(lower, point)
                    upper = simd_max(upper, point)
                    world.append(contentsOf: [point.x, point.y, point.z])
                    if let rect = shown[group.slot] {
                        let mapped = rect.map(u: u, v: v)
                        groupUVs.append(mapped.u)
                        groupUVs.append(mapped.v)
                    } else {
                        groupUVs.append(u)
                        groupUVs.append(v)
                    }
                    colors.append(contentsOf: [red, green, blue, 255])
                }
                guard !indices.isEmpty else { continue }
                let vertexCount = world.count / 3
                let position = builder.accessor(bytes(world), componentType: 5126, count: vertexCount, type: "VEC3", min: [Double(lower.x), Double(lower.y), Double(lower.z)], max: [Double(upper.x), Double(upper.y), Double(upper.z)])
                let texcoord = builder.accessor(bytes(groupUVs), componentType: 5126, count: vertexCount, type: "VEC2")
                let color = builder.accessor(Data(colors), componentType: 5121, count: vertexCount, type: "VEC4", normalized: true)
                let index = vertexCount <= Int(UInt16.max)
                    ? builder.accessor(indexBytes16(indices), componentType: 5123, count: indices.count, type: "SCALAR", target: 34963)
                    : builder.accessor(indexBytes32(indices), componentType: 5125, count: indices.count, type: "SCALAR", target: 34963)

                let key = (group.slot + 1) * 256 + Int(group.classId)
                if materialIndex[key] == nil {
                    var pbr: [String: Any] = ["metallicFactor": 0, "roughnessFactor": 1]
                    if let texture = textureIndex[group.slot] {
                        pbr["baseColorTexture"] = ["index": texture]
                    } else {
                        pbr["baseColorFactor"] = group.colourFill ? [1, 1, 1, 1] : [0.6, 0.6, 0.6, 1]
                    }
                    materials.append([
                        "name": "photo-\(group.slot)-class-\(group.classId)",
                        "pbrMetallicRoughness": pbr,
                        "doubleSided": true,
                        "extensions": ["KHR_materials_unlit": [String: Any]()],
                        "extras": ["class": Int(group.classId), "slot": group.slot]
                    ])
                    materialIndex[key] = materials.count - 1
                }
                primitives.append([
                    "attributes": ["POSITION": position, "TEXCOORD_0": texcoord, "COLOR_0": color],
                    "indices": index,
                    "material": materialIndex[key] ?? 0,
                    "mode": 4
                ])
                triangles += indices.count / 3
                if builder.bin.count > maxBytes {
                    return .failure(PlainError(message: "The photo model is larger than \(maxBytes / 1_048_576) MB, too big to send."))
                }
            }
        }
        guard !primitives.isEmpty else {
            return .failure(PlainError(message: "The photo model has no triangles to send."))
        }
        builder.pad()
        var gltf: [String: Any] = [
            "asset": ["version": "2.0", "generator": "Vuuro Scan LiDAR"],
            "extensionsUsed": ["KHR_materials_unlit"],
            "scene": 0,
            "scenes": [sceneEntry(startView: startView, rooms: rooms, ceilingColour: ceilingColour)],
            "nodes": [["mesh": 0]],
            "meshes": [["primitives": primitives]],
            "materials": materials,
            "accessors": builder.accessors,
            "bufferViews": builder.bufferViews,
            "buffers": [["byteLength": builder.bin.count]]
        ]
        if !imageEntries.isEmpty {
            gltf["images"] = imageEntries
            gltf["textures"] = imageEntries.indices.map { ["source": $0, "sampler": 0] }
            gltf["samplers"] = [["magFilter": 9729, "minFilter": 9987, "wrapS": 33071, "wrapT": 33071]]
        }
        guard JSONSerialization.isValidJSONObject(gltf) else {
            return .failure(PlainError(message: "The photo model description could not be written."))
        }
        let json: Data
        do {
            json = try JSONSerialization.data(withJSONObject: gltf, options: [.sortedKeys])
        } catch {
            return .failure(error)
        }
        let glb = container(json: json, bin: builder.bin)
        guard glb.count <= maxBytes else {
            return .failure(PlainError(message: "The photo model is larger than \(maxBytes / 1_048_576) MB, too big to send."))
        }
        return .success(Encoded(data: glb, triangles: triangles, photos: imageEntries.count))
    }

    static func sceneEntry(startView: StartView?, rooms: [RoomMark], ceilingColour: SIMD3<Float>? = nil) -> [String: Any] {
        var extras: [String: Any] = [:]
        if let startView, finite(startView.position), finite(startView.target), simd_distance(startView.position, startView.target) >= minimumStartDistanceM * 0.99 {
            extras["start_view"] = ["position": doubles(startView.position), "target": doubles(startView.target)]
        }
        let marks = rooms.filter { finite($0.center) && $0.areaM2.isFinite && $0.areaM2 >= minimumRoomAreaM2 && $0.widthM.isFinite && $0.lengthM.isFinite }
        if !marks.isEmpty {
            extras["rooms"] = marks.map { mark -> [String: Any] in
                ["center": doubles(mark.center), "area_m2": Double(mark.areaM2), "width_m": Double(mark.widthM), "length_m": Double(mark.lengthM)]
            }
        }
        if let ceilingColour, finite(ceilingColour) {
            let clamped = simd_clamp(ceilingColour, SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 1))
            extras["ceiling_colour"] = [clamped.x, clamped.y, clamped.z].map { (Double($0) * 1000).rounded() / 1000 }
        }
        var entry: [String: Any] = ["nodes": [0]]
        if !extras.isEmpty { entry["extras"] = extras }
        return entry
    }

    static func startView(cameraTransform: simd_float4x4, lookingToward center: SIMD3<Float>) -> StartView? {
        let position = SIMD3<Float>(cameraTransform.columns.3.x, cameraTransform.columns.3.y, cameraTransform.columns.3.z)
        let back = SIMD3<Float>(cameraTransform.columns.2.x, cameraTransform.columns.2.y, cameraTransform.columns.2.z)
        guard finite(position), finite(center), finite(back), simd_length(back) > 0.0001 else { return nil }
        let forward = -simd_normalize(back)
        let along = simd_dot(center - position, forward)
        let distance = max(along.isFinite ? along : 0, minimumStartDistanceM)
        return StartView(position: position, target: position + forward * distance)
    }

    static func roomMarks(from boxes: [LidarRoomBox]) -> [RoomMark] {
        boxes.compactMap { box -> RoomMark? in
            guard box.kind == "floor", let corners = box.corners, corners.count >= 3 else { return nil }
            let points = corners.compactMap { corner -> SIMD3<Float>? in
                guard corner.count == 3, corner.allSatisfy({ $0.isFinite }) else { return nil }
                return SIMD3<Float>(corner[0], corner[1], corner[2])
            }
            guard points.count == corners.count else { return nil }
            var twiceArea: Float = 0
            for index in points.indices {
                let a = points[index]
                let b = points[(index + 1) % points.count]
                twiceArea += a.x * b.z - b.x * a.z
            }
            let area = abs(twiceArea) / 2
            guard area.isFinite, area >= minimumRoomAreaM2 else { return nil }
            let lower = points.reduce(SIMD3<Float>(repeating: .greatestFiniteMagnitude)) { simd_min($0, $1) }
            let upper = points.reduce(SIMD3<Float>(repeating: -.greatestFiniteMagnitude)) { simd_max($0, $1) }
            let mean = points.reduce(SIMD3<Float>.zero, +) / Float(points.count)
            let middle = floorLabelPoint(points.map { SIMD2<Float>($0.x, $0.z) }) ?? SIMD2<Float>(mean.x, mean.z)
            let center = SIMD3<Float>(middle.x, mean.y, middle.y)
            return RoomMark(center: center, areaM2: area, widthM: upper.x - lower.x, lengthM: upper.z - lower.z)
        }
    }

    static func floorLabelPoint(_ polygon: [SIMD2<Float>]) -> SIMD2<Float>? {
        guard polygon.count >= 3 else { return nil }
        var twice: Float = 0
        var sumX: Float = 0
        var sumZ: Float = 0
        for index in polygon.indices {
            let a = polygon[index]
            let b = polygon[(index + 1) % polygon.count]
            let cross = a.x * b.y - b.x * a.y
            twice += cross
            sumX += (a.x + b.x) * cross
            sumZ += (a.y + b.y) * cross
        }
        guard abs(twice) > 1e-6 else { return nil }
        let centroid = SIMD2<Float>(sumX / (3 * twice), sumZ / (3 * twice))
        var crossings: [Float] = []
        for index in polygon.indices {
            let a = polygon[index]
            let b = polygon[(index + 1) % polygon.count]
            if (a.y > centroid.y) != (b.y > centroid.y) {
                crossings.append(a.x + (centroid.y - a.y) * (b.x - a.x) / (b.y - a.y))
            }
        }
        crossings.sort()
        var best: (start: Float, end: Float)?
        var inside = false
        var pairIndex = 0
        while pairIndex + 1 < crossings.count {
            let start = crossings[pairIndex]
            let end = crossings[pairIndex + 1]
            if centroid.x > start && centroid.x < end {
                inside = true
            }
            if best.map({ end - start > $0.end - $0.start }) ?? true {
                best = (start: start, end: end)
            }
            pairIndex += 2
        }
        if inside {
            return centroid
        }
        guard let widest = best else { return nil }
        return SIMD2<Float>((widest.start + widest.end) / 2, centroid.y)
    }

    private static func finite(_ value: SIMD3<Float>) -> Bool {
        value.x.isFinite && value.y.isFinite && value.z.isFinite
    }

    private static func doubles(_ value: SIMD3<Float>) -> [Double] {
        [Double(value.x), Double(value.y), Double(value.z)]
    }

    static func container(json: Data, bin: Data) -> Data {
        var jsonChunk = json
        while jsonChunk.count % 4 != 0 { jsonChunk.append(0x20) }
        var binChunk = bin
        while binChunk.count % 4 != 0 { binChunk.append(0) }
        var out = Data()
        let total = 12 + 8 + jsonChunk.count + 8 + binChunk.count
        append(&out, 0x46546C67)
        append(&out, 2)
        append(&out, UInt32(total))
        append(&out, UInt32(jsonChunk.count))
        append(&out, 0x4E4F534A)
        out.append(jsonChunk)
        append(&out, UInt32(binChunk.count))
        append(&out, 0x004E4942)
        out.append(binChunk)
        return out
    }

    static let shadeGamma: Float = 2.2

    static func shadeByte(_ shade: Float) -> UInt8 {
        UInt8((pow(min(max(shade.isFinite ? shade : 1, 0), 1), shadeGamma) * 255).rounded())
    }

    struct UVRect: Equatable {
        var minU: Float
        var minV: Float
        var maxU: Float
        var maxV: Float

        static let margin: Float = 0.01
        static let minSide: Float = 1.0 / 16

        static let empty = UVRect(minU: .greatestFiniteMagnitude, minV: .greatestFiniteMagnitude, maxU: -.greatestFiniteMagnitude, maxV: -.greatestFiniteMagnitude)

        var isValid: Bool { minU.isFinite && minV.isFinite && maxU > minU && maxV > minV && maxU <= 1 && maxV <= 1 && minU >= 0 && minV >= 0 }
        var area: Float { (maxU - minU) * (maxV - minV) }

        mutating func include(u: Float, v: Float) {
            guard u.isFinite, v.isFinite else { return }
            minU = min(minU, u)
            maxU = max(maxU, u)
            minV = min(minV, v)
            maxV = max(maxV, v)
        }

        func padded() -> UVRect {
            guard minU <= maxU, minV <= maxV else { return self }
            func widen(_ low: Float, _ high: Float) -> (Float, Float) {
                var lo = low - Self.margin
                var hi = high + Self.margin
                if hi - lo < Self.minSide {
                    let middle = (lo + hi) / 2
                    lo = middle - Self.minSide / 2
                    hi = middle + Self.minSide / 2
                }
                if lo < 0 { hi = min(1, hi - lo); lo = 0 }
                if hi > 1 { lo = max(0, lo - (hi - 1)); hi = 1 }
                return (lo, hi)
            }
            let across = widen(minU, maxU)
            let down = widen(minV, maxV)
            return UVRect(minU: across.0, minV: down.0, maxU: across.1, maxV: down.1)
        }

        func pixelArea(width: Int, height: Int) -> (crop: CGRect, rect: UVRect) {
            let x0 = max(0, min(width - 1, Int((minU * Float(width)).rounded(.down))))
            let y0 = max(0, min(height - 1, Int((minV * Float(height)).rounded(.down))))
            let x1 = max(x0 + 1, min(width, Int((maxU * Float(width)).rounded(.up))))
            let y1 = max(y0 + 1, min(height, Int((maxV * Float(height)).rounded(.up))))
            let exact = UVRect(minU: Float(x0) / Float(width), minV: Float(y0) / Float(height), maxU: Float(x1) / Float(width), maxV: Float(y1) / Float(height))
            return (CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0), exact)
        }

        func map(u: Float, v: Float) -> (u: Float, v: Float) {
            let across = maxU - minU
            let down = maxV - minV
            return (across > 0 ? (u - minU) / across : u, down > 0 ? (v - minV) / down : v)
        }
    }

    static func webScale(totalPixels: Int) -> CGFloat {
        guard totalPixels > webPixelBudget else { return 1 }
        return CGFloat((Double(webPixelBudget) / Double(totalPixels)).squareRoot())
    }

    static func resized(_ image: CGImage, scale: CGFloat) -> CGImage? {
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    static func jpeg(_ image: CGImage, scale: CGFloat = 1) -> Data? {
        var source = image
        if scale < 1 {
            guard let smaller = resized(image, scale: scale) else { return nil }
            source = smaller
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, source, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static func append(_ data: inout Data, _ value: UInt32) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private static func floats(_ data: Data) -> [Float] {
        var values = [Float](repeating: 0, count: data.count / 4)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return values
    }

    private static func bytes(_ values: [Float]) -> Data {
        values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func indexBytes16(_ indices: [UInt32]) -> Data {
        let narrow = indices.map { UInt16(truncatingIfNeeded: $0).littleEndian }
        return narrow.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func indexBytes32(_ indices: [UInt32]) -> Data {
        let little = indices.map { $0.littleEndian }
        return little.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
