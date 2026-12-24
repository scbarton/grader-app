import SwiftUI

struct AnnotationToolbar: ToolbarContent {
    @Binding var tool: AnnotationTool

    /// The key currently bound to `action` in Settings, for tooltips
    private func key(_ action: ShortcutAction) -> String {
        ShortcutSettings.shared.key(for: action).uppercased()
    }

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .principal) {

            ToolButton(label: "Select", icon: "arrow.up.left", active: tool == .pointer) {
                tool = .pointer
            }
            .help("Select annotation · click to select, then ⌫ or right-click to delete · shortcut: \(key(.pointer))")

            ToolButton(label: "Delete", icon: "trash", active: tool == .delete) {
                tool = .delete
            }
            .help("Delete annotation · click any annotation to remove it · shortcut: \(key(.delete))")

            ToolButton(label: "Grade", icon: "seal.fill", active: tool == .grade) {
                tool = .grade
            }
            .foregroundStyle(tool == .grade ? Color.white : Color(platform: GraderPalette.gradeText))
            .help("Place grade stamp · click where the targeted problem starts · shortcut: \(key(.grade))")

            ToolButton(label: "Comment", icon: "text.bubble", active: tool == .text) {
                tool = .text
            }
            .help("Add text comment · click anywhere on the PDF · shortcut: \(key(.comment))")

            ToolButton(label: "Highlight", icon: "highlighter", active: tool == .highlight) {
                tool = .highlight
            }
            .help("Highlight · drag a box over the area to highlight · shortcut: \(key(.highlight))")

            ToolButton(label: "Handwriting", icon: "pencil.and.scribble", active: tool == .ink) {
                tool = .ink
            }
            .help("Handwriting · drag to draw freehand ink · shortcut: \(key(.handwriting))")

            Divider()

            ForEach(AnnotationTool.StampType.allCases, id: \.self) { stampType in
                Button {
                    tool = .stamp(stampType)
                } label: {
                    Text(stampType.symbol)
                        .font(.system(size: 18))
                        .frame(width: 32, height: 22)
                }
                .background(tool == .stamp(stampType) ? Color.accentColor.opacity(0.15) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .help(stampType.label + " · select tool, then click on PDF")
            }
        }

        ToolbarItemGroup(placement: .principal) {
            Divider()

            Button {
                NotificationCenter.default.post(name: .movePageUp, object: nil)
            } label: {
                Label("Move Page Up", systemImage: "arrow.up")
                    .labelStyle(.iconOnly)
                    .frame(width: 28, height: 22)
            }
            .help("Move this page earlier in the document")

            Button {
                NotificationCenter.default.post(name: .movePageDown, object: nil)
            } label: {
                Label("Move Page Down", systemImage: "arrow.down")
                    .labelStyle(.iconOnly)
                    .frame(width: 28, height: 22)
            }
            .help("Move this page later in the document")

            Button {
                NotificationCenter.default.post(name: .rotatePage, object: nil)
            } label: {
                Label("Rotate Page", systemImage: "rotate.right")
                    .labelStyle(.iconOnly)
                    .frame(width: 28, height: 22)
            }
            .help("Rotate this page 90° · shortcut: \(key(.rotate))")
        }
    }
}

private struct ToolButton: View {
    let label: String
    let icon: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(label, systemImage: icon)
                .labelStyle(.iconOnly)
                .frame(width: 28, height: 22)
        }
        .background(active ? Color.accentColor.opacity(0.15) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}
