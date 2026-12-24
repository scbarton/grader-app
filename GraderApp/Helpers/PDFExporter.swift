import AppKit
import Foundation

/// Exports graded PDFs by copying the stored files byte for byte. Re-saving through PDFKit
/// would reload them first, and macOS 27 PDFKit drops comment styling on load.
enum PDFExporter {

    static func exportSingle(student: Student, bundleURL: URL) {
        let source = bundleURL.appendingPathComponent(student.pdfRelativePath)
        guard !student.pdfRelativePath.isEmpty, FileManager.default.fileExists(atPath: source.path) else {
            let alert = NSAlert()
            alert.messageText = "Could not read PDF for \(student.name)"
            alert.runModal()
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = student.fileName
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let dest = panel.url else { return }  // the panel confirms replacing
        do {
            try copyReplacing(source, to: dest)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    static func showExportPanel(for assignment: Assignment, bundleURL: URL) {
        let panel = NSOpenPanel()
        panel.message = "Choose a destination folder for the graded PDFs"
        panel.prompt = "Export Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        var exported = 0
        var failed: [String] = []
        // Names used in this export; a second student with the same file name gets "name 2.pdf".
        // Files from an earlier export of this assignment are replaced, as before.
        var used = Set<String>()

        for student in assignment.sortedStudents {
            let source = bundleURL.appendingPathComponent(student.pdfRelativePath)
            guard !student.pdfRelativePath.isEmpty, FileManager.default.fileExists(atPath: source.path) else {
                failed.append(student.name)
                continue
            }
            var name = student.fileName
            var n = 2
            while used.contains(name.lowercased()) {
                let base = (student.fileName as NSString).deletingPathExtension
                name = "\(base) \(n).pdf"
                n += 1
            }
            used.insert(name.lowercased())
            do {
                try copyReplacing(source, to: folder.appendingPathComponent(name))
                exported += 1
            } catch {
                failed.append(student.name)
            }
        }

        let alert = NSAlert()
        alert.messageText = failed.isEmpty ? "Export Complete" : "Export Finished with Errors"
        alert.alertStyle = failed.isEmpty ? .informational : .warning
        let destName = folder.lastPathComponent
        if failed.isEmpty {
            alert.informativeText = "Exported \(exported) PDF\(exported == 1 ? "" : "s") to \"\(destName)/\"."
        } else {
            alert.informativeText = "Exported \(exported) PDFs to \"\(destName)/\". Could not export: \(failed.joined(separator: ", "))."
        }
        alert.runModal()
    }

    private static func copyReplacing(_ source: URL, to dest: URL) throws {
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: source, to: dest)
    }
}
