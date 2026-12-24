import SwiftUI
import SwiftData
import AppKit

struct ImporterView: View {
    let assignment: Assignment
    @Binding var isPresented: Bool
    var roster: [RosterEntry] = []
    let bundleURL: URL
    var initialURLs: [URL] = []

    @Environment(\.modelContext) private var context
    @Query private var allAssignments: [Assignment]

    @State private var pendingFiles: [PendingFile] = []
    @State private var errorMessage: String?
    @State private var noticeMessage: String?
    @State private var isScaling = false

    var body: some View {
        VStack(spacing: 0) {
            Text("Import PDFs — \(assignment.name)")
                .font(.headline)
                .padding()

            Divider()

            if pendingFiles.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary)
                    Text("Drop PDF files here or click to browse")
                        .foregroundStyle(.secondary)
                    Button("Choose Files…") { browse() }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onDrop(of: [.fileURL], isTargeted: nil, perform: handleDrop)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach($pendingFiles) { $file in
                            PendingFileRow(file: $file, roster: roster) {
                                pendingFiles.removeAll { $0.id == file.id }
                            }
                            Divider()
                        }
                    }
                }
                .frame(minHeight: 200)

            }

            if let notice = noticeMessage {
                Text(notice).foregroundStyle(.secondary).font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
            }
            if let err = errorMessage {
                Text(err).foregroundStyle(.red).font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
            }

            Divider()

            HStack {
                if !pendingFiles.isEmpty {
                    Button("Add More…") { browse() }
                    Spacer()
                    Button("Cancel") { isPresented = false }
                    Button("Import \(pendingFiles.count) Student\(pendingFiles.count == 1 ? "" : "s")") {
                        performImport()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isScaling)
                } else {
                    Spacer()
                    Button("Cancel") { isPresented = false }
                }
            }
            .padding()

            if isScaling {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Copying and scaling pages to letter size…")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.bottom, 8)
            }
        }
        .frame(width: 560, height: 440)
        .onAppear { if !initialURLs.isEmpty { addURLs(initialURLs) } }
    }

    // MARK: - Browse / Drop

    private func browse() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.pdf]
        if panel.runModal() == .OK { addURLs(panel.urls) }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        PDFDrop.loadPDFURLs(from: providers) { addURLs($0) }
        return true
    }

    /// Queues files for import. A file already queued is ignored; a file whose name matches an
    /// already-imported student's file is skipped (so re-importing a folder adds only new
    /// submissions) and listed, so nothing is dropped silently.
    private func addURLs(_ urls: [URL]) {
        let existing = Set(assignment.students.map { $0.fileName.lowercased() })
        var skipped: [String] = []
        for url in urls {
            let path = url.standardizedFileURL.path
            guard !pendingFiles.contains(where: { $0.url.standardizedFileURL.path == path }) else { continue }
            guard !existing.contains(url.lastPathComponent.lowercased()) else {
                skipped.append(url.lastPathComponent)
                continue
            }
            let guessedName = nameFromFilename(url.deletingPathExtension().lastPathComponent)
            let matched = bestRosterMatch(for: guessedName)
            pendingFiles.append(PendingFile(
                url: url,
                name: matched?.fullName ?? guessedName,
                email: matched?.email ?? "",
                rosterEntry: matched
            ))
        }
        noticeMessage = skipped.isEmpty ? nil
            : "Skipped \(skipped.count) already imported: \(skipped.sorted().joined(separator: ", "))"
    }

    // MARK: - Import

    private func performImport() {
        let folder = assignment.resolvePDFFolder(among: allAssignments)
        let pdfDir = bundleURL.appendingPathComponent("PDFs/\(folder)")
        isScaling = true
        errorMessage = nil
        let files = pendingFiles

        DispatchQueue.global(qos: .userInitiated).async {
            try? FileManager.default.createDirectory(at: pdfDir, withIntermediateDirectories: true)

            var results: [(file: PendingFile, relativePath: String)] = []
            var failed: [String] = []
            var reserved = Set<String>()

            for file in files {
                // Never replace a file already in the course: two students' "HW3.pdf" (or a
                // look-alike in another assignment) each get their own copy.
                let dest = PDFDrop.uniqueDestination(for: file.url.lastPathComponent, in: pdfDir, reserved: &reserved)
                do {
                    try FileManager.default.copyItem(at: file.url, to: dest)
                } catch {
                    failed.append(file.url.lastPathComponent)
                    continue
                }
                // Flatten handwriting and typed answers, bake in rotation, scale to letter
                PDFScaler.prepareImportedPDF(at: dest)

                results.append((file, "PDFs/\(folder)/\(dest.lastPathComponent)"))
            }

            let copied = results, copyFailures = failed
            DispatchQueue.main.async {
                for (file, relativePath) in copied {
                    let student = Student(name: file.name, email: file.email, fileName: file.url.lastPathComponent)
                    student.pdfRelativePath = relativePath
                    context.insert(student)  // insert before appending scores so cascade tracks them
                    if let entry = file.rosterEntry {
                        student.rosterEntry = entry
                        student.orgDefinedId = entry.orgDefinedId
                        student.username = entry.username
                    }
                    for item in assignment.rubricItems {
                        student.ensureScore(for: item)
                    }
                    assignment.students.append(student)
                }
                try? context.save()
                isScaling = false
                if copyFailures.isEmpty {
                    isPresented = false
                } else {
                    // Keep the sheet open on the files that didn't copy, and say so
                    let imported = Set(copied.map { $0.file.id })
                    pendingFiles.removeAll { imported.contains($0.id) }
                    errorMessage = "Could not copy \(copyFailures.count) file\(copyFailures.count == 1 ? "" : "s"): \(copyFailures.joined(separator: ", "))"
                }
            }
        }
    }

    // MARK: - Name helpers

    private func nameFromFilename(_ raw: String) -> String {
        raw.replacingOccurrences(of: "_", with: " ")
           .replacingOccurrences(of: "-", with: " ")
           .trimmingCharacters(in: .whitespaces)
           .capitalized
    }

    /// The roster entry whose name best matches a name guessed from a file name. Requires two
    /// matching name parts (or the only part, for one-word names) and a single best match, so
    /// "john_smith.pdf" never auto-fills "John Doe" and ties are left for the grader to pick.
    private func bestRosterMatch(for name: String) -> RosterEntry? {
        let tokens = Set(name.lowercased().components(separatedBy: .whitespaces).filter { !$0.isEmpty })
        guard !roster.isEmpty, !tokens.isEmpty else { return nil }
        let needed = min(2, tokens.count)
        let scored = roster.map { entry -> (RosterEntry, Int) in
            let entryTokens = Set("\(entry.firstName) \(entry.lastName)".lowercased()
                .components(separatedBy: .whitespaces).filter { !$0.isEmpty })
            return (entry, tokens.intersection(entryTokens).count)
        }
        guard let best = scored.map(\.1).max(), best >= needed else { return nil }
        let top = scored.filter { $0.1 == best }
        return top.count == 1 ? top[0].0 : nil
    }
}

// MARK: - Row

struct PendingFileRow: View {
    @Binding var file: PendingFile
    let roster: [RosterEntry]
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.fill").foregroundStyle(.red)

            Text(file.url.lastPathComponent)
                .font(.caption).foregroundStyle(.secondary)
                .frame(width: 160, alignment: .leading)

            TextField("Name", text: $file.name)
                .textFieldStyle(.roundedBorder).frame(width: 140)

            TextField("Email", text: $file.email)
                .textFieldStyle(.roundedBorder).frame(width: 160)

            if !roster.isEmpty {
                Picker("", selection: $file.rosterEntry) {
                    Text("—").tag(Optional<RosterEntry>.none)
                    ForEach(roster) { entry in
                        Text(entry.sortKey).tag(Optional(entry))
                    }
                }
                .frame(width: 130)
                .onChange(of: file.rosterEntry) { _, entry in
                    if let entry { file.name = entry.fullName; file.email = entry.email }
                }
            }

            Button(action: onRemove) {
                Image(systemName: "xmark").foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }
}

// MARK: - Data model

struct PendingFile: Identifiable {
    let id = UUID()
    let url: URL
    var name: String
    var email: String
    var rosterEntry: RosterEntry?
}

// MARK: - Dropped and copied files

enum PDFDrop {
    /// Loads the PDF file URLs from dropped items, in drop order, and calls `completion` on the
    /// main queue. Each item loads on a background queue; results are gathered under a lock.
    static func loadPDFURLs(from providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var found: [(Int, URL)] = []
        for (index, provider) in providers.enumerated() {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                defer { group.leave() }
                guard let url, url.pathExtension.lowercased() == "pdf" else { return }
                lock.lock(); found.append((index, url)); lock.unlock()
            }
        }
        group.notify(queue: .main) {
            completion(found.sorted { $0.0 < $1.0 }.map(\.1))
        }
    }

    /// A URL in `dir` named `fileName`, or "name 2.pdf", "name 3.pdf"... if that name is taken on
    /// disk or already used in this batch (`reserved`, compared case-insensitively).
    static func uniqueDestination(for fileName: String, in dir: URL, reserved: inout Set<String>) -> URL {
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var candidate = fileName
        var n = 2
        while reserved.contains(candidate.lowercased())
                || FileManager.default.fileExists(atPath: dir.appendingPathComponent(candidate).path) {
            candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            n += 1
        }
        reserved.insert(candidate.lowercased())
        return dir.appendingPathComponent(candidate)
    }
}
