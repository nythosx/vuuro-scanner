import Foundation

struct DiagnosticsLogStore {
    struct Line: Equatable {
        let timestamp: Date
        let category: String
        let message: String
    }

    static let separator = "\t"

    let url: URL
    let maxLines: Int
    let maxBytes: Int

    private static let sharedFormatter = makeFormatter()

    private static func formatter() -> ISO8601DateFormatter {
        sharedFormatter
    }

    private static func makeFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }

    static func encode(_ line: Line) -> String {
        let message = line.message
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        return formatter().string(from: line.timestamp) + separator + line.category + separator + message
    }

    static func decode(_ text: String) -> Line? {
        let parts = text.split(separator: Character(separator), maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let date = formatter().date(from: String(parts[0])) else { return nil }
        var message = ""
        var escaped = false
        for character in parts[2] {
            if escaped {
                switch character {
                case "n": message.append("\n")
                case "r": message.append("\r")
                case "t": message.append("\t")
                default: message.append(character)
                }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                message.append(character)
            }
        }
        return Line(timestamp: date, category: String(parts[1]), message: message)
    }

    func load() -> [Line] {
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else { return [] }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).compactMap { Self.decode(String($0)) }
        return Array(lines.suffix(maxLines))
    }

    func append(_ line: Line) {
        let manager = FileManager.default
        let directory = url.deletingLastPathComponent()
        if !manager.fileExists(atPath: directory.path) {
            try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let record = Self.encode(line) + "\n"
        guard let data = record.data(using: .utf8) else { return }
        if !manager.fileExists(atPath: url.path) {
            _ = manager.createFile(atPath: url.path, contents: data)
            return
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        do {
            let size = try handle.seekToEnd()
            try handle.write(contentsOf: data)
            if Int(size) + data.count > maxBytes {
                compact()
            }
        } catch {
            return
        }
    }

    private func compact() {
        let kept = load()
        let text = kept.map { Self.encode($0) + "\n" }.joined()
        try? text.data(using: .utf8)?.write(to: url, options: .atomic)
    }
}
