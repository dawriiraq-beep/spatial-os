@preconcurrency import AVFoundation
import CoreImage
import CoreTransferable
import ImageIO
@preconcurrency import Photos
import UIKit
import UniformTypeIdentifiers

/// A video picked with the system PhotosPicker, copied out of the picker's temporary file (which is deleted as
/// soon as the import closure returns).
struct PickedMovie: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let target = FileManager.default.temporaryDirectory.appendingPathComponent("sos-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: target)
            return PickedMovie(url: target)
        }
    }
}

/// "المعرض": the iPhone photo library on a giant curved screen.
///
///  • Library — a 4 × 3 grid of your newest photos and videos (Photos framework), paged with ‹ ›, tap one to open
///    it. Works everywhere, including inside the VR headset where no system picker can be used.
///  • Photo — one picture (downscaled with ImageIO / Photos, orientation applied); ‹ › step through the library.
///  • Video — `AVPlayer` + `AVPlayerItemVideoOutput` pulled at display rate into the window's texture (track
///    `preferredTransform` applied, so portrait iPhone videos stand upright), with −10 s · play / pause · +10 s ·
///    speed ×1 · mute in the ornament.
/// Items picked with the system PhotosPicker (handheld) open straight into photo / video mode.
@MainActor
final class MediaWindowContent: WindowContent {
    enum Mode: Equatable { case library, photo, video }

    static let canvas = CGSize(width: 1920, height: 1080)
    static let gridColumns = 4
    static let gridRows = 3
    static var pageSize: Int { gridColumns * gridRows }
    static let speeds: [Float] = [1, 1.25, 1.5, 2, 0.5]

    let texture: LiveTexture
    let contentAspect: Float = 16.0 / 9.0
    var onChange: (@MainActor () -> Void)?
    private(set) var title = "المعرض"
    private(set) var isLoading = false
    private(set) var mode: Mode = .library
    let persistedURL: String? = nil

    // Library
    private let imageManager = PHCachingImageManager()
    private var assets: PHFetchResult<PHAsset>?
    private var page = 0
    private var currentIndex: Int?
    private var libraryMessage: String?
    private var thumbnails: [Int: UncheckedBox<UIImage>] = [:]
    private var gridToken = 0
    /// Thumbnails of the current page still on their way.
    private var thumbnailsPending = 0

    // Playback
    private var player: AVPlayer?
    private var videoOutput: AVPlayerItemVideoOutput?
    private var videoOrientation: CGImagePropertyOrientation = .up
    private var endObserver: NSObjectProtocol?
    private var loadToken = 0
    private var isMuted = false
    private var speedIndex = 0
    private var gain: Float = 1
    private var active = false

    // Pointer
    private var downU: Float = 0, downV: Float = 0
    private var lastU: Float = 0
    private var scrollAccumulator: Float = 0

    init() throws {
        texture = try LiveTexture(width: Int(Self.canvas.width), height: Int(Self.canvas.height))
    }

    // MARK: WindowContent

    var controls: [WindowControl] {
        switch mode {
        case .library: return [.minimize, .back, .forward, .cinema, .close]
        case .photo: return [.minimize, .library, .back, .forward, .cinema, .close]
        case .video: return [.minimize, .library, .rewind, .playPause, .fastForward, .speed, .mute, .cinema, .close]
        }
    }

    var canGoBack: Bool {
        switch mode {
        case .library: return page > 0
        case .photo, .video: return (currentIndex ?? 0) > 0
        }
    }

    var canGoForward: Bool {
        let count = assets?.count ?? 0
        switch mode {
        case .library: return (page + 1) * Self.pageSize < count
        case .photo, .video:
            guard let index = currentIndex else { return false }
            return index + 1 < count
        }
    }

    func isActive(_ control: WindowControl) -> Bool {
        switch control {
        case .playPause: return (player?.rate ?? 0) != 0
        case .mute: return isMuted
        default: return false
        }
    }

    func label(for control: WindowControl) -> String? {
        guard control == .speed else { return nil }
        let speed = Self.speeds[speedIndex]
        return speed == speed.rounded() ? "×\(Int(speed))" : "×\(speed)"
    }

    func start() { active = true }

    func stop() {
        active = false
        stopPlayback()
        imageManager.stopCachingImagesForAllAssets()
    }

    /// Pulls the newest decoded video frame at display rate (only while no upload is in flight).
    func tick(now: CFTimeInterval, isFocused: Bool) {
        guard active, mode == .video, let output = videoOutput, !texture.isUploading else { return }
        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: itemTime),
              let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) else { return }
        texture.submit(CIImage(cvPixelBuffer: buffer).oriented(videoOrientation))
    }

    func pointerBegan(u: Float, v: Float) {
        downU = u; downV = v
        lastU = u
    }

    func pointerMoved(u: Float, v: Float) {
        lastU = u
    }

    /// Tap: open the tapped thumbnail (library) or play / pause (video). Horizontal swipe: previous / next.
    func pointerEnded(u: Float, v: Float, cancelled: Bool) {
        guard !cancelled else { return }
        let swipe = u - downU
        if abs(swipe) > 0.12 {
            perform(swipe > 0 ? .back : .forward)
            return
        }
        guard abs(u - downU) < 0.02, abs(v - downV) < 0.02 else { return }
        switch mode {
        case .library:
            if let index = gridIndex(u: u, v: v) { openAsset(at: index) }
        case .video:
            perform(.playPause)
        case .photo:
            break
        }
    }

    func scroll(dx: Float, dy: Float) {
        scrollAccumulator += dy + dx
        if abs(scrollAccumulator) > 0.3 {
            perform(scrollAccumulator > 0 ? .forward : .back)
            scrollAccumulator = 0
        }
    }

    func perform(_ control: WindowControl) {
        switch control {
        case .back: step(-1)
        case .forward: step(+1)
        case .library: showLibrary()
        case .rewind: seek(by: -10)
        case .fastForward: seek(by: 10)
        case .playPause:
            guard let player else { return }
            if player.rate != 0 { player.pause() } else { player.playImmediately(atRate: Self.speeds[speedIndex]) }
        case .speed:
            speedIndex = (speedIndex + 1) % Self.speeds.count
            if let player, player.rate != 0 { player.rate = Self.speeds[speedIndex] }
        case .mute:
            isMuted.toggle()
            player?.isMuted = isMuted
        default:
            return
        }
        onChange?()
    }

    func setSpatialGain(_ gain: Float) {
        self.gain = gain
        player?.volume = gain
    }

    // MARK: Library

    /// Shows the photo-library grid (asks for Photos access the first time).
    func showLibrary() {
        stopPlayback()
        mode = .library
        currentIndex = nil
        title = "المعرض"
        onChange?()
        Task { [weak self] in
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard let self else { return }
            if status == .authorized || status == .limited {
                self.libraryMessage = nil
                if self.assets == nil { self.loadAssets() }
            } else {
                self.libraryMessage = "اسمح لـ SpatialOS بالوصول إلى الصور من الإعدادات"
            }
            self.renderGrid()
        }
    }

    private func loadAssets() {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType == %d || mediaType == %d",
                                        PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        options.fetchLimit = 600
        let result = PHAsset.fetchAssets(with: options)
        assets = result
        if result.count == 0 { libraryMessage = "لا توجد صور أو فيديوهات" }
    }

    private func step(_ delta: Int) {
        switch mode {
        case .library:
            let count = assets?.count ?? 0
            let pages = max((count + Self.pageSize - 1) / Self.pageSize, 1)
            let next = (page + delta).clamped(to: 0...(pages - 1))
            guard next != page else { return }
            page = next
            renderGrid()
        case .photo, .video:
            guard let index = currentIndex, let assets else { return }
            let next = index + delta
            guard next >= 0, next < assets.count else { return }
            openAsset(at: next)
        }
    }

    /// Grid cell rectangles in canvas pixels (top-left origin).
    private static func cellRect(_ slot: Int) -> CGRect {
        let margin: CGFloat = 60, gap: CGFloat = 24, top: CGFloat = 130, bottom: CGFloat = 40
        let w = (canvas.width - margin * 2 - gap * CGFloat(gridColumns - 1)) / CGFloat(gridColumns)
        let h = (canvas.height - top - bottom - gap * CGFloat(gridRows - 1)) / CGFloat(gridRows)
        let col = slot % gridColumns, row = slot / gridColumns
        return CGRect(x: margin + CGFloat(col) * (w + gap), y: top + CGFloat(row) * (h + gap), width: w, height: h)
    }

    private func gridIndex(u: Float, v: Float) -> Int? {
        let point = CGPoint(x: CGFloat(u) * Self.canvas.width, y: CGFloat(v) * Self.canvas.height)
        for slot in 0..<Self.pageSize where Self.cellRect(slot).contains(point) {
            let index = page * Self.pageSize + slot
            return index < (assets?.count ?? 0) ? index : nil
        }
        return nil
    }

    /// Draws the current page (placeholders first), then again once every thumbnail of the page has arrived.
    private func renderGrid() {
        guard mode == .library else { return }
        gridToken &+= 1
        let token = gridToken
        thumbnails.removeAll()
        drawGrid()
        guard let assets, libraryMessage == nil else { return }
        let start = page * Self.pageSize
        let end = min(start + Self.pageSize, assets.count)
        guard start < end else { return }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let size = CGSize(width: 520, height: 520)
        thumbnailsPending = end - start
        for index in start..<end {
            let asset = assets.object(at: index)
            imageManager.requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options) { @Sendable [weak self] image, _ in
                let box = image.map { UncheckedBox($0) }
                Task { @MainActor in
                    guard let self, token == self.gridToken else { return }
                    if let box { self.thumbnails[index] = box }
                    self.thumbnailsPending -= 1
                    if self.thumbnailsPending == 0 { self.drawGrid() }
                }
            }
        }
    }

    private func drawGrid() {
        guard let assets else {
            presentCanvas { _ in self.drawHeader(subtitle: nil) }
            return
        }
        let start = page * Self.pageSize
        let pages = max((assets.count + Self.pageSize - 1) / Self.pageSize, 1)
        presentCanvas { context in
            self.drawHeader(subtitle: "\(self.page + 1) / \(pages)")
            for slot in 0..<Self.pageSize {
                let index = start + slot
                guard index < assets.count else { break }
                let rect = Self.cellRect(slot)
                let path = UIBezierPath(roundedRect: rect, cornerRadius: 22)
                context.cgContext.saveGState()
                path.addClip()
                UIColor(white: 0.14, alpha: 1).setFill()
                UIRectFill(rect)
                if let image = self.thumbnails[index]?.value {
                    let scale = max(rect.width / image.size.width, rect.height / image.size.height)
                    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                    image.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                                          width: size.width, height: size.height))
                }
                context.cgContext.restoreGState()
                let asset = assets.object(at: index)
                if asset.mediaType == .video {
                    let seconds = Int(asset.duration.rounded())
                    let text = String(format: "▶︎ %d:%02d", seconds / 60, seconds % 60) as NSString
                    let attributes: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: 30, weight: .semibold), .foregroundColor: UIColor.white]
                    let textSize = text.size(withAttributes: attributes)
                    let badge = CGRect(x: rect.minX + 14, y: rect.maxY - textSize.height - 26,
                                       width: textSize.width + 24, height: textSize.height + 12)
                    UIColor.black.withAlphaComponent(0.55).setFill()
                    UIBezierPath(roundedRect: badge, cornerRadius: badge.height / 2).fill()
                    text.draw(at: CGPoint(x: badge.minX + 12, y: badge.minY + 6), withAttributes: attributes)
                }
            }
        }
    }

    private func drawHeader(subtitle: String?) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .right
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 56, weight: .bold), .foregroundColor: UIColor.white, .paragraphStyle: paragraph]
        ("المعرض" as NSString).draw(in: CGRect(x: 60, y: 34, width: Self.canvas.width - 120, height: 80),
                                     withAttributes: titleAttributes)
        let small: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 34, weight: .medium), .foregroundColor: UIColor.white.withAlphaComponent(0.7)]
        if let message = libraryMessage {
            let centered = NSMutableParagraphStyle()
            centered.alignment = .center
            var attributes = small
            attributes[.paragraphStyle] = centered
            attributes[.foregroundColor] = UIColor.white
            (message as NSString).draw(in: CGRect(x: 100, y: Self.canvas.height / 2 - 30, width: Self.canvas.width - 200, height: 60),
                                       withAttributes: attributes)
        } else if let subtitle {
            (subtitle as NSString).draw(at: CGPoint(x: 64, y: 52), withAttributes: small)
        }
    }

    /// Renders a 1920×1080 frame with UIKit drawing and shows it in the window.
    private func presentCanvas(_ draw: (UIGraphicsImageRendererContext) -> Void) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: Self.canvas, format: format)
        let image = renderer.image { context in
            let colors = [UIColor(white: 0.07, alpha: 1).cgColor, UIColor(white: 0.02, alpha: 1).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: Self.canvas.height), options: [])
            }
            draw(context)
        }
        if let cg = image.cgImage { texture.submit(CIImage(cgImage: cg)) }
    }

    // MARK: Opening items

    private func openAsset(at index: Int) {
        guard let assets, index >= 0, index < assets.count else { return }
        let asset = assets.object(at: index)
        currentIndex = index
        loadToken &+= 1
        let token = loadToken
        isLoading = true
        if asset.mediaType == .video {
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .automatic
            mode = .video
            onChange?()
            imageManager.requestAVAsset(forVideo: asset, options: options) { @Sendable [weak self] avAsset, _, _ in
                let box = avAsset.map { UncheckedBox($0) }
                Task { @MainActor in
                    guard let self, token == self.loadToken else { return }
                    if let box { self.playVideo(box.value, title: "فيديو") } else { self.failLoading() }
                }
            }
        } else {
            stopPlayback()
            mode = .photo
            onChange?()
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            options.resizeMode = .fast
            imageManager.requestImage(for: asset, targetSize: CGSize(width: 2560, height: 2560), contentMode: .aspectFit,
                                      options: options) { @Sendable [weak self] image, _ in
                let box = image.map { UncheckedBox($0) }
                Task { @MainActor in
                    guard let self, token == self.loadToken else { return }
                    if let image = box?.value { self.showImage(image, title: "صورة") } else { self.failLoading() }
                }
            }
        }
    }

    /// A video file picked with the system PhotosPicker.
    func openPicked(movie url: URL) {
        loadToken &+= 1
        currentIndex = nil
        mode = .video
        isLoading = true
        playVideo(AVURLAsset(url: url), title: "فيديو")
    }

    /// An image picked with the system PhotosPicker: downscaled with ImageIO (EXIF orientation applied).
    func openPicked(imageData data: Data) {
        loadToken &+= 1
        stopPlayback()
        currentIndex = nil
        mode = .photo
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 2560]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            failLoading()
            return
        }
        title = "صورة"
        isLoading = false
        texture.submit(CIImage(cgImage: image))
        onChange?()
    }

    private func showImage(_ image: UIImage, title: String) {
        guard let cg = image.cgImage else { failLoading(); return }
        self.title = title
        isLoading = false
        texture.submit(CIImage(cgImage: cg).oriented(Self.orientation(image.imageOrientation)))
        onChange?()
    }

    private func failLoading() {
        isLoading = false
        libraryMessage = nil
        presentCanvas { _ in
            let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 40, weight: .semibold),
                                                             .foregroundColor: UIColor.white]
            ("تعذّر فتح هذا العنصر" as NSString).draw(at: CGPoint(x: 120, y: Self.canvas.height / 2 - 24), withAttributes: attributes)
        }
        onChange?()
    }

    private func playVideo(_ asset: AVAsset, title: String) {
        stopPlayback()
        mode = .video
        self.title = title
        let item = AVPlayerItem(asset: asset)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = isMuted
        player.volume = gain
        self.player = player
        videoOutput = output
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item,
                                                             queue: .main) { [weak self] _ in
            Task { @MainActor in self?.onChange?() }
        }
        let token = loadToken
        onChange?()
        Task { [weak self] in
            let orientation = await Self.videoOrientation(of: asset)
            guard let self, token == self.loadToken else { return }
            self.videoOrientation = orientation
            self.isLoading = false
            self.player?.playImmediately(atRate: Self.speeds[self.speedIndex])
            self.onChange?()
        }
    }

    private func seek(by seconds: Double) {
        guard let player, let item = player.currentItem else { return }
        let duration = item.duration.seconds
        var target = player.currentTime().seconds + seconds
        if duration.isFinite { target = min(target, max(duration - 0.1, 0)) }
        player.seek(to: CMTime(seconds: max(target, 0), preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func stopPlayback() {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player?.pause()
        player = nil
        videoOutput = nil
    }

    // MARK: Orientation helpers

    /// Display orientation of a video track from its `preferredTransform` (portrait iPhone videos are stored
    /// landscape with a 90° transform).
    private static func videoOrientation(of asset: AVAsset) async -> CGImagePropertyOrientation {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let t = try? await track.load(.preferredTransform) else { return .up }
        if t.a == 0, t.b == 1, t.c == -1, t.d == 0 { return .right }
        if t.a == 0, t.b == -1, t.c == 1, t.d == 0 { return .left }
        if t.a == -1, t.b == 0, t.c == 0, t.d == -1 { return .down }
        return .up
    }

    private static func orientation(_ o: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch o {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}
