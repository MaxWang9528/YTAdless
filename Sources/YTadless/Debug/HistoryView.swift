// HistoryView — owner: Module B (PLAN.md §6.2 Debug tooling; data from Module D, §6.7).
//
// The History tab of the Debug panel, like a browser's history: every video played in this app
// (WatchHistoryRecorder), grouped by day (Today, Yesterday, then dates), newest first, each with
// the time it started. Search matches title, channel or id. Tap a video to play it (the Debug
// sheet closes); swipe to delete; long-press for Play next, Add to queue, Copy link and Delete.
// "Clear History" asks first.

import SwiftUI
import UIKit
import YTCore

struct HistoryView: View {
    let store: WebViewStore
    let session: PlayerSession
    let recorder: WatchHistoryRecorder

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var confirmsClear = false

    var body: some View {
        let entries = recorder.history.matching(query)
        let days = WatchHistory.days(entries, calendar: .current)
        List {
            if !recorder.history.isEmpty {
                Section {
                    Button("Clear History…", role: .destructive) { confirmsClear = true }
                }
            }
            ForEach(days) { day in
                Section(Self.title(for: day.start)) {
                    ForEach(day.entries) { entry in
                        row(entry)
                    }
                    .onDelete { offsets in
                        for index in offsets { recorder.remove(day.entries[index].id) }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search history")
        .overlay {
            if recorder.history.isEmpty {
                ContentUnavailableView("No history yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("Videos you play in YTadless appear here, with the time you started them."))
            } else if entries.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .confirmationDialog("Clear all watch history in YTadless?", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { recorder.clear() }
        } message: {
            Text("This only clears the app's own list. YouTube's history in your account isn't changed.")
        }
    }

    private func row(_ entry: WatchHistory.Entry) -> some View {
        Button {
            play(entry)
        } label: {
            HStack(spacing: 12) {
                AsyncImage(url: entry.thumbnail) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: 96, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    if let length = entry.lengthSeconds, length > 0 {
                        Text(SegmentDisplay.timestamp(length))
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 3)
                            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 3))
                            .padding(3)
                    }
                }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.displayTitle)
                        .font(.subheadline)
                        .lineLimit(2)
                    if let author = entry.author, !author.isEmpty {
                        Text(author)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Text(entry.watchedAt, format: .dateTime.hour().minute())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Plays it")
        .contextMenu {
            Button("Play", systemImage: "play") { play(entry) }
            if let request = request(for: entry) {
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    AppServices.shared.media.queue.add(request, at: .next)
                }
                Button("Add to Queue", systemImage: "text.badge.plus") {
                    AppServices.shared.media.queue.add(request, at: .end)
                }
            }
            Button("Copy Link", systemImage: "link") {
                UIPasteboard.general.url = URL(string: "https://youtu.be/\(entry.videoId)")
            }
            Button("Delete", systemImage: "trash", role: .destructive) { recorder.remove(entry.id) }
        }
    }

    private func request(for entry: WatchHistory.Entry) -> VideoRequest? {
        if case .video(let request) = Router.classify(entry.watchURL) { return request }
        return nil
    }

    private func play(_ entry: WatchHistory.Entry) {
        guard let request = request(for: entry) else { return }
        store.debugLog.native(.info, "History", "play \(entry.videoId)")
        store.open(request)
        session.presentation = .expanded  // also from the mini player
        dismiss()
    }

    /// "Today", "Yesterday", then "Monday, December 7" (with the year when it isn't this one).
    static func title(for day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        if calendar.isDate(day, equalTo: .now, toGranularity: .year) {
            return day.formatted(.dateTime.weekday(.wide).month(.wide).day())
        }
        return day.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
    }
}
