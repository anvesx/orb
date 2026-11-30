import Darwin
import Foundation

/// What orb may read (docs/design/file-reading.md section 4): any path under a root, never a private one. Every check
/// runs on the resolved path (no `~`, `..` or symlink left) and in lower case, as APFS compares names. The built-in
/// deny list is code: the person can add paths to it, never take one away.
public struct FileAccess: Sendable, Equatable {
    public enum Refusal: String, Error, Sendable { case privatePath = "private", outside }

    public let home: String
    public let roots: [String]
    let deny: [[String]]

    /// Private folders and files, under the home folder.
    public static let privateFolders = [
        // private messages and calls
        "library/group containers/*whatsapp*", "library/containers/*whatsapp*", "library/application support/whatsapp",
        "library/messages", "library/containers/com.apple.ichat", "library/mail", "library/containers/com.apple.mail",
        "library/application support/callhistorydb", "library/application support/callhistorytransactions",
        "library/group containers/*telegram*", "library/containers/*telegram*", "library/application support/telegram desktop",
        "library/application support/signal", "library/containers/*signal*",
        "library/application support/slack", "library/containers/com.tinyspeck.slackmacgap",
        "library/application support/discord", "library/application support/microsoft/teams",
        "library/containers/com.microsoft.teams*", "library/group containers/*.com.microsoft.teams",
        // keys, passwords and cloud credentials
        "library/keychains", ".ssh", ".gnupg", ".aws", ".azure", ".config/gcloud", ".kube", ".docker/config.json",
        ".netrc", ".npmrc", ".pypirc", ".git-credentials", ".config/gh/hosts.yml", "library/application support/1password",
        "library/group containers/*1password*", "library/containers/*1password*",
        // browsers: cookies, saved passwords, history
        "library/safari", "library/containers/com.apple.safari", "library/cookies",
        "library/application support/google/chrome", "library/application support/arc", "library/application support/firefox",
        "library/application support/bravesoftware", "library/application support/microsoft edge",
        // photos
        "pictures/photos library.photoslibrary",
    ]
    /// Private by name, anywhere.
    public static let privateNames = [".env", ".env.*", "*.pem", "*.key", "*.p12", "*.pfx", "id_rsa*", "id_dsa*",
                                      "id_ecdsa*", "id_ed25519*", "credentials.json", ".git-credentials", "*.keychain-db"]
    /// Names that look private but are templates.
    public static let publicNames: Set<String> = [".env.example", ".env.sample", ".env.template", ".env.dist"]

    /// `roots` empty: the home folder and `/Volumes`. `deny`: the person's own private paths, added to the built-in ones.
    public init(home: String = NSHomeDirectory(), roots: [String] = [], deny: [String] = []) {
        let home = Self.real(home)
        self.home = home
        self.roots = (roots.isEmpty ? [home, "/Volumes"] : roots).map { Self.real(Self.expand($0, home: home)) }
        self.deny = (Self.privateFolders.map { home + "/" + $0 } + deny.map { Self.real(Self.expand($0, home: home)) })
            .map { Self.parts($0.lowercased()) }
    }

    /// The path the model gave, resolved, if orb may read it.
    public func check(_ path: String) -> Result<URL, Refusal> {
        let resolved = Self.real(Self.expand(path, home: home))
        if isPrivate(resolved) { return .failure(.privatePath) }
        guard roots.contains(where: { Self.under(resolved, $0) }) else { return .failure(.outside) }
        return .success(URL(fileURLWithPath: resolved))
    }

    /// Whether an entry found in a folder may be shown (a symlink is judged by where it points).
    public func allows(_ url: URL) -> Bool {
        if case .success = check(url.path) { return true }
        return false
    }

    func isPrivate(_ resolved: String) -> Bool {
        let p = Self.parts(resolved.lowercased())
        if deny.contains(where: { d in d.count <= p.count && zip(d, p).allSatisfy { fnmatch($0, $1, 0) == 0 } }) { return true }
        // a private name anywhere on the path: a key file, or a file inside a folder named like one
        return p.contains { name in
            !Self.publicNames.contains(name) && Self.privateNames.contains { fnmatch($0, name, 0) == 0 }
        }
    }

    static func parts(_ path: String) -> [String] { path.split(separator: "/").map(String.init) }

    static func under(_ path: String, _ root: String) -> Bool {
        let p = path.lowercased(), r = root.lowercased()
        return r == "/" || p == r || p.hasPrefix(r.hasSuffix("/") ? r : r + "/")
    }

    /// `~` and relative paths from the home folder; `.` and `..` folded.
    static func expand(_ path: String, home: String) -> String {
        var p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if p == "~" { p = home } else if p.hasPrefix("~/") { p = home + p.dropFirst(1) }
        if !p.hasPrefix("/") { p = home + "/" + p }
        return URL(fileURLWithPath: p).standardizedFileURL.path
    }

    /// Every symlink resolved. A path that does not exist yet keeps its resolved existing part and the rest as is.
    static func real(_ path: String) -> String {
        if let r = realpath(path, nil) { defer { free(r) }; return String(cString: r) }
        let url = URL(fileURLWithPath: path)
        let parent = url.deletingLastPathComponent().path
        guard parent != path, parent != "/" || path != "/" else { return path }
        return (real(parent) as NSString).appendingPathComponent(url.lastPathComponent)
    }
}
