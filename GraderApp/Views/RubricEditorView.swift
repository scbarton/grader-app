import SwiftUI
import SwiftData

struct RubricEditorView: View {
    @Bindable var assignment: Assignment
    @Binding var isPresented: Bool

    @State private var newName = ""
    @State private var newMax = "10"
    @FocusState private var nameFieldFocused: Bool

    private var nextProblemName: String {
        let nums = assignment.rubricItems.compactMap { item -> Int? in
            let s = item.name.trimmingCharacters(in: .whitespaces)
            guard s.count > 1, s.uppercased().hasPrefix("P"), let n = Int(s.dropFirst()) else { return nil }
            return n
        }
        return "P\((nums.max() ?? 0) + 1)"
    }

    private var sorted: [RubricItem] {
        assignment.rubricItems.sorted(by: { $0.order < $1.order })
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
                        assignment.rubricItems.removeAll { $0.id == item.id }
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
                Button("Done") { isPresented = false }
                    .buttonStyle(.borderedProminent)
            }
            .padding()
        }
        .frame(width: 530, height: 540)
        .onAppear { newName = nextProblemName; nameFieldFocused = true }
    }

    private func addItem() {
        guard !newName.isEmpty, let max = Double(newMax) else { return }
        let order = (assignment.rubricItems.map(\.order).max() ?? -1) + 1
        assignment.rubricItems.append(RubricItem(name: newName, maxPoints: max, order: order))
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
            TextField(item.defaultQuickScores.map(fmt).joined(separator: ", "), text: $item.quickScoresText)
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

    private func fmt(_ v: Double) -> String {
        v.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(v)) : String(format: "%g", v)
    }
}
