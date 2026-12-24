import SwiftUI
import SwiftData

struct ContentView: View {
    let bundleURL: URL
    let courseManager: CourseManager

    @Query(sort: \RosterEntry.lastName) private var roster: [RosterEntry]

    @State private var selectedAssignment: Assignment?
    @State private var selectedStudent: Student?
    @State private var annotationTool: AnnotationTool = .pointer
    @State private var targetedRubricItem: RubricItem?
    @AppStorage(SettingsKey.showScorePanel) private var showScorePanel: Bool = true
    @AppStorage(SettingsKey.showScoreButtons) private var showScoreButtons: Bool = true

    var body: some View {
        NavigationSplitView {
            AssignmentSidebarView(
                bundleURL: bundleURL,
                selectedAssignment: $selectedAssignment,
                selectedStudent: $selectedStudent
            )
        } detail: {
            if let student = selectedStudent, let assignment = selectedAssignment {
                // Read every score, problem name and max here so SwiftUI tracks them and calls
                // PDFViewerView.updateNSView → refreshGradeAnnotations when any of them changes.
                let _ = student.scores.map { $0.points }
                let _ = assignment.rubricItems.map { ($0.name, $0.maxPoints) }
                HStack(spacing: 0) {
                    PDFViewerView(student: student, assignment: assignment, bundleURL: bundleURL, tool: $annotationTool, targetedRubricItem: targetedRubricItem)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if showScorePanel {
                        let panelWidth: CGFloat = showScoreButtons ? 280 : 200
                        Divider()
                        ScorePanelView(student: student, assignment: assignment, targetedRubricItem: $targetedRubricItem)
                            .id(student.id)  // fresh row state (typed text) for each student
                            .frame(minWidth: panelWidth, maxWidth: panelWidth, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .toolbar {
                    AnnotationToolbar(tool: $annotationTool)
                }
            } else {
                ContentUnavailableView(
                    "Select a Student",
                    systemImage: "doc.text",
                    description: Text("Choose an assignment and student from the sidebar")
                )
            }
        }
        .onChange(of: selectedAssignment) { _, assignment in
            // Auto-target first rubric item when switching assignments
            let sorted = assignment?.sortedRubricItems ?? []
            if !sorted.contains(where: { $0.id == targetedRubricItem?.id }) {
                targetedRubricItem = sorted.first
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .exportGradedPDFs)) { _ in
            if let assignment = selectedAssignment {
                PDFExporter.showExportPanel(for: assignment, bundleURL: bundleURL)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .exportGradesCSV)) { _ in
            if let assignment = selectedAssignment {
                CSVExporter.exportGrades(assignment: assignment, roster: roster)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .navigateRubricItem)) { note in
            guard let delta = note.object as? Int, let assignment = selectedAssignment else { return }
            let sorted = assignment.sortedRubricItems
            let index = sorted.firstIndex { $0.id == targetedRubricItem?.id }
            targetedRubricItem = index.flatMap { sorted.cycled(from: $0, by: delta) } ?? sorted.first
        }
        .onReceive(NotificationCenter.default.publisher(for: .navigateStudent)) { note in
            guard let delta = note.object as? Int, let assignment = selectedAssignment else { return }
            let students = assignment.sortedStudents
            let index = students.firstIndex { $0.id == selectedStudent?.id }
            selectedStudent = index.flatMap { students.cycled(from: $0, by: delta) } ?? students.first
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button("Close Course", systemImage: "xmark.circle") {
                    courseManager.closeCourse()
                }
                .help("Close this course and return to the picker")
            }
        }
    }
}
