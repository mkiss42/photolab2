// TurnoverXMP.swift
// Turnover QC (alpha.47): fast reader for XMP sidecars, ported from the Turnover QC app (TQCXMPReader).
// It gives the same shape of data as `exiftool -json -struct -G1` for the XMP groups ("XMP-dc:Subject"
// = [..], structures as dictionaries), so the scanner can't tell the difference. 1,500 sidecars read in
// about a second instead of most of a minute through ExifTool. Anything it can't parse goes to ExifTool.
// Read-only.

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

enum TQCXMP {
    private static let RDF = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    private static let XMLNS = "http://www.w3.org/XML/1998/namespace"

    /// Namespace URI -> ExifTool family-1 group (from ExifTool 13.59's XMP.pm, with its renames).
    private static let groups: [String: String] = [
        "http://ns.adobe.com/DICOM/": "XMP-DICOM",
        "http://ns.google.com/photos/1.0/audio/": "XMP-GAudio",
        "http://ns.google.com/photos/1.0/camera/": "XMP-GCamera",
        "http://ns.google.com/photos/1.0/container/": "XMP-GContainer",
        "http://ns.google.com/photos/1.0/creations/": "XMP-GCreations",
        "http://ns.google.com/photos/1.0/depthmap/": "XMP-GDepth",
        "http://ns.google.com/photos/1.0/focus/": "XMP-GFocus",
        "http://ns.google.com/photos/1.0/image/": "XMP-GImage",
        "http://ns.google.com/photos/1.0/panorama/": "XMP-GPano",
        "http://ns.google.com/videos/1.0/spherical/": "XMP-GSpherical",
        "http://xmp.gettyimages.com/gift/1.0/": "XMP-getty",
        "http://ns.apple.com/HDRGainMap/1.0/": "XMP-HDRGainMap",
        "http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/": "XMP-iptcCore",
        "http://iptc.org/std/Iptc4xmpExt/2008-02-29/": "XMP-iptcExt",
        "http://ns.leiainc.com/photos/1.0/image/": "XMP-LImage",
        "http://ns.microsoft.com/photo/1.2/": "XMP-MP",
        "http://ns.microsoft.com/photo/1.1": "XMP-MP1",
        "http://ns.microsoft.com/photo/1.2/t/RegionInfo#": "XMP-MPRI",
        "http://ns.microsoft.com/photo/1.2/t/Region#": "XMP-MPReg",
        "http://ns.microsoft.com/photo/1.0": "XMP-microsoft",
        "http://ns.google.com/photos/dd/1.0/profile/": "XMP-Profile",
        "http://ns.apple.com/adjustment-settings/1.0/": "XMP-aas",
        "http://ns.acdsee.com/iptc/1.0/": "XMP-acdsee",
        "http://ns.acdsee.com/regions/": "XMP-acdsee-rs",
        "http://ns.adobe.com/album/1.0/": "XMP-album",
        "http://ns.apple.com/pixeldatainfo/1.0/": "XMP-apdi",
        "http://ns.apple.com/faceinfo/1.0/": "XMP-apple-fi",
        "http://ns.nikon.com/asteroid/1.0/": "XMP-ast",
        "http://ns.adobe.com/exif/1.0/aux/": "XMP-aux",
        "http://creativecommons.org/ns#": "XMP-cc",
        "http://developer.sonyericsson.com/cell/1.0/": "XMP-cell",
        "http://ns.adobe.com/camera-raw-defaults/1.0/": "XMP-crd",
        "http://ns.adobe.com/creatorAtom/1.0/": "XMP-creatorAtom",
        "http://ns.adobe.com/camera-raw-embedded-lens-profile/1.0/": "XMP-crlcp",
        "http://ns.adobe.com/camera-raw-settings/1.0/": "XMP-crs",
        "http://ns.adobe.com/camera-raw-saved-settings/1.0/": "XMP-crss",
        "http://purl.org/dc/elements/1.1/": "XMP-dc",
        "http://ns.optimasc.com/dex/1.0/": "XMP-dex",
        "http://www.digikam.org/ns/1.0/": "XMP-digiKam",
        "http://www.dji.com/drone-dji/1.0/": "XMP-drone-dji",
        "http://rs.tdwg.org/dwc/index.htm": "XMP-dwc",
        "http://ns.exiftool.org/1.0/": "XMP-et",
        "http://ns.adobe.com/exif/1.0/": "XMP-exif",
        "http://cipa.jp/exif/1.0/": "XMP-exifEX",
        "http://ns.microsoft.com/expressionmedia/1.0/": "XMP-expressionmedia",
        "http://ns.extensis.com/extensis/1.0/": "XMP-extensis",
        "http://ns.fastpictureviewer.com/fpv/1.0/": "XMP-fpv",
        "http://ns.adobe.com/hdr-metadata/1.0/": "XMP-hdr",
        "http://ns.adobe.com/hdr-gain-map/1.0/": "XMP-hdrgm",
        "http://ns.adobe.com/iX/1.0/": "XMP-iX",
        "http://ns.idimager.com/ics/1.0/": "XMP-ics",
        "http://ns.adobe.com/lightroom/1.0/": "XMP-lr",
        "http://ns.iview-multimedia.com/mediapro/1.0/": "XMP-mediapro",
        "http://www.metadataworkinggroup.com/schemas/collections/": "XMP-mwg-coll",
        "http://www.metadataworkinggroup.com/schemas/keywords/": "XMP-mwg-kw",
        "http://www.metadataworkinggroup.com/schemas/regions/": "XMP-mwg-rs",
        "http://ns.nikon.com/nine/1.0/": "XMP-nine",
        "http://ns.adobe.com/photoshop/1.0/panorama-profile": "XMP-panorama",
        "http://ns.adobe.com/pdf/1.3/": "XMP-pdf",
        "http://ns.adobe.com/pdfx/1.3/": "XMP-pdfx",
        "http://ns.adobe.com/photoshop/1.0/": "XMP-photoshop",
        "http://ns.useplus.org/ldf/xmp/1.0/": "XMP-plus",
        "http://prismstandard.org/namespaces/pmi/2.2/": "XMP-pmi",
        "http://prismstandard.org/namespaces/basic/2.0/": "XMP-prism",
        "http://prismstandard.org/namespaces/prl/2.1/": "XMP-prl",
        "http://prismstandard.org/namespaces/prm/3.0/": "XMP-prm",
        "http://prismstandard.org/namespaces/prismusagerights/2.1/": "XMP-pur",
        "http://www.w3.org/1999/02/22-rdf-syntax-ns#": "XMP-rdf",
        "http://www.w3.org/2000/01/rdf-schema#": "XMP-rdfs",
        "http://ns.nikon.com/sdc/1.0/": "XMP-sdc",
        "http://ns.seal/2024/1.0/": "XMP-seal",
        "http://ns.adobe.com/xmp/sType/Area#": "XMP-stArea",
        "http://ns.adobe.com/photoshop/1.0/camera-profile": "XMP-stCamera",
        "http://ns.adobe.com/xap/1.0/sType/Dimensions#": "XMP-stDim",
        "http://ns.adobe.com/xap/1.0/sType/ResourceEvent#": "XMP-stEvt",
        "http://ns.adobe.com/xap/1.0/sType/Font#": "XMP-stFnt",
        "http://ns.adobe.com/xap/1.0/sType/Job#": "XMP-stJob",
        "http://ns.adobe.com/xap/1.0/sType/ManifestItem#": "XMP-stMfs",
        "http://ns.adobe.com/xap/1.0/sType/ResourceRef#": "XMP-stRef",
        "http://ns.adobe.com/xap/1.0/sType/Version#": "XMP-stVer",
        "http://www.w3.org/2000/svg": "XMP-svg",
        "http://ns.adobe.com/swf/1.0/": "XMP-swf",
        "http://ns.adobe.com/tiff/1.0/": "XMP-tiff",
        "adobe:ns:meta/": "XMP-x",
        "http://ns.adobe.com/xap/1.0/": "XMP-xmp",
        "http://ns.adobe.com/xap/1.0/bj/": "XMP-xmpBJ",
        "http://ns.adobe.com/xmp/1.0/DynamicMedia/": "XMP-xmpDM",
        "http://leica-camera.com/digital-shift-assistant/1.0/": "XMP-xmpDSA",
        "http://ns.adobe.com/xap/1.0/g/": "XMP-xmpG",
        "http://ns.adobe.com/xap/1.0/g/img/": "XMP-xmpGImg",
        "http://ns.adobe.com/xap/1.0/mm/": "XMP-xmpMM",
        "http://ns.adobe.com/xmp/note/": "XMP-xmpNote",
        "http://ns.adobe.com/xap/1.0/PLUS/": "XMP-xmpPLUS",
        "http://ns.adobe.com/xap/1.0/rights/": "XMP-xmpRights",
        "http://ns.adobe.com/xap/1.0/t/pg/": "XMP-xmpTPg",
        "http://ns.adobe.com/xmp/Identifier/qual/1.0/": "XMP-xmpidq",
        "http://ns.camerabits.com/photomechanic/1.0/": "XMP-photomech",
    ]
    /// ExifTool's renames for prefixes of namespaces it doesn't list by URI.
    private static let xlat: [String: String] = ["Iptc4xmpCore": "iptcCore", "Iptc4xmpExt": "iptcExt", "photomechanic": "photomech",
                                                 "MicrosoftPhoto": "microsoft", "prismusagerights": "pur", "GettyImagesGIFT": "getty",
                                                 "hdr_metadata": "hdr"]

    private final class Context { var prefixes: [String: String] = [:] }

    private static func nsLocal(_ node: XMLNode, _ ctx: XMLElement) -> (String, String) {
        let name = node.name ?? ""
        let prefix = XMLNode.prefix(forName: name) ?? ""
        var uri = node.uri ?? ""
        if uri.isEmpty && !prefix.isEmpty {
            uri = prefix == "xml" ? XMLNS : (ctx.resolveNamespace(forName: name)?.stringValue ?? "")
        }
        if uri.isEmpty && prefix.isEmpty && node.kind == .element {
            uri = ctx.resolveNamespace(forName: name)?.stringValue ?? ""
        }
        var l = node.localName ?? ""
        if l.isEmpty { l = XMLNode.localName(forName: name) }
        if l.isEmpty { l = name }
        return (uri, l)
    }

    private static func children(_ e: XMLElement) -> [XMLElement] {
        return (e.children ?? []).compactMap { $0.kind == .element ? $0 as? XMLElement : nil }
    }
    private static func isElem(_ e: XMLElement, _ ns: String, _ local: String) -> Bool {
        let (n, l) = nsLocal(e, e)
        return n == ns && l == local
    }
    private static func attr(_ e: XMLElement, _ ns: String, _ local: String) -> String? {
        for a in e.attributes ?? [] {
            let (n, l) = nsLocal(a, e)
            if n == ns && l == local { return a.stringValue ?? "" }
        }
        return nil
    }
    private static func isMetaNs(_ ns: String) -> Bool { return ns == RDF || ns == XMLNS }
    private static func tagName(_ local: String) -> String {
        guard let f = local.first else { return local }
        return String(f).uppercased() + local.dropFirst()
    }
    private static func groupFor(_ ns: String, _ ctx: Context) -> String {
        if let g = groups[ns] { return g }
        var prefix = ctx.prefixes[ns] ?? "unknown"
        if prefix.isEmpty { prefix = "unknown" }
        return "XMP-" + (xlat[prefix] ?? prefix)
    }

    private static func structFrom(_ elem: XMLElement) -> [String: Any] {
        var out: [String: Any] = [:]
        for a in elem.attributes ?? [] {
            let (ns, local) = nsLocal(a, elem)
            if isMetaNs(ns) { continue }
            out[tagName(local)] = a.stringValue ?? ""
        }
        for child in children(elem) {
            let (ns, local) = nsLocal(child, child)
            if ns == RDF && local == "Description" {
                for (k, v) in structFrom(child) { out[k] = v }
            } else {
                out[tagName(local)] = value(child)
            }
        }
        return out
    }
    private static func hasPlainAttrs(_ e: XMLElement) -> Bool {
        for a in e.attributes ?? [] where !isMetaNs(nsLocal(a, e).0) { return true }
        return false
    }
    private static func item(_ li: XMLElement) -> Any {
        if !children(li).isEmpty || hasPlainAttrs(li) || attr(li, RDF, "parseType") == "Resource" || attr(li, RDF, "resource") != nil {
            return value(li)
        }
        return li.stringValue ?? ""
    }
    private static func value(_ elem: XMLElement) -> Any {
        if let res = attr(elem, RDF, "resource") { return res }
        let kids = children(elem)
        if attr(elem, RDF, "parseType") == "Resource" { return structFrom(elem) }
        if let first = kids.first {
            let (ns, local) = nsLocal(first, first)
            if ns == RDF && (local == "Bag" || local == "Seq") {
                return children(first).filter { isElem($0, RDF, "li") }.map { item($0) }
            }
            if ns == RDF && local == "Alt" {
                let items = children(first).filter { isElem($0, RDF, "li") }
                for li in items where attr(li, XMLNS, "lang") == "x-default" { return item(li) }
                return items.first.map { item($0) } ?? ""
            }
            if ns == RDF && local == "Description" { return structFrom(first) }
            return structFrom(elem)
        }
        if hasPlainAttrs(elem) { return structFrom(elem) }
        return elem.stringValue ?? ""
    }
    private static func collectPrefixes(_ e: XMLElement, _ map: inout [String: String]) {
        for n in e.namespaces ?? [] {
            let uri = n.stringValue ?? ""
            if map[uri] == nil { map[uri] = n.name ?? "" }
        }
        for c in children(e) { collectPrefixes(c, &map) }
    }
    private static func findRDF(_ e: XMLElement) -> XMLElement? {
        if isElem(e, RDF, "RDF") { return e }
        for c in children(e) { if let f = findRDF(c) { return f } }
        return nil
    }

    /// The sidecar as an ExifTool-style record, or nil (then ExifTool reads it).
    static func readSidecar(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path), !data.isEmpty else { return nil }
        return parse(data, source: path)
    }

    static func parse(_ data: Data, source: String) -> [String: Any]? {
        guard let doc = try? XMLDocument(data: data, options: []), let root = doc.rootElement() else { return nil }
        let ctx = Context()
        collectPrefixes(root, &ctx.prefixes)
        guard let rdf = findRDF(root) else { return nil }
        var rec: [String: Any] = ["SourceFile": source]
        for desc in children(rdf) where isElem(desc, RDF, "Description") {
            for a in desc.attributes ?? [] {
                let (ns, local) = nsLocal(a, desc)
                if isMetaNs(ns) { continue }
                rec[groupFor(ns, ctx) + ":" + tagName(local)] = a.stringValue ?? ""
            }
            for child in children(desc) {
                let (ns, local) = nsLocal(child, child)
                let key = groupFor(ns, ctx) + ":" + tagName(local)
                rec[key] = value(child)
                // other languages of a lang-alt value, named as ExifTool does ("Description-fr")
                for alt in children(child) where isElem(alt, RDF, "Alt") {
                    for li in children(alt) {
                        if let lang = attr(li, XMLNS, "lang"), !lang.isEmpty, lang != "x-default" { rec[key + "-" + lang] = li.stringValue ?? "" }
                    }
                    break
                }
            }
        }
        return rec
    }
}
