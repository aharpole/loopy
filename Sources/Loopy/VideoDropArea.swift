import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Keep the promised movie available for playback and subsequent GIF exports.
final class ImportDirectory {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("Loopy-\(UUID().uuidString)", isDirectory: true)

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

struct VideoDropArea<Content: View>: NSViewRepresentable {
    let model: LoopyModel
    @Binding var targeted: Bool
    @Binding var receiving: Bool
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> Destination {
        let view = Destination(rootView: content())
        view.area = self
        view.registerForDraggedTypes(NSFilePromiseReceiver.readableDraggedTypes.map {
            NSPasteboard.PasteboardType($0)
        } + [.fileURL])
        return view
    }

    func updateNSView(_ view: Destination, context: Context) {
        view.area = self
        view.rootView = content()
    }

    final class Destination: NSHostingView<Content> {
        var area: VideoDropArea?

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard let area, !area.receiving, !area.model.isExporting,
                  sender.draggingSourceOperationMask.contains(.copy) else { return [] }
            area.targeted = true
            return .copy
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            area?.targeted == true ? .copy : []
        }

        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
            area?.targeted == true
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            area?.targeted = false
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            area?.targeted = false
            guard let area, !area.receiving, !area.model.isExporting else { return false }
            return area.accept(sender.draggingPasteboard)
        }
    }

    // Photos may vend a still preview as the URL. Read promises before asking for URLs.
    private func accept(_ board: NSPasteboard) -> Bool {
        let promises = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
        if let movie = promises.first(where: { receiver in
            receiver.fileTypes.contains { UTType($0)?.conforms(to: .movie) == true }
        }) {
            return receive(movie)
        }
        // Some sources advertise only a generic file promise.
        if let promise = promises.first {
            return receive(promise)
        }
        guard let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              let url = files.first(where: LoopyModel.isVideo) ?? files.first else { return false }
        _ = url.startAccessingSecurityScopedResource()
        model.load(url)
        return true
    }

    @MainActor
    private final class Receipt {
        var count = 0
        var finished = false
    }

    private func receive(_ promise: NSFilePromiseReceiver) -> Bool {
        do {
            let directory = try ImportDirectory()
            let receipt = Receipt()
            receiving = true
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            promise.receivePromisedFiles(atDestination: directory.url, options: [:], operationQueue: queue) { url, error in
                DispatchQueue.main.async {
                    guard !receipt.finished else { return }
                    receipt.count += 1
                    if error == nil && LoopyModel.isVideo(url) {
                        model.load(url, importedFiles: directory)
                    } else if receipt.count < promise.fileNames.count {
                        // A legacy promise can deliver a still before the movie.
                        return
                    } else if let error {
                        model.errorMessage = "Couldn’t import video: \(error.localizedDescription)"
                    } else {
                        model.errorMessage = "No supported movie was delivered. Try exporting the video from Photos and opening it in Loopy."
                    }
                    receipt.finished = true
                    receiving = false
                }
            }
            return true
        } catch {
            model.errorMessage = error.localizedDescription
            return false
        }
    }
}
