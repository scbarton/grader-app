import Foundation
import CoreGraphics
import PDFKit

enum PDFScaler {
    static let letterSize = CGSize(width: 612, height: 792) // 8.5 × 11 in at 72 dpi

    /// Runs the import passes in order: flatten marked-up pages (which must come first, while
    /// their annotations still exist), bake in page rotation, then scale to letter size.
    static func prepareImportedPDF(at url: URL) {
        rasterizeMarkedUpPagesIfNeeded(url: url)
        fixRotationIfNeeded(url: url)
        scaleToLetterIfNeeded(url: url)
    }

    /// Rewrites `url` in-place, scaling every page to fit letter size.
    /// Pages already within 2 pts of letter on both dimensions are left untouched.
    static func scaleToLetterIfNeeded(url: URL) {
        guard let source = CGPDFDocument(url as CFURL), source.numberOfPages > 0 else { return }
        guard pageNeedsScaling(source) else { return }

        rewrite(url, prefix: "grader_scale") { ctx in
            let letterRect = CGRect(origin: .zero, size: letterSize)
            for i in 1...source.numberOfPages {
                guard let page = source.page(at: i) else { continue }
                var box = letterRect
                ctx.beginPage(mediaBox: &box)

                let srcRect = page.getBoxRect(.mediaBox)
                let (scale, tx, ty) = fitTransform(from: srcRect.size, into: letterSize)

                ctx.saveGState()
                ctx.translateBy(x: tx, y: ty)
                ctx.scaleBy(x: scale, y: scale)
                if srcRect.origin != .zero {
                    ctx.translateBy(x: -srcRect.origin.x, y: -srcRect.origin.y)
                }
                ctx.drawPDFPage(page)
                ctx.restoreGState()
                ctx.endPage()
            }
        }
    }

    /// Rewrites `url` in-place, baking any page rotation into the content and clearing the flag.
    /// Scanners (e.g. Xerox) embed a rotation flag that Preview honors but PDFKit ignores during
    /// annotation placement, causing stamps to land in the wrong position.
    static func fixRotationIfNeeded(url: URL) {
        guard let source = CGPDFDocument(url as CFURL), source.numberOfPages > 0,
              hasRotation(source) else { return }
        rewrite(url, prefix: "grader_rot") { ctx in
            for i in 1...source.numberOfPages {
                guard let page = source.page(at: i) else { continue }
                writePageBakingRotation(page, to: ctx)
            }
        }
    }

    static let rasterDPI: CGFloat = 300

    /// Rewrites `url` in-place, rasterizing marked-up pages to flat `rasterDPI` images:
    ///   • pages with iPad handwriting, baked into the content stream as a transparency-group
    ///     Form XObject or stored as live `/Ink` annotations, and
    ///   • when the file will be redrawn at all (handwriting anywhere, a page to resize or a
    ///     rotation flag), any page carrying other annotations or form fields: typed answers in
    ///     Preview text boxes, highlights, AcroForm values.
    ///
    /// Why: (1) PDFKit flattens ("bakes") our FreeText grading annotations into the page content
    /// stream when it serializes a document containing a vector-ink layer, making comments and
    /// stamps opaque, immovable and undeletable. A rasterized page is a plain image, like a scan,
    /// and never bakes. (2) Every redraw pass here, this one included, goes through CoreGraphics'
    /// `drawPDFPage`, which renders content streams only and silently drops annotations, so a
    /// student's typed answers or handwriting would vanish. Rendering through PDFKit, which draws
    /// annotations, keeps them. Page rotation is baked in here too, since a rewritten page loses
    /// its rotation flag. Pages without markup that need no redraw are left untouched.
    static func rasterizeMarkedUpPagesIfNeeded(url: URL) {
        guard let source = CGPDFDocument(url as CFURL), source.numberOfPages > 0,
              let pdfDoc = PDFDocument(url: url) else { return }
        let pages = Array(1...source.numberOfPages)
        let inkPages = Set(pages.filter { i in
            (pdfDoc.page(at: i - 1).map(pageHasInkAnnotation) ?? false)
                || (source.page(at: i).map(pageHasTransparencyGroupForm) ?? false)
        })
        let willRedraw = !inkPages.isEmpty || pageNeedsScaling(source) || hasRotation(source)
        let annotatedPages = willRedraw
            ? Set(pages.filter { pdfDoc.page(at: $0 - 1).map(pageHasContentAnnotations) ?? false })
            : []
        let toRaster = inkPages.union(annotatedPages)
        guard !toRaster.isEmpty else { return }

        rewrite(url, prefix: "grader_raster") { ctx in
            for i in pages {
                guard let page = source.page(at: i) else { continue }
                if toRaster.contains(i), let pdfPage = pdfDoc.page(at: i - 1) {
                    var box = CGRect(origin: .zero, size: displaySize(of: page))
                    ctx.beginPage(mediaBox: &box)
                    drawPageRasterized(pdfPage, cgPage: page, into: ctx, size: box.size, dpi: rasterDPI)
                    ctx.endPage()
                } else {
                    writePageBakingRotation(page, to: ctx)
                }
            }
        }
    }

    /// Renders `pdfPage` (content + annotations, rotated as displayed) to an offscreen bitmap at
    /// `dpi` and draws it into `ctx` filling a page of `size`. Uses PDFKit's `draw(with:to:)`,
    /// which, unlike CoreGraphics' `drawPDFPage`, renders annotations. Falls back to a vector
    /// copy of `cgPage` if the bitmap can't be created.
    private static func drawPageRasterized(_ pdfPage: PDFPage, cgPage: CGPDFPage, into ctx: CGContext, size: CGSize, dpi: CGFloat) {
        let scale = dpi / 72.0
        let pxW = Int((size.width * scale).rounded()), pxH = Int((size.height * scale).rounded())
        let cs = CGColorSpaceCreateDeviceRGB()
        guard pxW > 0, pxH > 0,
              let bmp = CGContext(data: nil, width: pxW, height: pxH, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            drawBakingRotation(cgPage, into: ctx)  // fall back to a vector copy on failure
            return
        }
        bmp.setFillColor(CGColor(gray: 1, alpha: 1))
        bmp.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        bmp.saveGState()
        bmp.scaleBy(x: scale, y: scale)
        // draw(with:to:) applies the page's rotation and media box origin itself (checked for
        // 0/90/180/270° and offset boxes); adding transform(_:for:) would rotate twice.
        pdfPage.draw(with: .mediaBox, to: bmp)   // annotation-aware (content + ink + form values)
        bmp.restoreGState()
        guard let img = bmp.makeImage() else { drawBakingRotation(cgPage, into: ctx); return }
        ctx.draw(img, in: CGRect(origin: .zero, size: size))
    }

    /// Writes `page` as a new page whose box is the page as displayed, with any rotation flag
    /// baked into the content.
    private static func writePageBakingRotation(_ page: CGPDFPage, to ctx: CGContext) {
        var pageRect = CGRect(origin: .zero, size: displaySize(of: page))
        ctx.beginPage(mediaBox: &pageRect)
        drawBakingRotation(page, into: ctx)
        ctx.endPage()
    }

    private static func drawBakingRotation(_ page: CGPDFPage, into ctx: CGContext) {
        let srcBox = page.getBoxRect(.mediaBox)
        ctx.saveGState()
        switch page.rotationAngle {  // degrees CW (CGPDFPage convention)
        case 90:   // CGPDFPage CW 90° = CCW 270° display
            ctx.translateBy(x: 0, y: srcBox.width)
            ctx.rotate(by: -CGFloat.pi / 2)
        case 180:
            ctx.translateBy(x: srcBox.width, y: srcBox.height)
            ctx.rotate(by: CGFloat.pi)
        case 270:  // CGPDFPage CW 270° = CCW 90° display
            ctx.translateBy(x: srcBox.height, y: 0)
            ctx.rotate(by: CGFloat.pi / 2)
        default:
            break
        }
        if srcBox.origin != .zero {
            ctx.translateBy(x: -srcBox.origin.x, y: -srcBox.origin.y)
        }
        ctx.drawPDFPage(page)
        ctx.restoreGState()
    }

    /// Media box size as displayed (width and height swapped for 90° and 270° rotations).
    private static func displaySize(of page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.mediaBox)
        let r = page.rotationAngle
        return (r == 90 || r == 270) ? CGSize(width: box.height, height: box.width) : box.size
    }

    private static func hasRotation(_ doc: CGPDFDocument) -> Bool {
        (1...doc.numberOfPages).contains { doc.page(at: $0).map { $0.rotationAngle != 0 } ?? false }
    }

    /// Draws a new PDF to a temporary file with `body`, then replaces `url` with it. The temp
    /// directory is always writable in the sandbox, and the sandbox allows replacing the file.
    private static func rewrite(_ url: URL, prefix: String, body: (CGContext) -> Void) {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)_\(UUID().uuidString).pdf")
        guard let ctx = CGContext(tempURL as CFURL, mediaBox: nil, nil) else { return }
        body(ctx)
        ctx.closePDF()
        do {
            try FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: tempURL, to: url)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
        }
    }

    /// True if the page carries handwriting stored as /Ink annotations.
    private static func pageHasInkAnnotation(_ page: PDFPage) -> Bool {
        page.annotations.contains { $0.type == "Ink" }
    }

    /// True if the page has annotations or form fields that a redraw would lose. Links and
    /// pop-up notes are not content.
    private static func pageHasContentAnnotations(_ page: PDFPage) -> Bool {
        page.annotations.contains { !["Link", "Popup"].contains($0.type ?? "") }
    }

    /// True if any XObject in the page's resources (recursively) is a Form with a
    /// transparency group — the signature of iPad handwriting-ink layers.
    private static func pageHasTransparencyGroupForm(_ page: CGPDFPage) -> Bool {
        guard let dict = page.dictionary else { return false }
        var resources: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dict, "Resources", &resources), let resources else { return false }
        return dictionaryHasTransparencyGroupForm(resources, depth: 0)
    }

    private static func dictionaryHasTransparencyGroupForm(_ resources: CGPDFDictionaryRef, depth: Int) -> Bool {
        guard depth < 6 else { return false }
        var xobjects: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects else { return false }
        var found = false
        CGPDFDictionaryApplyBlock(xobjects, { _, value, _ in
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(value, .stream, &stream), let stream,
                  let sdict = CGPDFStreamGetDictionary(stream) else { return true }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(sdict, "Subtype", &subtype), let subtype,
                  String(cString: subtype) == "Form" else { return true }
            // Direct transparency group?
            var group: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(sdict, "Group", &group), let group {
                var s: UnsafePointer<CChar>?
                if CGPDFDictionaryGetName(group, "S", &s), let s, String(cString: s) == "Transparency" {
                    found = true
                    return false  // stop iterating
                }
            }
            // Otherwise recurse into the form's own resources
            var fres: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(sdict, "Resources", &fres), let fres,
               dictionaryHasTransparencyGroupForm(fres, depth: depth + 1) {
                found = true
                return false
            }
            return true
        }, nil)
        return found
    }

    private static func pageNeedsScaling(_ doc: CGPDFDocument) -> Bool {
        let tol: CGFloat = 2
        for i in 1...doc.numberOfPages {
            guard let page = doc.page(at: i) else { continue }
            let r = page.getBoxRect(.mediaBox)
            if abs(r.width - letterSize.width) > tol || abs(r.height - letterSize.height) > tol {
                return true
            }
        }
        return false
    }

    private static func fitTransform(from src: CGSize, into dst: CGSize) -> (CGFloat, CGFloat, CGFloat) {
        let scale = min(dst.width / src.width, dst.height / src.height)
        let tx = (dst.width  - src.width  * scale) / 2
        let ty = (dst.height - src.height * scale) / 2
        return (scale, tx, ty)
    }
}
