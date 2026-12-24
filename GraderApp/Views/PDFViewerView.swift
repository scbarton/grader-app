import SwiftUI
import PDFKit
import AppKit
import os

// MARK: - Annotation tool model

enum AnnotationTool: Equatable, Hashable {
    case pointer
    case text
    case highlight
    case ink
    case delete
    case grade
    case stamp(StampType)

    enum StampType: CaseIterable, Hashable {
        case correct, incorrect, partial, question

        var symbol: String {
            switch self {
            case .correct:   "✅"
            case .incorrect: "❌"
            case .partial:   "🆗"
            case .question:  "❓"
            }
        }

        var action: ShortcutAction {
            switch self {
            case .correct:   .correct
            case .incorrect: .incorrect
            case .partial:   .partial
            case .question:  .question
            }
        }

        /// "Correct (V)", with the key currently bound in Settings
        var label: String { "\(action.title) (\(ShortcutSettings.shared.key(for: action).uppercased()))" }
    }
}

// MARK: - SwiftUI wrapper

struct PDFViewerView: NSViewRepresentable {
    let student: Student
    let assignment: Assignment
    let bundleURL: URL
    @Binding var tool: AnnotationTool
    var targetedRubricItem: RubricItem?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AnnotatingPDFView {
        let view = AnnotatingPDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysAsBook = false
        view.annotationDelegate = context.coordinator
        view.autoresizingMask = [.width, .height]
        context.coordinator.pdfView = view

        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.movePageUp), name: .movePageUp, object: nil)
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.movePageDown), name: .movePageDown, object: nil)
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.rotatePage), name: .rotatePage, object: nil)

        // Cmd+Space focuses the PDF view from anywhere (score panel, sidebar, etc.)
        context.coordinator.focusMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if mods == .command, event.keyCode == 49 {  // 49 = Space
                view?.window?.makeFirstResponder(view)
                return nil  // consume event
            }
            return event
        }
        return view
    }

    static func dismantleNSView(_ nsView: AnnotatingPDFView, coordinator: Coordinator) {
        if let monitor = coordinator.focusMonitor {
            NSEvent.removeMonitor(monitor)
            coordinator.focusMonitor = nil
        }
    }

    func updateNSView(_ pdfView: AnnotatingPDFView, context: Context) {
        if pdfView.currentTool != tool {
            pdfView.selectAnnotation(nil)
            // Return focus to PDF view after toolbar button clicks so key shortcuts keep working
            DispatchQueue.main.async { pdfView.window?.makeFirstResponder(pdfView) }
        }
        pdfView.currentTool = tool
        context.coordinator.toolBinding = _tool
        context.coordinator.student = student
        context.coordinator.assignment = assignment
        context.coordinator.rubricItems = assignment.sortedRubricItems

        // Scroll to grade stamp when targeted problem changes
        let oldTargetID = context.coordinator.targetedRubricItem?.id
        context.coordinator.targetedRubricItem = targetedRubricItem
        if targetedRubricItem?.id != oldTargetID, let item = targetedRubricItem {
            context.coordinator.scrollToGradeStamp(for: item)
        }

        let url: URL? = student.pdfRelativePath.isEmpty
            ? nil
            : bundleURL.appendingPathComponent(student.pdfRelativePath)

        let newSnapshot = Coordinator.gradeSnapshot(rubric: context.coordinator.rubricItems, student: student)

        if url != context.coordinator.documentURL {
            // Student changed: clear selection (avoids touching a stale annotation's color
            // in savePDF), save the current PDF, then load the new one.
            pdfView.selectAnnotation(nil)
            context.coordinator.savePDF()
            // Undo actions capture the previous student's document and scores; drop them so
            // Cmd+Z can't change a PDF that is no longer on screen.
            pdfView.undoManager?.removeAllActions(withTarget: context.coordinator)
            pdfView.undoManager?.removeAllActions(withTarget: pdfView)
            context.coordinator.scoreSnapshot = newSnapshot
            context.coordinator.documentURL = url
            pdfView.document = url.flatMap { PDFDocument(url: $0) }
            if url != nil {
                pdfView.autoScales = true
                DispatchQueue.main.async {
                    pdfView.autoScales = false
                    // Turning autoScales back off applies the fitted scale but does NOT relay out
                    // the document view. Without this the page frames stay stale and
                    // page(for:nearest:) returns nil for every click — annotation tools go dead
                    // until the next swap happens to relayout. Rapid successive swaps make it
                    // likely, since these async blocks can run after a newer document is installed.
                    pdfView.layoutDocumentView()
                    DispatchQueue.main.async {
                        context.coordinator.ensureQuizStamps()
                        context.coordinator.refreshAnnotationColors()
                        // Stamps and summary may predate a rubric rename or a changed max
                        context.coordinator.refreshGradeAnnotations(createSummary: false)
                        context.coordinator.scrollToRelevantStamp()
                        pdfView.scheduleSharpen()
                    }
                }
            }
            DispatchQueue.main.async { pdfView.window?.makeFirstResponder(pdfView) }
        } else if newSnapshot != context.coordinator.scoreSnapshot {
            // Same student: a score, problem name or max changed.
            context.coordinator.scoreSnapshot = newSnapshot
            if context.coordinator.pdfView?.document != nil {
                context.coordinator.refreshGradeAnnotations()
            }
        }
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, AnnotationDelegate {
        weak var pdfView: AnnotatingPDFView?
        /// The file the displayed document is saved to (nil when the student has no PDF)
        var documentURL: URL?
        var toolBinding: Binding<AnnotationTool>?
        var student: Student?
        var assignment: Assignment?
        var rubricItems: [RubricItem] = []
        var targetedRubricItem: RubricItem?
        var scoreSnapshot: [String] = []
        var focusMonitor: Any?
        /// Files whose save failure was already reported, so a failing disk doesn't alert on every edit
        private var reportedSaveFailures = Set<URL>()

        /// Everything the stamps and summary show: each problem's name, max and score, in order.
        static func gradeSnapshot(rubric: [RubricItem], student: Student) -> [String] {
            rubric.map { item in
                "\(item.id)|\(item.name)|\(item.maxPoints)|\(student.score(for: item)?.points.map { "\($0)" } ?? "-")"
            }
        }

        // Keyboard grade input state
        private var gradeInputBuffer = ""
        private var gradeInputItemID: UUID? = nil
        private var gradeInputStudentID: UUID? = nil
        private var gradeInputLastKey: Date = .distantPast
        /// A pause longer than this starts a new score instead of appending digits
        private static let gradeInputPause: TimeInterval = 0.75

        // Re-style the open PDF when Settings → Annotations → Font size changes
        private var fontSizeObserver: NSObjectProtocol?
        private var appliedFontSize = AnnotationStyle.fontSize

        override init() {
            super.init()
            fontSizeObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.fontSizeSettingChanged() }
            }
        }

        deinit {
            if let fontSizeObserver { NotificationCenter.default.removeObserver(fontSizeObserver) }
        }

        private func fontSizeSettingChanged() {
            let size = AnnotationStyle.fontSize
            guard size != appliedFontSize else { return }
            appliedFontSize = size
            guard pdfView?.document != nil else { return }
            refreshAnnotationColors()
            savePDF()
        }

        func pdfView(_ view: AnnotatingPDFView, didClickAt point: CGPoint, on page: PDFPage, tool: AnnotationTool) {
            switch tool {
            case .text:         showTextAnnotation(page: page, at: point)
            case .stamp(let t): addStamp(type: t, page: page, at: point)
            default: break
            }
        }

        func pdfViewDidModify(_ view: AnnotatingPDFView) { savePDF() }

        func pdfViewDidRequestTool(_ tool: AnnotationTool) {
            DispatchQueue.main.async { [weak self] in
                self?.toolBinding?.wrappedValue = tool
            }
        }

        // Called by toolbar buttons (page-management bank)
        @objc func movePageUp()   { pdfView?.moveCurrentPage(by: -1) }
        @objc func movePageDown() { pdfView?.moveCurrentPage(by: 1) }
        @objc func rotatePage()   { pdfView?.rotateCurrentPage() }

        func pdfViewDidDrawHighlight(bounds: CGRect, on page: PDFPage) {
            let ann = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
            ann.color = GraderPalette.highlight
            addAnnotationWithUndo(ann, to: page)
        }

        // Freehand handwriting (Z). `points` are in page coordinates. Stored as a PDF /Ink
        // annotation: bounds = padded stroke bbox, path added relative to bounds origin.
        static let inkLineWidth: CGFloat = 1.5

        func pdfViewDidDrawInk(points: [CGPoint], on page: PDFPage) {
            guard points.count >= 2 else { return }
            let path = NSBezierPath()
            path.move(to: points[0])
            for pt in points.dropFirst() { path.line(to: pt) }
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.lineWidth = Self.inkLineWidth

            let pad = Self.inkLineWidth + 2
            let bbox = path.bounds.insetBy(dx: -pad, dy: -pad)
            let ann = PDFAnnotation(bounds: bbox, forType: .ink, withProperties: nil)
            ann.color = GraderPalette.ink
            let border = PDFBorder()
            border.lineWidth = Self.inkLineWidth
            ann.border = border
            // PDFKit interprets the added path relative to the annotation's bounds origin.
            let local = path.copy() as! NSBezierPath
            local.transform(using: AffineTransform(translationByX: -bbox.origin.x, byY: -bbox.origin.y))
            ann.add(local)
            addAnnotationWithUndo(ann, to: page)
        }

        func removeAnnotationWithUndo(_ annotation: PDFAnnotation) {
            guard let page = annotation.page else { return }
            page.removeAnnotation(annotation)
            pdfView?.undoManager?.registerUndo(withTarget: self) { coord in
                coord.addAnnotationWithUndo(annotation, to: page)
            }
            pdfView?.undoManager?.setActionName("Delete Annotation")
            savePDF()
        }

        private func addAnnotationWithUndo(_ annotation: PDFAnnotation, to page: PDFPage) {
            page.addAnnotation(annotation)
            pdfView?.undoManager?.registerUndo(withTarget: self) { coord in
                coord.removeAnnotationWithUndo(annotation)
            }
            pdfView?.undoManager?.setActionName("Add Annotation")
            savePDF()
        }

        private func showTextAnnotation(page: PDFPage, at point: CGPoint) {
            pdfView?.showInlineComment(at: point, on: page) { [weak self] text in
                guard let self else { return }
                let width = AnnotationStyle.commentWidth
                let textExtent = AnnotationStyle.commentHeight(for: text, width: width)
                let (w, h) = page.isQuarterTurned ? (textExtent, width) : (width, textExtent)
                let bounds = page.clampToPage(CGRect(x: point.x, y: point.y - h / 2, width: w, height: h))
                let annotation = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
                annotation.contents = text
                Self.applyStyle(to: annotation)
                self.addAnnotationWithUndo(annotation, to: page)
            }
        }

        private func addStamp(type: AnnotationTool.StampType, page: PDFPage, at point: CGPoint) {
            let size: CGFloat = 24
            let bounds = CGRect(x: point.x, y: point.y - size / 2, width: size, height: size)
            let annotation = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
            annotation.contents = type.symbol
            annotation.alignment = .center
            annotation.userName = AnnotationKind.emojiTag
            Self.applyStyle(to: annotation)
            addAnnotationWithUndo(annotation, to: page)
        }

        // MARK: - Grade stamping

        func pdfViewHandleGradeClick(at point: CGPoint, on page: PDFPage) {
            guard let item = targetedRubricItem else { return }  // no-op if nothing targeted
            placeGradeStamp(for: item, at: point, on: page)
        }

        /// Rewrites every grade stamp and the summary from the current rubric and scores.
        /// `createSummary: false` (on load) only updates a summary that already exists, so just
        /// viewing an ungraded student doesn't add one.
        func refreshGradeAnnotations(createSummary: Bool = true) {
            guard let doc = pdfView?.document, let student else { return }
            ensureQuizStamps()
            var didUpdate = false
            for item in rubricItems {
                let newText = GradeText.stamp(item: item, points: student.score(for: item)?.points)
                for (_, ann) in doc.annotations(ofKind: .gradeStamp(rubricItemID: item.id)) where ann.contents != newText {
                    ann.contents = newText
                    ann.color = GraderPalette.gradeFill()
                    didUpdate = true
                }
            }
            if updateSummary(create: createSummary) { didUpdate = true }
            if didUpdate { savePDF() }
        }

        /// Style for each kind of FreeText annotation Grader makes. Also re-applied on load:
        ///
        /// A PDF annotation's color entry (/C) is RGB-only and cannot store alpha, so a
        /// translucent annotation reloads with an opaque color and PDFKit then regenerates an
        /// opaque appearance: comments and grade stamps lose their transparency and emoji gain
        /// a background after a round-trip. Re-assigning `ann.color = ann.color` does NOT help
        /// (it re-reads the already-opaque value); the intended color must be set explicitly.
        /// Since macOS 27, PDFKit also drops /DA on load: every FreeText reloads as black
        /// Helvetica 12 with a 1pt border, and the appearance regenerated by touching .color
        /// bakes that in. So font, fontColor and border are reasserted alongside color.
        ///
        /// This marks the annotation dirty (forcing appearance regeneration on the next save).
        /// That is safe from the "baking" bug because iPad handwriting-ink pages are rasterized
        /// at import (see PDFScaler.rasterizeMarkedUpPagesIfNeeded).
        static func applyStyle(to ann: PDFAnnotation) {
            switch ann.kind {
            case .emoji:
                ann.color = .clear
                ann.font = AnnotationStyle.emojiFont
            case .summary, .translucentSummary:
                ann.color = GraderPalette.gradeFill(alpha: ann.kind == .summary ? 1 : 0.5)
                ann.font = AnnotationStyle.font
                ann.fontColor = GraderPalette.gradeText
            case .gradeStamp:
                ann.color = GraderPalette.gradeFill()
                ann.font = AnnotationStyle.font
                ann.fontColor = GraderPalette.gradeText
            case .comment, .other:
                ann.color = GraderPalette.commentFill
                ann.font = AnnotationStyle.font
                ann.fontColor = GraderPalette.commentText
            }
            ann.border = AnnotationStyle.noBorder()
        }

        /// On load (and when the font size setting changes): restyle every FreeText
        /// annotation and fit its box to the current font size.
        func refreshAnnotationColors() {
            guard let doc = pdfView?.document else { return }
            for (page, ann) in doc.allAnnotations {
                if ann.isReadOnly { ann.isReadOnly = false }
                // Only FreeText annotations (comments, grade stamps, summary, emoji) carry a
                // background color that loses alpha; highlights use a blend mode and are left alone.
                guard ann.isFreeText else { continue }
                Self.applyStyle(to: ann)
                fitToFontSize(ann, on: page)
            }
        }

        /// Sizes a FreeText box for the current annotation font size (macOS 27 drops the saved
        /// size on load, so the setting decides) and pulls boxes saved partly off the page back on,
        /// so their handles can be reached.
        private func fitToFontSize(_ ann: PDFAnnotation, on page: PDFPage) {
            let b = ann.bounds.standardized
            var fitted = b
            switch ann.kind {
            case .emoji:
                return
            case .summary, .translucentSummary:
                // Generated: always fit the text, anchored at the top-right corner
                let size = AnnotationStyle.summarySize(for: ann.contents ?? "")
                fitted = CGRect(x: b.maxX - size.width, y: b.maxY - size.height, width: size.width, height: size.height)
            case .gradeStamp:
                let size = AnnotationStyle.gradeStampSize(rotated: page.isQuarterTurned)
                fitted = CGRect(x: b.minX, y: b.midY - size.height / 2, width: size.width, height: size.height)
            case .comment, .other:
                // Comment: grow to fit its text, but never shrink a box the grader sized by hand
                guard page.rotation % 180 == 0 else { break }
                let needed = AnnotationStyle.commentHeight(for: ann.contents ?? "", width: b.width)
                if needed > b.height + 0.5 {
                    fitted = CGRect(x: b.minX, y: b.midY - needed / 2, width: b.width, height: needed)
                }
            }
            fitted = page.clampToPage(fitted)
            guard abs(fitted.minX - b.minX) > 0.5 || abs(fitted.minY - b.minY) > 0.5 ||
                  abs(fitted.width - b.width) > 0.5 || abs(fitted.height - b.height) > 0.5 else { return }
            page.setBounds(fitted, of: ann)
        }

        // TODO: moving a quiz grade stamp with the pointer tool doesn't update the stored
        // position or propagate to other students; re-placing with the grade tool is the fix.

        // Scroll so the annotation is visible with ~2 cm of space above it.
        private func scrollAbove(_ ann: PDFAnnotation, on page: PDFPage) {
            let abovePts: CGFloat = 57  // ~2 cm in PDF points
            let y = min(ann.bounds.maxY + abovePts, page.bounds(for: .mediaBox).maxY)
            pdfView?.go(to: PDFDestination(page: page, at: CGPoint(x: ann.bounds.midX, y: y)))
        }

        func scrollToGradeStamp(for item: RubricItem) {
            guard let doc = pdfView?.document,
                  let (page, ann) = doc.annotations(ofKind: .gradeStamp(rubricItemID: item.id)).first else { return }
            scrollAbove(ann, on: page)
        }

        func scrollToRelevantStamp() {
            guard let doc = pdfView?.document else { return }
            // The targeted problem's stamp first; otherwise the last stamp in page order
            // (grading proceeds top to bottom)
            let stamps = doc.allAnnotations.filter { $0.annotation.kind.isGradeStamp }
            let target = targetedRubricItem.flatMap { item in
                stamps.first { $0.annotation.kind == .gradeStamp(rubricItemID: item.id) }
            }
            if let (page, ann) = target ?? stamps.last { scrollAbove(ann, on: page) }
        }

        private func placeGradeStamp(for item: RubricItem, at point: CGPoint, on page: PDFPage) {
            guard let doc = pdfView?.document else { return }

            // Collect and remove any existing stamp for this problem (saved for undo)
            let previousStamps = doc.annotations(ofKind: .gradeStamp(rubricItemID: item.id))
            for (p, ann) in previousStamps { p.removeAnnotation(ann) }

            // Quiz: save canonical stamp position; capture previous for undo
            let prevPageIndex = item.stampPageIndex
            let prevX = item.stampX
            let prevY = item.stampY
            if assignment?.category == .quiz {
                item.stampPageIndex = doc.index(for: page)
                item.stampX = Double(point.x)
                item.stampY = Double(point.y)
            }

            let ann = makeGradeStamp(for: item, at: point, on: page)
            page.addAnnotation(ann)

            pdfView?.undoManager?.registerUndo(withTarget: self) { coord in
                page.removeAnnotation(ann)
                for (oldPage, oldAnn) in previousStamps {
                    oldPage.addAnnotation(oldAnn)
                }
                if coord.assignment?.category == .quiz {
                    item.stampPageIndex = prevPageIndex
                    item.stampX = prevX
                    item.stampY = prevY
                }
                coord.updateSummary()
                coord.savePDF()
            }
            pdfView?.undoManager?.setActionName("Place Grade Stamp")

            updateSummary()
            savePDF()
        }

        func ensureQuizStamps() {
            guard assignment?.category == .quiz,
                  let doc = pdfView?.document else { return }
            var didPlace = false
            for item in rubricItems {
                guard let pageIndex = item.stampPageIndex,
                      let x = item.stampX,
                      let y = item.stampY,
                      let page = doc.page(at: pageIndex),
                      doc.annotations(ofKind: .gradeStamp(rubricItemID: item.id)).isEmpty else { continue }
                page.addAnnotation(makeGradeStamp(for: item, at: CGPoint(x: x, y: y), on: page))
                didPlace = true
            }
            if didPlace { savePDF() }
        }

        /// A grade stamp for `item` whose left edge is at `point`, vertically centered on it.
        /// On 90°/270° rotated pages the PDF axes are swapped, so width and height swap too and
        /// the stamp still appears wide and short.
        private func makeGradeStamp(for item: RubricItem, at point: CGPoint, on page: PDFPage) -> PDFAnnotation {
            let size = AnnotationStyle.gradeStampSize(rotated: page.isQuarterTurned)
            let bounds = CGRect(x: point.x, y: point.y - size.height / 2, width: size.width, height: size.height)
            let ann = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
            ann.contents = GradeText.stamp(item: item, points: student?.score(for: item)?.points)
            ann.userName = AnnotationKind.gradeStampTag(for: item.id)
            Self.applyStyle(to: ann)
            return ann
        }

        /// Writes the grade summary on page 1: updates it in place (keeping its top-right corner
        /// and the grader's choice of transparency), removes any duplicates, and creates it if
        /// `create` is set and there is none. Returns true if anything changed.
        @discardableResult
        private func updateSummary(create: Bool = true) -> Bool {
            guard let doc = pdfView?.document,
                  let page1 = doc.page(at: 0),
                  let student,
                  !rubricItems.isEmpty else { return false }

            let newText = GradeText.summary(rubric: rubricItems, student: student)
            let size = AnnotationStyle.summarySize(for: newText)

            let summaries = doc.allAnnotations.filter { $0.annotation.kind.isSummary }
            if let (page, existing) = summaries.first {
                // Undo can bring back a deleted summary after a new one was made; keep one.
                var changed = false
                for (p, extra) in summaries.dropFirst() { p.removeAnnotation(extra); changed = true }
                // Keep the top-right corner where it is and fit the box to the text
                let old = existing.bounds.standardized
                let fitted = page.clampToPage(CGRect(x: old.maxX - size.width, y: old.maxY - size.height,
                                                     width: size.width, height: size.height))
                let resized = abs(fitted.height - old.height) > 0.5 || abs(fitted.width - old.width) > 0.5
                if existing.contents != newText { existing.contents = newText; changed = true }
                if resized { page.setBounds(fitted, of: existing); changed = true }
                return changed
            }

            guard create else { return false }
            let pageRect = page1.bounds(for: .mediaBox)
            let bounds = CGRect(x: pageRect.width - size.width - 10, y: pageRect.height - size.height - 10,
                                width: size.width, height: size.height)
            let summary = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
            summary.contents = newText
            summary.userName = AnnotationKind.summaryTag
            Self.applyStyle(to: summary)
            page1.addAnnotation(summary)
            return true
        }

        // MARK: - Keyboard grade entry

        /// Digits and "." type the targeted problem's score, ⌫ edits it, Escape clears it.
        /// Returns false for keys it doesn't handle (⌫ with nothing to erase falls through to
        /// deleting a selected annotation).
        func handleGradeKey(_ event: NSEvent) -> Bool {
            let raw = event.charactersIgnoringModifiers ?? ""
            let isDigit = raw.count == 1 && raw.unicodeScalars.allSatisfy { CharacterSet.decimalDigits.contains($0) }
            let isDot   = raw == "."
            let isBack  = event.keyCode == 51  // ⌫
            let isEsc   = event.keyCode == 53  // Escape → clear the targeted score
            guard isDigit || isDot || isBack || isEsc else { return false }
            guard let item = targetedRubricItem, let student else { return false }
            // A problem added after this student was imported may have no score yet
            let score = student.ensureScore(for: item)

            if isEsc {
                gradeInputBuffer = ""
                setScore(score, to: nil, actionName: "Clear Score")
                return true
            }

            // Start over when the problem or student changes, after a pause, or when the score
            // was changed some other way (score panel, quick button, undo). ⌫ then edits the
            // score as it stands, never a stale buffer.
            let now = Date()
            let paused = now.timeIntervalSince(gradeInputLastKey) > Coordinator.gradeInputPause
            gradeInputLastKey = now
            if item.id != gradeInputItemID || student.id != gradeInputStudentID || paused
                || Self.value(of: gradeInputBuffer) != score.points {
                gradeInputBuffer = isBack ? (score.points?.pointsText ?? "") : ""
                gradeInputItemID    = item.id
                gradeInputStudentID = student.id
            }

            if isDigit || isDot {
                if isDot && gradeInputBuffer.contains(".") { return true }  // one dot only
                let appended = gradeInputBuffer + raw
                // A digit that would push past the max starts a new score ("5" then "4" on a 10-pt problem → 4)
                gradeInputBuffer = (Self.value(of: appended) ?? 0) > item.maxPoints ? (isDot ? "0." : raw) : appended
            } else {
                if gradeInputBuffer.isEmpty { return false }  // let annotation-delete handle ⌫
                gradeInputBuffer.removeLast()
            }

            setScore(score, to: Self.value(of: gradeInputBuffer).map { min(max(0, $0), item.maxPoints) },
                     actionName: "Change Score")
            return true
        }

        /// "7.5" → 7.5, "7." → 7, "" → nil
        private static func value(of buffer: String) -> Double? {
            let text = buffer.hasSuffix(".") ? String(buffer.dropLast()) : buffer
            return text.isEmpty ? nil : Double(text)
        }

        /// Changes a score from the keyboard, undoably (Cmd+Z restores the previous value).
        private func setScore(_ score: Score, to value: Double?, actionName: String) {
            let old = score.points
            guard old != value else { return }
            score.points = value
            pdfView?.undoManager?.registerUndo(withTarget: self) { coord in
                coord.setScore(score, to: old, actionName: actionName)
            }
            pdfView?.undoManager?.setActionName(actionName)
        }

        // MARK: - Saving

        func savePDF() {
            guard let url = documentURL, let doc = pdfView?.document else { return }
            // Only the blue pointer-selection tint must be stripped before serializing, so it is
            // never baked into the file; a handle-selected comment keeps its real color
            // (selectionTinted == false).
            let tinted = pdfView?.selectionTinted ?? false
            let sel = pdfView?.selectedAnnotation
            let orig = pdfView?.selectedOriginalColor
            if tinted, let sel, let orig { sel.color = orig }
            let editing = pdfView?.editingAnnotation
            editing?.shouldDisplay = true
            let data = doc.dataRepresentation()
            editing?.shouldDisplay = false
            if tinted, let sel { sel.color = GraderPalette.selectionTint }
            do {
                guard let data else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: url, options: .atomic)
                reportedSaveFailures.remove(url)
            } catch {
                reportSaveFailure(url, error)
            }
            pdfView?.scheduleSharpen()
        }

        private func reportSaveFailure(_ url: URL, _ error: Error) {
            AnnotatingPDFView.log.error("Saving \(url.lastPathComponent, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            guard !reportedSaveFailures.contains(url) else { return }
            reportedSaveFailures.insert(url)
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Couldn't save \(url.lastPathComponent)"
                alert.informativeText = "Annotation changes to this PDF are not being saved. \(error.localizedDescription)"
                alert.alertStyle = .warning
                alert.runModal()
            }
        }
    }
}


// MARK: - Annotation delegate protocol

protocol AnnotationDelegate: AnyObject {
    func pdfView(_ view: AnnotatingPDFView, didClickAt point: CGPoint, on page: PDFPage, tool: AnnotationTool)
    func pdfViewDidModify(_ view: AnnotatingPDFView)
    func pdfViewDidRequestTool(_ tool: AnnotationTool)
    func pdfViewDidDrawHighlight(bounds: CGRect, on page: PDFPage)
    func pdfViewDidDrawInk(points: [CGPoint], on page: PDFPage)
    func pdfViewHandleGradeClick(at point: CGPoint, on page: PDFPage)
    func removeAnnotationWithUndo(_ annotation: PDFAnnotation)
    func handleGradeKey(_ event: NSEvent) -> Bool
}

// MARK: - Freehand ink live-preview overlay

/// Transparent, non-interactive subview that draws the in-progress handwriting stroke in view
/// coordinates while the mouse is down. Not layer-backed, so it shares the PDFView's unflipped
/// coordinate space (no vertical flip to correct).
private final class InkOverlayView: NSView {
    var points: [CGPoint] = [] { didSet { needsDisplay = true } }
    var strokeColor: NSColor = .systemRed
    var lineWidth: CGFloat = 1.5

    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }  // never intercept the drag

    override func draw(_ dirtyRect: NSRect) {
        guard points.count >= 2 else { return }
        let path = NSBezierPath()
        path.move(to: points[0])
        for p in points.dropFirst() { path.line(to: p) }
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        strokeColor.setStroke()
        path.stroke()
    }
}

// MARK: - Comment selection handles overlay

/// The four resize corners of a selected comment box. Corners are indexed to match
/// `CommentSelectionView.handleRects(for:)` so a hit index maps straight to a corner.
private enum HandleCorner: Int {
    case bottomLeft, bottomRight, topLeft, topRight

    var opposite: HandleCorner {
        switch self {
        case .bottomLeft:  .topRight
        case .bottomRight: .topLeft
        case .topLeft:     .bottomRight
        case .topRight:    .bottomLeft
        }
    }

    func point(in rect: CGRect) -> CGPoint {
        let r = rect.standardized
        switch self {
        case .bottomLeft:  return CGPoint(x: r.minX, y: r.minY)
        case .bottomRight: return CGPoint(x: r.maxX, y: r.minY)
        case .topLeft:     return CGPoint(x: r.minX, y: r.maxY)
        case .topRight:    return CGPoint(x: r.maxX, y: r.maxY)
        }
    }
}

/// Transparent, non-interactive subview that draws a selected comment's bounding box and its
/// four corner resize handles, in the PDFView's (unflipped) view coordinate space. Like
/// `InkOverlayView`, it never intercepts mouse events — the parent view owns hit-testing.
private final class CommentSelectionView: NSView {
    var boxRect: CGRect = .zero { didSet { needsDisplay = true } }

    static let handleSize: CGFloat = 9
    static let strokeColor = GraderPalette.handles

    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }  // parent owns hit-testing

    /// Corner handle rects (view space), indexed to match `HandleCorner`.
    static func handleRects(for box: CGRect) -> [CGRect] {
        let s = handleSize
        let b = box.standardized
        let centers = [
            CGPoint(x: b.minX, y: b.minY),  // bottomLeft
            CGPoint(x: b.maxX, y: b.minY),  // bottomRight
            CGPoint(x: b.minX, y: b.maxY),  // topLeft
            CGPoint(x: b.maxX, y: b.maxY),  // topRight
        ]
        return centers.map { CGRect(x: $0.x - s / 2, y: $0.y - s / 2, width: s, height: s) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard boxRect.width > 0, boxRect.height > 0 else { return }
        Self.strokeColor.setStroke()

        let border = NSBezierPath(rect: boxRect.standardized)
        border.lineWidth = 1
        border.setLineDash([4, 3], count: 2, phase: 0)
        border.stroke()

        for r in Self.handleRects(for: boxRect) {
            let hp = NSBezierPath(rect: r)
            NSColor.white.setFill()
            hp.fill()
            hp.lineWidth = 1
            hp.stroke()
        }
    }
}

// MARK: - Inline comment editor (NSTextView that commits on resign or Escape)

private final class InlineTextView: NSTextView {
    var onEnd: ((String, Bool) -> Void)?
    private var ended = false

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { end(cancelled: true); return }  // Escape → cancel
        if event.keyCode == 36 && event.modifierFlags.contains(.command) {
            end(cancelled: false); return  // Cmd+Return → commit
        }
        super.keyDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { end(cancelled: false) }
        return ok
    }

    private func end(cancelled: Bool) {
        guard !ended else { return }
        ended = true
        onEnd?(string, cancelled)
    }
}

// MARK: - Custom PDFView

final class AnnotatingPDFView: PDFView {
    // os.Logger rather than NSLog so this stays readable in Release builds: NSLog only
    // reaches stderr, which is /dev/null for a normally launched app.
    static let log = Logger(subsystem: "org.powrbox.grader", category: "pdfview")

    var currentTool: AnnotationTool = .pointer
    weak var annotationDelegate: AnnotationDelegate?

    // Selection highlight — internal so savePDF can temporarily restore real color before serializing
    var selectedAnnotation: PDFAnnotation?
    var selectedOriginalColor: NSColor?

    // Drag state for pointer mode
    private var draggingAnnotation: PDFAnnotation?
    private var dragStartPagePoint: CGPoint?
    private var dragOriginalOrigin: CGPoint?

    // Drag state for highlight rectangle
    private var highlightDragPage: PDFPage?
    private var highlightDragStartPagePoint: CGPoint?
    private var highlightRubberBand: NSView?

    // Drag state for freehand handwriting (ink)
    private var inkDragPage: PDFPage?
    private var inkPoints: [CGPoint] = []          // page coordinates
    private var inkOverlay: NSView?                // live stroke preview

    // Inline comment editor overlay
    private var inlineEditorContainer: NSView?
    // Comment hidden (shouldDisplay = false) while its inline editor is open; savePDF un-hides it.
    private(set) var editingAnnotation: PDFAnnotation?

    // Comment selection (Comment tool): a selected comment shows corner handles and can be
    // moved/resized. `selectionTinted` distinguishes the blue pointer-selection (which savePDF
    // must un-tint before serializing) from the handle-selection (real color, never tinted).
    var commentSelection: PDFAnnotation?
    var selectionTinted = false
    private var commentSelectionPage: PDFPage?
    private var commentHandles: NSView?
    private var resizingAnnotation: PDFAnnotation?
    private var resizeAnchorPagePoint: CGPoint = .zero
    private var resizeOriginalBounds: CGRect = .zero
    private var clipObserver: Any?
    private var scaleObserver: Any?

    // Anchor for the inline editor overlay, so it can be re-positioned as the page scrolls or zooms.
    private var inlineEditorPagePoint: CGPoint?
    private weak var inlineEditorPage: PDFPage?

    // MARK: - Page management (rotate / reorder)

    func rotateCurrentPage() {
        guard let page = currentPage else { return }
        page.rotation = (page.rotation + 90) % 360
        annotationDelegate?.pdfViewDidModify(self)
    }

    /// Swaps the current page with its neighbor `direction` places away (-1 = up/earlier,
    /// +1 = down/later) and keeps the same page displayed after the reorder.
    func moveCurrentPage(by direction: Int) {
        guard let document, let page = currentPage else { return }
        let index = document.index(for: page)
        let newIndex = index + direction
        guard newIndex >= 0, newIndex < document.pageCount else { return }
        document.exchangePage(at: index, withPageAt: newIndex)
        go(to: page)
        annotationDelegate?.pdfViewDidModify(self)
    }

    func showInlineComment(at pagePoint: CGPoint, on page: PDFPage, initialText: String = "", size: CGSize = CGSize(width: AnnotationStyle.commentWidth, height: 90), onCommit: @escaping (String) -> Void, onCancel: (() -> Void)? = nil) {
        inlineEditorContainer?.removeFromSuperview()
        inlineEditorContainer = nil
        inlineEditorPagePoint = pagePoint
        inlineEditorPage = page

        let viewPt = convert(pagePoint, from: page)
        let w = max(size.width, AnnotationStyle.commentWidth), h = max(size.height, 90)

        let container = NSView(frame: NSRect(x: viewPt.x, y: viewPt.y - h / 2, width: w, height: h))
        container.wantsLayer = true
        container.layer?.backgroundColor = GraderPalette.editorFill.cgColor
        container.layer?.cornerRadius = 4
        container.layer?.borderWidth = 0.75
        container.layer?.borderColor = GraderPalette.editorBorder.cgColor
        container.layer?.shadowOpacity = 0.18
        container.layer?.shadowRadius  = 6
        container.layer?.shadowOffset  = .zero

        let scrollView = NSScrollView(frame: container.bounds.insetBy(dx: 4, dy: 4))
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let tv = InlineTextView(frame: scrollView.bounds)
        tv.minSize = NSSize(width: 0, height: scrollView.bounds.height)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isEditable = true
        tv.isRichText = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.font = NSFont.systemFont(ofSize: 16)
        tv.textColor = GraderPalette.commentText
        tv.backgroundColor = .clear
        tv.drawsBackground = false
        tv.insertionPointColor = GraderPalette.commentText
        tv.string = initialText

        scrollView.documentView = tv
        container.addSubview(scrollView)

        inlineEditorContainer = container
        addSubview(container)
        positionInlineEditor()
        window?.makeFirstResponder(tv)

        tv.onEnd = { [weak self, weak container] text, cancelled in
            container?.removeFromSuperview()
            if let self, self.inlineEditorContainer === container {
                self.inlineEditorContainer = nil
                self.inlineEditorPagePoint = nil
                self.inlineEditorPage = nil
            }
            self?.window?.makeFirstResponder(self)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cancelled && !trimmed.isEmpty {
                onCommit(trimmed)
            } else {
                onCancel?()
            }
        }
    }

    /// Re-anchors the inline editor to its page location and keeps it fully within the visible
    /// viewport, so it neither drifts off-page while panning nor gets clipped behind side panes.
    /// Called on scroll/zoom (see `viewDidMoveToWindow`) and right after the editor is created.
    private func positionInlineEditor() {
        guard let container = inlineEditorContainer,
              let page = inlineEditorPage, let point = inlineEditorPagePoint else { return }
        let viewPt = convert(point, from: page)
        var frame = container.frame
        frame.origin = CGPoint(x: viewPt.x, y: viewPt.y - frame.height / 2)

        let visible = self.visibleRect
        if frame.width < visible.width {
            frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - frame.width)
        }
        if frame.height < visible.height {
            frame.origin.y = min(max(frame.origin.y, visible.minY), visible.maxY - frame.height)
        }
        container.frame = frame
    }

    private func editTextAnnotation(_ annotation: PDFAnnotation, on page: PDFPage) {
        let originalBounds = annotation.bounds
        annotation.shouldDisplay = false
        editingAnnotation = annotation

        let pagePoint = CGPoint(x: originalBounds.minX, y: originalBounds.midY)
        showInlineComment(at: pagePoint, on: page, initialText: annotation.contents ?? "", size: originalBounds.size,
        onCommit: { [weak self] text in
            guard let self else { return }
            let height = AnnotationStyle.commentHeight(for: text, width: originalBounds.width)
            annotation.contents = text
            annotation.bounds = page.clampToPage(CGRect(x: originalBounds.minX, y: originalBounds.midY - height / 2,
                                                        width: originalBounds.width, height: height))
            annotation.shouldDisplay = true
            self.editingAnnotation = nil
            self.annotationDelegate?.pdfViewDidModify(self)
        },
        onCancel: { [weak self] in
            annotation.shouldDisplay = true
            self?.editingAnnotation = nil
            self?.scheduleSharpen()
        })
    }

    override func mouseDown(with event: NSEvent) {
        let hadEditor = inlineEditorContainer != nil
        // Always claim focus — if an inline editor is open this causes it to resign and commit
        window?.makeFirstResponder(self)
        let loc = pageLocation(for: event)

        switch currentTool {
        case .pointer:
            let hit = loc.flatMap { annotation(at: $0.point, on: $0.page, slop: 2) }
            // Double-click on a user text annotation → edit it
            if event.clickCount == 2, let ann = hit, let hitLoc = loc, ann.kind == .comment {
                selectAnnotation(nil)
                editTextAnnotation(ann, on: hitLoc.page)
                return
            }
            selectAnnotation(hit)
            if let hit, let loc {
                // Begin drag
                draggingAnnotation = hit
                dragStartPagePoint = loc.point
                dragOriginalOrigin = hit.bounds.origin
            } else {
                super.mouseDown(with: event)
            }

        case .delete:
            if let loc, let hit = annotation(at: loc.point, on: loc.page, slop: 4) {
                selectAnnotation(nil)
                annotationDelegate?.removeAnnotationWithUndo(hit)
            }

        case .grade:
            if let loc {
                annotationDelegate?.pdfViewHandleGradeClick(at: loc.point, on: loc.page)
            }

        case .highlight:
            guard let loc else { return }
            highlightDragPage = loc.page
            highlightDragStartPagePoint = loc.point

        case .ink:
            guard let loc else { return }
            inkDragPage = loc.page
            inkPoints = [loc.point]
            beginInkOverlay()

        case .text:
            guard let loc else { super.mouseDown(with: event); return }
            let viewPoint = convert(event.locationInWindow, from: nil)

            // 1. A corner handle of the selected comment → begin resize (opposite corner anchors)
            if let sel = commentSelection, let corner = handleCorner(at: viewPoint) {
                resizeAnchorPagePoint = corner.opposite.point(in: sel.bounds)
                resizeOriginalBounds = sel.bounds
                resizingAnnotation = sel
                return
            }

            // 2. An existing comment under the click
            if let hit = annotation(at: loc.point, on: loc.page, where: { $0.kind == .comment }) {
                if event.clickCount == 2 {
                    selectAnnotation(nil)
                    editTextAnnotation(hit, on: loc.page)  // double-click → edit
                    return
                }
                // Single-click → select (show handles) and begin move
                selectAnnotation(hit, handles: true)
                draggingAnnotation = hit
                dragStartPagePoint = loc.point
                dragOriginalOrigin = hit.bounds.origin
                return
            }

            // 3. Empty area: deselect if something is selected, otherwise create a new comment
            if commentSelection != nil {
                selectAnnotation(nil)
                return
            }
            // If this click just dismissed an inline editor, don't also create a new comment
            if hadEditor { return }
            annotationDelegate?.pdfView(self, didClickAt: loc.point, on: loc.page, tool: currentTool)

        case .stamp:
            guard let loc else { super.mouseDown(with: event); return }
            annotationDelegate?.pdfView(self, didClickAt: loc.point, on: loc.page, tool: currentTool)
        }
    }

    /// The topmost annotation under `point`, optionally with `slop` points of grace around
    /// each box and limited to those matching `filter`.
    private func annotation(at point: CGPoint, on page: PDFPage, slop: CGFloat = 0,
                            where filter: (PDFAnnotation) -> Bool = { _ in true }) -> PDFAnnotation? {
        page.annotations.last { filter($0) && $0.bounds.standardized.insetBy(dx: -slop, dy: -slop).contains(point) }
    }

    // Right-click → Delete works regardless of current tool.
    // Summary transparency is stored in the userName (AnnotationKind.translucentSummary): the
    // PDF /T string persists, unlike the background-color alpha, which /C cannot store.
    override func menu(for event: NSEvent) -> NSMenu? {
        if let loc = pageLocation(for: event), let annotation = annotation(at: loc.point, on: loc.page) {
            selectAnnotation(annotation)
            let menu = NSMenu()

            // Summaries get a transparency toggle
            if annotation.kind.isSummary {
                let isTranslucent = annotation.kind == .translucentSummary
                let toggle = NSMenuItem(title: isTranslucent ? "Make Summary Opaque" : "Make Summary Transparent",
                                        action: #selector(toggleSummaryTransparency), keyEquivalent: "")
                toggle.target = self
                menu.addItem(toggle)
                menu.addItem(.separator())
            }

            let item = NSMenuItem(title: "Delete Annotation",
                                  action: #selector(deleteSelected), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
            return menu
        }
        return super.menu(for: event)
    }

    @objc private func toggleSummaryTransparency() {
        guard let annotation = selectedAnnotation, annotation.kind.isSummary else { return }
        setSummaryTransparency(annotation, translucent: annotation.kind != .translucentSummary)
    }

    /// Applies a transparency state to a summary annotation, registers the inverse toggle for
    /// undo/redo, and persists. State is stored in the userName so it survives save/reload.
    private func setSummaryTransparency(_ annotation: PDFAnnotation, translucent: Bool) {
        let yellow = GraderPalette.gradeFill(alpha: translucent ? 0.5 : 1.0)
        annotation.userName = translucent ? AnnotationKind.translucentSummaryTag : AnnotationKind.summaryTag
        if selectedAnnotation === annotation {
            // Keep the restore-color in sync and drop the blue selection tint to reveal the change.
            selectedOriginalColor = yellow
            selectAnnotation(nil)
        } else {
            annotation.color = yellow
        }
        undoManager?.registerUndo(withTarget: self) { view in
            view.setSummaryTransparency(annotation, translucent: !translucent)
        }
        undoManager?.setActionName("Toggle Summary Transparency")
        annotationDelegate?.pdfViewDidModify(self)  // persist
    }

    @objc private func deleteSelected() {
        guard let annotation = selectedAnnotation else { return }
        selectAnnotation(nil)
        annotationDelegate?.removeAnnotationWithUndo(annotation)
    }

    /// Selects `annotation`. With `handles: false` (pointer / right-click) the annotation is
    /// tinted blue. With `handles: true` (Comment tool) the real color is kept and four corner
    /// resize handles are shown instead. Passing nil clears any selection and the handles.
    func selectAnnotation(_ annotation: PDFAnnotation?, handles: Bool = false) {
        defer { scheduleSharpen() }
        // Restore previous selection's original color
        if let prev = selectedAnnotation, let orig = selectedOriginalColor {
            prev.color = orig
        }
        selectedAnnotation = annotation
        selectedOriginalColor = annotation?.color
        selectionTinted = false

        if let annotation, handles {
            commentSelection = annotation
            commentSelectionPage = annotation.page
            showCommentHandles()
            positionCommentHandles()
        } else {
            commentSelection = nil
            commentSelectionPage = nil
            hideCommentHandles()
            if let annotation {
                // Blue tint to signal selection; semi-transparent so content stays readable
                annotation.color = GraderPalette.selectionTint
                selectionTinted = true
            }
        }
    }

    // MARK: - Comment selection handles

    private func showCommentHandles() {
        if commentHandles == nil {
            let ov = CommentSelectionView(frame: bounds)
            ov.autoresizingMask = [.width, .height]
            addSubview(ov)
            commentHandles = ov
        }
    }

    private func hideCommentHandles() {
        commentHandles?.removeFromSuperview()
        commentHandles = nil
    }

    /// Reposition the handles overlay from the comment's current page-space bounds. Called on
    /// select, during move/resize, and on scroll/zoom so the handles stay glued to the box.
    func positionCommentHandles() {
        guard let ov = commentHandles as? CommentSelectionView,
              let ann = commentSelection, let page = commentSelectionPage else { return }
        ov.boxRect = convert(ann.bounds, from: page)
    }

    /// The resize corner under a view-space point, if a comment is selected.
    private func handleCorner(at viewPoint: CGPoint) -> HandleCorner? {
        guard let ov = commentHandles as? CommentSelectionView, commentSelection != nil else { return nil }
        for (i, r) in CommentSelectionView.handleRects(for: ov.boxRect).enumerated() where r.contains(viewPoint) {
            return HandleCorner(rawValue: i)
        }
        return nil
    }

    /// Registers a reversible bounds change (move/resize) for undo/redo.
    private func registerBoundsUndo(_ ann: PDFAnnotation, old: CGRect, name: String) {
        undoManager?.registerUndo(withTarget: self) { view in
            let current = ann.bounds
            if let page = ann.page {
                page.setBounds(old, of: ann)
            } else {
                ann.bounds = old
            }
            view.registerBoundsUndo(ann, old: current, name: name)  // redo
            if view.commentSelection === ann { view.positionCommentHandles() }
            view.annotationDelegate?.pdfViewDidModify(view)
        }
        undoManager?.setActionName(name)
    }

    // MARK: - Freehand ink preview overlay

    private func beginInkOverlay() {
        endInkOverlay()
        let ov = InkOverlayView(frame: bounds)
        ov.autoresizingMask = [.width, .height]
        ov.strokeColor = GraderPalette.ink
        ov.lineWidth = PDFViewerView.Coordinator.inkLineWidth * scaleFactor
        addSubview(ov)
        inkOverlay = ov
    }

    private func updateInkOverlay() {
        guard let ov = inkOverlay as? InkOverlayView, let page = inkDragPage else { return }
        ov.lineWidth = PDFViewerView.Coordinator.inkLineWidth * scaleFactor
        ov.points = inkPoints.map { convert($0, from: page) }
    }

    private func endInkOverlay() {
        inkOverlay?.removeFromSuperview()
        inkOverlay = nil
    }

    override func mouseDragged(with event: NSEvent) {
        defer { scheduleSharpen() }
        // Comment resize drag — span a rect between the fixed anchor corner and the cursor
        if let ann = resizingAnnotation, let page = commentSelectionPage {
            let viewPoint = convert(event.locationInWindow, from: nil)
            var p = page.clampPointToPage(convert(viewPoint, to: page))
            let a = resizeAnchorPagePoint
            let minSize = AnnotationStyle.minCommentSize
            let minW = minSize.width, minH = minSize.height
            if abs(p.x - a.x) < minW { p.x = a.x + (p.x >= a.x ? minW : -minW) }
            if abs(p.y - a.y) < minH { p.y = a.y + (p.y >= a.y ? minH : -minH) }
            ann.bounds = page.clampToPage(CGRect(x: min(a.x, p.x), y: min(a.y, p.y),
                                                 width: abs(p.x - a.x), height: abs(p.y - a.y)))
            positionCommentHandles()
            return
        }

        // Freehand ink drag — accumulate page-space points and refresh the live preview
        if let page = inkDragPage {
            let viewPt = convert(event.locationInWindow, from: nil)
            inkPoints.append(convert(viewPt, to: page))
            updateInkOverlay()
            return
        }

        // Highlight rubber-band drag
        if let startPage = highlightDragPage, let startPt = highlightDragStartPagePoint {
            let viewPt = convert(event.locationInWindow, from: nil)
            let startViewPt = convert(startPt, from: startPage)
            let rect = NSRect(
                x: min(startViewPt.x, viewPt.x),
                y: min(startViewPt.y, viewPt.y),
                width: abs(viewPt.x - startViewPt.x),
                height: abs(viewPt.y - startViewPt.y)
            )
            if let rb = highlightRubberBand {
                rb.frame = rect
            } else {
                let rb = NSView(frame: rect)
                rb.wantsLayer = true
                rb.layer?.backgroundColor = GraderPalette.highlightDragFill.cgColor
                rb.layer?.borderWidth = 1
                rb.layer?.borderColor = GraderPalette.highlightDragEdge.cgColor
                addSubview(rb)
                highlightRubberBand = rb
            }
            return
        }

        guard let ann = draggingAnnotation,
              let page = ann.page,
              let startPt = dragStartPagePoint,
              let origOrigin = dragOriginalOrigin else {
            super.mouseDragged(with: event)
            return
        }
        let viewPoint = convert(event.locationInWindow, from: nil)
        let pagePoint = convert(viewPoint, to: page)
        let dx = pagePoint.x - startPt.x
        let dy = pagePoint.y - startPt.y
        ann.bounds = page.clampToPage(CGRect(
            origin: CGPoint(x: origOrigin.x + dx, y: origOrigin.y + dy),
            size: ann.bounds.size
        ))
        if ann === commentSelection { positionCommentHandles() }
    }

    override func mouseUp(with event: NSEvent) {
        defer { scheduleSharpen() }
        // Commit freehand ink stroke
        if let page = inkDragPage {
            let viewPt = convert(event.locationInWindow, from: nil)
            inkPoints.append(convert(viewPt, to: page))
            let points = inkPoints
            endInkOverlay()
            inkDragPage = nil
            inkPoints = []
            annotationDelegate?.pdfViewDidDrawInk(points: points, on: page)
            return
        }

        // Commit highlight rectangle
        if let startPage = highlightDragPage, let startPt = highlightDragStartPagePoint {
            highlightRubberBand?.removeFromSuperview()
            highlightRubberBand = nil
            highlightDragPage = nil
            highlightDragStartPagePoint = nil
            let viewPt = convert(event.locationInWindow, from: nil)
            let endPt = convert(viewPt, to: startPage)
            let pageRect = CGRect(
                x: min(startPt.x, endPt.x),
                y: min(startPt.y, endPt.y),
                width: abs(endPt.x - startPt.x),
                height: abs(endPt.y - startPt.y)
            )
            guard pageRect.width > 4 && pageRect.height > 4 else { return }
            annotationDelegate?.pdfViewDidDrawHighlight(bounds: pageRect, on: startPage)
            return
        }

        // Commit comment resize
        if let ann = resizingAnnotation, let page = ann.page {
            let finalBounds = ann.bounds
            let oldBounds = resizeOriginalBounds
            page.setBounds(finalBounds, of: ann)
            resizingAnnotation = nil
            if oldBounds != finalBounds {
                registerBoundsUndo(ann, old: oldBounds, name: "Resize Comment")
            }
            selectAnnotation(ann, handles: true)  // keep selection + handles
            annotationDelegate?.pdfViewDidModify(self)
            return
        }

        if let ann = draggingAnnotation, let page = ann.page {
            let finalBounds = ann.bounds
            let wasComment = (ann === commentSelection)
            let origin = dragOriginalOrigin
            draggingAnnotation = nil
            dragStartPagePoint = nil
            dragOriginalOrigin = nil
            let moved = origin.map { $0 != finalBounds.origin } ?? false
            if moved, let origin {
                // Commit the move: remove+re-add forces PDFKit to clear the old rendered
                // position and draw at the new one (file-loaded annotations otherwise leave a ghost)
                page.setBounds(finalBounds, of: ann)
                registerBoundsUndo(ann, old: CGRect(origin: origin, size: finalBounds.size),
                                   name: wasComment ? "Move Comment" : "Move Annotation")
            }
            // Keep the selection, so "click, then ⌫" deletes the annotation (rather than
            // falling through to the targeted score)
            selectAnnotation(ann, handles: wasComment)
            if moved { annotationDelegate?.pdfViewDidModify(self) }
        } else {
            super.mouseUp(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // Cmd+Option+Up/Down: cycle through rubric problems
        if mods == [.command, .option] {
            switch event.keyCode {
            case 126: NotificationCenter.default.post(name: .navigateRubricItem, object: -1); return
            case 125: NotificationCenter.default.post(name: .navigateRubricItem, object:  1); return
            default: break
            }
        }

        // Cmd+Up/Down: navigate students
        if mods == .command {
            switch event.keyCode {
            case 126: NotificationCenter.default.post(name: .navigateStudent, object: -1); return
            case 125: NotificationCenter.default.post(name: .navigateStudent, object:  1); return
            default: break
            }
        }

        // Digits and "." → direct grade entry; ⌫ only if no annotation is selected
        if mods.isEmpty || mods == .shift {
            let raw = event.charactersIgnoringModifiers ?? ""
            let isDigitOrDot = raw.count == 1 &&
                raw.unicodeScalars.allSatisfy { CharacterSet.decimalDigits.union(.init(charactersIn: ".")).contains($0) }
            let isBackForGrade = event.keyCode == 51 && selectedAnnotation == nil
            if (isDigitOrDot || isBackForGrade) && annotationDelegate?.handleGradeKey(event) == true { return }
        }

        let ch = event.charactersIgnoringModifiers?.lowercased()

        // Annotation tool shortcuts (PDF view must have focus — won't fire in sidebar).
        // Keys are user-configurable via Settings; resolve the bound action dynamically.
        if (mods.isEmpty || mods == .shift), let ch,
           let action = ShortcutSettings.shared.action(forKey: ch) {
            if let tool = action.tool {
                annotationDelegate?.pdfViewDidRequestTool(tool)
            } else if action == .rotate {
                rotateCurrentPage()
            }
            return
        }

        // Escape clears an annotation selection first; with nothing selected it clears
        // the targeted problem's score
        if event.keyCode == 53 {
            if commentSelection != nil || selectedAnnotation != nil {
                selectAnnotation(nil)
                return
            }
            if annotationDelegate?.handleGradeKey(event) == true { return }
        }

        // ⌫ / Forward-delete removes the currently selected annotation
        if event.keyCode == 51 || event.keyCode == 117 {
            if let annotation = selectedAnnotation {
                selectAnnotation(nil)
                annotationDelegate?.removeAnnotationWithUndo(annotation)
                return
            }
        }

        super.keyDown(with: event)
    }

    override var acceptsFirstResponder: Bool { true }

    // Keep the comment handles glued to the box as the content scrolls or the zoom changes.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if clipObserver == nil,
           let clip = subviews.compactMap({ $0 as? NSScrollView }).first?.contentView {
            clip.postsBoundsChangedNotifications = true
            clipObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
            ) { [weak self] _ in
                self?.positionCommentHandles()
                self?.positionInlineEditor()
                self?.sharpenAnnotationLayers()
            }
        }
        if scaleObserver == nil {
            scaleObserver = NotificationCenter.default.addObserver(
                forName: Notification.Name.PDFViewScaleChanged, object: self, queue: .main
            ) { [weak self] _ in
                self?.positionCommentHandles()
                self?.positionInlineEditor()
                self?.sharpenAnnotationLayers()
            }
        }
    }

    override func layout() {
        super.layout()
        sharpenAnnotationLayers()
    }

    override func annotationsChanged(on page: PDFPage) {
        super.annotationsChanged(on: page)
        scheduleSharpen()
    }

    // Any annotation mutation (color tint, bounds, remove/re-add) makes PDFKit rebuild its layer
    // at scale 1, sometimes on a later display pass, so sharpen now and again shortly after.
    private var sharpenRetryPending = false
    func scheduleSharpen() {
        sharpenAnnotationLayers()
        DispatchQueue.main.async { [weak self] in self?.sharpenAnnotationLayers() }
        guard !sharpenRetryPending else { return }
        sharpenRetryPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.sharpenRetryPending = false
            self?.sharpenAnnotationLayers()
        }
    }

    // macOS 27 PDFView rasterizes each annotation into a private PDFPageLayerAnnotationEffect
    // layer at contentsScale 1 (one pixel per PDF point) while page tiles render at
    // backing × zoom, so annotation text looks blocky when zoomed. Match the tiles' scale.
    func sharpenAnnotationLayers() {
        guard let root = documentView?.layer else { return }
        let target = min((window?.backingScaleFactor ?? 2) * scaleFactor, 8)
        func visit(_ layer: CALayer) {
            if NSStringFromClass(type(of: layer)) == "PDFPageLayerAnnotationEffect" {
                if abs(layer.contentsScale - target) > 0.01 {
                    layer.contentsScale = target
                    layer.setNeedsDisplay()
                }
                return
            }
            layer.sublayers?.forEach(visit)
        }
        visit(root)
    }

    deinit {
        if let o = clipObserver  { NotificationCenter.default.removeObserver(o) }
        if let o = scaleObserver { NotificationCenter.default.removeObserver(o) }
    }

    private func pageLocation(for event: NSEvent) -> (page: PDFPage, point: CGPoint)? {
        let viewPoint = convert(event.locationInWindow, from: nil)
        var hit = page(for: viewPoint, nearest: true)
        if hit == nil, document != nil {
            // Safety net: a stale document-view layout makes every annotation click miss
            // silently (see the swap path in updateNSView). Relayout and retry rather than
            // dropping the click on the floor.
            Self.log.warning("pageLocation found no page with \(self.document?.pageCount ?? -1, privacy: .public) pages loaded — relaying out and retrying")
            layoutDocumentView()
            hit = page(for: viewPoint, nearest: true)
        }
        guard let page = hit else { return nil }
        return (page, convert(viewPoint, to: page))
    }
}
