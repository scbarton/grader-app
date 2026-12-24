import PDFKit
import SwiftUI
#if canImport(AppKit)
import AppKit
typealias PlatformColor = NSColor
typealias PlatformFont = NSFont
#else
import UIKit
typealias PlatformColor = UIColor
typealias PlatformFont = UIFont
#endif

// MARK: - Colors

/// Every color the app draws annotations and their editors with.
enum GraderPalette {
    /// Grade stamp and summary background (pale yellow); stamps at 50% opacity
    static func gradeFill(alpha: CGFloat = 0.5) -> PlatformColor {
        PlatformColor(red: 1.0, green: 251/255, blue: 179/255, alpha: alpha)
    }
    static let gradeText    = PlatformColor(red: 0, green: 0.40, blue: 0.12, alpha: 1)    // dark green
    static let commentFill  = PlatformColor(red: 0.95, green: 0.92, blue: 1.0, alpha: 0.5)  // lavender
    static let commentText  = PlatformColor(red: 0.45, green: 0, blue: 0.6, alpha: 1)       // purple
    static let editorFill   = PlatformColor(red: 0.95, green: 0.92, blue: 1.0, alpha: 0.85)
    static let editorBorder = PlatformColor(red: 0.45, green: 0, blue: 0.6, alpha: 0.5)
    static let ink          = PlatformColor(red: 0.55, green: 0.15, blue: 0.75, alpha: 1)   // violet
    static let handles      = PlatformColor(red: 0.55, green: 0.15, blue: 0.75, alpha: 0.9)
    /// Full opacity: the PDF highlight blend mode supplies the translucency when drawn
    static let highlight          = PlatformColor(red: 1, green: 0.85, blue: 0, alpha: 1)
    static let highlightDragFill  = PlatformColor(red: 1, green: 0.85, blue: 0, alpha: 0.35)
    static let highlightDragEdge  = PlatformColor(red: 1, green: 0.75, blue: 0, alpha: 0.8)
    static let selectionTint      = PlatformColor.systemBlue.withAlphaComponent(0.25)
}

extension Color {
    init(platform color: PlatformColor) {
        #if canImport(AppKit)
        self.init(nsColor: color)
        #else
        self.init(uiColor: color)
        #endif
    }
}

// MARK: - Text size and box sizing

/// Text size and FreeText box sizing shared by comments, grade stamps, and the grade summary.
enum AnnotationStyle {
    static let fontSizeKey = "annotationFontSize"
    static let defaultFontSize: CGFloat = 10
    /// Width of a new comment box, and the narrowest the inline editor gets
    static let commentWidth: CGFloat = 200

    /// Settings → Annotations → Font size (points)
    static var fontSize: CGFloat {
        let v = UserDefaults.standard.double(forKey: fontSizeKey)
        return v > 0 ? min(max(CGFloat(v), 6), 24) : defaultFontSize
    }

    static var font: PlatformFont {
        PlatformFont(name: "Helvetica", size: fontSize) ?? .systemFont(ofSize: fontSize)
    }

    static let emojiFont = PlatformFont(name: "Helvetica", size: 12) ?? .systemFont(ofSize: 12)

    /// Height of a FreeText box that fits `text` wrapped to `width` at the current font size.
    /// Matches PDFKit's own layout: 2pt inset and baselines `pointSize + 1` apart (AppKit's
    /// measured line height is taller, which left blank space at the bottom of long boxes).
    static func boxHeight(for text: String, width: CGFloat) -> CGFloat {
        let font = self.font
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: max(width - 6, 10), height: 100_000),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        )
        let lines = max(1, (measured.height / lineHeight(of: font)).rounded())
        return ceil(lines * (font.pointSize + 1) + 6)
    }

    /// Height of a comment box for `text`, never shorter than `minCommentHeight`.
    static func commentHeight(for text: String, width: CGFloat = commentWidth) -> CGFloat {
        max(minCommentHeight, boxHeight(for: text, width: width))
    }

    /// The line height `boundingRect` uses for `font`, to count wrapped lines.
    private static func lineHeight(of font: PlatformFont) -> CGFloat {
        #if canImport(AppKit)
        NSLayoutManager().defaultLineHeight(for: font)
        #else
        font.lineHeight
        #endif
    }

    /// Grade stamp ("P1D" over "5 / 10"): 60×36 at 10pt, scaled with the font
    static func gradeStampSize(rotated: Bool) -> CGSize {
        let w = 6 * fontSize, h = 3.6 * fontSize
        return rotated ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// Grade summary box that fits `text`, kept wide enough for its longest lines
    static func summarySize(for text: String) -> CGSize {
        let width = max(160, 16 * fontSize)
        return CGSize(width: width, height: boxHeight(for: text, width: width))
    }

    /// Minimum comment height (30pt at 10pt)
    static var minCommentHeight: CGFloat { 3 * fontSize }

    /// Smallest box a comment can be resized to (40×16 at 10pt)
    static var minCommentSize: CGSize { CGSize(width: 4 * fontSize, height: 1.6 * fontSize) }

    static func noBorder() -> PDFBorder {
        let border = PDFBorder()
        border.lineWidth = 0
        return border
    }
}

// MARK: - Annotation kinds

/// What an annotation is to Grader. Grader's own annotations are tagged through `userName`
/// (the PDF /T entry), which survives saving and reloading.
enum AnnotationKind: Equatable {
    case gradeStamp(rubricItemID: UUID)
    case summary
    case translucentSummary
    case emoji
    /// A text comment: an untagged FreeText annotation
    case comment
    /// Anything else: highlights, ink, student annotations that aren't FreeText
    case other

    static let graderPrefix          = "grader."
    static let gradeStampPrefix      = "grader.grade."
    static let summaryTag            = "grader.summary"
    static let translucentSummaryTag = "grader.summary.translucent"
    static let emojiTag              = "grader.emoji"

    static func gradeStampTag(for itemID: UUID) -> String { gradeStampPrefix + itemID.uuidString }

    var isSummary: Bool { self == .summary || self == .translucentSummary }

    var isGradeStamp: Bool {
        if case .gradeStamp = self { return true }
        return false
    }
}

extension PDFAnnotation {
    var isFreeText: Bool { type?.hasSuffix("FreeText") == true }

    var kind: AnnotationKind {
        switch userName {
        case AnnotationKind.emojiTag?:              return .emoji
        case AnnotationKind.summaryTag?:            return .summary
        case AnnotationKind.translucentSummaryTag?: return .translucentSummary
        case let name? where name.hasPrefix(AnnotationKind.gradeStampPrefix):
            let id = UUID(uuidString: String(name.dropFirst(AnnotationKind.gradeStampPrefix.count)))
            return id.map { .gradeStamp(rubricItemID: $0) } ?? .other
        case let name? where name.hasPrefix(AnnotationKind.graderPrefix):
            return .other
        default:
            return isFreeText && font != nil ? .comment : .other
        }
    }
}

// MARK: - PDFKit helpers

extension PDFPage {
    /// True for pages turned 90° or 270°, where the stamp's width and height swap.
    var isQuarterTurned: Bool {
        let r = ((rotation % 360) + 360) % 360
        return r == 90 || r == 270
    }

    /// Shifts `rect` so it lies inside the page's visible (crop) box; a rect larger than the
    /// page is pinned to the left/bottom edge. Keeps comments and their handles on the page.
    func clampToPage(_ rect: CGRect) -> CGRect {
        let box = bounds(for: .cropBox)
        var r = rect.standardized
        r.origin.x = r.width  >= box.width  ? box.minX : min(max(r.minX, box.minX), box.maxX - r.width)
        r.origin.y = r.height >= box.height ? box.minY : min(max(r.minY, box.minY), box.maxY - r.height)
        return r
    }

    func clampPointToPage(_ p: CGPoint) -> CGPoint {
        let box = bounds(for: .cropBox)
        return CGPoint(x: min(max(p.x, box.minX), box.maxX), y: min(max(p.y, box.minY), box.maxY))
    }

    /// Moves or resizes an annotation on this page. Removing and re-adding it makes PDFKit
    /// redraw at the new bounds; setting bounds alone leaves a ghost of file-loaded annotations.
    func setBounds(_ rect: CGRect, of annotation: PDFAnnotation) {
        removeAnnotation(annotation)
        annotation.bounds = rect
        addAnnotation(annotation)
    }
}

extension PDFDocument {
    /// Every annotation with its page, in page order.
    var allAnnotations: [(page: PDFPage, annotation: PDFAnnotation)] {
        (0..<pageCount).compactMap { page(at: $0) }.flatMap { page in
            page.annotations.map { (page, $0) }
        }
    }

    func annotations(ofKind kind: AnnotationKind) -> [(page: PDFPage, annotation: PDFAnnotation)] {
        allAnnotations.filter { $0.annotation.kind == kind }
    }
}
