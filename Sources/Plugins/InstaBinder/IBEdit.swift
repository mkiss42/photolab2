// IBEdit.swift
// alpha.122 (user): right-click > Edit opens the binder's pictures in Photoshop, or - on a Mac without
// Photoshop - in the application macOS has as the editor for that kind of file (else its default
// application). Edit With... (Option) opens them in an application the user picks. Opening only: nothing
// is read or changed here; the picture changes in the binder when the editing app saves it (host.watch).

import AppKit

enum IBEdit {
    static let photoshopID = "com.adobe.Photoshop"

    /// Photoshop (the newest copy macOS knows), else the Editor-role application for the file's type,
    /// else the file's default application. From the type alone: the file itself is not read (shares).
    static func editor(for path: String) -> String? {
        if let ps = NSWorkspace.shared.urlForApplication(withBundleIdentifier: photoshopID) { return ps.path }
        let ext = (path as NSString).pathExtension
        guard !ext.isEmpty,
            let uti = UTTypeCreatePreferredIdentifierForTag(kUTTagClassFilenameExtension, ext as CFString, nil)?.takeRetainedValue() else { return nil }
        if let url = LSCopyDefaultApplicationURLForContentType(uti, .editor, nil)?.takeRetainedValue() { return (url as URL).path }
        if let url = LSCopyDefaultApplicationURLForContentType(uti, .all, nil)?.takeRetainedValue() { return (url as URL).path }
        return nil
    }

    /// All the paths in one request to the application at `app` (Photoshop gets several RAWs as one Camera
    /// Raw session - PhotoLab's own rule, Decision Log 2026-11-27). false: macOS refused.
    static func open(_ paths: [String], app: String) -> Bool {
        let appURL = NSURL(fileURLWithPath: app) as CFURL
        let items = (paths.map { NSURL(fileURLWithPath: $0) } as NSArray) as CFArray
        var spec = LSLaunchURLSpec(appURL: Unmanaged.passUnretained(appURL),
                                   itemURLs: Unmanaged.passUnretained(items),
                                   passThruParams: nil,
                                   launchFlags: LSLaunchFlags(rawValue: 0x00000001),   // kLSLaunchDefaults
                                   asyncRefCon: nil)
        let status = withExtendedLifetime((appURL, items)) { LSOpenFromURLSpec(&spec, nil) }
        return status == noErr
    }
}
