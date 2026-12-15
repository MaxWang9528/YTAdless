// DownloadsView — owner: Module B (PLAN.md §6.2 Debug tooling; data from Module D, §6.8).
//
// The Downloads tab of the Debug panel: every video saved by DownloadController, newest first,
// with its progress or why it failed. Tap a saved video to play it in the normal player from disk
// (WebViewStore.openDownloaded: the offline watch page, offline player 2026-12-15) and close the
// Debug panel; swipe to delete; long-press for Play, Share, Retry, Cancel and Delete. The files
// themselves are in Files › On My iPhone › YTadless › downloads.

import SwiftUI
import YTCore

struct DownloadsView: View {
    let store: WebViewStore
    let controller: DownloadController

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if !controller.items.isEmpty {
                Section {
                    ForEach(controller.items) { item in
                        row(item)
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { controller.items[$0].id }
                        for id in ids { controller.remove(id) }
                    }
                } footer: {
                    Text("Saved in Files › On My iPhone › YTadless › downloads.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if controller.items.isEmpty {
                ContentUnavailableView("No downloads", systemImage: "arrow.down.circle",
                                       description: Text("Long-press a video and choose Download, or tap the download button above an open video."))
            }
        }
    }

    private func row(_ item: DownloadController.Item) -> some View {
        Button {
            if isFailed(item) {
                controller.retry(item.id)
            } else if controller.savedFile(videoId: item.id) != nil {
                play(item)
            }
        } label: {
            HStack(spacing: 12) {
                DownloadThumbnail(videoId: item.id)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.subheadline)
                        .lineLimit(2)
                    status(item)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if controller.savedFile(videoId: item.id) != nil {
                Button("Play", systemImage: "play") { play(item) }
            }
            if let url = controller.fileURL(item) {
                ShareLink(item: url)
            }
            if isFailed(item) {
                Button("Retry", systemImage: "arrow.clockwise") { controller.retry(item.id) }
            }
            if item.isActive {
                Button("Cancel", systemImage: "xmark") { controller.cancel(item.id) }
            }
            Button("Delete", systemImage: "trash", role: .destructive) { controller.remove(item.id) }
        }
    }

    @ViewBuilder
    private func status(_ item: DownloadController.Item) -> some View {
        switch item.state {
        case .queued:
            Text("Waiting…").font(.caption).foregroundStyle(.secondary)
        case .downloading:
            VStack(alignment: .leading, spacing: 2) {
                if let progress = item.progress {
                    ProgressView(value: progress)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(item.note ?? sizeText(item, done: false)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        case .merging:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Merging video and audio…").font(.caption).foregroundStyle(.secondary)
            }
        case .finished:
            Text(sizeText(item, done: true)).font(.caption).foregroundStyle(.secondary)
        case .failed(let reason):
            VStack(alignment: .leading, spacing: 2) {
                Text(reason).font(.caption).foregroundStyle(.red).lineLimit(3)
                Text("Tap to retry").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func play(_ item: DownloadController.Item) {
        store.debugLog.native(.info, "Downloads", "play \(item.id) from disk")
        store.openDownloaded(videoId: item.id)
        dismiss()
    }

    private func isFailed(_ item: DownloadController.Item) -> Bool {
        if case .failed = item.state { true } else { false }
    }

    private func sizeText(_ item: DownloadController.Item, done: Bool) -> String {
        let format = ByteCountFormatStyle(style: .file)
        var parts: [String] = []
        if let author = item.author { parts.append(author) }
        if let quality = item.quality { parts.append(quality) }
        if done {
            parts.append(format.format(item.total ?? item.received))
        } else {
            parts.append(format.format(item.received) + (item.total.map { " of " + format.format($0) } ?? ""))
        }
        return parts.joined(separator: " · ")
    }
}

/// The thumbnail saved with the video's details (details.json `images[thumbnailURL]`, the same
/// lookup as the offline page), else YouTube's. Resolved once per row, off the main thread.
private struct DownloadThumbnail: View {
    let videoId: String
    @State private var url: URL?

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
            Color.secondary.opacity(0.2)
        }
        .frame(width: 96, height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
        .task(id: videoId) {
            url = await Self.resolve(videoId)
        }
    }

    @concurrent
    private nonisolated static func resolve(_ videoId: String) async -> URL? {
        let support = URL.applicationSupportDirectory
        if let data = try? Data(contentsOf: OfflineVideo.detailsFile(videoId: videoId, in: support)),
           let details = try? JSONDecoder().decode(WatchDetails.self, from: data),
           let remote = details.thumbnailURL, let name = details.images[remote], OfflineVideo.isPlainName(name) {
            let file = OfflineVideo.imageFolder(videoId: videoId, in: support).appending(path: name)
            if FileManager.default.fileExists(atPath: file.path) { return file }
        }
        return URL(string: "https://i.ytimg.com/vi/\(videoId)/mqdefault.jpg")
    }
}
