import Foundation

struct ServerEvent: Equatable {
    let name: String?
    let data: String
}

struct SSEParser {
    private var line: [UInt8] = []
    private var previousWasCR = false
    private var firstLine = true
    private var name: String?
    private var data: [String] = []
    private var eventBytes = 0

    mutating func receive(_ byte: UInt8) throws -> ServerEvent? {
        if byte == 10 && previousWasCR {
            previousWasCR = false
            return nil
        }
        previousWasCR = byte == 13
        if byte == 10 || byte == 13 {
            let event = try receiveLine(String(decoding: line, as: UTF8.self))
            line.removeAll(keepingCapacity: true)
            return event
        }
        guard line.count < 4_194_304 else { throw ProviderError.invalidResponse }
        line.append(byte)
        return nil
    }

    private mutating func receiveLine(_ raw: String) throws -> ServerEvent? {
        var text = raw
        if firstLine && text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        firstLine = false
        if text.isEmpty {
            defer {
                data.removeAll(keepingCapacity: true)
                name = nil
                eventBytes = 0
            }
            return data.isEmpty ? nil : ServerEvent(name: name, data: data.joined(separator: "\n"))
        }
        guard !text.hasPrefix(":") else { return nil }
        let pieces = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        var value = pieces.count == 2 ? String(pieces[1]) : ""
        if value.hasPrefix(" ") { value.removeFirst() }
        switch pieces.first {
        case "event": name = value
        case "data":
            eventBytes += value.utf8.count + 1
            guard eventBytes <= 4_194_304 else { throw ProviderError.invalidResponse }
            data.append(value)
        default: break
        }
        return nil
    }
}
