// Native player chrome — owner: Module C (PLAN.md §6.3).
//
// Styled after the YouTube app (user decision, 2026-11-24):
// - Expanded: a slim strip above the watch view with PiP on the left (user decision 2026-12-12:
//   no collapse chevron), a grabber, and on the right download (DownloadController; progress
//   while it runs, a check once saved; while the player plays a downloaded copy from disk, a filled
//   badge reading "Downloaded" instead, offline player 2026-12-15), a ladybug that opens Debug, the sleep timer (moon; its
//   countdown next to it when armed) and the play queue (its count when not empty; a sheet to
//   play, reorder and remove). Drag it, or the video itself (VideoSwipeDown), down to minimize.
//   YouTube's own controls do the rest.
// - Mini player: a small floating video in the bottom-right corner, above the site's bottom nav.
//   PlayerLayoutView draws the scaled player webview there; this overlay adds close, play/pause
//   and a progress line on top. Tap or drag up expands; drag down or fling sideways closes.
// None of these hold a webview, so they can be created and dropped freely.

import SwiftUI
import UIKit
import YTCore

/// What the chrome can ask PlayerLayoutView to do.
struct PlayerChromeActions {
    let playback: PlaybackState
    let onGesture: (PresentationGesture) -> Void
    let onPlayPause: () -> Void
    let onPiP: () -> Void
    let sleepTimer: SleepTimerController
    let queue: QueueController
    let downloads: DownloadController
    /// The player shows a downloaded copy from disk (WebViewStore.isPlayingDownloaded).
    var isPlayingDownloaded: Bool = false

    /// The video in the player, if known.
    var videoId: String? { playback.meta?.videoId ?? playback.snapshot.videoId }
    var isPlaying: Bool { playback.snapshot.status.isPlayingOrWaiting }
    var isInPiP: Bool { playback.presentation == .pip }
}

struct ExpandedHeader: View {
    let actions: PlayerChromeActions
    @State private var showsQueue = false

    var body: some View {
        ZStack {
            Capsule()
                .fill(Color.secondary.opacity(0.45))
                .frame(width: 36, height: 5)
                .accessibilityHidden(true)
            HStack(spacing: 0) {
                ChromeButton(systemName: actions.isInPiP ? "pip.exit" : "pip.enter",
                             label: "Picture in Picture", action: actions.onPiP)
                Spacer(minLength: 0)
                if actions.isPlayingDownloaded {
                    DownloadedBadge()
                } else {
                    DownloadButton(actions: actions)
                }
                // Debug (user decision 2026-11-27): the floating ladybug is gone; while a video
                // is open, Debug sits here with the sleep timer and PiP (DebugEntryView opens it).
                ChromeButton(systemName: "ladybug", label: "Debug and Settings") {
                    NotificationCenter.default.post(name: .ytadlessOpenDebug, object: nil)
                }
                SleepTimerMenu(controller: actions.sleepTimer)
                QueueButton(count: actions.queue.queue.count) { showsQueue = true }
            }
            .padding(.horizontal, 2)
        }
        .background(Color(uiColor: .systemBackground))
        .contentShape(Rectangle())
        .accessibilityHint("Drag down to minimize")
        .sheet(isPresented: $showsQueue) {
            QueueSheet(controller: actions.queue)
                .presentationDetents([.medium, .large])
        }
    }
}

/// Shown in place of the download button while a downloaded copy plays from disk.
private struct DownloadedBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.body)
            Text("Downloaded")
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .foregroundStyle(Color.accentColor)
        .background(Color.accentColor.opacity(0.15), in: Capsule())
        .frame(minHeight: 44)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playing downloaded video")
    }
}

/// Downloads the video in the player: an arrow, a progress ring while it runs, a check once saved.
private struct DownloadButton: View {
    let actions: PlayerChromeActions

    var body: some View {
        let item = actions.videoId.flatMap { id in actions.downloads.items.first { $0.id == id } }
        Button {
            guard let id = actions.videoId else { return }
            actions.downloads.download(videoId: id, title: actions.playback.meta?.title)
        } label: {
            Group {
                switch item?.state {
                case .queued?, .downloading?, .merging?:
                    ProgressView(value: item?.progress ?? 0)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                case .finished?:
                    Image(systemName: "checkmark.circle").font(.title3)
                default:
                    Image(systemName: "arrow.down.circle").font(.title3)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .disabled(actions.videoId == nil)
        .accessibilityLabel("Download")
        .accessibilityValue(accessibilityValue(item))
    }

    private func accessibilityValue(_ item: DownloadController.Item?) -> String {
        switch item?.state {
        case .queued?, .downloading?, .merging?: "Downloading" + (item?.progress.map { ", \(Int($0 * 100)) percent" } ?? "")
        case .finished?: "Downloaded"
        case .failed?: "Failed; tap to try again"
        case nil: ""
        }
    }
}

/// The queue button: a list icon with the number of queued videos next to it.
private struct QueueButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "list.bullet")
                    .font(.title3)
                if count > 0 {
                    Text("\(count)").font(.caption.monospacedDigit())
                }
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityLabel("Queue")
        .accessibilityValue(count == 0 ? "Empty" : "\(count) videos")
    }
}

/// The play queue: tap a video to play it now, swipe to remove, Edit to reorder.
private struct QueueSheet: View {
    let controller: QueueController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let entries = controller.queue.entries
        NavigationStack {
            List {
                if entries.isEmpty {
                    ContentUnavailableView(
                        "Queue is empty",
                        systemImage: "list.bullet",
                        description: Text("Long-press a video and choose Play next or Add to queue, or copy a video link and tap +.")
                    )
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(entries) { entry in
                            Button {
                                controller.play(entry.id)
                                dismiss()
                            } label: {
                                QueueRow(entry: entry)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Plays it now")
                        }
                        .onDelete { offsets in
                            for index in offsets { controller.remove(entries[index].id) }
                        }
                        .onMove { source, destination in
                            controller.move(fromOffsets: source, toOffset: destination)
                        }
                    } footer: {
                        Text("Plays when the current video ends.")
                    }
                }
            }
            .navigationTitle("Up next")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !entries.isEmpty { EditButton() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !entries.isEmpty {
                        Button("Clear", role: .destructive) { controller.clear() }
                    }
                    Button {
                        controller.addFromClipboard()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add copied link")
                }
            }
        }
    }
}

private struct QueueRow: View {
    let entry: PlaybackQueue.Entry

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: URL(string: "https://i.ytimg.com/vi/\(entry.id)/mqdefault.jpg")) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                Color.secondary.opacity(0.2)
            }
            .frame(width: 96, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.displayTitle)
                    .font(.subheadline)
                    .lineLimit(2)
                if let author = entry.author {
                    Text(author)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

/// The moon button: a menu of durations, end of video and (when armed) turn off. When armed, the
/// time left is shown next to it; `Text(timerInterval:)` counts down without re-rendering.
private struct SleepTimerMenu: View {
    let controller: SleepTimerController

    var body: some View {
        let timer = controller.timer
        Menu {
            Section("Sleep timer") {
                ForEach(SleepTimer.presetMinutes, id: \.self) { minutes in
                    Button("\(minutes) minutes") { controller.arm(.minutes(minutes)) }
                }
                Button("End of video") { controller.arm(.endOfVideo) }
                    .disabled(!controller.canArmEndOfVideo)
                if timer.isArmed {
                    Button("Turn off", role: .destructive) { controller.disarm() }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: timer.isArmed ? "moon.zzz.fill" : "moon.zzz")
                    .font(.title3)
                switch timer.mode {
                case .until(let deadline, let armedAt):
                    // armedAt ≤ deadline always holds; a range built from `.now` could trap once it passed.
                    Text(timerInterval: armedAt...deadline, countsDown: true)
                        .font(.caption.monospacedDigit())
                case .endOfVideo:
                    Text("End").font(.caption)
                case .off:
                    EmptyView()
                }
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityLabel("Sleep timer")
        .accessibilityValue(accessibilityValue(timer.mode))
    }

    private func accessibilityValue(_ mode: SleepTimer.Mode) -> String {
        switch mode {
        case .off: "Off"
        case .until(let deadline, _): "Pauses at \(deadline.formatted(date: .omitted, time: .shortened))"
        case .endOfVideo: "Pauses at the end of the video"
        }
    }
}

/// The mini player's shadow and backing, drawn *behind* the player webview.
struct MiniPlayerBackground: View {
    let cornerRadius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.black)
            .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
    }
}

/// The mini player's controls, drawn over the scaled video: a tap anywhere else expands.
struct MiniPlayerOverlay: View {
    let actions: PlayerChromeActions
    let progress: Double
    let progressHeight: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        ZStack {
            // Takes the tap (expand) and the drag; the page never sees them.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { actions.onGesture(.tap) }
                .accessibilityElement()
                .accessibilityLabel("Mini player")
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Expands the player")

            // Keeps the buttons readable over a bright frame.
            LinearGradient(colors: [.black.opacity(0.55), .clear, .clear, .black.opacity(0.45)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    MiniButton(systemName: "xmark", label: "Close player") { actions.onGesture(.closeButton) }
                }
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    MiniButton(systemName: actions.isPlaying ? "pause.fill" : "play.fill",
                               label: actions.isPlaying ? "Pause" : "Play", action: actions.onPlayPause)
                    Spacer(minLength: 0)
                }
            }
        }
        .overlay(alignment: .bottomLeading) {
            GeometryReader { proxy in
                Rectangle()
                    .fill(Color.red)
                    .frame(width: proxy.size.width * progress, height: progressHeight)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
    }
}

/// A small icon on the video; the hit area stays 36 pt.
private struct MiniButton: View {
    let systemName: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 2)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct ChromeButton: View {
    let systemName: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.title3)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityLabel(label)
    }
}
