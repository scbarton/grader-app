import SwiftUI

struct ScorePanelView: View {
    @Bindable var student: Student
    let assignment: Assignment
    @Binding var targetedRubricItem: RubricItem?

    private var sortedRubric: [RubricItem] {
        assignment.rubricItems.sorted(by: { $0.order < $1.order })
    }

    private func score(for item: RubricItem) -> Score? {
        student.scores.first { $0.rubricItemID == item.id }
    }

    private func ensureScore(for item: RubricItem) -> Score {
        if let existing = score(for: item) { return existing }
        let s = Score(rubricItemID: item.id)
        student.scores.append(s)
        return s
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text(student.name)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(.bar)

            Divider()

            if sortedRubric.isEmpty {
                ContentUnavailableView(
                    "No Rubric",
                    systemImage: "list.bullet.rectangle",
                    description: Text("Add problems in the rubric editor")
                )
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(sortedRubric) { item in
                            ScoreRow(
                                item: item,
                                score: ensureScore(for: item),
                                isTargeted: targetedRubricItem?.id == item.id,
                                onTarget: { targetedRubricItem = item }
                            )
                            Divider()
                        }
                    }
                }

                Divider()

                // Total
                HStack {
                    Text("Total")
                        .font(.headline)
                    Spacer()
                    let total = student.totalScore
                    let max = assignment.maxPoints
                    Text("\(total, specifier: "%.1f") / \(max, specifier: "%.0f")")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(scoreColor(total: total, max: max))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(.bar)

                if !assignment.d2lColumnHeader.isEmpty {
                    Divider()
                    Text(assignment.d2lColumnHeader)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func scoreColor(total: Double, max: Double) -> Color {
        guard max > 0 else { return .primary }
        let pct = total / max
        if pct >= 0.9 { return .green }
        if pct >= 0.7 { return .primary }
        return .red
    }
}

struct ScoreRow: View {
    let item: RubricItem
    @Bindable var score: Score
    var isTargeted: Bool = false
    var onTarget: () -> Void = {}

    @State private var pointsText: String = ""
    @State private var editingButtons = false
    @FocusState private var isPointsFocused: Bool
    @AppStorage("showScoreButtons") private var showScoreButtons: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Button(action: onTarget) {
                    Text(isTargeted ? "🎯" : "◎")
                        .font(.system(size: isTargeted ? 15 : 13))
                        .opacity(isTargeted ? 1 : 0.35)
                }
                .buttonStyle(.borderless)
                .help(isTargeted ? "Targeted — click PDF in grade mode to stamp" : "Target this problem")
                Text(item.name)
                    .font(.subheadline)
                    .lineLimit(1)
                    .fontWeight(isTargeted ? .bold : .medium)
                    .foregroundStyle(isTargeted ? Color.accentColor : .primary)
                Spacer()
                HStack(spacing: 4) {
                    TextField("—", text: $pointsText)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 44)
                        .focused($isPointsFocused)
                        .onAppear { pointsText = score.points.map { formatPts($0) } ?? "" }
                        .onChange(of: score.points) { _, val in
                            if !isPointsFocused {
                                pointsText = val.map { formatPts($0) } ?? ""
                            }
                        }
                        .onChange(of: isPointsFocused) { _, focused in
                            if focused { onTarget() } else { commitPoints() }
                        }
                        .onChange(of: pointsText) { _, text in
                            if isPointsFocused { applyLive(text) }
                        }
                        .onSubmit { commitPoints() }
                        .onExitCommand { clearScore() }  // Escape
                    Text("/ \(item.maxPoints, specifier: "%.0f")")
                        .foregroundStyle(.secondary)
                        .font(.subheadline)
                        .lineLimit(1)
                        .fixedSize()
                }
            }

            if showScoreButtons {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(item.quickScores, id: \.self) { val in
                            Button(formatPts(val)) {
                                onTarget()
                                score.points = val
                                pointsText = formatPts(val)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .foregroundStyle(score.points == val ? .white : .primary)
                            .background(score.points == val ? Color.accentColor : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        if score.points != nil {
                            Button(action: clearScore) {
                                Image(systemName: "xmark")
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.mini)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                .contextMenu {
                    Button("Edit Score Buttons…") { editingButtons = true }
                    if !item.quickScoresText.isEmpty {
                        Button("Reset Score Buttons") { item.quickScoresText = "" }
                    }
                }
                .popover(isPresented: $editingButtons, arrowEdge: .leading) {
                    QuickScoresEditor(item: item)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isTargeted ? Color.accentColor.opacity(0.10) : Color.clear)
        .contentShape(Rectangle())
        // Simultaneous so the text field and buttons still get their own clicks
        .simultaneousGesture(TapGesture().onEnded { onTarget() })
    }

    // Update the score as each character is typed; formatting waits for commitPoints.
    private func applyLive(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespaces)
        if clean.isEmpty {
            score.points = nil
        } else if let val = Double(clean) {
            score.points = min(max(0, val), item.maxPoints)
        }
    }

    private func commitPoints() {
        let clean = pointsText.trimmingCharacters(in: .whitespaces)
        if clean.isEmpty {
            score.points = nil
        } else if let val = Double(clean) {
            let clamped = min(max(0, val), item.maxPoints)
            score.points = clamped
            pointsText = formatPts(clamped)
        } else {
            pointsText = score.points.map { formatPts($0) } ?? ""
        }
    }

    private func clearScore() {
        score.points = nil
        pointsText = ""
    }

    private func formatPts(_ val: Double) -> String {
        val.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(val)) : String(format: "%.1f", val)
    }
}

/// Popover for editing one problem's score-button values (shared by every student).
private struct QuickScoresEditor: View {
    let item: RubricItem
    @State private var draft = ""
    @Environment(\.dismiss) private var dismiss

    private var preview: [Double] {
        let parsed = RubricItem.parseQuickScores(draft, max: item.maxPoints)
        return parsed.isEmpty ? item.defaultQuickScores : parsed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Score buttons for \(item.name)")
                .font(.headline)
            TextField(item.defaultQuickScores.map(fmt).joined(separator: ", "), text: $draft)
                .frame(width: 220)
                .onSubmit(save)
            Text("Comma-separated points, 0 to \(fmt(item.maxPoints)). Leave empty for defaults.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Buttons: " + preview.map(fmt).joined(separator: "  "))
                .font(.caption.monospacedDigit())
            HStack {
                Button("Use Defaults") { draft = "" }
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
        .frame(width: 250)
        .onAppear {
            let custom = RubricItem.parseQuickScores(item.quickScoresText, max: item.maxPoints)
            draft = custom.map(fmt).joined(separator: ", ")
        }
    }

    private func save() {
        let values = RubricItem.parseQuickScores(draft, max: item.maxPoints)
        item.quickScoresText = values.map(fmt).joined(separator: ", ")
        dismiss()
    }

    private func fmt(_ v: Double) -> String {
        v.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(v)) : String(format: "%g", v)
    }
}
