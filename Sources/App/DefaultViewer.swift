import AppKit
import CoreServices

/// alpha.76 (user): PhotoLab in Finder's place, as far as macOS lets another app take it.
/// - "Show in Finder" / Reveal in other apps: the system-wide NSFileViewer setting (the one
///   `defaults write -g NSFileViewer` sets) names PhotoLab; apps that use the standard reveal call then
///   ask PhotoLab, which opens the folder with the item selected (application(_:openFiles:) and the
///   reveal Apple event, AppDelegate).
/// - Opening folders (Dock, Spotlight, other apps, `open` in Terminal): PhotoLab becomes the default
///   app for folders (public.folder).
/// Finder keeps running underneath (the Desktop, Trash, ejecting, AirDrop); double-clicking a folder
/// inside a Finder window still opens in Finder. Off puts both back to Finder. Preferences only:
/// no file is changed.
enum DefaultViewer {
    static let finder = "com.apple.finder"
    static var me: String { return Bundle.main.bundleIdentifier ?? "com.smp.photolab" }

    static var isFileViewer: Bool {
        return (CFPreferencesCopyValue("NSFileViewer" as CFString, kCFPreferencesAnyApplication,
                                       kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String) == me
    }

    static var opensFolders: Bool {
        guard let h = LSCopyDefaultRoleHandlerForContentType("public.folder" as CFString, .all)?.takeRetainedValue() else { return false }
        return (h as String).lowercased() == me.lowercased()
    }

    static var isOn: Bool { return isFileViewer && opensFolders }

    /// Both on or both off. Returns what did not take (empty when all did).
    @discardableResult
    static func set(_ on: Bool) -> [String] {
        var failed: [String] = []
        CFPreferencesSetValue("NSFileViewer" as CFString, on ? me as CFString : nil, kCFPreferencesAnyApplication,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        if !CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) {
            failed.append("Show in Finder")
        }
        let st = LSSetDefaultRoleHandlerForContentType("public.folder" as CFString, .all, (on ? me : finder) as CFString)
        if st != noErr { failed.append("opening folders (\(st))") }
        App.log.info("PhotoLab as the file viewer: \(on ? "ON" : "OFF")\(failed.isEmpty ? "" : " - not taken: " + failed.joined(separator: ", "))")
        return failed
    }
}
