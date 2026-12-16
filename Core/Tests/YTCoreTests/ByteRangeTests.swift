// ByteRange (YTCore/Download/ByteRange.swift): the offline MP4's Range answers. Owner: Module D.

import Testing
@testable import YTCore

@Suite("Download › ByteRange")
struct ByteRangeTests {
    let size: Int64 = 10_000_000

    @Test("no Range › whole file › 200 without Content-Range")
    func noRange() {
        let plan = ByteRange.plan(rangeHeader: nil, fileSize: size)
        #expect(plan == .init(status: 200, offset: 0, length: size, contentRange: nil))
        #expect(ByteRange.plan(rangeHeader: "  ", fileSize: size).status == 200)
    }

    @Test("bytes=0-1 probe › 206 with two bytes")
    func probe() {
        let plan = ByteRange.plan(rangeHeader: "bytes=0-1", fileSize: size)
        #expect(plan == .init(status: 206, offset: 0, length: 2, contentRange: "bytes 0-1/10000000"))
    }

    @Test("open range › capped › 206 for the first cap bytes")
    func openCapped() {
        let plan = ByteRange.plan(rangeHeader: "bytes=100-", fileSize: size, cap: 1000)
        #expect(plan == .init(status: 206, offset: 100, length: 1000, contentRange: "bytes 100-1099/10000000"))
    }

    @Test("closed range past the end › clamped to the last byte")
    func clamped() {
        let plan = ByteRange.plan(rangeHeader: "bytes=9999990-20000000", fileSize: size)
        #expect(plan == .init(status: 206, offset: 9_999_990, length: 10, contentRange: "bytes 9999990-9999999/10000000"))
    }

    @Test("whole file as a range › still 206")
    func wholeAsRange() {
        let plan = ByteRange.plan(rangeHeader: "bytes=0-", fileSize: 500)
        #expect(plan == .init(status: 206, offset: 0, length: 500, contentRange: "bytes 0-499/500"))
    }

    @Test("suffix range › last N bytes")
    func suffix() {
        #expect(ByteRange.plan(rangeHeader: "bytes=-500", fileSize: size)
                == .init(status: 206, offset: 9_999_500, length: 500, contentRange: "bytes 9999500-9999999/10000000"))
        #expect(ByteRange.plan(rangeHeader: "bytes=-50", fileSize: 20)
                == .init(status: 206, offset: 0, length: 20, contentRange: "bytes 0-19/20"))
        #expect(ByteRange.plan(rangeHeader: "bytes=-0", fileSize: 20).status == 416)
    }

    @Test("start past the end › 416 with bytes */size")
    func unsatisfiable() {
        #expect(ByteRange.plan(rangeHeader: "bytes=10000000-", fileSize: size)
                == .init(status: 416, offset: 0, length: 0, contentRange: "bytes */10000000"))
        #expect(ByteRange.plan(rangeHeader: "bytes=0-1", fileSize: 0).status == 416)
    }

    @Test("malformed or multi-range › ignored › 200")
    func malformed() {
        for header in ["items=0-1", "bytes=a-b", "bytes=5-1", "bytes=0-1,5-9", "bytes=-", "bytes", "bytes=1.5-"] {
            #expect(ByteRange.plan(rangeHeader: header, fileSize: size).status == 200, "\(header)")
        }
        #expect(ByteRange.plan(rangeHeader: "Bytes=0-1", fileSize: size).status == 206)
    }
}
