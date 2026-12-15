// ByteRange — owner: Module D (PLAN.md §6.8; offline player 2026-12-15).
//
// The HTTP Range arithmetic of Web/OfflineSchemeHandler, which serves a downloaded MP4 to the
// player webview's <video>. WebKit's media loader probes with `bytes=0-1`, then asks for open
// ranges (`bytes=N-`); one response is capped at `cap` bytes (a server may send less than asked,
// RFC 9110 §14.4: the client asks again for the rest), so the handler never reads a whole video
// into memory. A request without Range gets 200 and the whole file, which the handler streams in
// chunks.

import Foundation

public enum ByteRange {
    /// How the handler answers one request for a file of `fileSize` bytes.
    public struct Plan: Equatable, Sendable {
        /// 200 (no Range), 206 (a range), 416 (unsatisfiable).
        public var status: Int
        /// First byte to send.
        public var offset: Int64
        /// Bytes to send (0 for 416).
        public var length: Int64
        /// `bytes 0-1/12345` for 206, `bytes */12345` for 416, nil for 200.
        public var contentRange: String?

        public init(status: Int, offset: Int64, length: Int64, contentRange: String?) {
            self.status = status
            self.offset = offset
            self.length = length
            self.contentRange = contentRange
        }
    }

    /// Bytes per 206 response (4 MiB).
    public static let defaultCap: Int64 = 4 << 20

    /// Parses `Range` (nil = no header) against a file of `fileSize` bytes. Only single byte ranges
    /// are honoured: `bytes=A-B`, `bytes=A-`, `bytes=-N`. A malformed or multi-range header is
    /// ignored (200, as RFC 9110 allows); a well-formed range that starts past the end is 416.
    public static func plan(rangeHeader: String?, fileSize: Int64, cap: Int64 = defaultCap) -> Plan {
        let size = max(0, fileSize)
        let whole = Plan(status: 200, offset: 0, length: size, contentRange: nil)
        guard let header = rangeHeader?.trimmingCharacters(in: .whitespaces), !header.isEmpty else { return whole }
        guard let spec = parse(header) else { return whole }
        let unsatisfiable = Plan(status: 416, offset: 0, length: 0, contentRange: "bytes */\(size)")
        var first: Int64
        var last: Int64
        switch spec {
        case .from(let start, let end):
            guard start < size else { return unsatisfiable }
            first = start
            last = min(end ?? (size - 1), size - 1)
        case .suffix(let count):
            guard count > 0, size > 0 else { return unsatisfiable }
            first = max(0, size - count)
            last = size - 1
        }
        if cap > 0, last - first + 1 > cap { last = first + cap - 1 }
        return Plan(status: 206, offset: first, length: last - first + 1, contentRange: "bytes \(first)-\(last)/\(size)")
    }

    enum Spec: Equatable {
        case from(Int64, Int64?)
        case suffix(Int64)
    }

    /// `bytes=A-B` / `bytes=A-` / `bytes=-N` → Spec; anything else (other units, several ranges,
    /// B < A, non-digits) → nil.
    static func parse(_ header: String) -> Spec? {
        let lower = header.lowercased()
        guard lower.hasPrefix("bytes=") else { return nil }
        let body = lower.dropFirst("bytes=".count).trimmingCharacters(in: .whitespaces)
        guard !body.contains(","), let dash = body.firstIndex(of: "-") else { return nil }
        let startText = body[..<dash].trimmingCharacters(in: .whitespaces)
        let endText = body[body.index(after: dash)...].trimmingCharacters(in: .whitespaces)
        func number(_ text: String) -> Int64? {
            guard !text.isEmpty, text.count <= 18, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int64(text)
        }
        if startText.isEmpty {
            guard let count = number(endText) else { return nil }
            return .suffix(count)
        }
        guard let start = number(startText) else { return nil }
        if endText.isEmpty { return .from(start, nil) }
        guard let end = number(endText), end >= start else { return nil }
        return .from(start, end)
    }
}
