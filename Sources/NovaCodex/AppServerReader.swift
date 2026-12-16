import CryptoKit
import Foundation

final class AppServerReader {
    enum Part {
        case ready
        case message(Data)
        case ping(Data)
        case closed
    }

    let stream: AsyncStream<Part>
    let upgrade: Data?
    private let continuation: AsyncStream<Part>.Continuation
    private let handle: FileHandle
    private let expectedAccept: String?
    private var upgraded = false
    private var buffer = Data()
    private var fragments = Data()
    private var fragmenting = false
    private static let maxMessage = 4 * 1024 * 1024

    init(_ handle: FileHandle, webSocket: Bool) {
        self.handle = handle
        let (stream, continuation) = AsyncStream.makeStream(of: Part.self)
        self.stream = stream
        self.continuation = continuation
        if webSocket {
            let nonce = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
            let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
            expectedAccept = Data(Insecure.SHA1.hash(data: Data((nonce + guid).utf8))).base64EncodedString()
            let lines = ["GET / HTTP/1.1", "Host: localhost", "Connection: Upgrade", "Upgrade: websocket",
                         "Sec-WebSocket-Version: 13", "Sec-WebSocket-Key: " + nonce, "", ""]
            upgrade = Data(lines.joined(separator: "\r\n").utf8)
        } else {
            expectedAccept = nil
            upgrade = nil
        }
        handle.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let data = handle.availableData
            if data.isEmpty {
                self.finish()
                return
            }
            self.buffer.append(data)
            if webSocket { self.readWebSocket() } else { self.readLines() }
        }
    }

    deinit {
        continuation.finish()
        handle.readabilityHandler = nil
        try? handle.close()
    }

    static func frame(_ payload: Data, opcode: UInt8 = 1) -> Data {
        var data = Data([0x80 | opcode])
        switch payload.count {
        case 0...125:
            data.append(0x80 | UInt8(payload.count))
        case 126...65_535:
            data.append(0xfe)
            data.append(UInt8((payload.count >> 8) & 0xff))
            data.append(UInt8(payload.count & 0xff))
        default:
            data.append(0xff)
            for shift in (0..<8).reversed() {
                data.append(UInt8((UInt64(payload.count) >> (shift * 8)) & 0xff))
            }
        }
        let mask = (0..<4).map { _ in UInt8.random(in: .min ... .max) }
        data.append(contentsOf: mask)
        data.append(contentsOf: payload.enumerated().map { $0.element ^ mask[$0.offset % 4] })
        return data
    }

    private func readLines() {
        while let end = buffer.firstIndex(of: 10) {
            continuation.yield(.message(Data(buffer[..<end])))
            buffer.removeSubrange(...end)
        }
        if buffer.count > Self.maxMessage { finish() }
    }

    private func readWebSocket() {
        if !upgraded {
            guard let end = buffer.range(of: Data([13, 10, 13, 10])) else {
                if buffer.count > 16_384 { finish() }
                return
            }
            let header = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            let lines = header.components(separatedBy: "\r\n")
            let accept = lines.first { $0.lowercased().hasPrefix("sec-websocket-accept:") }
                .map { String($0.dropFirst("sec-websocket-accept:".count)).trimmingCharacters(in: .whitespaces) }
            guard lines.first?.hasPrefix("HTTP/1.1 101 ") == true, accept == expectedAccept else {
                finish()
                return
            }
            buffer = Data(buffer[end.upperBound...])
            upgraded = true
            continuation.yield(.ready)
        }
        while buffer.count >= 2 {
            let first = buffer[0]
            let second = buffer[1]
            let opcode = first & 0x0f
            let final = first & 0x80 != 0
            guard first & 0x70 == 0, second & 0x80 == 0 else { finish(); return }
            let tag = second & 0x7f
            let extended = tag == 126 ? 2 : tag == 127 ? 8 : 0
            let start = 2 + extended
            guard buffer.count >= start else { return }
            let size = extended == 0 ? UInt64(tag) : buffer[2..<start].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            guard size <= Self.maxMessage, opcode < 8 || (final && size <= 125) else { finish(); return }
            let end = start + Int(size)
            guard buffer.count >= end else { return }
            let payload = Data(buffer[start..<end])
            buffer = Data(buffer.dropFirst(end))
            switch opcode {
            case 0x0:
                guard fragmenting, fragments.count + payload.count <= Self.maxMessage else { finish(); return }
                fragments.append(payload)
                if final {
                    continuation.yield(.message(fragments))
                    fragments.removeAll()
                    fragmenting = false
                }
            case 0x1, 0x2:
                guard !fragmenting else { finish(); return }
                if final { continuation.yield(.message(payload)) }
                else { fragments = payload; fragmenting = true }
            case 0x8:
                finish()
                return
            case 0x9:
                continuation.yield(.ping(payload))
            case 0xa:
                break
            default:
                finish()
                return
            }
        }
    }

    private func finish() {
        handle.readabilityHandler = nil
        continuation.yield(.closed)
        continuation.finish()
    }
}
