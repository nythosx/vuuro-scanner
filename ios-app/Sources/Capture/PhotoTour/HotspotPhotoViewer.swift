import SwiftUI
import UIKit

struct HotspotPhotoTarget: Identifiable {
    let photo: FloorPlan.Photo360
    let photos: [FloorPlan.Photo360]

    init(photo: FloorPlan.Photo360, photos: [FloorPlan.Photo360] = []) {
        self.photo = photo
        self.photos = photos.contains(where: { $0.photoId == photo.photoId }) ? photos : [photo]
    }

    var id: String { photo.photoId }
}

enum HotspotPhotoPaging {
    static func startIndex(for photo: FloorPlan.Photo360, in photos: [FloorPlan.Photo360]) -> Int {
        photos.firstIndex(where: { $0.photoId == photo.photoId }) ?? 0
    }

    static func counter(index: Int, count: Int) -> String {
        "\(index + 1) of \(count)"
    }
}

struct HotspotPhotoViewer: View {
    let session: ScanSessionResponse
    let target: HotspotPhotoTarget
    let onClose: () -> Void

    @State private var selectedId: String

    init(session: ScanSessionResponse, photo: FloorPlan.Photo360, photos: [FloorPlan.Photo360] = [], onClose: @escaping () -> Void) {
        self.session = session
        self.target = HotspotPhotoTarget(photo: photo, photos: photos)
        self.onClose = onClose
        _selectedId = State(initialValue: photo.photoId)
    }

    private var photos: [FloorPlan.Photo360] { target.photos }

    private var currentIndex: Int {
        photos.firstIndex(where: { $0.photoId == selectedId }) ?? 0
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                TabView(selection: $selectedId) {
                    ForEach(photos, id: \.photoId) { photo in
                        HotspotPhotoPage(session: session, photo: photo)
                            .tag(photo.photoId)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if photos.count > 1 {
                    HotspotThumbnailStrip(session: session, photos: photos, selectedId: $selectedId)
                }
            }
        }
    }

    private var header: some View {
        HStack {
            Text(photos.count > 1
                 ? HotspotPhotoPaging.counter(index: currentIndex, count: photos.count)
                 : vuuroLocalized("Tour photo"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .accessibilityIdentifier("hotspotPhotoViewer.counter")
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .accessibilityIdentifier("hotspotPhotoViewer.close")
            .accessibilityLabel(vuuroLocalized("Close photo"))
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }
}

private struct HotspotPhotoPage: View {
    let session: ScanSessionResponse
    let photo: FloorPlan.Photo360

    @State private var image: UIImage?
    @State private var isLoading = false
    @State private var loadError: AppError?

    private let client = ScanServiceClient()

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task { await loadImage() }
    }

    @ViewBuilder
    private var content: some View {
        if let image {
            ZoomableImage(image: image)
                .padding(.horizontal, 8)
                .padding(.vertical, 12)
                .accessibilityIdentifier("hotspotPhotoViewer.image")
        } else if isLoading {
            ProgressView().tint(.white)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "photo")
                    .font(.system(size: 34))
                    .foregroundStyle(.white.opacity(0.4))
                Text(vuuroLocalized("Couldn't load this photo."))
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.7))
                if let loadError {
                    ErrorCodeView(error: loadError)
                        .frame(maxWidth: 320)
                }
                Button(vuuroLocalized("Try again")) {
                    Task { await loadImage() }
                }
                .accessibilityIdentifier("hotspotPhotoViewer.retry")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .background(Color.white.opacity(0.12), in: Capsule())
            }
            .padding(.horizontal, 20)
        }
    }

    @MainActor
    private func loadImage() async {
        if let cached = PhotoImageCache.shared.image(for: photo.url) {
            image = cached
            return
        }
        guard !isLoading else { return }
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        do {
            let data = try await client.fetchPhotoData(url: photo.url, accessToken: session.accessToken)
            guard let decoded = UIImage(data: data) else {
                throw PlainError(message: "The photo came back from the Scan Service but could not be decoded.")
            }
            PhotoImageCache.shared.store(decoded, for: photo.url)
            image = decoded
        } catch is CancellationError {
        } catch {
            loadError = AppError(site: .photoLoad, underlying: error)
        }
    }
}

private struct HotspotThumbnailStrip: View {
    let session: ScanSessionResponse
    let photos: [FloorPlan.Photo360]
    @Binding var selectedId: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(photos, id: \.photoId) { photo in
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) { selectedId = photo.photoId }
                        } label: {
                            HotspotThumbnail(session: session, photo: photo)
                                .frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(Color.white, lineWidth: photo.photoId == selectedId ? 2 : 0)
                                )
                                .opacity(photo.photoId == selectedId ? 1 : 0.6)
                        }
                        .buttonStyle(.plain)
                        .id(photo.photoId)
                        .accessibilityIdentifier("hotspotPhotoViewer.thumb.\(photo.photoId)")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .onChange(of: selectedId) { _, newValue in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(newValue, anchor: .center) }
            }
            .onAppear { proxy.scrollTo(selectedId, anchor: .center) }
        }
        .background(Color.black)
    }
}

private struct HotspotThumbnail: View {
    let session: ScanSessionResponse
    let photo: FloorPlan.Photo360

    @State private var image: UIImage?

    private let client = ScanServiceClient()

    var body: some View {
        ZStack {
            Color.white.opacity(0.08)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .task { await load() }
    }

    @MainActor
    private func load() async {
        if let cached = HotspotThumbnailCache.shared.object(forKey: photo.url as NSString) {
            image = cached
            return
        }
        let data: Data
        do {
            data = try await client.fetchPhotoData(url: photo.url, accessToken: session.accessToken)
        } catch is CancellationError {
            return
        } catch {
            DiagnosticsLog.shared.record("Tour photo thumbnail not loaded: \(error.localizedDescription)", category: .error)
            return
        }
        guard let decoded = UIImage(data: data) else {
            DiagnosticsLog.shared.record("Tour photo thumbnail could not be read as an image", category: .error)
            return
        }
        let side = 160 * UIScreen.main.scale
        let thumb = await decoded.byPreparingThumbnail(ofSize: CGSize(width: side, height: side * decoded.size.height / max(decoded.size.width, 1))) ?? decoded
        HotspotThumbnailCache.shared.setObject(thumb, forKey: photo.url as NSString)
        image = thumb
    }
}

private enum HotspotThumbnailCache {
    static let shared: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 200
        return cache
    }()
}
