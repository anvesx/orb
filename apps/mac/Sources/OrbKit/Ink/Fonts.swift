import CoreText
import Foundation

/// The handwriting faces live in `apps/mac/Resources/Fonts` (drawing-engine.md section 5.4). The app registers its
/// `Contents/Resources/Fonts`; tests and the gallery register the repo folder. Not `Bundle.module`: its accessor does
/// not find bundles inside `Contents/Resources` (LLD.md "Bundle").
public enum Fonts {
    /// Registers every font file under `folder` for this process. Registering a file again is not an error.
    public static func register(at folder: URL) throws {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { ["ttf", "otf"].contains($0.pathExtension.lowercased()) } ?? []
        guard !files.isEmpty else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: folder.path]) }
        for file in files {
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(file as CFURL, .process, &error) { continue }
            guard let failure = error?.takeRetainedValue(),
                  CFErrorGetCode(failure) != CTFontManagerError.alreadyRegistered.rawValue
            else { continue }
            throw failure
        }
    }
}
