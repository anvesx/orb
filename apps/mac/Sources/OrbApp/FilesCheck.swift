import Foundation
import OrbKit

/// `ORB_FILES_CHECK='{"op":"find","query":"notes"}'`: runs file ops in the real app at launch, with its macOS
/// permissions and the settings' roots and private paths, and prints each answer (docs/design/file-reading.md, FR-10).
/// Several ops: one per line. For checking Spotlight and the permission prompts without a call.
enum FilesCheck {
    static func runIfWanted() {
        guard let ops = ProcessInfo.processInfo.environment["ORB_FILES_CHECK"] else { return }
        let s = Settings.load()
        let files = FileOps(access: FileAccess(roots: s.fileRoots, deny: s.filePrivate))
        Task.detached {
            for payload in ops.split(separator: "\n").map(String.init) {
                let t0 = Date.now
                let (answer, _) = await files.answer(payload)
                let ms = Int(Date.now.timeIntervalSince(t0) * 1000)
                FileHandle.standardError.write(Data("files.check \(payload) -> \(ms) ms \(answer.utf8.count) bytes: \(answer.prefix(600))\n".utf8))
            }
        }
    }
}
