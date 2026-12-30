import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MeshPhotoAtlas {
    static let pageSize = 2048
    static let paddingPx = 4
    static let packingShare: Float = 0.8
    static let maxPages = 40
    static let bytesPerPage = pageSize * pageSize * 4 * 4 / 3
    static let minScale: Float = 0.1
    static let shrinkStep: Float = 0.9
    static let growStep: Float = 1.04
    static let capSearchSteps = 14
    static let greyByte: CGFloat = 128.0 / 255.0
    static let folderName = "PhotoAtlas"
    static let staleAfter: TimeInterval = 24 * 3600

    struct Rect: Equatable {
        let slot: Int
        let x: Int
        let y: Int
        let width: Int
        let height: Int
        var density: Float = 0
    }

    struct Placement: Equatable {
        let page: Int
        let x: Int
        let y: Int
        let width: Int
        let height: Int
    }

    struct Plan {
        let rects: [Rect]
        let placements: [Placement]
        let heights: [Int]
        let scale: Float

        var pageCount: Int { heights.count }
    }

    static func pageLimit(available: Int, reserve: Int) -> Int {
        guard available > 0 else { return maxPages }
        return max(1, min(maxPages, max(0, available - reserve) / bytesPerPage))
    }

    static func charts(faceCount: Int, corner: (Int, Int) -> UInt32, slots: [Int]) -> [[Int]] {
        var parent = Array(0..<faceCount)
        func root(_ node: Int) -> Int {
            var node = node
            while parent[node] != node {
                parent[node] = parent[parent[node]]
                node = parent[node]
            }
            return node
        }
        var firstOnEdge: [UInt64: Int] = [:]
        for face in 0..<faceCount where face < slots.count && slots[face] >= 0 {
            for index in 0..<3 {
                let p = corner(face, index)
                let q = corner(face, (index + 1) % 3)
                let key = UInt64(min(p, q)) << 32 | UInt64(max(p, q))
                if let other = firstOnEdge[key] {
                    if slots[other] == slots[face] {
                        let x = root(face), y = root(other)
                        if x != y { parent[x] = y }
                    }
                } else {
                    firstOnEdge[key] = face
                }
            }
        }
        var groups: [Int: [Int]] = [:]
        for face in 0..<faceCount where face < slots.count && slots[face] >= 0 {
            groups[root(face), default: []].append(face)
        }
        return groups.keys.sorted().compactMap { groups[$0] }
    }

    static func rect(slot: Int, faces: [Int], uvs: [Float], width: Int, height: Int, worldArea: Float = 0) -> Rect {
        var minU = Float.greatestFiniteMagnitude, minV = Float.greatestFiniteMagnitude
        var maxU = -Float.greatestFiniteMagnitude, maxV = -Float.greatestFiniteMagnitude
        var pixelArea: Float = 0
        for face in faces {
            if face * 6 + 5 < uvs.count {
                let ax = uvs[face * 6] * Float(width), ay = uvs[face * 6 + 1] * Float(height)
                let bx = uvs[face * 6 + 2] * Float(width), by = uvs[face * 6 + 3] * Float(height)
                let cx = uvs[face * 6 + 4] * Float(width), cy = uvs[face * 6 + 5] * Float(height)
                pixelArea += abs((bx - ax) * (cy - ay) - (cx - ax) * (by - ay)) / 2
            }
            for corner in 0..<3 where face * 6 + corner * 2 + 1 < uvs.count {
                let u = uvs[face * 6 + corner * 2]
                let v = uvs[face * 6 + corner * 2 + 1]
                minU = min(minU, u); maxU = max(maxU, u)
                minV = min(minV, v); maxV = max(maxV, v)
            }
        }
        guard minU <= maxU, minV <= maxV else { return Rect(slot: slot, x: 0, y: 0, width: 1, height: 1) }
        let x0 = max(0, Int((minU * Float(width)).rounded(.down)) - paddingPx)
        let y0 = max(0, Int((minV * Float(height)).rounded(.down)) - paddingPx)
        let x1 = min(width, Int((maxU * Float(width)).rounded(.up)) + paddingPx)
        let y1 = min(height, Int((maxV * Float(height)).rounded(.up)) + paddingPx)
        let density = worldArea > 0 && pixelArea > 0 ? (pixelArea / worldArea).squareRoot() : 0
        return Rect(slot: slot, x: min(x0, max(0, width - 1)), y: min(y0, max(0, height - 1)), width: max(1, x1 - x0), height: max(1, y1 - y0), density: density)
    }

    static func pack(_ rects: [Rect], scale: Float, pages: Int) -> (placements: [Placement], heights: [Int])? {
        pack(rects, fits: [Float](repeating: scale, count: rects.count), pages: pages)
    }

    static func pack(_ rects: [Rect], fits: [Float], pages: Int) -> (placements: [Placement], heights: [Int])? {
        guard !rects.isEmpty else { return ([], []) }
        guard fits.count == rects.count else { return nil }
        let order = rects.indices.sorted { rects[$0].height > rects[$1].height || (rects[$0].height == rects[$1].height && $0 < $1) }
        var placements = [Placement?](repeating: nil, count: rects.count)
        var heights = [0]
        var page = 0, x = 0, y = 0, shelf = 0
        for index in order {
            let rect = rects[index]
            let fit = min(fits[index], Float(pageSize) / Float(rect.width), Float(pageSize) / Float(rect.height))
            let width = max(1, Int((Float(rect.width) * fit).rounded(.up)))
            let height = max(1, Int((Float(rect.height) * fit).rounded(.up)))
            if x + width > pageSize {
                x = 0
                y += shelf
                shelf = 0
            }
            if y + height > pageSize {
                page += 1
                if page >= pages { return nil }
                heights.append(0)
                x = 0
                y = 0
                shelf = 0
            }
            placements[index] = Placement(page: page, x: x, y: y, width: width, height: height)
            x += width
            shelf = max(shelf, height)
            heights[page] = max(heights[page], y + height)
        }
        return (placements.compactMap { $0 }, heights.map { min(pageSize, ($0 + 3) / 4 * 4) })
    }

    static func plan(_ rects: [Rect], pages: Int) -> Plan? {
        guard let uniform = uniformPlan(rects, pages: pages) else { return nil }
        guard uniform.scale < 1, let capped = cappedPlan(rects, pages: pages, floor: uniform.scale) else { return uniform }
        return capped
    }

    static func cappedFits(_ rects: [Rect], cap: Float, floor: Float) -> [Float] {
        let known = rects.map(\.density).filter { $0 > 0 }.sorted()
        let middle = known.isEmpty ? 0 : known[known.count / 2]
        return rects.map { rect in
            let density = rect.density > 0 ? rect.density : middle
            guard density > 0 else { return floor }
            return max(floor, min(1, cap / density))
        }
    }

    static func cappedPlan(_ rects: [Rect], pages: Int, floor: Float) -> Plan? {
        let densities = rects.map(\.density).filter { $0 > 0 }
        guard densities.count * 2 >= rects.count, let highest = densities.max(), let lowest = densities.min(), highest > lowest else { return nil }
        let lowFloor = max(minScale, floor * 0.5)
        var low = lowest * floor
        var high = highest
        var best: (placements: [Placement], heights: [Int], fits: [Float])?
        for _ in 0..<capSearchSteps {
            let cap = (low + high) / 2
            let fits = cappedFits(rects, cap: cap, floor: lowFloor)
            if let packed = pack(rects, fits: fits, pages: pages) {
                best = (packed.placements, packed.heights, fits)
                low = cap
            } else {
                high = cap
            }
        }
        guard let best else { return nil }
        let area = rects.reduce(Float(0)) { $0 + Float($1.width * $1.height) }
        let placed = best.placements.reduce(Float(0)) { $0 + Float($1.width * $1.height) }
        let uniformLow = rects.indices.map { index in rects[index].density > 0 ? rects[index].density * floor : 0 }.filter { $0 > 0 }.min() ?? 0
        let cappedLow = rects.indices.map { index in rects[index].density > 0 ? rects[index].density * best.fits[index] : 0 }.filter { $0 > 0 }.min() ?? 0
        guard cappedLow > uniformLow else { return nil }
        return Plan(rects: rects, placements: best.placements, heights: best.heights, scale: area > 0 ? (placed / area).squareRoot() : floor)
    }

    static func uniformPlan(_ rects: [Rect], pages: Int) -> Plan? {
        let area = rects.reduce(0.0) { $0 + Double($1.width) * Double($1.height) }
        let capacity = Double(pages) * Double(pageSize * pageSize) * Double(packingShare)
        var scale = Float(min(1, (capacity / max(area, 1)).squareRoot()))
        while scale >= minScale {
            if var packed = pack(rects, scale: scale, pages: pages) {
                var grown = min(1, scale * growStep)
                while scale < 1, let bigger = pack(rects, scale: grown, pages: pages) {
                    packed = bigger
                    scale = grown
                    grown = min(1, scale * growStep)
                }
                return Plan(rects: rects, placements: packed.placements, heights: packed.heights, scale: scale)
            }
            scale *= shrinkStep
        }
        return nil
    }

    static func remap(u: Float, v: Float, rect: Rect, placement: Placement, width: Int, height: Int, pageHeight: Int) -> (u: Float, v: Float) {
        let sx = Float(placement.width) / Float(rect.width)
        let sy = Float(placement.height) / Float(rect.height)
        let pu = (Float(placement.x) + (u * Float(width) - Float(rect.x)) * sx) / Float(pageSize)
        let pv = (Float(placement.y) + (v * Float(height) - Float(rect.y)) * sy) / Float(max(1, pageHeight))
        return (pu, pv)
    }

    static func draw(plan: Plan, sizes: [(width: Int, height: Int)], load: (Int) -> CGImage?, isCancelled: () -> Bool, lowMemory: () -> Bool, finish: (Int, CGContext) -> Void = { _, _ in }) -> Result<(pages: [CGImage], photosDrawn: Int), Error> {
        var bySlot: [Int: [Int]] = [:]
        for (index, rect) in plan.rects.enumerated() {
            bySlot[rect.slot, default: []].append(index)
        }
        var contexts: [CGContext] = []
        var drawn = 0
        for slot in bySlot.keys.sorted() {
            if isCancelled() { return .failure(CancellationError()) }
            if lowMemory() {
                return .failure(PlainError(message: "3D builds later. The Photo model stopped. Close the 3D view and open it again, then try again."))
            }
            guard let members = bySlot[slot], slot < sizes.count else { continue }
            let ok: Bool = autoreleasepool {
                guard let image = load(slot) else { return true }
                if contexts.isEmpty {
                    let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
                    for height in plan.heights {
                        guard let context = CGContext(data: nil, width: pageSize, height: max(1, height), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                        context.setFillColor(red: greyByte, green: greyByte, blue: greyByte, alpha: 1)
                        context.fill(CGRect(x: 0, y: 0, width: pageSize, height: max(1, height)))
                        context.interpolationQuality = .high
                        contexts.append(context)
                    }
                }
                let expected = sizes[slot]
                let sx = CGFloat(image.width) / CGFloat(max(1, expected.width))
                let sy = CGFloat(image.height) / CGFloat(max(1, expected.height))
                for index in members {
                    let rect = plan.rects[index]
                    let place = plan.placements[index]
                    guard place.page < contexts.count else { continue }
                    let source = CGRect(x: CGFloat(rect.x) * sx, y: CGFloat(rect.y) * sy, width: CGFloat(rect.width) * sx, height: CGFloat(rect.height) * sy).integral
                    guard let piece = image.cropping(to: source) else { continue }
                    let pageHeight = plan.heights[place.page]
                    contexts[place.page].draw(piece, in: CGRect(x: place.x, y: pageHeight - place.y - place.height, width: place.width, height: place.height))
                }
                drawn += 1
                return true
            }
            if !ok {
                return .failure(PlainError(message: "The phone could not make room for the photo texture pages."))
            }
        }
        if contexts.isEmpty {
            return .failure(PlainError(message: "None of the chosen frame photos could be opened for the texture."))
        }
        var pages: [CGImage] = []
        for (index, context) in contexts.enumerated() {
            if isCancelled() { return .failure(CancellationError()) }
            finish(index, context)
            guard let page = context.makeImage() else {
                return .failure(PlainError(message: "The phone could not finish a photo texture page."))
            }
            pages.append(page)
        }
        return .success((pages, drawn))
    }

    static func folder() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(folderName, isDirectory: true)
    }

    static func clearStale(now: Date = Date()) {
        let root = folder()
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for entry in entries {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            guard now.timeIntervalSince(modified) > staleAfter else { continue }
            do {
                try manager.removeItem(at: entry)
            } catch {
                DiagnosticsLog.shared.record("Photo texture pages: an old folder could not be removed: \(error.localizedDescription)", category: .error)
            }
        }
    }

    static func write(_ pages: [CGImage], quality: CGFloat) -> Result<[URL], Error> {
        clearStale()
        let directory = folder().appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return .failure(PlainError(message: "The photo texture pages could not be saved: \(error.localizedDescription)"))
        }
        var urls: [URL] = []
        for (index, page) in pages.enumerated() {
            let url = directory.appendingPathComponent("page-\(index).jpg")
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                return .failure(PlainError(message: "The photo texture page \(index + 1) could not be saved."))
            }
            CGImageDestinationAddImage(destination, page, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                return .failure(PlainError(message: "The photo texture page \(index + 1) could not be saved."))
            }
            urls.append(url)
        }
        return .success(urls)
    }
}
