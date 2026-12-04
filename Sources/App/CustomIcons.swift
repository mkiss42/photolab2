// CustomIcons.swift - alpha.84 (user): your own icons for folders, drives and other places
// (Settings > Appearance > Icons). A dropped picture (at least 1024 pixels on its longer side) is made
// into an .icns file with every size macOS uses, Retina ones included (ICNSWriter), kept in PhotoLab's
// own Application Support folder, and then used everywhere PhotoLab shows that kind of item: lists,
// Contact Sheet, sidebar, path bar, Info, folder chooser, the PhotoLab Desktop and dock.
// PhotoLab's own windows only: macOS and Finder keep their icons (changing those would mean changing
// every folder).

import AppKit
import ImageIO

enum IconKind: String {
    case folder, home, desktop, documents, downloads, pictures, applications, startup, drive, network, trash

    static let all: [IconKind] = [.folder, .home, .desktop, .documents, .downloads, .pictures, .applications,
                                  .startup, .drive, .network, .trash]

    var title: String {
        switch self {
        case .folder: return "Folders"
        case .home: return "Home"
        case .desktop: return "Desktop"
        case .documents: return "Documents"
        case .downloads: return "Downloads"
        case .pictures: return "Pictures"
        case .applications: return "Applications"
        case .startup: return "Startup disk"
        case .drive: return "Drives"
        case .network: return "Network shares"
        case .trash: return "Trash"
        }
    }
}

final class CustomIcons {
    static let shared = CustomIcons()
    static let changed = Notification.Name("PhotoLabCustomIconsChanged")
    static let minimumPixels = 1024

    private var images: [IconKind: NSImage] = [:]
    private var loaded = false
    private var any = false

    var dir: String { return Paths.join(App.files.supportDir, "Icons") }
    func path(_ k: IconKind) -> String { return Paths.join(dir, k.rawValue + ".icns") }

    private func load() {
        if loaded { return }
        loaded = true
        images.removeAll()
        for k in IconKind.all {
            let p = path(k)
            if Sys.exists(p), let img = NSImage(contentsOfFile: p) { images[k] = img }
        }
        any = !images.isEmpty
    }

    func image(_ k: IconKind) -> NSImage? {
        load()
        return images[k]
    }

    /// What kind of place a path is, from the path alone (no disk access: safe on the main thread and
    /// for shares). nil = not a folder kind.
    static func kind(forPath p: String, isDirectory: Bool) -> IconKind? {
        let home = NSHomeDirectory()
        if p == home { return .home }
        if p == Paths.join(home, "Desktop") { return .desktop }
        if p == Paths.join(home, "Documents") { return .documents }
        if p == Paths.join(home, "Downloads") { return .downloads }
        if p == Paths.join(home, "Pictures") { return .pictures }
        if p == "/Applications" { return .applications }
        if p == Paths.join(home, ".Trash") { return .trash }
        if p == "/" { return .startup }
        if p.hasPrefix("/Volumes/") && Paths.parent(p) == "/Volumes" {
            return VolumeRegistry.shared.treatAsNetwork(p) ? .network : .drive
        }
        return isDirectory ? .folder : nil
    }

    /// The custom icon for a path, if one is set for its kind.
    func icon(forPath p: String, isDirectory: Bool) -> NSImage? {
        load()
        guard any, let k = CustomIcons.kind(forPath: p, isDirectory: isDirectory) else { return nil }
        return images[k]
    }

    /// alpha.102 (user): an alias (or symbolic link) to a folder shows the custom icon of the place it points
    /// to with macOS's little alias arrow on top - no icon of its own needed. Local items only (resolving
    /// an alias reads it); remembered per path. nil: not an alias to a folder, or no custom icon for it.
    private var aliasIcons: [String: NSImage?] = [:]
    func aliasIcon(forPath p: String) -> NSImage? {
        load()
        guard any, !VolumeRegistry.shared.treatAsNetwork(p) else { return nil }
        if let c = aliasIcons[p] { return c }
        var out: NSImage? = nil
        let url = URL(fileURLWithPath: p)
        if let v = try? url.resourceValues(forKeys: [.isAliasFileKey]), v.isAliasFile == true,
            let t = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting]) {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: t.path, isDirectory: &isDir), isDir.boolValue,
                let ci = icon(forPath: t.path, isDirectory: true) {
                out = CustomIcons.withAliasArrow(ci)
            }
        }
        if aliasIcons.count > 2000 { aliasIcons.removeAll() }
        aliasIcons[p] = out
        return out
    }

    /// An icon with macOS's alias arrow (bottom left) drawn on top.
    static func withAliasArrow(_ base: NSImage) -> NSImage {
        let badge = NSWorkspace.shared.icon(forFileType: NSFileTypeForHFSTypeCode(OSType(0x61626467)))   // 'abdg'
        let size = NSSize(width: 512, height: 512)
        return NSImage(size: size, flipped: false) { r in
            base.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1)
            badge.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
    }

    /// Plain folders: the custom one or macOS's.
    var folderIcon: NSImage {
        return image(.folder) ?? NSWorkspace.shared.icon(forFileType: "public.folder")
    }

    // MARK: Setting one

    /// The largest picture in a file (an .icns or .tiff holds several).
    static func largestImage(at url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        var best: CGImage? = nil
        for i in 0..<CGImageSourceGetCount(src) {
            guard let img = CGImageSourceCreateImageAtIndex(src, i, nil) else { continue }
            if best == nil || img.width * img.height > best!.width * best!.height { best = img }
        }
        return best
    }

    /// A square PNG of `px` pixels with the picture fitted in the middle (transparent around).
    static func png(_ cg: CGImage, _ px: Int) -> Data? {
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        let w = CGFloat(cg.width), h = CGFloat(cg.height), k = CGFloat(px) / max(w, h)
        ctx.draw(cg, in: CGRect(x: (CGFloat(px) - w * k) / 2, y: (CGFloat(px) - h * k) / 2, width: w * k, height: h * k))
        guard let out = ctx.makeImage() else { return nil }
        let d = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(d, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, out, nil)
        return CGImageDestinationFinalize(dest) ? d as Data : nil
    }

    /// Make and save the icon for a kind from a picture file. nil = done, else what went wrong.
    func set(_ k: IconKind, from url: URL) -> String? {
        guard let cg = CustomIcons.largestImage(at: url) else { return "That file isn't a picture PhotoLab can read." }
        let longer = max(cg.width, cg.height)
        if longer < CustomIcons.minimumPixels {
            return "That picture is \(cg.width) x \(cg.height) pixels. Use one at least \(CustomIcons.minimumPixels) pixels on its longer side (\(CustomIcons.minimumPixels) x \(CustomIcons.minimumPixels) is best), so the icon is sharp on Retina screens."
        }
        var pngs: [Int: Data] = [:]
        for px in ICNSWriter.pixelSizes {
            guard let d = CustomIcons.png(cg, px) else { return "The \(px)-pixel version could not be made." }
            pngs[px] = d
        }
        let icns = ICNSWriter.make(pngs)
        _ = App.files.makeDir(dir)
        let p = path(k)
        if Sys.exists(p) { _ = App.files.removeOwned(p) }
        guard App.files.writeData(icns, to: p) else { return "The icon file could not be saved. Nothing else was changed." }
        App.log.info("Custom icon set: \(k.rawValue) (\(pngs.count) sizes, from \(cg.width) x \(cg.height))")
        changedNow()
        return nil
    }

    func reset(_ k: IconKind) {
        let p = path(k)
        if Sys.exists(p) { _ = App.files.removeOwned(p) }
        App.log.info("Custom icon removed: \(k.rawValue)")
        changedNow()
    }

    private func changedNow() {
        loaded = false
        aliasIcons.removeAll()
        load()
        IconCache.shared.clear()
        NotificationCenter.default.post(name: CustomIcons.changed, object: nil)
        NotificationCenter.default.post(name: .findThemeChanged, object: nil)
    }
}

/// A square well in Settings > Appearance: shows a kind's icon; drop a picture on it to use your own.
final class IconWell: NSView {
    let kind: IconKind
    var onDrop: ((URL) -> Void)?
    private var hot = false

    init(kind: IconKind) {
        self.kind = kind
        super.init(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
        registerForDraggedTypes([.fileURL])
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 64).isActive = true
        heightAnchor.constraint(equalToConstant: 64).isActive = true
        toolTip = "Drop a picture here (at least \(CustomIcons.minimumPixels) pixels on its longer side) to use it for \(kind.title.lowercased())"
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private var standard: NSImage {
        switch kind {
        case .folder: return NSWorkspace.shared.icon(forFileType: "public.folder")
        case .home: return NSWorkspace.shared.icon(forFile: NSHomeDirectory())
        case .desktop: return NSWorkspace.shared.icon(forFile: Paths.join(NSHomeDirectory(), "Desktop"))
        case .documents: return NSWorkspace.shared.icon(forFile: Paths.join(NSHomeDirectory(), "Documents"))
        case .downloads: return NSWorkspace.shared.icon(forFile: Paths.join(NSHomeDirectory(), "Downloads"))
        case .pictures: return NSWorkspace.shared.icon(forFile: Paths.join(NSHomeDirectory(), "Pictures"))
        case .applications: return NSWorkspace.shared.icon(forFile: "/Applications")
        case .startup: return NSWorkspace.shared.icon(forFile: "/")
        case .drive:
            if let v = GlobalMode.volumes().first(where: { !VolumeRegistry.shared.treatAsNetwork($0) }) { return NSWorkspace.shared.icon(forFile: v) }
            return NSWorkspace.shared.icon(forFileType: NSFileTypeForHFSTypeCode(OSType(kGenericRemovableMediaIcon)))
        case .network: return NSImage(named: NSImage.Name("NSNetwork")) ?? NSWorkspace.shared.icon(forFileType: "public.folder")
        case .trash: return NSImage(named: NSImage.trashEmptyName) ?? NSWorkspace.shared.icon(forFileType: "public.folder")
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let tm = ThemeManager.shared
        let r = bounds.insetBy(dx: 1, dy: 1)
        let bg = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
        (hot ? tm.accent.withAlphaComponent(0.25) : NSColor(white: 0.5, alpha: 0.08)).setFill()
        bg.fill()
        (hot ? tm.accent : tm.separator).setStroke()
        bg.setLineDash([4, 3], count: 2, phase: 0)
        bg.lineWidth = 1
        bg.stroke()
        (CustomIcons.shared.image(kind) ?? standard).draw(in: bounds.insetBy(dx: 8, dy: 8))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        hot = true
        needsDisplay = true
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { hot = false; needsDisplay = true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hot = false
        needsDisplay = true
        guard let p = FileDrag.paths(sender).first else { return false }
        onDrop?(URL(fileURLWithPath: p))
        return true
    }
}
