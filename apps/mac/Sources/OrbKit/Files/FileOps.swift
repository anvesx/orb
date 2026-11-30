import Foundation

/// The app's side of the file tools (contracts/file-ops.json): one op in, one JSON answer out, at most 12 000 bytes.
/// Read-only. A refusal is a sentence the model can say, with its code.
public actor FileOps {
    public static let method = "orb.files"
    public static let answerBytes = ScreenReading.maxBytes
    public static let pagesPerCall = 40

    public enum Code: String, Error, CaseIterable, Sendable {
        case privatePath = "private", outside, missing, notText = "not_text", tooBig = "too_big", isFolder = "is_folder"
        case notFolder = "not_folder", noPermission = "no_permission", budget, off, badRequest = "bad_request"

        public var sentence: String {
            switch self {
            case .privatePath: "That's private: orb never reads it."
            case .outside: "That's outside the folders orb may read."
            case .missing: "There's no file or folder at that path."
            case .notText: "That file isn't text, so orb can't read it."
            case .tooBig: "That file is too big for orb to read."
            case .isFolder: "That's a folder: list it instead."
            case .notFolder: "That's a file, not a folder: read it instead."
            case .noPermission: "macOS hasn't let orb read that folder yet. You can allow it in System Settings, Privacy & Security, Files and Folders."
            case .budget: "orb has read a lot in this call. Start a new call to read more."
            case .off: "The person turned off file reading in orb."
            case .badRequest: "orb's app did not understand that file request."
            }
        }
    }

    /// What was done, for the notch and the inspector: the op and the path (never sent anywhere).
    public struct Done: Equatable, Sendable {
        public var op: String
        public var path: String
        public var ok: Bool
    }

    struct Request: Decodable {
        var op: String
        var path: String?
        var fromLine: Int?
        var lines: Int?
        var depth: Int?
        var query: String?
        var under: String?
        var by: String?
        enum CodingKeys: String, CodingKey { case op, path, lines, depth, query, under, by, fromLine = "from_line" }
    }

    let access: FileAccess
    let pageBudget: Int
    let spotlight: FileSearch.Spotlight
    public private(set) var pagesRead = 0

    public init(access: FileAccess = FileAccess(), pageBudget: Int = pagesPerCall,
                spotlight: @escaping FileSearch.Spotlight = FileSearch.mdfind) {
        (self.access, self.pageBudget, self.spotlight) = (access, pageBudget, spotlight)
    }

    public static func refusal(_ code: Code) -> String { json(["error": code.sentence, "code": code.rawValue]) }

    /// The answer to one RPC payload, and what was done.
    public func answer(_ payload: String) async -> (json: String, done: Done?) {
        guard let r = try? JSONDecoder().decode(Request.self, from: Data(payload.utf8)) else {
            return (Self.refusal(.badRequest), nil)
        }
        switch r.op {
        case "read": return read(r)
        case "list": return list(r)
        case "find": return await find(r)
        default: return (Self.refusal(.badRequest), nil)
        }
    }

    func resolve(_ path: String?) -> Result<URL, Code> {
        guard let path, !path.isEmpty else { return .failure(.badRequest) }
        switch access.check(path) {
        case .failure(.privatePath): return .failure(.privatePath)
        case .failure(.outside): return .failure(.outside)
        case .success(let url): return .success(url)
        }
    }

    static func exists(_ url: URL) -> (exists: Bool, folder: Bool) {
        var folder: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &folder)
        return (exists, folder.boolValue && !FileSearch.isPackage(url))
    }

    static func code(of error: Error) -> Code {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain, e.code == NSFileReadNoPermissionError { return .noPermission }
        if let posix = (e.userInfo[NSUnderlyingErrorKey] as? NSError) ?? (e.domain == NSPOSIXErrorDomain ? e : nil),
           posix.domain == NSPOSIXErrorDomain, posix.code == Int(EPERM) || posix.code == Int(EACCES) { return .noPermission }
        if e.domain == NSCocoaErrorDomain, e.code == NSFileReadNoSuchFileError { return .missing }
        return .missing
    }

    func read(_ r: Request) -> (String, Done?) {
        let url: URL
        switch resolve(r.path) {
        case .failure(let c): return (Self.refusal(c), r.path.map { Done(op: "read", path: $0, ok: false) })
        case .success(let u): url = u
        }
        let done = { (ok: Bool) in Done(op: "read", path: url.path, ok: ok) }
        let (exists, folder) = Self.exists(url)
        if !exists { return (Self.refusal(.missing), done(false)) }
        if folder { return (Self.refusal(.isFolder), done(false)) }
        if pagesRead >= pageBudget { return (Self.refusal(.budget), done(false)) }
        let text: String
        do { text = try FileReader.text(of: url) } catch FileReader.Failure.notText {
            return (Self.refusal(.notText), done(false))
        } catch FileReader.Failure.tooBig {
            return (Self.refusal(.tooBig), done(false))
        } catch { return (Self.refusal(Self.code(of: error)), done(false)) }
        // the page's text gets what the other keys leave
        let room = Self.answerBytes - url.path.utf8.count - 200
        let page = FileReader.page(text, path: url.path, from: r.fromLine ?? 1, lines: r.lines ?? FileReader.pageLines,
                                   budget: room)
        pagesRead += 1
        return (Self.encode(page), done(true))
    }

    func list(_ r: Request) -> (String, Done?) {
        let url: URL
        switch resolve(r.path) {
        case .failure(let c): return (Self.refusal(c), r.path.map { Done(op: "list", path: $0, ok: false) })
        case .success(let u): url = u
        }
        let done = { (ok: Bool) in Done(op: "list", path: url.path, ok: ok) }
        let (exists, folder) = Self.exists(url)
        if !exists { return (Self.refusal(.missing), done(false)) }
        if !folder { return (Self.refusal(.notFolder), done(false)) }
        do {
            let depth = min(max(r.depth ?? 1, 1), FileSearch.maxDepth)
            var (entries, more) = try FileSearch.list(url, depth: depth, access: access)
            var out = Self.encode(Listing(path: url.path, entries: entries, more: more))
            while out.utf8.count > Self.answerBytes, !entries.isEmpty {  // long paths: fewer entries
                let drop = max(1, entries.count / 5)
                entries.removeLast(drop)
                more += drop
                out = Self.encode(Listing(path: url.path, entries: entries, more: more))
            }
            return (out, done(true))
        } catch { return (Self.refusal(Self.code(of: error)), done(false)) }
    }

    func find(_ r: Request) async -> (String, Done?) {
        guard let query = r.query?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else {
            return (Self.refusal(.badRequest), nil)
        }
        var roots: [URL]
        if let under = r.under, !under.isEmpty {
            switch resolve(under) {
            case .failure(let c): return (Self.refusal(c), Done(op: "find", path: under, ok: false))
            case .success(let u): roots = [u]
            }
        } else {
            roots = access.roots.map { URL(fileURLWithPath: $0) }
        }
        roots = roots.filter { Self.exists($0).folder }
        var matches: [FileSearch.Entry] = [], cut = false
        for root in roots where matches.count < FileSearch.findMatches {
            let found = await FileSearch.find(query, under: root, byName: r.by != "content", access: access,
                                              spotlight: spotlight)
            matches += found.matches.prefix(FileSearch.findMatches - matches.count)
            cut = cut || found.cut
        }
        var out = Self.encode(Found(query: query, matches: matches, cut: cut))
        while out.utf8.count > Self.answerBytes, !matches.isEmpty {
            matches.removeLast(max(1, matches.count / 5))
            out = Self.encode(Found(query: query, matches: matches, cut: true))
        }
        return (out, Done(op: "find", path: r.under ?? query, ok: true))
    }

    struct Listing: Encodable { var path: String; var entries: [FileSearch.Entry]; var more: Int }
    struct Found: Encodable { var query: String; var matches: [FileSearch.Entry]; var cut: Bool }

    static func encode<T: Encodable>(_ value: T) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? refusal(.badRequest)
    }

    static func json(_ dict: [String: String]) -> String { encode(dict) }
}
