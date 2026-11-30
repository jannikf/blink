import SwiftUI
import UniformTypeIdentifiers

// MARK: Thumbnail

struct CaptureThumbnail: View {
    let item: CaptureItem
    let revision: Int
    @State private var thumbnail: NSImage?
    @State private var hovering = false

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH.mm.ss"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                // The image is an overlay so a very tall or wide capture can't change the
                // tile's size — it is cropped to the tile instead (from the top).
                BlinkTheme.surface
                    .overlay(alignment: .top) {
                        if let thumbnail {
                            Image(nsImage: thumbnail)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .transition(.opacity)
                        }
                    }
                    .clipped()
                if item.kind == .video {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.white, .black.opacity(0.5))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(hovering ? BlinkTheme.accent.opacity(0.8) : BlinkTheme.border, lineWidth: hovering ? 2 : 1)
            }
            .scaleEffect(hovering ? 1.015 : 1)
            .animation(.easeOut(duration: 0.15), value: hovering)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: Self.time.string(from: item.date))
                    .font(.system(size: 14, weight: .medium, design: .monospaced))
                Text(verbatim: "\(item.pixelWidth)×\(item.pixelHeight)")
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(BlinkTheme.secondaryText)
            }
            .lineLimit(1)
            .frame(height: 34, alignment: .topLeading)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { open() }
        .onDrag { NSItemProvider(contentsOf: item.fileURL) ?? NSItemProvider() }
        .help("\(item.fileURL.lastPathComponent)\nDouble-click to \(item.kind == .image ? "annotate" : "play") · drag into any app")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.kind == .image ? "Screenshot" : "Recording") \(Self.time.string(from: item.date)), \(item.pixelWidth) by \(item.pixelHeight)")
        .accessibilityAction(named: item.kind == .image ? "Annotate" : "Play") { open() }
        .contextMenu {
            Button(item.kind == .image ? "Annotate…" : "Play") { open() }
            Button("Copy") { OutputManager.shared.copy(item: item) }
            if item.kind == .image {
                Button("Pin to Screen") { PinManager.shared.pin(item: item) }
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.fileURL]) }
            if item.isInternal {
                Button("Save to Folder") { OutputManager.shared.saveToUserFolder(item) }
            }
            Divider()
            Button("Remove from History") { HistoryStore.shared.remove(item) }
            Button("Move to Trash", role: .destructive) { HistoryStore.shared.remove(item, deleteFile: true) }
        }
        .task(id: "\(item.id)-\(revision)") {
            let url = item.fileURL
            let kind = item.kind
            let image = await Task.detached(priority: .utility) {
                kind == .image ? ImageIOHelpers.thumbnail(url: url, maxPixel: 640) : ImageIOHelpers.videoThumbnail(url: url, maxPixel: 640)
            }.value
            withAnimation(.easeOut(duration: 0.2)) { thumbnail = image }
        }
    }

    private func open() {
        CaptureBarController.shared.hide()
        if item.kind == .image {
            EditorWindowController.open(item: item)
        } else {
            NSWorkspace.shared.open(item.fileURL)
        }
    }
}
