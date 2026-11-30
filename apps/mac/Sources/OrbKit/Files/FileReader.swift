import Foundation

/// The text of a file, a page at a time (docs/design/file-reading.md section 5). Text is known by its bytes, not its
/// extension, so `.tsx`, `.mjs`, `.d.ts`, a dotfile or a file with no extension all read; PDF and Word go through
/// `Extractor`.
public enum FileReader {
    public enum Failure: Error, Equatable { case notText, tooBig }

    public struct Page: Codable, Equatable, Sendable {
        public var path: String
        public var fromLine: Int
        public var toLine: Int
        public var totalLines: Int
        public var nextLine: Int?
        public var text: String

        enum CodingKeys: String, CodingKey {
            case path, text, fromLine = "from_line", toLine = "to_line", totalLines = "total_lines", nextLine = "next_line"
        }
    }

    public static let maxFileBytes = 20_000_000
    public static let pageLines = 400
    public static let lineChars = 2_000
    static let sniffBytes = 8_192

    /// The whole text of the file at `url`.
    public static func text(of url: URL, maxBytes: Int = maxFileBytes) throws -> String {
        let size = (try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
        if size > maxBytes { throw Failure.tooBig }
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" || Extractor.document.contains(ext) {
            let text = Extractor.extract(url, ext == "pdf" ? .pdf : .document)
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw Failure.notText }
            return text
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let text = decode(data) else { throw Failure.notText }
        return text
    }

    /// Text when the bytes are text: a byte-order mark, or no NUL in the first 8 KB and valid UTF-8, else Latin-1 when
    /// it has no control bytes past tab, newline and return.
    static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(data: data.dropFirst(3), encoding: .utf8) }
        let head = data.prefix(sniffBytes)
        if head.contains(0) { return nil }
        if let s = String(data: data, encoding: .utf8) { return s }
        // UTF-8 cut inside a character at a mapped boundary is not the case here; a legacy encoding is
        if head.contains(where: { $0 < 0x09 || ($0 > 0x0D && $0 < 0x20 && $0 != 0x1B) }) { return nil }
        return String(data: data, encoding: .isoLatin1)
    }

    /// Lines `from` (1-based) on, numbered "12| …", at most `lines` of them and `budget` UTF-8 bytes of text.
    public static func page(_ text: String, path: String, from: Int = 1, lines: Int = pageLines, budget: Int) -> Page {
        var all = text.split(separator: "\n", omittingEmptySubsequences: false)
        if all.last == "" && all.count > 1 { all.removeLast() }  // the newline at the end
        let total = all.count
        let start = min(max(from, 1), max(total, 1))
        let want = min(max(lines, 1), pageLines)
        var out: [String] = [], used = 0, line = start
        while line <= total, out.count < want {
            var body = String(all[line - 1])
            if body.hasSuffix("\r") { body.removeLast() }
            if body.count > lineChars { body = String(body.prefix(lineChars)) + "…" }
            let numbered = "\(line)| " + body
            let cost = numbered.utf8.count + 1
            if used + cost > budget {
                if out.isEmpty { out.append(numbered.prefix(bytes: max(0, budget - 1))); line += 1 }  // one long line still moves on
                break
            }
            out.append(numbered)
            used += cost
            line += 1
        }
        let to = line - 1
        return Page(path: path, fromLine: start, toLine: max(to, start - 1), totalLines: total,
                    nextLine: to < total ? to + 1 : nil, text: out.joined(separator: "\n"))
    }
}
