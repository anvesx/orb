import Foundation
import Testing
@testable import OrbKit

/// A home folder in a temp directory: a project, private stores and a link that points into one.
struct TempHome {
    let root: URL

    init() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("orb-files-\(UUID().uuidString)")
        let files: [String: String] = [
            "Desktop/notes.md": "# Notes\nCall the bank.\n",
            "code/app/page.tsx": "export default function Page() { return <main/> }\n",
            "code/app/util.mjs": "export const two = 2\n",
            "code/app/types.d.ts": "declare const x: number\n",
            "code/Makefile": "test:\n\tpytest\n",
            "code/.env": "SECRET=1\n",
            "code/.env.example": "SECRET=\n",
            "code/node_modules/pkg/screen_tools.js": "x\n",
            "code/screen_tools.py": "READ = 'orb.screen.read'\n",
            ".ssh/id_rsa": "KEY\n",
            "Library/Group Containers/group.net.whatsapp.WhatsApp.shared/ChatStorage.sqlite": "chats\n",
            "Library/Messages/chat.db": "messages\n",
            "Library/Application Support/Code/settings.json": "{}\n",
        ]
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("Desktop/keys").path,
                                                   withDestinationPath: root.appendingPathComponent(".ssh").path)
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x00, 0x01]).write(to: root.appendingPathComponent("Desktop/logo.png"))
    }

    var access: FileAccess { FileAccess(home: root.path) }
    func path(_ p: String) -> String { FileAccess.real(root.path) + "/" + p }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Suite struct FileAccessTests {
    @Test func privateStoresAreNeverReadableHoweverTheyAreNamed() throws {
        let home = try TempHome()
        defer { home.remove() }
        let a = home.access
        for p in ["~/.ssh/id_rsa", "~/Library/Group Containers/group.net.whatsapp.WhatsApp.shared/ChatStorage.sqlite",
                  "~/Library/Messages/chat.db", "~/library/MESSAGES/chat.db", "~/Desktop/../.ssh/id_rsa",
                  "~/Desktop/keys/id_rsa", "~/code/.env", "~/Library/Keychains/login.keychain-db",
                  "~/Library/Application Support/Google/Chrome/Default/Cookies"] {
            #expect(a.check(p) == .failure(.privatePath), "\(p)")
        }
        for p in ["~/Desktop/notes.md", "~/code/.env.example", "~/code/app/page.tsx", "~/Library/Application Support/Code/settings.json",
                  "code/Makefile"] {
            #expect((try? a.check(p).get()) != nil, "\(p)")
        }
        #expect(a.check("/etc/hosts") == .failure(.outside))
    }

    @Test func thePersonCanAddPrivatePathsButNotRemoveTheBuiltInOnes() throws {
        let home = try TempHome()
        defer { home.remove() }
        let a = FileAccess(home: home.root.path, deny: ["~/code/app"])
        #expect(a.check("~/code/app/page.tsx") == .failure(.privatePath))
        #expect(a.check("~/.ssh/id_rsa") == .failure(.privatePath))
        #expect((try? a.check("~/code/Makefile").get()) != nil)
    }
}

@Suite struct FileReaderTests {
    @Test func anyTextFileReadsWhateverItsExtension() throws {
        let home = try TempHome()
        defer { home.remove() }
        for p in ["code/app/page.tsx", "code/app/util.mjs", "code/app/types.d.ts", "code/Makefile", "Desktop/notes.md"] {
            #expect(try FileReader.text(of: URL(fileURLWithPath: home.path(p))).isEmpty == false, "\(p)")
        }
        #expect(throws: FileReader.Failure.notText) { try FileReader.text(of: URL(fileURLWithPath: home.path("Desktop/logo.png"))) }
        let utf16 = Data([0xFF, 0xFE]) + "héllo".data(using: .utf16LittleEndian)!
        #expect(FileReader.decode(utf16) == "héllo")
        #expect(FileReader.decode(Data([0x63, 0x61, 0x66, 0xE9])) == "café")  // Latin-1
    }

    @Test func aLongFileComesInNumberedPagesThatFitTheAnswer() {
        let text = (1...5000).map { "line \($0) " + String(repeating: "x", count: 40) }.joined(separator: "\n") + "\n"
        let first = FileReader.page(text, path: "/a", budget: 11_000)
        #expect(first.fromLine == 1 && first.totalLines == 5000 && first.text.hasPrefix("1| line 1 "))
        #expect(first.text.utf8.count <= 11_000 && first.nextLine == first.toLine + 1)
        let next = FileReader.page(text, path: "/a", from: first.nextLine!, budget: 11_000)
        #expect(next.fromLine == first.toLine + 1)
        let last = FileReader.page(text, path: "/a", from: 4990, budget: 11_000)
        #expect(last.toLine == 5000 && last.nextLine == nil)
        let wide = FileReader.page(String(repeating: "y", count: 9000), path: "/a", budget: 11_000)
        #expect(wide.text.hasSuffix("…") && wide.text.count < 2_100)
        #expect(FileReader.page("", path: "/a", budget: 100).nextLine == nil)
    }
}

@Suite struct FileSearchTests {
    @Test func aListShowsTheAllowedEntriesOnly() throws {
        let home = try TempHome()
        defer { home.remove() }
        let (entries, more) = try FileSearch.list(URL(fileURLWithPath: home.path("")), depth: 1, access: home.access)
        let names = entries.map { URL(fileURLWithPath: $0.path).lastPathComponent }
        #expect(names.contains("Desktop") && names.contains("code") && names.contains("Library") && more == 0)
        #expect(!names.contains(".ssh"))
        let desktop = try FileSearch.list(URL(fileURLWithPath: home.path("Desktop")), depth: 1, access: home.access).entries
        #expect(desktop.map { URL(fileURLWithPath: $0.path).lastPathComponent }.sorted() == ["logo.png", "notes.md"])  // not the link to .ssh
        let deep = try FileSearch.list(URL(fileURLWithPath: home.path("code")), depth: 3, access: home.access).entries
        #expect(deep.contains { $0.path.hasSuffix("app/page.tsx") } && !deep.contains { $0.path.hasSuffix("pkg/screen_tools.js") })
        #expect(!deep.contains { $0.path.hasSuffix("/.env") } && deep.contains { $0.path.hasSuffix(".env.example") })
    }

    @Test func findSkipsPrivateAndGeneratedFilesWhenSpotlightHasNothing() async throws {
        let home = try TempHome()
        defer { home.remove() }
        let none: FileSearch.Spotlight = { _, _, _ in nil }
        let byName = await FileSearch.find("screen_tools", under: URL(fileURLWithPath: home.path("")), byName: true,
                                           access: home.access, spotlight: none)
        #expect(byName.matches.map(\.path) == [home.path("code/screen_tools.py")])
        let byWords = await FileSearch.find("call the bank", under: URL(fileURLWithPath: home.path("")), byName: false,
                                            access: home.access, spotlight: none)
        #expect(byWords.matches.map(\.path) == [home.path("Desktop/notes.md")])
        let secret = await FileSearch.find("SECRET", under: URL(fileURLWithPath: home.path("code")), byName: false,
                                           access: home.access, spotlight: none)
        #expect(secret.matches.map(\.path) == [home.path("code/.env.example")])
    }

    /// 2026-11-30, the real app: Spotlight had nothing for the home folder and the walk spent its time in ~/Library.
    @Test func theWalkLooksInThePersonsFoldersFirstAndSkipsLibraryAndHiddenOnes() async throws {
        let home = try TempHome()
        defer { home.remove() }
        for p in ["Library/Caches/x/screen_tools.py", ".cache/screen_tools.py", "Desktop/deep/er/still/screen_tools.md"] {
            let url = home.root.appendingPathComponent(p)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "x".write(to: url, atomically: true, encoding: .utf8)
        }
        let none: FileSearch.Spotlight = { _, _, _ in nil }
        let r = await FileSearch.find("screen_tools", under: URL(fileURLWithPath: home.path("")), byName: true,
                                      access: home.access, spotlight: none)
        #expect(r.matches.map(\.path) == [home.path("code/screen_tools.py"), home.path("Desktop/deep/er/still/screen_tools.md")])
        let inLibrary = await FileSearch.find("screen_tools", under: URL(fileURLWithPath: home.path("Library")), byName: true,
                                              access: home.access, spotlight: none)
        #expect(inLibrary.matches.map(\.path) == [home.path("Library/Caches/x/screen_tools.py")])
    }

    @Test func spotlightsMatchesAreCheckedToo() async throws {
        let home = try TempHome()
        defer { home.remove() }
        let found = [home.path(".ssh/id_rsa"), home.path("Desktop/notes.md"), home.path("code/node_modules/pkg/screen_tools.js")]
        let spotlight: FileSearch.Spotlight = { _, _, _ in found }
        let r = await FileSearch.find("x", under: URL(fileURLWithPath: home.path("")), byName: true, access: home.access,
                                      spotlight: spotlight)
        #expect(r.matches.map(\.path) == [home.path("Desktop/notes.md")])
    }
}

@Suite struct FileOpsTests {
    static let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../contracts/file-ops.json").standardized

    func contract() throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: Self.url)) as! [String: Any]
    }

    @Test func theAppKeepsTheSharedContract() throws {
        let c = try contract()
        #expect(c["method"] as? String == FileOps.method)
        let errors = c["errors"] as! [String: String]
        #expect(Set(errors.keys) == Set(FileOps.Code.allCases.map(\.rawValue)))
        for code in FileOps.Code.allCases { #expect(errors[code.rawValue] == code.sentence, "\(code)") }
        let limits = c["limits"] as! [String: Int]
        #expect(limits["answer_bytes"] == FileOps.answerBytes && limits["pages_per_call"] == FileOps.pagesPerCall)
        #expect(limits["page_lines"] == FileReader.pageLines && limits["line_chars"] == FileReader.lineChars)
        #expect(limits["file_bytes"] == FileReader.maxFileBytes && limits["list_entries"] == FileSearch.listEntries)
        #expect(limits["list_depth"] == FileSearch.maxDepth && limits["find_matches"] == FileSearch.findMatches)
    }

    func object(_ json: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
    }

    @Test func eachOpAnswersOrSaysWhyNot() async throws {
        let home = try TempHome()
        defer { home.remove() }
        let ops = FileOps(access: home.access, pageBudget: 3, spotlight: { _, _, _ in nil })
        let (read, done) = await ops.answer(#"{"v":1,"op":"read","path":"~/Desktop/notes.md"}"#)
        #expect(object(read)["text"] as? String == "1| # Notes\n2| Call the bank.")
        #expect(object(read)["total_lines"] as? Int == 2 && done == .init(op: "read", path: home.path("Desktop/notes.md"), ok: true))
        let codes = [(#"{"op":"read","path":"~/.ssh/id_rsa"}"#, "private"), (#"{"op":"read","path":"/etc/hosts"}"#, "outside"),
                     (#"{"op":"read","path":"~/nope.md"}"#, "missing"), (#"{"op":"read","path":"~/Desktop/logo.png"}"#, "not_text"),
                     (#"{"op":"read","path":"~/Desktop"}"#, "is_folder"), (#"{"op":"list","path":"~/Desktop/notes.md"}"#, "not_folder"),
                     (#"{"op":"write","path":"~/x"}"#, "bad_request"), ("nonsense", "bad_request")]
        for (payload, code) in codes {
            let a = object(await ops.answer(payload).json)
            #expect(a["code"] as? String == code, "\(payload)")
            #expect(a["error"] as? String == FileOps.Code(rawValue: code)!.sentence)
        }
        let list = object(await ops.answer(#"{"op":"list","path":"~/Desktop"}"#).json)
        #expect((list["entries"] as? [[String: Any]])?.count == 2)
        let find = object(await ops.answer(#"{"op":"find","query":"screen_tools","by":"name"}"#).json)
        #expect((find["matches"] as? [[String: Any]])?.first?["path"] as? String == home.path("code/screen_tools.py"))
        _ = await ops.answer(#"{"op":"read","path":"~/code/Makefile"}"#)
        _ = await ops.answer(#"{"op":"read","path":"~/code/Makefile"}"#)
        #expect(object(await ops.answer(#"{"op":"read","path":"~/code/Makefile"}"#).json)["code"] as? String == "budget")
    }

    @Test func everyAnswerFitsTheRPC() async throws {
        let home = try TempHome()
        defer { home.remove() }
        let big = home.root.appendingPathComponent("code/big.log")
        try (1...20_000).map { "event \($0) " + String(repeating: "é", count: 30) }.joined(separator: "\n").write(to: big, atomically: true, encoding: .utf8)
        for i in 0..<300 { try "x".write(to: home.root.appendingPathComponent("Desktop/a-very-long-file-name-for-the-list-\(i)-\(String(repeating: "z", count: 40)).txt"), atomically: true, encoding: .utf8) }
        let ops = FileOps(access: home.access, spotlight: { _, _, _ in nil })
        for payload in [#"{"op":"read","path":"~/code/big.log"}"#, #"{"op":"list","path":"~/Desktop"}"#,
                        #"{"op":"find","query":"a-very-long","by":"name"}"#] {
            let a = await ops.answer(payload).json
            #expect(a.utf8.count <= FileOps.answerBytes, "\(payload): \(a.utf8.count)")
            #expect(object(a)["error"] == nil, "\(payload)")
        }
    }
}
