// DownloadsView — owner: Module B (PLAN.md §6.2 Debug tooling; data from Module D, §6.8).
//
// The Downloads tab of the Debug panel: every video saved by DownloadController, newest first,
// with its progress or why it failed. Tap a saved video to play it (the web player pauses);
// swipe to delete; long-press for Share, Retry, Cancel and Delete. The files themselves are in
// Files › On My iPhone › YTadless › downloads.

import AVKit
import SwiftUI
import YTCore

struct DownloadsView: View {
    let store: WebViewStore
    let controller: DownloadController

    @State private var playing: PlayingFile?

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
        .fullScreenCover(item: $playing) { file in
            DownloadPlayer(url: file.url)
        }
    }

    private func row(_ item: DownloadController.Item) -> some View {
        Button {
            if isFailed(item) {
                controller.retry(item.id)
            } else if let url = controller.fileURL(item) {
                Task { try? await store.send(.pause) }
                playing = PlayingFile(url: url)
            }
        } label: {
            HStack(spacing: 12) {
                AsyncImage(url: URL(string: "https://i.ytimg.com/vi/\(item.id)/mqdefault.jpg")) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: 96, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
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

private struct PlayingFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// A saved video, full screen, in the system player.
private struct DownloadPlayer: View {
    let url: URL
    @State private var player: AVPlayer?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            if let player {
                VideoPlayer(player: player)
                    .ignoresSafeArea()
            }
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.black.opacity(0.5), in: Circle())
            }
            .padding()
            .accessibilityLabel("Close")
        }
        .onAppear {
            let player = AVPlayer(url: url)
            self.player = player
            player.play()
        }
        .onDisappear { player?.pause() }
    }
}
