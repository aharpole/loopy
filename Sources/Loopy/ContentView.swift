import AVFoundation
import AppKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class LoopyModel: ObservableObject {
    @Published var videoURL: URL?
    @Published var duration: Double = 0
    @Published var startTime: Double = 0
    @Published var endTime: Double = 0
    @Published var thumbnails: [NSImage] = []
    @Published var gifURL: URL?
    @Published var isExporting = false
    @Published var progress = 0.0
    @Published var errorMessage: String?
    @Published var currentTime = 0.0
    @Published var isPlaying = false

    var player: AVPlayer?
    private var timeObserver: Any?
    private var isLoopSeekInFlight = false

    private var importedFiles: ImportDirectory?

    func load(_ url: URL, importedFiles: ImportDirectory? = nil) {
        guard Self.isVideo(url) else {
            errorMessage = "That file doesn’t look like a video. Try a .mov, .mp4, or .m4v file."
            return
        }
        reset()
        self.importedFiles = importedFiles
        videoURL = url
        gifURL = nil
        thumbnails = []
        currentTime = 0
        isPlaying = false
        let asset = AVURLAsset(url: url)
        player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        player?.isMuted = true
        timeObserver = player?.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.15, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            guard time.seconds.isFinite else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.currentTime = time.seconds
                self.loopIfNeeded(at: time.seconds)
            }
        }
        Task {
            do {
                let loadedDuration = try await asset.load(.duration)
                let seconds = loadedDuration.seconds
                guard seconds.isFinite, seconds > 0 else { throw GIFExportError.invalidVideo }
                duration = seconds
                startTime = 0
                endTime = seconds
                playTrimmedPreview()
                await makeThumbnails(for: asset, duration: seconds)
            } catch {
                errorMessage = "Couldn’t read this video: \(error.localizedDescription)"
            }
        }
    }

    func makeGIF() {
        guard let videoURL else { return }
        isExporting = true
        progress = 0
        errorMessage = nil
        let range = max(0.1, endTime - startTime)
        let selectedStart = startTime
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("Loopy-\(UUID().uuidString).gif")
        Task { [weak self] in
            do {
                let result = try await GIFExporter.export(
                    videoURL: videoURL,
                    outputURL: output,
                    start: selectedStart,
                    duration: range,
                    progress: { [weak self] value in
                        Task { @MainActor [weak self] in self?.progress = value }
                    }
                )
                self?.gifURL = result
            } catch {
                self?.errorMessage = "GIF export failed: \(error.localizedDescription)"
            }
            self?.isExporting = false
        }
    }

    func reset() {
        player?.pause()
        isPlaying = false
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player = nil
        videoURL = nil
        importedFiles = nil
        gifURL = nil
        thumbnails = []
        duration = 0
        startTime = 0
        endTime = 0
    }

    func previewTrimBoundary(at seconds: Double) {
        guard seconds.isFinite else { return }
        guard let player else { return }
        player.pause()
        isPlaying = false
        isLoopSeekInFlight = false
        player.currentItem?.cancelPendingSeeks()
        currentTime = seconds
        player.seek(
            to: CMTime(seconds: max(0, seconds), preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    func playTrimmedPreview() {
        guard let player, endTime > startTime else { return }
        isLoopSeekInFlight = false
        player.pause()
        player.isMuted = true
        player.currentItem?.cancelPendingSeeks()
        let loopStart = startTime
        player.seek(
            to: CMTime(seconds: loopStart, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self, weak player] finished in
            Task { @MainActor [weak self, weak player] in
                guard let self, let player, finished, self.endTime > self.startTime else { return }
                self.currentTime = loopStart
                self.isPlaying = true
                player.play()
            }
        }
    }

    func togglePlayback() {
        if isPlaying {
            player?.pause()
            isPlaying = false
        } else {
            playTrimmedPreview()
        }
    }

    private func loopIfNeeded(at seconds: Double) {
        guard isPlaying, !isLoopSeekInFlight, endTime > startTime, seconds >= endTime,
              let player else { return }
        isLoopSeekInFlight = true
        player.pause()
        let loopStart = startTime
        player.seek(
            to: CMTime(seconds: loopStart, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self, weak player] finished in
            Task { @MainActor [weak self, weak player] in
                guard let self else { return }
                self.isLoopSeekInFlight = false
                guard let player, finished, self.isPlaying, self.endTime > self.startTime else { return }
                self.currentTime = loopStart
                player.play()
            }
        }
    }

    private func makeThumbnails(for asset: AVAsset, duration: Double) async {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 180, height: 120)
        let count = 10
        var images: [NSImage] = []
        for index in 0..<count {
            let time = duration * (Double(index) + 0.5) / Double(count)
            do {
                let image = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
                images.append(NSImage(cgImage: image, size: .zero))
            } catch {
                continue
            }
        }
        thumbnails = images
    }

    static func isVideo(_ url: URL) -> Bool {
        let allowed = ["mov", "mp4", "m4v", "avi", "mkv", "webm"]
        return allowed.contains(url.pathExtension.lowercased())
    }
}

struct ContentView: View {
    @StateObject private var model = LoopyModel()
    @State private var isImporterPresented = false
    @State private var isReceiving = false
    @State private var isDropTargeted = false
    @State private var isSavePresented = false

    var body: some View {
        VideoDropArea(model: model, targeted: $isDropTargeted, receiving: $isReceiving) {
            clipContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .disabled(isReceiving)
        }
        .overlay {
            if isReceiving {
                ProgressView("Importing video…")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle(model.videoURL?.lastPathComponent ?? "Loopy")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                if model.gifURL != nil {
                    Button { model.gifURL = nil } label: {
                        Label("Edit Clip", systemImage: "chevron.backward")
                    }
                    .help("Return to trimming")
                    .disabled(isReceiving)
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if model.videoURL != nil {
                    Button { model.reset() } label: {
                        Label("New Clip", systemImage: "plus")
                    }
                    .help("Start a new clip")
                    .disabled(model.isExporting || isReceiving)
                }
                if let url = model.gifURL {
                    ShareLink(item: url)
                    Button("Save GIF…") { isSavePresented = true }
                        .keyboardShortcut("s")
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .overlay {
            if isDropTargeted && model.videoURL != nil && !model.isExporting {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .background(Color.accentColor.opacity(0.08))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .fileImporter(isPresented: $isImporterPresented, allowedContentTypes: [.movie, .video], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                _ = url.startAccessingSecurityScopedResource()
                model.load(url)
            }
        }
        .fileExporter(isPresented: $isSavePresented, document: GIFDocument(url: model.gifURL), contentType: .gif, defaultFilename: "loopy.gif") { result in
            if case .failure(let error) = result { model.errorMessage = "Couldn’t save GIF: \(error.localizedDescription)" }
        }
        .alert("Something went wrong", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    @ViewBuilder private var clipContent: some View {
        if let gifURL = model.gifURL {
            resultView(gifURL)
        } else if model.videoURL != nil {
            editorView
        } else {
            VideoWelcomeView(targeted: isDropTargeted) { isImporterPresented = true }
                .opacity(isReceiving ? 0 : 1)
        }
    }

    private var editorView: some View {
        VStack(spacing: 0) {
            Color.black.overlay {
                if let player = model.player {
                    PlayerLayerPreview(player: player)
                        .onAppear { model.playTrimmedPreview() }
                }
            }
            VStack(spacing: 12) {
                HStack {
                    Button { model.togglePlayback() } label: {
                        Label(model.isPlaying ? "Pause" : "Play",
                              systemImage: model.isPlaying ? "pause.fill" : "play.fill")
                            .labelStyle(.iconOnly)
                            .frame(width: 20)
                    }
                    .keyboardShortcut(.space, modifiers: [])
                    .disabled(model.duration == 0)
                    Text(timeString(model.currentTime))
                    Text("/ \(timeString(model.duration))").foregroundStyle(.secondary)
                    Spacer()
                    Label(timeString(model.endTime - model.startTime), systemImage: "repeat")
                        .help("Selected duration")
                }
                .monospacedDigit()

                TrimTimeline(
                    thumbnails: model.thumbnails,
                    duration: model.duration,
                    currentTime: model.currentTime,
                    start: $model.startTime,
                    end: $model.endTime,
                    onStartChanged: { model.previewTrimBoundary(at: $0) },
                    onEndChanged: { model.previewTrimBoundary(at: $0) },
                    onDragEnded: { model.playTrimmedPreview() }
                )
                .frame(height: 64)
                .disabled(model.duration == 0 || model.isExporting)
                .help("Drag the yellow handles to trim the loop")

                HStack {
                    Label("\(timeString(model.startTime)) – \(timeString(model.endTime))", systemImage: "scissors")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    if model.isExporting {
                        ProgressView(value: model.progress).frame(width: 120)
                        Text(model.progress, format: .percent).monospacedDigit()
                    } else {
                        Button("Create GIF") { model.makeGIF() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(model.duration == 0)
                    }
                }
                .frame(height: 24)
            }
            .padding(16)
        }
    }

    private func resultView(_ url: URL) -> some View {
        VStack(spacing: 0) {
            Color(nsColor: .underPageBackgroundColor)
                .overlay {
                    AnimatedGIFView(url: url)
                        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                }
                .clipped()
            Divider()
            HStack {
                Label("Drag the GIF to another app or folder.", systemImage: "hand.draw")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Recreate GIF") {
                    model.gifURL = nil
                    model.makeGIF()
                }
            }
            .padding(14)
        }
    }

    private func timeString(_ value: Double) -> String {
        let value = max(0, value)
        return String(format: "%d:%04.1f", Int(value) / 60, value.truncatingRemainder(dividingBy: 60))
    }
}

private struct VideoWelcomeView: View {
    let targeted: Bool
    let open: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(spacing: 8) {
            ZStack {
                card("film.fill", color: .blue, side: -1)
                card("livephoto", color: .pink, side: 1)
                if targeted {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 64, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Color.accentColor)
                        .transition(.opacity)
                } else {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 104, height: 104)
                        .transition(.opacity)
                }
            }
            .frame(height: 112)
            .accessibilityHidden(true)

            Text(targeted ? "Drop to Open" : "Drop a Video Here")
                .font(.title.bold())
            Text(targeted ? "Release to start trimming." : "Drag a video from Photos or Finder to make a GIF.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Open Video…", action: open)
                .keyboardShortcut("o")
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 12)
                .opacity(targeted ? 0 : 1)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(outline.fill(Color.accentColor.opacity(targeted ? 0.10 : 0.025)))
        .overlay {
            if targeted {
                outline.strokeBorder(Color.accentColor, lineWidth: 3)
            } else {
                outline.strokeBorder(.secondary.opacity(0.35),
                                     style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [6, 6]))
            }
        }
        .padding(24)
        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.78), value: targeted)
    }

    private func card(_ symbol: String, color: Color, side: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 32, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 78, height: 62)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.35)))
            .shadow(color: color.opacity(0.22), radius: 5, y: 3)
            .rotationEffect(.degrees(side * (targeted ? 24 : 14)))
            .offset(x: side * (targeted ? 104 : 64), y: targeted ? -6 : 6)
    }
}

private struct TrimTimeline: View {
    let thumbnails: [NSImage]
    let duration: Double
    let currentTime: Double
    @Binding var start: Double
    @Binding var end: Double
    let onStartChanged: (Double) -> Void
    let onEndChanged: (Double) -> Void
    let onDragEnded: () -> Void
    @State private var dragStart = 0.0
    @State private var dragEnd = 0.0
    @State private var isDraggingStart = false
    @State private var isDraggingEnd = false

    private let handleWidth: CGFloat = 14

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 2 * handleWidth)
            let safeDuration = max(duration, 0.01)
            let left = CGFloat(start / safeDuration) * width
            let right = CGFloat(end / safeDuration) * width
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(Array(thumbnails.enumerated()), id: \.offset) { _, image in
                        Image(nsImage: image).resizable().scaledToFill()
                            .frame(width: width / CGFloat(max(1, thumbnails.count)), height: 58).clipped()
                    }
                    if thumbnails.isEmpty {
                        RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .separatorColor).opacity(0.5))
                    }
                }.frame(height: 58).clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
                Rectangle().fill(.black.opacity(0.48)).frame(width: max(0, left), height: 58).allowsHitTesting(false)
                Rectangle().fill(.black.opacity(0.48)).frame(width: max(0, width - right), height: 58).offset(x: right).allowsHitTesting(false)
                Rectangle().stroke(Color.yellow, lineWidth: 3)
                    .frame(width: max(0, right - left), height: 64).offset(x: left).allowsHitTesting(false)
                Rectangle().fill(.white)
                    .frame(width: 2, height: 58)
                    .shadow(radius: 1)
                    .offset(x: min(right, max(left, currentTime / safeDuration * width)) - 1)
                    .allowsHitTesting(false)
                handle(isLeading: true).offset(x: left - handleWidth)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        if !isDraggingStart { dragStart = start; isDraggingStart = true }
                        let proposed = dragStart + Double(value.translation.width / max(width, 1)) * safeDuration
                        start = min(max(0, proposed), end - min(0.15, safeDuration / 2))
                        onStartChanged(start)
                    }.onEnded { _ in
                        isDraggingStart = false
                        onDragEnded()
                    })
                handle(isLeading: false).offset(x: right)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        if !isDraggingEnd { dragEnd = end; isDraggingEnd = true }
                        let proposed = dragEnd + Double(value.translation.width / max(width, 1)) * safeDuration
                        end = max(min(safeDuration, proposed), start + min(0.15, safeDuration / 2))
                        onEndChanged(end)
                    }.onEnded { _ in
                        isDraggingEnd = false
                        onDragEnded()
                    })
            }.frame(width: width, height: 64).offset(x: handleWidth)
        }
    }

    private func handle(isLeading: Bool) -> some View {
        RoundedRectangle(cornerRadius: 5).fill(Color.yellow)
            .frame(width: handleWidth, height: 64)
            .overlay(alignment: .center) {
                Capsule().fill(Color.black.opacity(0.78)).frame(width: 2, height: 18)
            }
            .overlay(alignment: isLeading ? .leading : .trailing) {
                RoundedRectangle(cornerRadius: isLeading ? 4 : 0).fill(Color.black.opacity(0.25)).frame(width: 3)
            }
            .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }
}

private struct AnimatedGIFView: NSViewRepresentable {
    let url: URL

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSImageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = true
        view.image = NSImage(contentsOf: url)
        context.coordinator.url = url
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        if context.coordinator.url != url {
            view.image = NSImage(contentsOf: url)
            context.coordinator.url = url
        }
        view.animates = true
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var url: URL?
    }
}

/// A direct AVPlayerLayer host avoids AVKit's SwiftUI VideoPlayer bridge while
/// keeping video rendering native and lightweight.
private struct PlayerLayerPreview: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> LayerHostView {
        let view = LayerHostView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ view: LayerHostView, context: Context) {
        view.playerLayer.player = player
    }

    final class LayerHostView: NSView {
        let playerLayer = AVPlayerLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            playerLayer.videoGravity = .resizeAspect
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }
    }
}

private struct GIFDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.gif] }
    let url: URL?

    init(url: URL?) { self.url = url }
    init(configuration: ReadConfiguration) throws { url = nil }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        guard let url else { throw CocoaError(.fileNoSuchFile) }
        return try FileWrapper(url: url, options: .immediate)
    }
}
