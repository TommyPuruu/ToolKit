import Foundation

/// Minimal, standards-conformant OOXML/EPUB writers built on the internal ZIP writer.
enum OfficeWriters {
    // MARK: PPTX (one picture per slide)

    static func pptx(slides: [Data], aspect: Double, to url: URL) throws {
        let cx = 12_192_000
        let cy = Int(Double(cx) / max(aspect, 0.1))
        var zip = ZipWriter()
        let slideOverrides = slides.indices.map {
            "<Override PartName=\"/ppt/slides/slide\($0 + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slide+xml\"/>"
        }.joined()
        try zip.add(name: "[Content_Types].xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
        <Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/>\
        <Default Extension="jpeg" ContentType="image/jpeg"/>\
        <Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>\
        <Override PartName="/ppt/slideMasters/slideMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/>\
        <Override PartName="/ppt/slideLayouts/slideLayout1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/>\
        <Override PartName="/ppt/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>\
        \(slideOverrides)</Types>
        """.utf8))
        try zip.add(name: "_rels/.rels", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="ppt/presentation.xml"/></Relationships>
        """.utf8))
        let slideIDs = slides.indices.map { "<p:sldId id=\"\(256 + $0)\" r:id=\"rId\($0 + 3)\"/>" }.joined()
        try zip.add(name: "ppt/presentation.xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:presentation xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">\
        <p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst><p:sldIdLst>\(slideIDs)</p:sldIdLst>\
        <p:sldSz cx="\(cx)" cy="\(cy)"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>
        """.utf8))
        let slideRels = slides.indices.map {
            "<Relationship Id=\"rId\($0 + 3)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide\" Target=\"slides/slide\($0 + 1).xml\"/>"
        }.joined()
        try zip.add(name: "ppt/_rels/presentation.xml.rels", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="slideMasters/slideMaster1.xml"/>\
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="theme/theme1.xml"/>\
        \(slideRels)</Relationships>
        """.utf8))
        let emptyTree = """
        <p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>\
        <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr></p:spTree></p:cSld>
        """
        let ns = #"xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main""#
        try zip.add(name: "ppt/slideMasters/slideMaster1.xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:sldMaster \(ns)>\(emptyTree)\
        <p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>\
        <p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst></p:sldMaster>
        """.utf8))
        try zip.add(name: "ppt/slideMasters/_rels/slideMaster1.xml.rels", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>\
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="../theme/theme1.xml"/></Relationships>
        """.utf8))
        try zip.add(name: "ppt/slideLayouts/slideLayout1.xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:sldLayout \(ns) type="blank" preserve="1">\(emptyTree)<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>
        """.utf8))
        try zip.add(name: "ppt/slideLayouts/_rels/slideLayout1.xml.rels", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="../slideMasters/slideMaster1.xml"/></Relationships>
        """.utf8))
        try zip.add(name: "ppt/theme/theme1.xml", data: Data(theme.utf8))
        for (index, image) in slides.enumerated() {
            let n = index + 1
            try zip.add(name: "ppt/media/image\(n).jpeg", data: image, level: nil)
            try zip.add(name: "ppt/slides/slide\(n).xml", data: Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <p:sld \(ns)><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>\
            <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>\
            <p:pic><p:nvPicPr><p:cNvPr id="2" name="Pagina \(n)"/><p:cNvPicPr><a:picLocks noChangeAspect="1"/></p:cNvPicPr><p:nvPr/></p:nvPicPr>\
            <p:blipFill><a:blip r:embed="rId2"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>\
            <p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(cx)" cy="\(cy)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>\
            </p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>
            """.utf8))
            try zip.add(name: "ppt/slides/_rels/slide\(n).xml.rels", data: Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
            <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>\
            <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="../media/image\(n).jpeg"/></Relationships>
            """.utf8))
        }
        try zip.finish().write(to: url, options: .atomic)
    }

    private static let theme: String = {
        func fills(_ n: Int) -> String { String(repeating: "<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>", count: n) }
        let lines = String(repeating: "<a:ln w=\"6350\"><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:ln>", count: 3)
        let effects = String(repeating: "<a:effectStyle><a:effectLst/></a:effectStyle>", count: 3)
        func color(_ name: String, _ hex: String) -> String { "<a:\(name)><a:srgbClr val=\"\(hex)\"/></a:\(name)>" }
        let scheme = color("dk1", "000000") + color("lt1", "FFFFFF") + color("dk2", "1F2937") + color("lt2", "F3F4F6")
            + color("accent1", "0A84FF") + color("accent2", "30D158") + color("accent3", "FF9F0A") + color("accent4", "FF375F")
            + color("accent5", "BF5AF2") + color("accent6", "64D2FF") + color("hlink", "0A84FF") + color("folHlink", "5E5CE6")
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="ToolKit"><a:themeElements>\
        <a:clrScheme name="ToolKit">\(scheme)</a:clrScheme>\
        <a:fontScheme name="ToolKit"><a:majorFont><a:latin typeface="Helvetica Neue"/><a:ea typeface=""/><a:cs typeface=""/></a:majorFont>\
        <a:minorFont><a:latin typeface="Helvetica Neue"/><a:ea typeface=""/><a:cs typeface=""/></a:minorFont></a:fontScheme>\
        <a:fmtScheme name="ToolKit"><a:fillStyleLst>\(fills(3))</a:fillStyleLst><a:lnStyleLst>\(lines)</a:lnStyleLst>\
        <a:effectStyleLst>\(effects)</a:effectStyleLst><a:bgFillStyleLst>\(fills(3))</a:bgFillStyleLst></a:fmtScheme>\
        </a:themeElements></a:theme>
        """
    }()

    // MARK: XLSX (inline strings, numbers detected)

    static func xlsx(sheets: [(name: String, rows: [[String]])], to url: URL) throws {
        var zip = ZipWriter()
        let overrides = sheets.indices.map {
            "<Override PartName=\"/xl/worksheets/sheet\($0 + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
        }.joined()
        try zip.add(name: "[Content_Types].xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/>\
        <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>\(overrides)</Types>
        """.utf8))
        try zip.add(name: "_rels/.rels", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """.utf8))
        let sheetEntries = sheets.enumerated().map { index, sheet in
            let name = String(sheet.name.replacingOccurrences(of: #"[\[\]\*\?/\\:]"#, with: " ", options: .regularExpression).prefix(31))
            return "<sheet name=\"\((name.isEmpty ? "Foglio\(index + 1)" : name).xmlEscaped)\" sheetId=\"\(index + 1)\" r:id=\"rId\(index + 1)\"/>"
        }.joined()
        try zip.add(name: "xl/workbook.xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>\(sheetEntries)</sheets></workbook>
        """.utf8))
        let rels = sheets.indices.map {
            "<Relationship Id=\"rId\($0 + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\($0 + 1).xml\"/>"
        }.joined()
        try zip.add(name: "xl/_rels/workbook.xml.rels", data: Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(rels)</Relationships>
        """.utf8))
        for (index, sheet) in sheets.enumerated() {
            var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>"
            for (r, row) in sheet.rows.enumerated() {
                xml += "<row r=\"\(r + 1)\">"
                for (c, value) in row.enumerated() {
                    let ref = columnName(c) + "\(r + 1)"
                    if !value.isEmpty, Double(value) != nil, !value.hasPrefix("0") || value == "0" || value.hasPrefix("0.") {
                        xml += "<c r=\"\(ref)\"><v>\(value)</v></c>"
                    } else if !value.isEmpty {
                        xml += "<c r=\"\(ref)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(sanitizeXML(value).xmlEscaped)</t></is></c>"
                    }
                }
                xml += "</row>"
            }
            xml += "</sheetData></worksheet>"
            try zip.add(name: "xl/worksheets/sheet\(index + 1).xml", data: Data(xml.utf8))
        }
        try zip.finish().write(to: url, options: .atomic)
    }

    static func columnName(_ index: Int) -> String {
        var n = index + 1, name = ""
        while n > 0 {
            let r = (n - 1) % 26
            name = String(UnicodeScalar(65 + r)!) + name
            n = (n - 1) / 26
        }
        return name
    }

    /// Removes characters that are illegal in XML 1.0.
    static func sanitizeXML(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { $0 == "\t" || $0 == "\n" || $0 == "\r" || $0.value >= 0x20 }))
    }

    // MARK: EPUB 3

    struct EPUBChapter { let title: String; let xhtmlBody: String }

    static func epub(title: String, author: String, language: String, chapters: [EPUBChapter],
                     images: [(name: String, data: Data, mime: String)] = [], kobo: Bool = false, to url: URL) throws {
        var zip = ZipWriter()
        try zip.add(name: "mimetype", data: Data("application/epub+zip".utf8), level: nil)
        try zip.add(name: "META-INF/container.xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">\
        <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """.utf8))
        let id = "urn:uuid:\(UUID().uuidString)"
        var manifest = "<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>"
        var spine = ""
        var navItems = ""
        for (index, chapter) in chapters.enumerated() {
            let file = "chapter\(index + 1).xhtml"
            manifest += "<item id=\"c\(index + 1)\" href=\"\(file)\" media-type=\"application/xhtml+xml\"/>"
            spine += "<itemref idref=\"c\(index + 1)\"/>"
            navItems += "<li><a href=\"\(file)\">\(chapter.title.xmlEscaped)</a></li>"
            var body = chapter.xhtmlBody
            if kobo {
                // Kobo spans let the reader track progress per sentence.
                var counter = 0
                body = body.replacingOccurrences(of: "<p>", with: "<p>").components(separatedBy: "<p>").enumerated().map { i, part in
                    guard i > 0 else { return part }
                    counter += 1
                    return "<p><span class=\"koboSpan\" id=\"kobo.\(counter).1\">" + part.replacingOccurrences(of: "</p>", with: "</span></p>")
                }.joined()
            }
            try zip.add(name: "OEBPS/\(file)", data: Data(xhtml(title: chapter.title, body: body, language: language).utf8))
        }
        for (index, image) in images.enumerated() {
            manifest += "<item id=\"img\(index)\" href=\"images/\(image.name)\" media-type=\"\(image.mime)\"/>"
            try zip.add(name: "OEBPS/images/\(image.name)", data: image.data, level: nil)
        }
        let modified = ISO8601DateFormatter().string(from: Date())
        try zip.add(name: "OEBPS/content.opf", data: Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">\
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="bookid">\(id)</dc:identifier>\
        <dc:title>\(title.xmlEscaped)</dc:title><dc:creator>\(author.xmlEscaped)</dc:creator><dc:language>\(language)</dc:language>\
        <meta property="dcterms:modified">\(modified.prefix(19))Z</meta></metadata>\
        <manifest>\(manifest)</manifest><spine>\(spine)</spine></package>
        """.utf8))
        try zip.add(name: "OEBPS/nav.xhtml", data: Data(xhtml(title: title, body: "<nav epub:type=\"toc\" id=\"toc\"><h1>Indice</h1><ol>\(navItems)</ol></nav>", language: language).utf8))
        try zip.finish().write(to: url, options: .atomic)
    }

    static func xhtml(title: String, body: String, language: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="\(language)" lang="\(language)">
        <head><meta charset="UTF-8"/><title>\(title.xmlEscaped)</title></head>
        <body>\(body)</body></html>
        """
    }
}
