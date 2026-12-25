import AVFoundation
import AppKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

private enum LoopyStyle {
    static let ink = Color(red: 0.13, green: 0.15, blue: 0.17)
    static let muted = Color(red: 0.48, green: 0.50, blue: 0.51)
    static let canvas = Color(red: 0.96, green: 0.95, blue: 0.92)
    static let paper = Color(red: 0.99, green: 0.985, blue: 0.97)
    static let green = Color(red: 0.22, green: 0.38, blue: 0.29)
    static let lime = Color(red: 0.78, green: 0.91, blue: 0.47)
    static let line = Color(red: 0.87, green: 0.86, blue: 0.82)
}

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

    func load(_ url: URL) {
        guard Self.isVideo(url) else {
            errorMessage = "That file doesn’t look like a video. Try a .mov, .mp4, or .m4v file."
            return
        }
        videoURL = url
        gifURL = nil
        thumbnails = []
        currentTime = 0
        isPlaying = false
        let asset = AVURLAsset(url: url)
        if let timeObserver, let player {
            player.pause()
            player.removeTimeObserver(timeObserver)
        }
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

    private static func isVideo(_ url: URL) -> Bool {
        let allowed = ["mov", "mp4", "m4v", "avi", "mkv", "webm"]
        return allowed.contains(url.pathExtension.lowercased())
    }
}

struct ContentView: View {
    @StateObject private var model = LoopyModel()
    @State private var isImporterPresented = false
    @State private var isDropTargeted = false
    @State private var isSavePresented = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if let gifURL = model.gifURL {
                resultView(gifURL)
            } else if model.videoURL != nil {
                editorView
            } else {
                emptyView
            }
        }
        .background(LoopyStyle.canvas)
        .foregroundStyle(LoopyStyle.ink)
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
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted, perform: acceptDrop)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(LoopyStyle.green).frame(width: 34, height: 34)
                Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90")
                    .font(.system(size: 16, weight: .bold)).foregroundStyle(LoopyStyle.lime)
            }
            Text("loopy").font(.system(size: 19, weight: .bold, design: .rounded)).tracking(-0.7)
            Text("GIF STUDIO").font(.system(size: 9, weight: .bold, design: .monospaced)).tracking(1.6)
                .foregroundStyle(LoopyStyle.muted).padding(.leading, 3)
            Spacer()
            if model.videoURL != nil {
                Button("New clip") { model.reset() }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LoopyStyle.muted)
            }
            Circle().fill(LoopyStyle.green).frame(width: 7, height: 7)
            Text("ON YOUR MAC").font(.system(size: 9, weight: .bold, design: .monospaced)).tracking(1.2).foregroundStyle(LoopyStyle.muted)
        }
        .padding(.horizontal, 28).frame(height: 62)
        .background(LoopyStyle.paper.opacity(0.88))
        .overlay(alignment: .bottom) { Rectangle().fill(LoopyStyle.line).frame(height: 1) }
    }

    private var emptyView: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 35)
            VStack(spacing: 22) {
                ZStack {
                    RoundedRectangle(cornerRadius: 24).fill(LoopyStyle.lime).frame(width: 88, height: 88).rotationEffect(.degrees(-5))
                    Image(systemName: "film").font(.system(size: 34, weight: .medium)).foregroundStyle(LoopyStyle.green)
                    Image(systemName: "sparkle").font(.system(size: 18, weight: .bold)).foregroundStyle(LoopyStyle.green).offset(x: 37, y: -35)
                }
                VStack(spacing: 9) {
                    Text("Make a moment\nloop forever.")
                        .font(.system(size: 38, weight: .semibold, design: .rounded)).tracking(-1.6).multilineTextAlignment(.center)
                    Text("Drop in a video. Trim the good bit. Get a beautifully\noptimized GIF, ready to share anywhere.")
                        .font(.system(size: 14)).foregroundStyle(LoopyStyle.muted).multilineTextAlignment(.center).lineSpacing(4)
                }
                Button { isImporterPresented = true } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "plus").font(.system(size: 13, weight: .bold))
                        Text("Choose a video").font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(.white).padding(.horizontal, 22).frame(height: 46)
                    .background(LoopyStyle.green, in: Capsule())
                }.buttonStyle(.plain)
                Text("MOV · MP4 · M4V · AVI · and more")
                    .font(.system(size: 10, weight: .medium, design: .monospaced)).tracking(0.5).foregroundStyle(LoopyStyle.muted)
            }
            .padding(.vertical, 40).padding(.horizontal, 50)
            .frame(maxWidth: 530)
            .background(LoopyStyle.paper, in: RoundedRectangle(cornerRadius: 28))
            .overlay(RoundedRectangle(cornerRadius: 28).strokeBorder(isDropTargeted ? LoopyStyle.green : LoopyStyle.line, style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: [7, 6])))
            Spacer(minLength: 24)
            HStack(spacing: 26) {
                feature("slider.horizontal.3", "PRECISE TRIM")
                feature("dial.low", "SMART SETTINGS")
                feature("square.and.arrow.up", "READY TO SHARE")
            }.padding(.bottom, 28)
        }
        .padding(.horizontal, 30)
        .animation(.easeInOut(duration: 0.18), value: isDropTargeted)
    }

    private var editorView: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("THE EDITOR").font(.system(size: 9, weight: .bold, design: .monospaced)).tracking(1.8).foregroundStyle(LoopyStyle.green)
                    Text("Pick your moment").font(.system(size: 25, weight: .semibold, design: .rounded)).tracking(-0.8)
                }
                Spacer()
                if let url = model.videoURL {
                    Label(url.lastPathComponent, systemImage: "film")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(LoopyStyle.muted)
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 240)
                }
            }.padding(.top, 28).padding(.bottom, 21)

            HStack(spacing: 22) {
                videoPreview
                VStack(alignment: .leading, spacing: 17) {
                    Text("YOUR CLIP").font(.system(size: 9, weight: .bold, design: .monospaced)).tracking(1.5).foregroundStyle(LoopyStyle.muted)
                    Text("Drag the handles\nto set your loop.")
                        .font(.system(size: 21, weight: .semibold, design: .rounded)).tracking(-0.5).lineSpacing(2)
                    Rectangle().fill(LoopyStyle.line).frame(height: 1)
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("SELECTED LENGTH").font(.system(size: 9, weight: .bold, design: .monospaced)).tracking(1).foregroundStyle(LoopyStyle.muted)
                            Text(timeString(model.endTime - model.startTime)).font(.system(size: 18, weight: .semibold, design: .monospaced))
                        }
                        Spacer()
                        Image(systemName: "infinity").font(.system(size: 20, weight: .medium)).foregroundStyle(LoopyStyle.green)
                    }
                }
                .padding(22).frame(width: 235, height: 290, alignment: .leading)
                .background(LoopyStyle.paper, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(LoopyStyle.line, lineWidth: 1))
            }.frame(height: 290)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("TIMELINE").font(.system(size: 9, weight: .bold, design: .monospaced)).tracking(1.6).foregroundStyle(LoopyStyle.muted)
                    Spacer()
                    Text("\(timeString(model.startTime))  —  \(timeString(model.endTime))")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(LoopyStyle.green)
                }
                TrimTimeline(
                    thumbnails: model.thumbnails,
                    duration: model.duration,
                    start: $model.startTime,
                    end: $model.endTime,
                    onStartChanged: { model.previewTrimBoundary(at: $0) },
                    onEndChanged: { model.previewTrimBoundary(at: $0) },
                    onDragEnded: { model.playTrimmedPreview() }
                )
                    .frame(height: 72)
            }
            .padding(18).background(LoopyStyle.paper, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(LoopyStyle.line, lineWidth: 1))
            .padding(.top, 17)

            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles").foregroundStyle(LoopyStyle.green)
                    Text("We’ll tune frame rate & size for a lighter GIF")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(LoopyStyle.muted)
                }
                Spacer()
                Button { model.makeGIF() } label: {
                    HStack(spacing: 10) {
                        if model.isExporting { ProgressView().controlSize(.small).tint(.white) }
                        else { Image(systemName: "wand.and.stars") }
                        Text(model.isExporting ? "Making GIF… \(Int(model.progress * 100))%" : "Make my GIF")
                    }
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 20).frame(height: 44).background(LoopyStyle.green, in: Capsule())
                }.buttonStyle(.plain).disabled(model.isExporting || model.duration == 0)
            }.padding(.top, 17)
            Spacer(minLength: 18)
        }
        .padding(.horizontal, 34)
    }

    private var videoPreview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20).fill(Color.black)
            if let player = model.player {
                PlayerLayerPreview(player: player)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .onAppear { model.playTrimmedPreview() }
            }
            VStack {
                Spacer()
                HStack {
                    Button { model.togglePlayback() } label: {
                        Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 29, height: 29)
                            .background(.black.opacity(0.48), in: Circle())
                    }
                    .buttonStyle(.plain)
                    Text("SOURCE PREVIEW").font(.system(size: 9, weight: .bold, design: .monospaced)).tracking(1.2)
                        .foregroundStyle(.white.opacity(0.9)).padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.black.opacity(0.42), in: Capsule())
                    Spacer()
                    Text(timeString(model.currentTime)).font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white).padding(.horizontal, 9).padding(.vertical, 6)
                        .background(.black.opacity(0.42), in: Capsule())
                }.padding(13)
            }
        }.frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 20))
    }

    private func resultView(_ url: URL) -> some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("LOOP COMPLETE").font(.system(size: 9, weight: .bold, design: .monospaced)).tracking(1.7).foregroundStyle(LoopyStyle.green)
                    Text("A little loop, ready to go.").font(.system(size: 25, weight: .semibold, design: .rounded)).tracking(-0.8)
                }
                Spacer()
                Button { model.gifURL = nil } label: {
                    Label("Back to edit", systemImage: "arrow.uturn.backward").font(.system(size: 11, weight: .medium)).foregroundStyle(LoopyStyle.muted)
                }.buttonStyle(.plain)
            }.padding(.top, 28).padding(.bottom, 19)
            HStack(spacing: 20) {
                VStack(spacing: 0) {
                    AnimatedGIFView(url: url)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(checkerboard)
                        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                    HStack(spacing: 7) {
                        Circle().fill(LoopyStyle.green).frame(width: 6, height: 6)
                        Text("LOOPING PREVIEW").font(.system(size: 9, weight: .bold, design: .monospaced)).tracking(1.2).foregroundStyle(LoopyStyle.muted)
                        Spacer()
                        Text("GIF").font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(LoopyStyle.green)
                    }.padding(.horizontal, 15).frame(height: 39).background(LoopyStyle.paper)
                }
                .frame(maxWidth: .infinity).frame(height: 385)
                .clipShape(RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(LoopyStyle.line, lineWidth: 1))
                VStack(alignment: .leading, spacing: 17) {
                    Text("LOOKS GOOD?").font(.system(size: 9, weight: .bold, design: .monospaced)).tracking(1.4).foregroundStyle(LoopyStyle.muted)
                    Text("It’s in\nthe loop.").font(.system(size: 28, weight: .semibold, design: .rounded)).tracking(-1).lineSpacing(1)
                    Text("Drag the GIF straight into another app, or save a copy wherever you like.")
                        .font(.system(size: 12)).foregroundStyle(LoopyStyle.muted).lineSpacing(4)
                    Rectangle().fill(LoopyStyle.line).frame(height: 1)
                    Button { isSavePresented = true } label: {
                        Label("Export GIF", systemImage: "square.and.arrow.down")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 43).background(LoopyStyle.green, in: Capsule())
                    }.buttonStyle(.plain)
                    Button {
                        model.gifURL = nil
                        model.makeGIF()
                    } label: {
                        Label("Try another version", systemImage: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(LoopyStyle.muted)
                            .frame(maxWidth: .infinity).frame(height: 35)
                    }.buttonStyle(.plain)
                    Spacer(minLength: 0)
                }
                .padding(20).frame(width: 235, height: 385, alignment: .topLeading)
                .background(LoopyStyle.paper, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(LoopyStyle.line, lineWidth: 1))
            }
            HStack(spacing: 8) {
                Image(systemName: "hand.draw").foregroundStyle(LoopyStyle.green)
                Text("DRAG TO SHARE").font(.system(size: 9, weight: .bold, design: .monospaced)).tracking(1.1).foregroundStyle(LoopyStyle.muted)
                Spacer()
                Text(url.lastPathComponent).font(.system(size: 10, design: .monospaced)).foregroundStyle(LoopyStyle.muted)
            }.padding(.top, 16)
            Spacer(minLength: 18)
        }
        .padding(.horizontal, 34)
    }

    private var checkerboard: some View {
        Canvas { context, size in
            let side: CGFloat = 16
            for row in 0..<Int(ceil(size.height / side)) {
                for column in 0..<Int(ceil(size.width / side)) where (row + column).isMultiple(of: 2) {
                    let rect = CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side, width: side, height: side)
                    context.fill(Path(rect), with: .color(Color.black.opacity(0.035)))
                }
            }
        }
    }

    private func feature(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(LoopyStyle.green)
            Text(title).font(.system(size: 9, weight: .bold, design: .monospaced)).tracking(0.8).foregroundStyle(LoopyStyle.muted)
        }
    }

    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
            else { url = item as? URL }
            guard let url else { return }
            DispatchQueue.main.async {
                _ = url.startAccessingSecurityScopedResource()
                model.load(url)
            }
        }
        return true
    }

    private func timeString(_ value: Double) -> String {
        let value = max(0, value)
        return String(format: "%d:%04.1f", Int(value) / 60, value.truncatingRemainder(dividingBy: 60))
    }
}

private struct TrimTimeline: View {
    let thumbnails: [NSImage]
    let duration: Double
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
            let width = proxy.size.width
            let safeDuration = max(duration, 0.01)
            let left = CGFloat(start / safeDuration) * width
            let right = CGFloat(end / safeDuration) * width
            ZStack(alignment: .leading) {
                HStack(spacing: 2) {
                    ForEach(Array(thumbnails.enumerated()), id: \.offset) { _, image in
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).frame(maxWidth: .infinity).clipped()
                    }
                    if thumbnails.isEmpty {
                        RoundedRectangle(cornerRadius: 8).fill(LoopyStyle.line.opacity(0.5))
                    }
                }.frame(height: 58).clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(LoopyStyle.line, lineWidth: 1))
                Rectangle().fill(.black.opacity(0.48)).frame(width: max(0, left), height: 58).allowsHitTesting(false)
                Rectangle().fill(.black.opacity(0.48)).frame(width: max(0, width - right), height: 58).offset(x: right).allowsHitTesting(false)
                RoundedRectangle(cornerRadius: 8).stroke(LoopyStyle.lime, lineWidth: 3)
                    .frame(width: max(0, right - left), height: 64).offset(x: left).allowsHitTesting(false)
                handle(isLeading: true).offset(x: max(0, left - handleWidth / 2))
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        if !isDraggingStart { dragStart = start; isDraggingStart = true }
                        let proposed = dragStart + Double(value.translation.width / max(width, 1)) * safeDuration
                        start = min(max(0, proposed), end - min(0.15, safeDuration / 2))
                        onStartChanged(start)
                    }.onEnded { _ in
                        isDraggingStart = false
                        onDragEnded()
                    })
                handle(isLeading: false).offset(x: min(width - handleWidth, right - handleWidth / 2))
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        if !isDraggingEnd { dragEnd = end; isDraggingEnd = true }
                        let proposed = dragEnd + Double(value.translation.width / max(width, 1)) * safeDuration
                        end = max(min(safeDuration, proposed), start + min(0.15, safeDuration / 2))
                        onEndChanged(end)
                    }.onEnded { _ in
                        isDraggingEnd = false
                        onDragEnded()
                    })
            }.frame(height: 64).contentShape(Rectangle())
        }
    }

    private func handle(isLeading: Bool) -> some View {
        RoundedRectangle(cornerRadius: 5).fill(LoopyStyle.lime)
            .frame(width: handleWidth, height: 64)
            .overlay(alignment: .center) {
                Capsule().fill(LoopyStyle.green.opacity(0.78)).frame(width: 2, height: 18)
            }
            .overlay(alignment: isLeading ? .leading : .trailing) {
                RoundedRectangle(cornerRadius: isLeading ? 4 : 0).fill(LoopyStyle.green.opacity(0.25)).frame(width: 3)
            }
            .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }
}

private struct AnimatedGIFView: NSViewRepresentable {
    let url: URL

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
