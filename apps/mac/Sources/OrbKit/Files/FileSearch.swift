import Foundation

/// Listing a folder and finding files (docs/design/file-reading.md section 6). Every entry and match goes through
/// `FileAccess` first: a private folder's names never reach the model.
public enum FileSearch {
    public struct Entry: Codable, Equatable, Sendable {
        public var path: String
        public var kind: String  // "file" or "folder"
        public var bytes: Int?
        public var modified: String?
    }

    public static let listEntries = 200
    public static let maxDepth = 3
    public static let findMatches = 30
    static let walkEntries = 200_000
    static let walkSeconds = 4.0
    /// Shown in a list, never searched inside unless asked for by name.
    public static let heavy: Set<String> = ["node_modules", ".git", "build", ".build", "dist", "__pycache__", ".venv",
                                            "venv", ".next", "deriveddata", ".cache", "pods", ".gradle", "target"]
    static let noise: Set<String> = [".ds_store", ".localized"]

    /// Spotlight's answer for a query under a folder, by name or by the words in files; nil when it can't answer.
    public typealias Spotlight = @Sendable (_ query: String, _ under: String, _ byName: Bool) async -> [String]?

    static func entry(_ url: URL) -> Entry? {
        guard let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        else { return nil }
        let folder = v.isDirectory == true && !isPackage(url)  // an app or a bundle is one file
        return Entry(path: url.path, kind: folder ? "folder" : "file", bytes: folder ? nil : v.fileSize,
                     modified: v.contentModificationDate.map { $0.formatted(.iso8601) })
    }

    static func isPackage(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true }

    /// The entries of `folder`, `depth` levels down, the allowed ones only; at most `listEntries`, then how many more.
    public static func list(_ folder: URL, depth: Int, access: FileAccess) throws -> (entries: [Entry], more: Int) {
        var out: [Entry] = [], more = 0
        func walk(_ dir: URL, _ level: Int) throws {
            let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }
            for name in names where !noise.contains(name.lowercased()) {
                let url = dir.appendingPathComponent(name)
                guard access.allows(url), let e = entry(url) else { continue }
                if out.count < listEntries { out.append(e) } else { more += 1 }
                if e.kind == "folder", level < depth, !heavy.contains(name.lowercased()) { try? walk(url, level + 1) }
            }
        }
        try walk(folder, 1)
        return (out, more)
    }

    /// Files under `under` whose name (or text) has `query`: Spotlight first, a bounded walk when it has nothing.
    public static func find(_ query: String, under: URL, byName: Bool, access: FileAccess,
                            spotlight: Spotlight = mdfind) async -> (matches: [Entry], cut: Bool) {
        var cut = false
        var paths = await spotlight(query, under.path, byName) ?? []
        if paths.isEmpty { (paths, cut) = walk(query, under: under, byName: byName, access: access) }
        let heavyAsked = Set(FileAccess.parts(under.path.lowercased())).intersection(heavy)
        var out: [Entry] = []
        for p in paths {
            let parts = Set(FileAccess.parts(p.lowercased()))
            if !parts.intersection(heavy).subtracting(heavyAsked).isEmpty { continue }
            let url = URL(fileURLWithPath: p)
            guard access.allows(url), let e = entry(url) else { continue }
            if out.count == findMatches { cut = true; break }
            out.append(e)
        }
        return (out, cut)
    }

    /// The walk when Spotlight has nothing (a folder it does not index; on a Mac whose home is left out of Spotlight,
    /// everything): breadth first, so the person's own folders come before deep ones, at most `walkEntries` entries
    /// or `walkSeconds`. Hidden folders, `~/Library` and generated folders are skipped unless the search starts in
    /// one. By content: text files of 1 MB or less.
    static func walk(_ query: String, under: URL, byName: Bool, access: FileAccess) -> ([String], Bool) {
        let q = query.lowercased(), start = Date.now
        let library = FileAccess.real(access.home + "/Library").lowercased()
        var found: [String] = [], seen = 0, queue = [under], next = 0
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey]
        while next < queue.count {
            let dir = queue[next]
            next += 1
            guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)
            else { continue }
            for url in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                seen += 1
                if seen > walkEntries || Date.now.timeIntervalSince(start) > walkSeconds { return (found, true) }
                let name = url.lastPathComponent.lowercased()
                let v = try? url.resourceValues(forKeys: Set(keys))
                if v?.isDirectory == true, v?.isPackage != true {
                    if byName, name.contains(q) { found.append(url.path) }
                    let skip = heavy.contains(name) || name.hasPrefix(".") || url.path.lowercased() == library
                    if !skip, access.allows(url) { queue.append(url) }
                } else if byName {
                    if name.contains(q) { found.append(url.path) }
                } else if (v?.fileSize ?? 0) <= 1_000_000, access.allows(url),
                          let data = try? Data(contentsOf: url), let text = FileReader.decode(data),
                          text.range(of: query, options: .caseInsensitive) != nil {
                    found.append(url.path)
                }
                if found.count > findMatches * 2 { return (found, true) }
            }
        }
        return (found, false)
    }

    /// Spotlight through `mdfind`, at most 3 s.
    public static let mdfind: Spotlight = { query, under, byName in
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["-onlyin", under] + (byName ? ["-name", query] : [query])
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let reader = Task.detached { out.fileHandleForReading.readDataToEndOfFile() }
        let deadline = Task.detached {
            try? await Task.sleep(for: .seconds(3))
            if p.isRunning { p.terminate() }
        }
        let data = await reader.value
        deadline.cancel()
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        return Array(lines.prefix(500))
    }
}
