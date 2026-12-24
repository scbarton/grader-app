import SwiftUI
import SwiftData

struct RubricEditorView: View {
    @Bindable var assignment: Assignment
    @Binding var isPresented: Bool

    @Environment(\.modelContext) private var context
    @State private var newName = ""
    @State private var newMax = "10"
    @State private var itemPendingDelete: RubricItem?
    @FocusState private var nameFieldFocused: Bool

    private var nextProblemName: String {
        let nums = assignment.rubricItems.compactMap { item -> Int? in
            let s = item.name.trimmingCharacters(in: .whitespaces)
            guard s.count > 1, s.uppercased().hasPrefix("P"), let n = Int(s.dropFirst()) else { return nil }
            return n
        }
        return "P\((nums.max() ?? 0) + 1)"
    }

    private var sorted: [RubricItem] { assignment.sortedRubricItems }

    private func gradedCount(_ item: RubricItem) -> Int {
        assignment.students.filter { $0.score(for: item)?.points != nil }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Rubric — \(assignment.name)")
                    .font(.headline)
                Spacer()
                Picker("", selection: Binding(
                    get: { assignment.category },
                    set: { assignment.category = $0 }
                )) {
                    Text("Homework").tag(AssignmentCategory.homework)
                    Text("Quiz").tag(AssignmentCategory.quiz)
                }
                .pickerStyle(.segmented)
                .frame(width: 160)
            }
            .padding()

            Divider()

            HStack {
                Text("Problem")
                Spacer()
                Text("Pts").frame(width: 50, alignment: .trailing)
                Text("Score buttons").frame(width: 140, alignment: .leading)
                    .padding(.leading, RubricRowEditor.buttonsGap)
                Color.clear.frame(width: 16, height: 1)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.leading, 24)
            .padding(.trailing, 7)
            .padding(.vertical, 4)

            List {
                ForEach(sorted) { item in
                    RubricRowEditor(item: item) {
                        if gradedCount(item) > 0 { itemPendingDelete = item } else { delete(item) }
                    }
                }
                .onMove { from, to in
                    var items = sorted
                    items.move(fromOffsets: from, toOffset: to)
                    for (idx, item) in items.enumerated() { item.order = idx }
                }
            }
            .listStyle(.plain)
            .frame(minHeight: 200)

            Divider()

            // Add row
            HStack(spacing: 8) {
                TextField("Problem name", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: .infinity)
                    .focused($nameFieldFocused)
                TextField("Pts", text: $newMax)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 60)
                Button("Add") { addItem() }
                    .disabled(newName.isEmpty || Double(newMax) == nil)
            }
            .padding()

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text("D2L Grade Column Header")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("e.g. Homework 1 Points Grade <Numeric MaxPoints:50 Weight:10 …>",
                          text: $assignment.d2lColumnHeader)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
            }
            .padding()

            Divider()

            HStack {
                Spacer()
                Button("Done") {
                    try? context.save()
                    isPresented = false
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
        }
        .frame(width: 530, height: 540)
        .onAppear { newName = nextProblemName; nameFieldFocused = true }
        .confirmationDialog(
            "Delete \(itemPendingDelete?.name ?? "problem")?",
            isPresented: Binding(get: { itemPendingDelete != nil }, set: { if !$0 { itemPendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: itemPendingDelete
        ) { item in
            Button("Delete Problem", role: .destructive) { delete(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            let n = gradedCount(item)
            Text("\(n) student\(n == 1 ? " has a score" : "s have scores") for \(item.name). Deleting the problem deletes those scores. It can't be undone.")
        }
    }

    /// Removes the problem and, through the cascade, every student's score for it.
    private func delete(_ item: RubricItem) {
        assignment.rubricItems.removeAll { $0.id == item.id }
        context.delete(item)
        try? context.save()
    }

    private func addItem() {
        guard !newName.isEmpty, let max = Double(newMax) else { return }
        let order = (assignment.rubricItems.map(\.order).max() ?? -1) + 1
        let item = RubricItem(name: newName, maxPoints: max, order: order)
        assignment.rubricItems.append(item)
        // Every student gets an (ungraded) score right away, so keyboard grading works for the
        // new problem even before the score panel has shown it.
        for student in assignment.students { student.ensureScore(for: item) }
        newName = nextProblemName
        newMax = "10"
        nameFieldFocused = true
    }
}

struct RubricRowEditor: View {
    @Bindable var item: RubricItem
    let onDelete: () -> Void
    /// Extra space between the Pts and Score buttons columns (header uses it too)
    static let buttonsGap: CGFloat = 16

    var body: some View {
        HStack {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
            TextField("Name", text: $item.name)
            Spacer()
            TextField("Pts", value: $item.maxPoints, format: .number)
                .multilineTextAlignment(.trailing)
                .frame(width: 50)
            TextField(item.defaultQuickScores.map(\.pointsText).joined(separator: ", "), text: $item.quickScoresText)
                .frame(width: 140)
                .padding(.leading, RubricRowEditor.buttonsGap)
                .help("Score buttons: comma-separated points (empty = defaults)")
            Button(action: onDelete) {
                Image(systemName: "trash")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
        }
    }

}
