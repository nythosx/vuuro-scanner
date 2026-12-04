import Foundation

enum CaptureWalkFrames {
    static let minimumFrames = 12
    static let keepFractionWhenMostBlurry = 4

    static func indices(blurPx: [Float?]) -> [Int] {
        guard !blurPx.isEmpty else { return [] }
        let sharp = blurPx.indices.filter { index in
            guard let blur = blurPx[index] else { return true }
            return blur <= LidarMotionSpeed.blurryPx
        }
        if sharp.count >= min(minimumFrames, blurPx.count) {
            return sharp
        }
        let keep = min(blurPx.count, max(minimumFrames, blurPx.count / keepFractionWhenMostBlurry))
        let sharpest = blurPx.indices
            .sorted { (blurPx[$0] ?? 0) < (blurPx[$1] ?? 0) }
            .prefix(keep)
        return sharpest.sorted()
    }

    static func position(of frameIndex: Int, in order: [Int]) -> Int {
        order.firstIndex(of: frameIndex) ?? 0
    }
}
