import Foundation

struct WebReadReceiptContext: Decodable, Equatable {
    let threadFBID: String
    let viewerID: String
    let names: [String: String]
    let watermarks: [String: Int64]
}

struct InstagramReadReceipt: Equatable {
    let threadFBID: String
    let participantFBID: String
    let watermarkMs: Int64

    private init?(delta: Fields) {
        guard delta["__typename"] as? String == "SlideUQPPReadReceipt",
              let thread = Self.identifier(delta["thread_fbid"]),
              let receipt = delta["read_receipt"] as? Fields,
              let participant = Self.identifier(receipt["participant_fbid"]),
              let watermark = Self.identifier(receipt["watermark_timestamp_ms"]).flatMap(Int64.init),
              watermark > 0 else { return nil }
        threadFBID = thread
        participantFBID = participant
        watermarkMs = watermark
    }

    // Lightspeed wraps the JSON delta batch in protobuf, inside a DGW data packet.
    static func decode(from frame: Data) -> [Self] {
        guard frame.count <= 384_000 else { return [] }
        let bytes = Array(frame)
        var offset = 0
        var receipts: [Self] = []
        while offset < bytes.count {
            let type = bytes[offset]
            if type == 2 || type == 9 || type == 10 {
                offset += 1
                continue
            }
            guard (1...31).contains(type), bytes.count - offset >= 6 else { return [] }
            let length = Int(bytes[offset + 3]) | (Int(bytes[offset + 4]) << 8) | (Int(bytes[offset + 5]) << 16)
            let payload = offset + 6
            let end = payload + length
            guard end <= bytes.count else { return [] }
            if type == 13, length >= 2 {
                let body = Data(bytes[(payload + 2)..<end])
                if let envelope = (try? JSONSerialization.jsonObject(with: body)) as? Fields,
                   let encoded = envelope["payload"] as? String,
                   let protobuf = Data(base64Encoded: encoded) {
                    var budget = 256
                    if let batches = deltaBatches(Array(protobuf)[...], depth: 0, budget: &budget) {
                        for batch in batches.prefix(128) {
                            guard let data = batch["data"] as? Fields,
                                  let deltas = data["slide_delta_processor"] as? [Fields] else { continue }
                            receipts.append(contentsOf: deltas.prefix(256).compactMap(Self.init(delta:)))
                        }
                    }
                }
            }
            offset = end
        }
        return receipts
    }

    private static func deltaBatches(_ bytes: ArraySlice<UInt8>, depth: Int, budget: inout Int) -> [Fields]? {
        guard !bytes.isEmpty, depth < 5, budget > 0 else { return nil }
        budget -= 1
        if bytes.first(where: { ![UInt8(9), 10, 13, 32].contains($0) }) == 91,
           let batches = (try? JSONSerialization.jsonObject(with: Data(bytes))) as? [Fields],
           batches.contains(where: { ($0["data"] as? Fields)?["slide_delta_processor"] is [Fields] }) {
            return batches
        }

        var cursor = bytes.startIndex
        while cursor < bytes.endIndex, budget > 0 {
            budget -= 1
            guard let tag = varint(bytes, at: &cursor), tag >> 3 > 0 else { return nil }
            switch tag & 7 {
            case 0:
                guard varint(bytes, at: &cursor) != nil else { return nil }
            case 1: cursor += 8
            case 2:
                guard let length = varint(bytes, at: &cursor),
                      length <= UInt64(bytes.endIndex - cursor) else { return nil }
                let end = cursor + Int(length)
                if let batches = deltaBatches(bytes[cursor..<end], depth: depth + 1, budget: &budget) { return batches }
                cursor = end
            case 5: cursor += 4
            default: return nil
            }
            guard cursor <= bytes.endIndex else { return nil }
        }
        return nil
    }

    private static func varint(_ bytes: ArraySlice<UInt8>, at cursor: inout Int) -> UInt64? {
        var value: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard cursor < bytes.endIndex else { return nil }
            let byte = bytes[cursor]
            cursor += 1
            guard shift != 63 || byte < 2 else { return nil }
            value |= UInt64(byte & 127) << shift
            if byte < 128 { return value }
        }
        return nil
    }

    private static func identifier(_ value: Any?) -> String? {
        let text = value as? String ?? (value as? NSNumber)?.stringValue
        guard let text, !text.isEmpty, text.utf8.count <= 64,
              text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return text
    }
}
