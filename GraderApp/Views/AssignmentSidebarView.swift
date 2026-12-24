import SwiftUI
import SwiftData

/// Bundles the target assignment with any dropped file URLs so the importer sheet
/// is presented from a single atomic value (no stale sibling-@State on drop).
private struct ImportRequest: Identifiable {
    let id = UUID()
    let assignment: Assignment
    let urls: [URL]
}

/// A deletion waiting for the user to confirm it.
private enum PendingDeletion {
    case assignment(Assignment)
    case student(Student, from: Assignment)

    var title: String {
        switch self {
        case .assignment(let a):        "Delete \u{201C}\(a.name)\u{201D}?"
        case .student(let s, let a):    "Remove \(s.name) from \(a.name)?"
        }
    }

    var message: String {
        switch self {
        case .assignment(let a):
            let n = a.students.count
            return "This deletes the rubric and the scores of \(n) student\(n == 1 ? "" : "s"). It can't be undone. The PDFs stay in the course folder."
        case .student:
            return "This deletes the student's scores for this assignment. It can't be undone. The PDF stays in the course folder."
        }
    }

    var buttonTitle: String {
        switch self {
        case .assignment: "Delete Assignment"
        case .student:    "Remove Student"
        }
    }
}

struct AssignmentSidebarView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Assignment.name) private var assignments: [Assignment]
    @Query(sort: \RosterEntry.lastName) private var roster: [RosterEntry]

    let bundleURL: URL
    @Binding var selectedAssignment: Assignment?
    @Binding var selectedStudent: Student?

    @State private var showingNewAssignment = false
    @State private var showingRoster = false
    @State private var expandedIDs: Set<UUID> = []
    // Single atomic value so the target assignment and its dropped URLs are always
    // presented together — avoids the .sheet(item:) race where a sibling @State
    // (the URL list) is read stale and the importer opens empty.
    @State private var importRequest: ImportRequest?
    @State private var rubricAssignment: Assignment?
    @State private var d2lExportAssignment: Assignment?
    @State private var pendingDeletion: PendingDeletion?

    // Plain String sort puts "Hw10"/"Hw11" before "Hw2"; natural sort orders them numerically.
    private var sortedAssignments: [Assignment] {
        assignments.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        List(selection: $selectedStudent) {
            ForEach(sortedAssignments) { assignment in
                AssignmentSection(
                    assignment: assignment,
                    bundleURL: bundleURL,
                    isExpanded: Binding(
                        get: { expandedIDs.contains(assignment.id) },
                        set: { if $0 { expandedIDs.insert(assignment.id) } else { expandedIDs.remove(assignment.id) } }
                    ),
                    onRemoveStudent: { pendingDeletion = .student($0, from: assignment) },
                    onEditRubric:   { rubricAssignment = assignment },
                    onImport:       { importRequest = ImportRequest(assignment: assignment, urls: []) },
                    onDropFiles:    { urls in importRequest = ImportRequest(assignment: assignment, urls: urls) },
                    onExport:       { PDFExporter.showExportPanel(for: assignment, bundleURL: bundleURL) },
                    onExportGrades: { CSVExporter.exportGrades(assignment: assignment, roster: roster) },
                    onExportD2L:    {
                        if assignment.d2lColumnHeader.isEmpty {
                            d2lExportAssignment = assignment
                        } else {
                            CSVExporter.exportD2L(assignment: assignment, roster: roster, columnHeader: assignment.d2lColumnHeader)
                        }
                    },
                    onDelete:       { pendingDeletion = .assignment(assignment) }
                )
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Grader")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                Button { showingNewAssignment = true } label: {
                    Label("New Assignment", systemImage: "plus.circle")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                Divider().frame(height: 20)
                Button { showingRoster = true } label: {
                    Label("Roster", systemImage: "person.3")
                        .labelStyle(.iconOnly)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .help("Edit class roster")
            }
            .background(.bar)
        }
        .onChange(of: selectedStudent) { _, student in
            if let student {
                selectedAssignment = assignments.first { $0.students.contains(student) }
            }
        }
        .confirmationDialog(
            pendingDeletion?.title ?? "",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { deletion in
            Button(deletion.buttonTitle, role: .destructive) { perform(deletion) }
            Button("Cancel", role: .cancel) {}
        } message: { deletion in
            Text(deletion.message)
        }
        .sheet(isPresented: $showingNewAssignment) {
            NewAssignmentSheet(isPresented: $showingNewAssignment)
        }
        .sheet(item: $rubricAssignment) { assignment in
            RubricEditorView(
                assignment: assignment,
                isPresented: Binding(
                    get: { rubricAssignment != nil },
                    set: { if !$0 { rubricAssignment = nil } }
                )
            )
        }
        .sheet(item: $importRequest) { req in
            ImporterView(
                assignment: req.assignment,
                isPresented: Binding(
                    get: { importRequest != nil },
                    set: { if !$0 { importRequest = nil } }
                ),
                roster: roster,
                bundleURL: bundleURL,
                initialURLs: req.urls
            )
        }
        .sheet(isPresented: $showingRoster) {
            RosterView(isPresented: $showingRoster)
        }
        .sheet(item: $d2lExportAssignment) { assignment in
            D2LExportSheet(assignment: assignment, roster: roster, isPresented: Binding(
                get: { d2lExportAssignment != nil },
                set: { if !$0 { d2lExportAssignment = nil } }
            ))
        }
    }

    private func perform(_ deletion: PendingDeletion) {
        switch deletion {
        case .assignment(let a):     deleteAssignment(a)
        case .student(let s, let a): removeStudent(s, from: a)
        }
        try? context.save()
    }

    private func removeStudent(_ student: Student, from assignment: Assignment) {
        assignment.students.removeAll { $0.id == student.id }
        context.delete(student)
        if selectedStudent?.id == student.id { selectedStudent = nil }
    }

    private func deleteAssignment(_ assignment: Assignment) {
        if selectedAssignment?.id == assignment.id {
            selectedAssignment = nil
            selectedStudent = nil
        }
        context.delete(assignment)
    }
}

private struct AssignmentSection: View {
    let assignment: Assignment
    let bundleURL: URL
    @Binding var isExpanded: Bool
    let onRemoveStudent: (Student) -> Void
    let onEditRubric: () -> Void
    let onImport: () -> Void
    let onDropFiles: ([URL]) -> Void
    let onExport: () -> Void
    let onExportGrades: () -> Void
    let onExportD2L: () -> Void
    let onDelete: () -> Void

    @State private var isDropTargeted = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(assignment.sortedStudents) { student in
                StudentRow(student: student, assignment: assignment)
                    .tag(student)
                    .contextMenu {
                        Button("Reveal in Finder") {
                            guard !student.pdfRelativePath.isEmpty else { return }
                            NSWorkspace.shared.activateFileViewerSelecting(
                                [bundleURL.appendingPathComponent(student.pdfRelativePath)]
                            )
                        }
                        .disabled(student.pdfRelativePath.isEmpty)
                        Button("Export PDF…") {
                            PDFExporter.exportSingle(student: student, bundleURL: bundleURL)
                        }
                        Divider()
                        Button("Remove Student", role: .destructive) {
                            onRemoveStudent(student)
                        }
                    }
            }
        } label: {
            HStack {
                Text(assignment.name).font(.headline).foregroundStyle(isDropTargeted ? Color.accentColor : .primary)
                    .contentShape(Rectangle())
                    .onTapGesture { isExpanded.toggle() }
                Spacer()
                Button {
                    let menu = NSMenu()
                    menu.addItem(withTitle: "Edit Rubric…",          action: onEditRubric)
                    menu.addItem(withTitle: "Import PDFs…",          action: onImport)
                    menu.addItem(withTitle: "Export Graded PDFs…",   action: onExport)
                    menu.addItem(withTitle: "Export Grades…",        action: onExportGrades)
                    menu.addItem(withTitle: "Export Grades for D2L…",action: onExportD2L)
                    menu.addItem(.separator())
                    menu.addItem(withTitle: "Delete Assignment", action: onDelete, destructive: true)
                    if let event = NSApp.currentEvent {
                        NSMenu.popUpContextMenu(menu, with: event, for: NSView())
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .onTapGesture {}
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                PDFDrop.loadPDFURLs(from: providers) { urls in
                    if !urls.isEmpty { onDropFiles(urls) }
                }
                return true
            }
        }
    }
}

private extension NSMenu {
    func addItem(withTitle title: String, action: @escaping () -> Void, destructive: Bool = false) {
        let holder = MenuActionHolder(action)
        let item = NSMenuItem(title: title, action: #selector(MenuActionHolder.invoke), keyEquivalent: "")
        item.target = holder
        item.representedObject = holder
        if destructive {
            item.attributedTitle = NSAttributedString(
                string: title, attributes: [.foregroundColor: NSColor.systemRed])
        }
        addItem(item)
    }
}

private class MenuActionHolder: NSObject {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func invoke() { action() }
}

struct StudentRow: View {
    let student: Student
    let assignment: Assignment

    private var gradedCount: Int { assignment.gradedCount(for: student) }
    private var totalItems: Int { assignment.rubricItems.count }
    private var isComplete: Bool { gradedCount == totalItems && totalItems > 0 }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(student.name).font(.body)
                if totalItems > 0 {
                    Text("\(assignment.total(for: student).pointsText) / \(assignment.maxPoints.pointsText) pts")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if isComplete {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
            } else if gradedCount > 0 {
                Text("\(gradedCount)/\(totalItems)").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 1)
    }
}

struct NewAssignmentSheet: View {
    @Environment(\.modelContext) private var context
    @Binding var isPresented: Bool
    @State private var name = ""

    var body: some View {
        VStack(spacing: 20) {
            Text("New Assignment").font(.headline)
            TextField("Assignment name (e.g. HW1, Midterm)", text: $name)
                .textFieldStyle(.roundedBorder).frame(width: 300)
            HStack {
                Button("Cancel") { isPresented = false }
                Button("Create") {
                    guard !name.isEmpty else { return }
                    context.insert(Assignment(name: name))
                    isPresented = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.isEmpty)
            }
        }
        .padding(24).frame(width: 360)
    }
}

struct D2LExportSheet: View {
    let assignment: Assignment
    let roster: [RosterEntry]
    @Binding var isPresented: Bool
    @State private var columnHeader = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export Grades for D2L").font(.headline)
            Text("Paste the column header string from your D2L grade export file.\nExample: Homework 1 Points Grade <Numeric MaxPoints:50 Weight:10 Category:Homework CategoryWeight:20>")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Column header", text: $columnHeader)
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
                .onSubmit { if !columnHeader.isEmpty { export() } }
            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }
                Button("Export…") { export() }
                    .buttonStyle(.borderedProminent)
                    .disabled(columnHeader.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520)
        .onAppear { fieldFocused = true }
    }

    private func export() {
        isPresented = false
        CSVExporter.exportD2L(assignment: assignment, roster: roster, columnHeader: columnHeader)
    }
}
