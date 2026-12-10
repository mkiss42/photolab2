// ImageMeta.swift
// Read-only photo metadata and thumbnails using Apple's ImageIO and Quick Look (built into macOS).
// ImageIO reads only the parts of a file it needs (header, embedded preview), never develops RAW
// data and never writes. ExifTool, if installed, is run read-only for "All metadata".

import Foundation
import ImageIO
import QuickLook
import CoreServices

enum ImageMeta {
    /// Read the metadata sections for one image. Blocking: call off the main thread.
    static func read(path: String) -> [MetaSection] {
        let opts = [kCGImageSourceShouldCache as String: false] as CFDictionary
        guard let src = source(path) else {
            return [MetaSection("Image", [("Metadata", "macOS could not read this file's image data")])]
        }
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, opts) as? [String: Any] else {
            var s = MetaSection("Image")
            s.add("Metadata", "macOS can't read this format's details on this system")
            if let t = CGImageSourceGetType(src) { s.add("Format seen", t as String) }
            return [s]
        }
        let exif = props["{Exif}"] as? [String: Any] ?? [:]
        let aux = props["{ExifAux}"] as? [String: Any] ?? [:]
        let tiff = props["{TIFF}"] as? [String: Any] ?? [:]
        let gps = props["{GPS}"] as? [String: Any] ?? [:]
        let iptc = props["{IPTC}"] as? [String: Any] ?? [:]

        var image = MetaSection("Image")
        let real = photoshopSize(path)          // alpha.83: the stand-in is 1 x 1
        let w = real?.width ?? int(props["PixelWidth"]), h = real?.height ?? int(props["PixelHeight"])
        if let w = w, let h = h {
            image.add("Dimensions", "\(w) x \(h) pixels")
            image.add("Megapixels", MetaFormat.megapixels(w, h))
            image.add("Aspect ratio", MetaFormat.aspect(w, h))
        }
        if let dx = double(props["DPIWidth"]) {
            let dy = double(props["DPIHeight"]) ?? dx
            image.add("Resolution", dx == dy ? "\(clean(dx)) ppi" : "\(clean(dx)) x \(clean(dy)) ppi")
        }
        image.add("Color profile", props["ProfileName"] as? String)
        image.add("Color model", props["ColorModel"] as? String)
        if let d = int(props["Depth"]) { image.add("Bit depth", "\(d) bits per channel") }
        if let o = int(props["Orientation"]), o != 1 { image.add("Orientation", orientation(o)) }
        let count = CGImageSourceGetCount(src)
        if count > 1 { image.add("Images in file", "\(count)") }

        var camera = MetaSection("Camera")
        camera.add("Make", tiff["Make"] as? String)
        camera.add("Model", tiff["Model"] as? String)
        camera.add("Lens", (exif["LensModel"] as? String) ?? (aux["LensModel"] as? String))
        if let f = double(exif["FocalLength"]) { camera.add("Focal length", MetaFormat.focal(f, equiv35: double(exif["FocalLenIn35mmFilm"]))) }
        if let a = double(exif["FNumber"]) { camera.add("Aperture", MetaFormat.aperture(a)) }
        if let t = double(exif["ExposureTime"]) { camera.add("Shutter speed", MetaFormat.shutter(t)) }
        if let isoList = exif["ISOSpeedRatings"] as? [Any], let iso = int(isoList.first) { camera.add("ISO", "\(iso)") }
        if let b = double(exif["ExposureBiasValue"]) { camera.add("Exposure comp.", MetaFormat.exposureBias(b)) }
        if let p = int(exif["ExposureProgram"]) { camera.add("Program", exposureProgram(p)) }
        if let m = int(exif["MeteringMode"]) { camera.add("Metering", metering(m)) }
        if let fl = int(exif["Flash"]) { camera.add("Flash", (fl & 1) == 1 ? "Fired" : "Did not fire") }
        camera.add("Taken", exif["DateTimeOriginal"] as? String)
        camera.add("Serial number", (exif["BodySerialNumber"] as? String) ?? (aux["SerialNumber"] as? String))
        camera.add("Software", tiff["Software"] as? String)

        var location = MetaSection("Location")
        if let la = double(gps["Latitude"]), let lo = double(gps["Longitude"]) {
            let laR = gps["LatitudeRef"] as? String ?? "N", loR = gps["LongitudeRef"] as? String ?? "E"
            location.add("GPS", MetaFormat.gps(lat: la, latRef: laR, lon: lo, lonRef: loR))
            location.add("Decimal", MetaFormat.gpsDecimal(lat: la, latRef: laR, lon: lo, lonRef: loR))
            if let alt = double(gps["Altitude"]) { location.add("Altitude", "\(clean(alt)) m") }
        }
        location.add("City", iptc["City"] as? String)
        location.add("Country", iptc["Country/PrimaryLocationName"] as? String)

        var desc = MetaSection("Description (embedded IPTC / XMP)")
        var rating: Int? = int(iptc["StarRating"])
        var label: String? = nil
        if let meta = metadata(src, path) {
            if let r = CGImageMetadataCopyStringValueWithPath(meta, nil, "xmp:Rating" as CFString) { rating = Int(r as String) ?? rating }
            if let l = CGImageMetadataCopyStringValueWithPath(meta, nil, "xmp:Label" as CFString) { label = l as String }
        }
        if let x = photoshopFields(path) { rating = x.rating ?? rating; label = x.label ?? label }   // alpha.86
        if let r = rating { desc.add("Rating", MetaFormat.stars(r)) }
        desc.add("Label", label)
        desc.add("Title", iptc["ObjectName"] as? String)
        desc.add("Description", iptc["Caption/Abstract"] as? String)
        if let k = iptc["Keywords"] as? [String], !k.isEmpty { desc.add("Keywords", k.joined(separator: ", ")) }
        let byline = (iptc["Byline"] as? [String])?.joined(separator: ", ") ?? (tiff["Artist"] as? String)
        desc.add("Creator", byline)
        desc.add("Copyright", (iptc["CopyrightNotice"] as? String) ?? (tiff["Copyright"] as? String))

        let out = [image, camera, location, desc].filter { !$0.rows.isEmpty }
        // PhotoLab: some macOS versions (12) give an empty description for a file they can't read
        // (T-PHOTO-10 on the lab's 12.6 Mac): say so instead of showing nothing.
        if out.isEmpty { return [MetaSection("Image", [("Metadata", "macOS can't read this file's details on this system")])] }
        return out
    }

    /// Preview image no larger than `maxPixels` on its long side.
    /// RAW: the camera's embedded JPEG (fast, never develops the RAW). Other images: ImageIO, decoding
    /// at reduced size (it never uses the tiny EXIF thumbnail). Other files: Quick Look's thumbnail.
    /// Thumbnails never wait for a slow full read (Photoshop): saved preview or Photoshop's own thumbnail.
    /// PhotoLab: kept on disk between launches (Caches/PhotoLab/Thumbs) when size and date are given.
    /// alpha.62: set by the lab network; called before a thumbnail is made from the file (any thread).
    static var beforeMakingThumbnail: ((String) -> Void)?

    /// alpha.77 (P3): which of PhotoLab's ways may make a picture. `.own`: PhotoLab's readers only (the
    /// contact sheet's fast lane - never Quick Look); `.quickLook`: Quick Look only (the slow lane); `.all`.
    enum Way { case all, own, quickLook }

    static func thumbnail(path: String, maxPixels: Int, size: Int64? = nil, modified: Double? = nil, way: Way = .all) -> CGImage? {
        // 1.0.0-alpha.22 Archives: the thumbnail Find Anything stored in its index (nothing else is read).
        if ArchiveCatalog.isArchive(path) { return ArchiveThumbs.data(path).flatMap { decodeStored($0) } }
        // 1.0.0-alpha.134 Elvis: Elvis's own thumbnail (never the original), kept like any other thumbnail.
        if ElvisCatalog.isElvis(path) {
            let key = path + "|\(maxPixels)"
            if let sz = size, let m = modified, m > 0, let store = App.thumbs, let d = store.get(path: key, size: sz, modified: m), let img = decodeStored(d) {
                return img
            }
            guard let img = elvisPicture(path, maxPixels: min(maxPixels, ElvisPictures.thumbnailLimit)) else { return nil }
            if let sz = size, let m = modified, m > 0, let store = App.thumbs, let d = jpegData(img, quality: 0.8) { store.put(d, path: key, size: sz, modified: m) }
            return img
        }
        if let sz = size, let m = modified, let store = App.thumbs {
            let key = path + "|\(maxPixels)"
            if let d = store.get(path: key, size: sz, modified: m), let img = decodeStored(d) { return img }
            // alpha.62: another PhotoLab of the lab network may be sending this one; look again after.
            if let wait = beforeMakingThumbnail {
                wait(path)
                if let d = store.get(path: key, size: sz, modified: m), let img = decodeStored(d) { return img }
            }
            guard let made = preview(path: path, maxPixels: maxPixels, allowSlow: false, size: sz, modified: m, way: way)?.image else { return nil }
            if let d = jpegData(made, quality: 0.8) { store.put(d, path: key, size: sz, modified: m) }
            return made
        }
        return preview(path: path, maxPixels: maxPixels, allowSlow: false, way: way)?.image
    }

    /// 1.0.0-alpha.134: an Elvis item's picture; a collection's is up to four members' thumbnails in a grid.
    /// alpha.146 (user): a collection's picture is the collection icon.
    static func elvisPicture(_ path: String, maxPixels: Int) -> CGImage? {
        if ElvisCatalog.shared.ref(path)?.kind == .collection { return ElvisCollectionIcon.image(side: min(512, max(64, maxPixels))) }
        let parts = ElvisPictures.data(path, maxPixels: maxPixels).compactMap { decodeStored($0) }
        if parts.count <= 1 || ElvisCatalog.shared.ref(path)?.kind != .collection { return parts.first }
        let side = 512, cell = side / 2, gap = 4
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return parts.first }
        ctx.interpolationQuality = .high
        for (i, img) in parts.prefix(4).enumerated() {
            let col = i % 2, row = 1 - i / 2
            let box = CGRect(x: col * cell + gap, y: row * cell + gap, width: cell - 2 * gap, height: cell - 2 * gap)
            let s = min(box.width / CGFloat(img.width), box.height / CGFloat(img.height))
            let w = CGFloat(img.width) * s, h = CGFloat(img.height) * s
            ctx.draw(img, in: CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h))
        }
        return ctx.makeImage() ?? parts.first
    }

    static func decodeStored(_ d: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// ImageIO's type hint from the extension (sources made from a reader have no file name).
    static func typeHint(_ path: String) -> CFString? {
        let e = Paths.fileExtension(path).lowercased()
        if e.isEmpty { return nil }
        return UTTypeCreatePreferredIdentifierForTag(kUTTagClassFilenameExtension, e as CFString, nil)?.takeRetainedValue()
    }

    /// An ImageIO source reading through the file's shared reader (PhotoLab: every part of a file
    /// crosses the network once, whoever asks - thumbnail, facts, inspector, preview).
    /// Not for RAWs: macOS's RAW support reads the WHOLE file through a reader (alpha.3 measured 34 MB per
    /// file); given the file itself it reads only what it needs. RAW previews come from CameraPreviews.
    static func source(_ path: String, size: Int64? = nil, modified: Double? = nil, forPixels: Bool = false) -> CGImageSource? {
        // alpha.83: Photoshop files' details from a stand-in made of their header and image resources -
        // never the layers or the picture (PSDStandIn). Only real pixels read the file itself.
        if !forPixels, isPhotoshop(path), let r = FileReads.reader(path, size: size, modified: modified),
            let ps = photoshopSource(r) { return ps.source }
        if !PhotoFormats.isRaw(path), let r = FileReads.reader(path, size: size, modified: modified),
            let s = r.imageSource(hint: typeHint(path)) { return s }
        let opts = [kCGImageSourceShouldCache as String: false] as CFDictionary
        IOLog.smallRead(path, bytes: -1)   // macOS reads the file itself (I/O logs; size not known)
        return CGImageSourceCreateWithURL(NSURL(fileURLWithPath: path) as CFURL, opts)
    }

    static func isPhotoshop(_ path: String) -> Bool {
        return PhotoFormats.photoshop.contains(Paths.fileExtension(path).lowercased())
    }

    /// alpha.83: a Photoshop file's details for ImageIO - header, colour data and image resources only
    /// (typically a few KB), handed over as a 1 x 1 stand-in; with the real size from the header.
    static func photoshopSource(_ r: BlockReader) -> (source: CGImageSource, width: Int, height: Int)? {
        guard let hb = r.read(0, 26), hb.count == 26, let h = PSDStandIn.header(hb),
            let cl = r.read(26, 4), cl.count == 4 else { return nil }
        let cmLen = PSDStandIn.be32([UInt8](cl), 0)
        guard cmLen <= PSDStandIn.maxColorMode else { return nil }
        let cm = cmLen == 0 ? Data() : (r.read(30, cmLen) ?? Data())
        guard cm.count == cmLen, let rl = r.read(Int64(30 + cmLen), 4), rl.count == 4 else { return nil }
        let resLen = PSDStandIn.be32([UInt8](rl), 0)
        guard resLen <= PSDStandIn.maxResources else { return nil }
        let res = resLen == 0 ? Data() : (r.read(Int64(34 + cmLen), resLen) ?? Data())
        guard res.count == resLen else { return nil }
        let standIn = PSDStandIn.make(h, headerBytes: hb, colorMode: cm, resources: res)
        // macOS must read the stand-in's properties; if not, the caller falls back to the whole file.
        guard let src = CGImageSourceCreateWithData(standIn as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceCopyPropertiesAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary) != nil else {
            Log.shared?.warn("W-PSD-1 Photoshop stand-in not read by macOS (\(h.width)x\(h.height), mode \(h.mode), \(h.depth) bit): whole file used")
            return nil
        }
        return (src, h.width, h.height)
    }

    /// The picture's XMP. alpha.83: for a Photoshop file, its XMP resource (1060) read by PhotoLab - macOS
    /// does not report a PSD's XMP (stars, label, colour class); otherwise what macOS reports.
    static func metadata(_ src: CGImageSource, _ path: String) -> CGImageMetadata? {
        if isPhotoshop(path), let x = photoshopXMP(path) { return x }
        return CGImageSourceCopyMetadataAtIndex(src, 0, nil)
    }

    static func photoshopXMP(_ path: String) -> CGImageMetadata? {
        return photoshopXMPData(path).flatMap { CGImageMetadataCreateFromXMPData($0 as CFData) }
    }

    /// alpha.86: stars, label, colour class and metadata date of a Photoshop file's own XMP, by PhotoLab's
    /// XMP reader (the sidecars' - CI showed macOS gives none of them for a PSD).
    static func photoshopFields(_ path: String) -> XMPFields? {
        guard isPhotoshop(path), let d = photoshopXMPData(path), let t = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) else { return nil }
        return XMPReader.parse(t)
    }

    /// Resource 1060 of a Photoshop file, from the bytes the shared reader already holds.
    static func photoshopXMPData(_ path: String) -> Data? {
        guard let r = FileReads.reader(path), let hb = r.read(0, 26), PSDStandIn.header(hb) != nil,
            let cl = r.read(26, 4), cl.count == 4 else { return nil }
        let cmLen = PSDStandIn.be32([UInt8](cl), 0)
        guard cmLen <= PSDStandIn.maxColorMode, let rl = r.read(Int64(30 + cmLen), 4), rl.count == 4 else { return nil }
        let resLen = PSDStandIn.be32([UInt8](rl), 0)
        guard resLen > 0, resLen <= PSDStandIn.maxResources, let res = r.read(Int64(34 + cmLen), resLen), res.count == resLen,
            let xmp = PSDStandIn.resource(1060, in: res), !xmp.isEmpty else { return nil }
        return xmp
    }

    /// A Photoshop file's real size from its header (the shared reader already holds those bytes).
    static func photoshopSize(_ path: String) -> (width: Int, height: Int)? {
        guard isPhotoshop(path), let r = FileReads.reader(path), let hb = r.read(0, 26), let h = PSDStandIn.header(hb) else { return nil }
        return (h.width, h.height)
    }

    /// Same as `thumbnail`, plus a word on where the picture came from ("embedded camera preview").
    /// `allowSlow` false: for files that are slow to decode (PSD/PSB, huge TIFF), answer at once from the
    /// saved preview or Photoshop's own small thumbnail instead of reading the whole file.
    /// PhotoLab: the camera's/Photoshop's embedded JPEGs come first - the smallest that is big enough,
    /// read through the shared reader (CameraPreviews); ImageIO also reads through it.
    static func preview(path: String, maxPixels: Int, allowSlow: Bool = true, size: Int64? = nil, modified: Double? = nil, way: Way = .all) -> (image: CGImage, source: String)? {
        // 1.0.0-alpha.22 Archives: the stored thumbnail is all there is (the drive may be offline).
        if ArchiveCatalog.isArchive(path) {
            guard let img = ArchiveThumbs.data(path).flatMap({ decodeStored($0) }) else { return nil }
            return (img, "thumbnail saved in the Find Anything index")
        }
        // 1.0.0-alpha.134 Elvis: Elvis's preview (1600 px) or thumbnail - its own renditions, never the original.
        if ElvisCatalog.isElvis(path) {
            guard let img = elvisPicture(path, maxPixels: maxPixels) else { return nil }
            return (img, maxPixels > ElvisPictures.thumbnailLimit ? "Elvis preview" : "Elvis thumbnail")
        }
        let url = NSURL(fileURLWithPath: path)
        if way == .quickLook { return quickLookPicture(url, path: path, maxPixels: maxPixels) }
        let ext = Paths.fileExtension(path).lowercased()
        var serr: Int32 = 0
        let info: (size: Int64, modified: Double)? = size.flatMap { sz in modified.map { (sz, $0) } }
            ?? Sys.lstatInfo(path, &serr).map { ($0.size, $0.modified) }
        // Only pictures and PDFs are read by PhotoLab itself (others go to Quick Look, which opens them anyway).
        let reader = PhotoFormats.isImage(path) || ext == "pdf" ? FileReads.reader(path, size: info?.size, modified: info?.modified) : nil
        let layered = PhotoFormats.photoshop.contains(ext) || PhotoFormats.tiff.contains(ext)
        let thumbOpts: [String: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways as String: true,
            kCGImageSourceCreateThumbnailWithTransform as String: true,
            kCGImageSourceThumbnailMaxPixelSize as String: maxPixels,
            kCGImageSourceShouldCacheImmediately as String: true,
        ]
        if let info = info, PreviewCache.worthCaching(name: path, size: info.size), let cache = App.previews {
            if let d = cache.get(path: path, size: info.size, modified: info.modified),
                let img = decode(NSData(data: d) as CFData, maxPixels: maxPixels, tiffOrientation: 1) {
                return (img, "saved preview")
            }
            if !allowSlow {
                // Photoshop's own thumbnail, or a preview inside the TIFF: a few small reads.
                if let r = reader, let img = CameraPreviews.thumbnail(r, ext: ext, maxPixels: maxPixels, minSide: min(maxPixels, 160)).image {
                    return (img, "quick thumbnail")
                }
                return nil
            }
            // Full read once, at screen size; saved so the next look is instant.
            let srcOpts = [kCGImageSourceShouldCache as String: false] as CFDictionary
            if let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts) {
                var opts = thumbOpts
                opts[kCGImageSourceThumbnailMaxPixelSize as String] = PreviewCache.pixels
                if let full = CGImageSourceCreateThumbnailAtIndex(src, 0, NSDictionary(dictionary: opts) as CFDictionary) {
                    if let jpeg = jpegData(full, quality: 0.85) { cache.put(jpeg, path: path, size: info.size, modified: info.modified) }
                    IOLog.smallRead(path, bytes: info.size)   // a full read of the picture (I/O logs)
                    return (full, "image (preview saved for next time)")
                }
            }
        }
        // Embedded JPEGs: RAW (camera preview), camera JPEG (EXIF/MPF, thumbnails only), PSD/TIFF.
        let isJPEG = PhotoFormats.jpeg.contains(ext)
        if let r = reader, PhotoFormats.isRaw(path) || layered || (isJPEG && maxPixels <= 640) {
            let e = CameraPreviews.thumbnail(r, ext: ext, maxPixels: maxPixels,
                                             orientation: PhotoFormats.isRaw(path) ? XMPOrientation.ofSidecar(for: path) : nil)
            if let img = e.image {
                if PhotoFormats.isRaw(path) { return (img, "embedded camera preview") }
                // Not a RAW: only when it is big enough (else the picture itself is decoded).
                if max(img.width, img.height) >= maxPixels / 2 {
                    return (img, isJPEG ? "camera preview inside the JPEG" : "embedded preview")
                }
            }
        }
        if PhotoFormats.isImage(path), let src = source(path, size: info?.size, modified: info?.modified, forPixels: true) {
            if PhotoFormats.isRaw(path) {
                // A RAW without a usable embedded JPEG: ImageIO's own thumbnail before developing.
                var o = thumbOpts
                o.removeValue(forKey: kCGImageSourceCreateThumbnailFromImageAlways as String)
                o[kCGImageSourceCreateThumbnailFromImageIfAbsent as String] = true
                if let t = CGImageSourceCreateThumbnailAtIndex(src, 0, NSDictionary(dictionary: o) as CFDictionary),
                    max(t.width, t.height) >= maxPixels / 2 {
                    return (t, "embedded camera preview")
                }
            }
            if let img = CGImageSourceCreateThumbnailAtIndex(src, 0, NSDictionary(dictionary: thumbOpts) as CFDictionary) {
                return (img, PhotoFormats.isRaw(path) ? "developed by macOS" : "image")
            }
        }
        // PDF: page 1 drawn by CoreGraphics, reading only what that page needs.
        if ext == "pdf", let r = reader, let img = pdfPage(r, maxPixels: maxPixels) { return (img, "PDF page 1") }
        if way == .own { return nil }
        return quickLookPicture(url, path: path, maxPixels: maxPixels)
    }

    /// Quick Look's thumbnail (it reads the file itself, sometimes much of it: the contact sheet asks for it
    /// on its slow lane only - ThumbTrack).
    private static func quickLookPicture(_ url: NSURL, path: String, maxPixels: Int) -> (image: CGImage, source: String)? {
        let qsize = CGSize(width: maxPixels, height: maxPixels)
        if let u = QLThumbnailImageCreate(kCFAllocatorDefault, url as CFURL, qsize, nil) {
            IOLog.smallRead(path, bytes: -1)
            return (u.takeRetainedValue(), "Quick Look thumbnail")
        }
        return nil
    }

    /// PhotoLab S6: the picture's own xmp:MetadataDate (embedded XMP), nil if it has none.
    static func metadataDate(_ path: String) -> Double? {
        guard let src = source(path), let meta = metadata(src, path),
            let d = CGImageMetadataCopyStringValueWithPath(meta, nil, "xmp:MetadataDate" as CFString) else { return nil }
        return MetaPlan.xmpDate(d as String)
    }

    /// PhotoLab: the size the biggest version of this picture will have, upright - from the header
    /// (RAW: the largest embedded preview, which is what the preview shows; others: the image).
    static func finalSize(_ path: String, size: Int64? = nil, modified: Double? = nil) -> CGSize? {
        guard let r = FileReads.reader(path, size: size, modified: modified) else { return nil }
        if PhotoFormats.isRaw(path), let s = CameraPreviews.largestSize(r) { return CGSize(width: s.width, height: s.height) }
        if PhotoFormats.isRaw(path) { return nil }
        if let ps = photoshopSize(path) { return CGSize(width: ps.width, height: ps.height) }   // alpha.83: the header only
        guard let src = r.imageSource(hint: typeHint(path)),
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary) as? [String: Any],
            let w = (props["PixelWidth"] as? NSNumber)?.intValue, let h = (props["PixelHeight"] as? NSNumber)?.intValue, w > 0, h > 0 else { return nil }
        let o = (props["Orientation"] as? NSNumber)?.intValue ?? 1
        return o >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    static func pdfPage(_ r: BlockReader, maxPixels: Int) -> CGImage? {
        guard let provider = r.dataProvider(), let doc = CGPDFDocument(provider), !doc.isEncrypted || doc.isUnlocked,
            let page = doc.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        let rot = (page.rotationAngle % 180 + 180) % 180 == 90
        let pw = rot ? box.height : box.width, ph = rot ? box.width : box.height
        guard pw > 0, ph > 0 else { return nil }
        let k = CGFloat(maxPixels) / max(pw, ph)
        let w = max(1, Int(pw * k)), h = max(1, Int(ph * k))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .medium
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: w, height: h), rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }

    /// JPEG bytes for an image (previews saved to the cache, contact sheets).
    static func jpegData(_ img: CGImage, quality: Double) -> Data? {
        let d = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(d as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return nil }
        let props = NSDictionary(dictionary: [kCGImageDestinationLossyCompressionQuality as String: quality])
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return Data(referencing: d)
    }

    /// Decode JPEG bytes at reduced size. If the JPEG has no orientation of its own, the RAW file's
    /// TIFF orientation is applied.
    static func decode(_ data: CFData, maxPixels: Int, tiffOrientation: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any]
        let own = (props?["Orientation"] as? NSNumber)?.intValue ?? 0
        let opts: [String: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways as String: true,
            kCGImageSourceCreateThumbnailWithTransform as String: true,
            kCGImageSourceThumbnailMaxPixelSize as String: maxPixels,
            kCGImageSourceShouldCacheImmediately as String: true,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, NSDictionary(dictionary: opts) as CFDictionary) else { return nil }
        if own > 1 || tiffOrientation <= 1 { return img }
        return rotate(img, tiffOrientation)
    }

    /// alpha.128: how the picture stands when shown - its pixel size turned by its orientation (EXIF / TIFF; a
    /// RAW's sidecar first). Headers only, through the shared reader. nil: not known.
    static func displayShape(_ path: String) -> (width: Int, height: Int, orientation: Int)? {
        guard PhotoFormats.isImage(path), let src = source(path),
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, w > 0, h > 0 else { return nil }
        var o = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if PhotoFormats.isRaw(path), let x = XMPOrientation.ofSidecar(for: path) { o = x }
        let turned = o >= 5 && o <= 8
        return (turned ? h : w, turned ? w : h, o)
    }

    /// alpha.128 (InstaBinder: verticals sometimes shown as horizontals): a preview standing the other way from
    /// the file as shown (its orientation was lost on the way) is turned as the file's orientation says. Only
    /// when the file has a quarter-turn orientation (5-8); otherwise the preview is left as it is.
    static func matchingOrientation(_ img: CGImage, path: String) -> (image: CGImage, turned: Bool) {
        guard img.width != img.height, let ds = displayShape(path), ds.width != ds.height,
            (img.width > img.height) != (ds.width > ds.height), ds.orientation >= 5 && ds.orientation <= 8 else { return (img, false) }
        return (rotate(img, ds.orientation == 7 || ds.orientation == 8 ? 8 : 6), true)
    }

    /// Apply TIFF orientation 3 (180), 6 (90 CW) or 8 (90 CCW). Mirrored values are left as they are.
    static func rotate(_ img: CGImage, _ o: Int) -> CGImage {
        guard o == 3 || o == 6 || o == 8 else { return img }
        let w = img.width, h = img.height
        let ow = o == 3 ? w : h, oh = o == 3 ? h : w
        guard let ctx = CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return img }
        switch o {
        case 3:
            ctx.translateBy(x: CGFloat(w), y: CGFloat(h))
            ctx.rotate(by: CGFloat.pi)
        case 6:
            ctx.translateBy(x: 0, y: CGFloat(w))
            ctx.rotate(by: -CGFloat.pi / 2)
        default:
            ctx.translateBy(x: CGFloat(h), y: 0)
            ctx.rotate(by: CGFloat.pi / 2)
        }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? img
    }
}

/// Rating, label, camera, lens and size for photography mode's badges and filters.
enum PhotoFactsReader {
    /// What macOS itself can read. `readable` is false when macOS has no camera details for it
    /// (then ExifTool is asked, in batches).
    static func readNative(path: String) -> (facts: PhotoFacts, readable: Bool) {
        var f = PhotoFacts()
        let opts = [kCGImageSourceShouldCache as String: false] as CFDictionary
        guard let src = ImageMeta.source(path),   // PhotoLab: the shared reader (counted there)
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, opts) as? [String: Any] else { return (f, false) }
        let tiff = props["{TIFF}"] as? [String: Any] ?? [:]
        let exif = props["{Exif}"] as? [String: Any] ?? [:]
        let aux = props["{ExifAux}"] as? [String: Any] ?? [:]
        let iptc = props["{IPTC}"] as? [String: Any] ?? [:]
        f.width = (props["PixelWidth"] as? NSNumber)?.intValue ?? 0
        f.height = (props["PixelHeight"] as? NSNumber)?.intValue ?? 0
        if let real = ImageMeta.photoshopSize(path) { f.width = real.width; f.height = real.height }   // alpha.83: stand-in is 1 x 1
        f.camera = ExifSummary.cameraName(make: tiff["Make"] as? String, model: tiff["Model"] as? String)
        f.lens = (exif["LensModel"] as? String) ?? (aux["LensModel"] as? String)
        f.iso = (exif["ISOSpeedRatings"] as? [NSNumber])?.first?.intValue
        f.fNumber = (exif["FNumber"] as? NSNumber)?.doubleValue
        f.exposure = (exif["ExposureTime"] as? NSNumber)?.doubleValue
        f.dateTaken = exif["DateTimeOriginal"] as? String
        if let r = (iptc["StarRating"] as? NSNumber)?.intValue { f.rating = r; f.ratingSource = "embedded" }
        if let meta = ImageMeta.metadata(src, path) {
            if let r = CGImageMetadataCopyStringValueWithPath(meta, nil, "xmp:Rating" as CFString), let v = Int(r as String) {
                f.rating = v
                f.ratingSource = "embedded"
            }
            if let l = CGImageMetadataCopyStringValueWithPath(meta, nil, "xmp:Label" as CFString) { f.label = l as String }
            f.colorClass = ImageMetaColorClass.read(meta)
            if let d = CGImageMetadataCopyStringValueWithPath(meta, nil, "xmp:MetadataDate" as CFString) { f.metadataDate = MetaPlan.xmpDate(d as String) }
        }
        // alpha.86: a Photoshop file's own XMP (macOS reports none of it for a PSD).
        if let x = ImageMeta.photoshopFields(path) {
            if let r = x.rating { f.rating = r; f.ratingSource = "embedded" }
            if let l = x.label { f.label = l }
            if let c = x.colorClass { f.colorClass = c }
            if let d = x.metadataDate { f.metadataDate = d }
        }
        let readable = f.camera != nil || (!PhotoFormats.isRaw(path) && f.width > 0)
        return (f, readable)
    }

    /// ExifTool for many files in one run (much faster than one run per file).
    static func readBatchExifTool(_ paths: [String]) -> [String: PhotoFacts] {
        if paths.isEmpty { return [:] }
        guard let data = ExifTool.runBatch(["-j", "-q", "-fast"] + ExifSummary.factTags.map { "-" + $0 }, files: paths, timeout: 60) else { return [:] }
        return ExifSummary.facts(fromJSON: data)
    }
}

/// ExifTool: the copy bundled inside Find.app (run with macOS's own /usr/bin/perl), or an installed one.
/// Always run read-only: fixed arguments, no write options, "-config" "" so no personal config file is
/// loaded, and the file path is always absolute (starts with "/") so it can't be taken for an option.
enum ExifTool {
    static let installed = ["/usr/local/bin/exiftool", "/opt/homebrew/bin/exiftool", "/usr/bin/exiftool", "/opt/local/bin/exiftool"]

    static var bundledScript: String? {
        guard let r = Bundle.main.resourcePath else { return nil }
        let p = r + "/exiftool/exiftool"
        return access(p, R_OK) == 0 && access("/usr/bin/perl", X_OK) == 0 ? p : nil
    }

    /// (program, leading arguments), or nil if no ExifTool is available.
    static var command: (String, [String])? {
        if let b = bundledScript { return ("/usr/bin/perl", [b]) }
        for c in installed where access(c, X_OK) == 0 { return (c, []) }
        return nil
    }

    static var path: String? {
        guard let c = command else { return nil }
        return c.1.first ?? c.0
    }

    static var isBundled: Bool { return bundledScript != nil }

    /// All metadata as "[Group] Tag : value" lines.
    static func allMetadata(of file: String, timeout: Double = 20) -> (lines: [String], error: String?) {
        let r = run(["-G1", "-a", "-q", file], file: file, timeout: timeout)
        guard let data = r.data else { return ([], r.error) }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        return (text.split(separator: "\n").map { String($0) }, nil)
    }

    /// The inspector's summary sections, for files macOS can't read itself.
    static func summary(of file: String, timeout: Double = 15) -> (sections: [MetaSection], error: String?) {
        let r = run(["-j", "-q", "-fast"] + ExifSummary.tags.map { "-" + $0 } + [file], file: file, timeout: timeout)
        guard let data = r.data else { return ([], r.error) }
        guard let secs = ExifSummary.sections(fromJSON: data) else { return ([], "ExifTool output could not be read") }
        return (secs, nil)
    }

    /// Several files at once (JSON output). Every path must be absolute.
    static func runBatch(_ args: [String], files: [String], timeout: Double) -> Data? {
        guard !files.isEmpty, files.allSatisfyCompat({ $0.hasPrefix("/") }) else { return nil }
        return run(args + files, file: files[0], timeout: timeout).data
    }

    /// WRITING (metadata only): used solely by FileOperations.writeMetadata, and only ever on Find's own
    /// hidden working copies (".find-partial-..."), never on an original. Arguments come from MetaPlan.
    /// 0.18.5: ExifTool reads each original and writes the changed version as a NEW file beside it
    /// (`prefix` + name; -o never replaces an existing file). The originals are only read. Every
    /// "-overwrite_original..." option is removed first: with -o it would ERASE the original.
    static func runWriteBeside(_ args: [String], files: [String], prefix: String, timeout: Double) -> String? {
        guard prefix.hasPrefix(".find-partial-"), !prefix.contains("/"), !prefix.contains("%"),
            !files.isEmpty, files.allSatisfyCompat({ $0.hasPrefix("/") && !Paths.fileExtension($0).isEmpty }) else {
            return "refused: not PhotoLab's own hidden output names"
        }
        let safe = args.filter { !$0.lowercased().hasPrefix("-overwrite") && !$0.lowercased().hasPrefix("-delete_original") && $0 != "-o" && $0 != "-out" }
        if safe.contains(where: { $0.lowercased().contains("overwrite_original") }) { return "refused: overwrite option" }
        let r = run(["-q"] + safe + ["-o", "%d" + prefix + "%f.%e"] + files, file: files[0], timeout: timeout)
        return r.error
    }

    static func runWrite(_ args: [String], files: [String], timeout: Double) -> String? {
        guard !files.isEmpty, files.allSatisfyCompat({ $0.hasPrefix("/") && Paths.lastComponent($0).hasPrefix(".find-partial-") }) else {
            return "refused: ExifTool writes only PhotoLab's own working copies"
        }
        let r = run(["-q"] + args + files, file: files[0], timeout: timeout)
        return r.error
    }

    /// 0.18.6: through a kept-running ExifTool (ExifToolPool); a one-time ExifTool only if none can run.
    private static func run(_ args: [String], file: String, timeout: Double) -> (data: Data?, error: String?) {
        guard file.hasPrefix("/") else { return (nil, "Not an absolute path") }
        if let r = ExifToolPool.shared.run(args, timeout: timeout) { return r }
        return runOnce(args, file: file, timeout: timeout)
    }

    /// One ExifTool started for this command alone (before 0.18.6 every command; now the fallback).
    private static func runOnce(_ args: [String], file: String, timeout: Double) -> (data: Data?, error: String?) {
        guard let (program, lead) = command else { return (nil, "ExifTool is not available") }
        guard file.hasPrefix("/") else { return (nil, "Not an absolute path") }
        let p = Process()
        p.launchPath = program
        p.arguments = lead + ["-config", ""] + args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        var data = Data()
        var errData = Data()
        let done = DispatchSemaphore(value: 0)
        let errDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            data = out.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        DispatchQueue.global(qos: .utility).async {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            errDone.signal()
        }
        p.launch()
        if done.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            _ = done.wait(timeout: .now() + 2)
            _ = errDone.wait(timeout: .now() + 1)
            return (nil, "ExifTool did not finish within \(Int(timeout)) seconds")
        }
        p.waitUntilExit()
        _ = errDone.wait(timeout: .now() + 2)
        if p.terminationStatus != 0 && data.isEmpty {
            let e = String(data: errData, encoding: .utf8) ?? ""
            return (nil, "ExifTool error \(p.terminationStatus): \(e.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return (data, nil)
    }
}

private func int(_ v: Any?) -> Int? {
    if let i = v as? Int { return i }
    if let n = v as? NSNumber { return n.intValue }
    if let s = v as? String { return Int(s) }
    return nil
}

private func double(_ v: Any?) -> Double? {
    if let d = v as? Double { return d }
    if let n = v as? NSNumber { return n.doubleValue }
    if let s = v as? String { return Double(s) }
    return nil
}

private func clean(_ d: Double) -> String {
    return d == d.rounded() ? String(Int(d)) : String(format: "%.1f", d)
}

private func orientation(_ o: Int) -> String {
    switch o {
    case 3: return "Rotated 180"
    case 6: return "Rotated 90 CW"
    case 8: return "Rotated 90 CCW"
    case 2, 4, 5, 7: return "Mirrored (\(o))"
    default: return "\(o)"
    }
}

private func exposureProgram(_ p: Int) -> String {
    let names = [1: "Manual", 2: "Program", 3: "Aperture priority", 4: "Shutter priority", 5: "Creative",
                 6: "Action", 7: "Portrait", 8: "Landscape"]
    return names[p] ?? "Other (\(p))"
}

private func metering(_ m: Int) -> String {
    let names = [1: "Average", 2: "Center-weighted", 3: "Spot", 4: "Multi-spot", 5: "Matrix / pattern", 6: "Partial"]
    return names[m] ?? "Other (\(m))"
}


/// Ratings and metadata through the bundled ExifTool (see FileOperations.writeMetadata for the procedure).
final class ExifToolMetadata: MetadataTool {
    /// 0.18.2: ExifTool runs on one core; a batch is split over up to 4 ExifTools running at once
    /// (the iMac has 4 cores), which makes big metadata jobs several times faster.
    static var workers = 4

    private func records(_ data: Data?) -> [[String: Any]] {
        guard let d = data, let arr = (try? JSONSerialization.jsonObject(with: d, options: [])) as? [[String: Any]] else { return [] }
        return arr
    }

    /// `files` in up to `workers` parts (at least 2 files a part), each handled at the same time.
    private func inParallel<T>(_ files: [String], _ work: ([String]) -> T) -> [T] {
        let n = max(1, min(ExifToolMetadata.workers, files.count / 2))
        if n == 1 { return [work(files)] }
        let size = (files.count + n - 1) / n
        let parts = stride(from: 0, to: files.count, by: size).map { Array(files[$0..<min(files.count, $0 + size)]) }
        var out = [T?](repeating: nil, count: parts.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: parts.count) { i in
            let r = work(parts[i])
            lock.lock(); out[i] = r; lock.unlock()
        }
        return out.compactMap { $0 }
    }

    func imageHashes(_ files: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for data in inParallel(files, { part in
            ExifTool.runBatch(["-j", "-q", "-api", "ImageHashType=MD5", "-ImageDataHash"], files: part,
                              timeout: 120 + Double(part.count) * 10)
        }) {
            for r in records(data) {
                if let f = r["SourceFile"] as? String, let h = r["ImageDataHash"] as? String, !h.isEmpty { out[f] = h }
            }
        }
        return out
    }

    func writeBeside(_ args: [String], files: [String], prefix: String) -> String? {
        let errors = inParallel(files, { part in ExifTool.runWriteBeside(args, files: part, prefix: prefix, timeout: 120 + Double(part.count) * 10) }).compactMap { $0 }
        return errors.isEmpty ? nil : errors.joined(separator: " | ")
    }

    func write(_ args: [String], files: [String]) -> String? {
        let errors = inParallel(files, { part in ExifTool.runWrite(args, files: part, timeout: 120 + Double(part.count) * 10) }).compactMap { $0 }
        return errors.isEmpty ? nil : errors.joined(separator: " | ")
    }

    func read(_ tags: [String], files: [String]) -> [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        for data in inParallel(files, { part in ExifTool.runBatch(["-j", "-G1", "-q"] + tags, files: part, timeout: 60 + Double(part.count) * 2) }) {
            for r in records(data) {
                if let f = r["SourceFile"] as? String { out[f] = r }
            }
        }
        return out
    }
}


/// Photo Mechanic's colour class from embedded XMP (0.14). Its namespace isn't one macOS knows by
/// prefix, so the tags are looked through by namespace and name.
enum ImageMetaColorClass {
    static let namespace = "http://ns.camerabits.com/photomechanic/1.0/"

    static func read(_ meta: CGImageMetadata) -> Int? {
        #if os(macOS)
        guard let tags = CGImageMetadataCopyTags(meta) as? [CGImageMetadataTag] else { return nil }
        for t in tags {
            guard let ns = CGImageMetadataTagCopyNamespace(t) as String?, ns == namespace,
                let name = CGImageMetadataTagCopyName(t) as String?, name == "ColorClass",
                let v = CGImageMetadataTagCopyValue(t) else { continue }
            let str = (v as? String) ?? (v as? NSNumber)?.stringValue ?? ""
            if let n = Int(str.trimmingCharacters(in: .whitespaces)), n > 0, n <= 8 { return n }
        }
        #endif
        return nil
    }
}
