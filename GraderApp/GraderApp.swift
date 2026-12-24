import SwiftUI
import SwiftData

@main
struct GraderApp: App {
    @State private var courseManager = CourseManager()
    @AppStorage(SettingsKey.showScorePanel) private var showScorePanel: Bool = true
    @AppStorage(SettingsKey.showScoreButtons) private var showScoreButtons: Bool = true
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                if courseManager.isOpen,
                   let container = courseManager.modelContainer,
                   let bundleURL = courseManager.bundleURL {
                    ContentView(bundleURL: bundleURL, courseManager: courseManager)
                        .modelContainer(container)
                        .id(courseManager.sessionID)
                } else {
                    CoursePicker(courseManager: courseManager)
                }
            }
            .frame(minWidth: 900, minHeight: 600)
            .onOpenURL { url in
                guard url.pathExtension == "gradercourse" else { return }
                do { try courseManager.open(url: url) }
                catch { NSAlert(error: error).runModal() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                courseManager.save()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { courseManager.save() }
            }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Course…") { courseManager.newCourse() }
                    .keyboardShortcut("n", modifiers: .command)
                Button("Open Course…") { courseManager.openExisting() }
                    .keyboardShortcut("o", modifiers: .command)
                Menu("Open Recent") {
                    if courseManager.recentURLs.isEmpty {
                        Text("No Recent Courses")
                    } else {
                        ForEach(courseManager.recentURLs, id: \.path) { url in
                            Button(url.deletingPathExtension().lastPathComponent) {
                                do { try courseManager.open(url: url) }
                                catch { NSAlert(error: error).runModal() }
                            }
                        }
                        Divider()
                        Button("Clear Menu") { courseManager.clearRecents() }
                    }
                }
                if courseManager.isOpen {
                    Divider()
                    Button("Close Course") { courseManager.closeCourse() }
                }
            }
            CommandGroup(after: .newItem) {
                Divider()
                Button("Export Graded PDFs…") {
                    NotificationCenter.default.post(name: .exportGradedPDFs, object: nil)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Export Grades as CSV…") {
                    NotificationCenter.default.post(name: .exportGradesCSV, object: nil)
                }
            }
            CommandGroup(replacing: .sidebar) {
                Button("Left Sidebar") {
                    NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("[", modifiers: .control)
                Button(showScorePanel ? "Hide Right Sidebar" : "Show Right Sidebar") {
                    showScorePanel.toggle()
                }
                .keyboardShortcut("]", modifiers: .control)
                Divider()
                Button(showScoreButtons ? "Hide Score Buttons" : "Show Score Buttons") {
                    showScoreButtons.toggle()
                }
            }
        }

        Settings {
            TabView {
                AnnotationSettingsView()
                    .tabItem { Label("Annotations", systemImage: "textformat.size") }
                ShortcutSettingsView()
                    .tabItem { Label("Shortcuts", systemImage: "keyboard") }
            }
        }
    }
}

/// UserDefaults keys shared by more than one view.
enum SettingsKey {
    static let showScorePanel = "showScorePanel"
    static let showScoreButtons = "showScoreButtons"
}

/// App-wide commands, posted by menus, toolbar buttons and key handlers.
extension Notification.Name {
    static let exportGradedPDFs   = Notification.Name("GraderApp.exportGradedPDFs")
    static let exportGradesCSV    = Notification.Name("GraderApp.exportGradesCSV")
    static let navigateStudent    = Notification.Name("GraderApp.navigateStudent")
    static let navigateRubricItem = Notification.Name("GraderApp.navigateRubricItem")
    static let movePageUp         = Notification.Name("GraderApp.movePageUp")
    static let movePageDown       = Notification.Name("GraderApp.movePageDown")
    static let rotatePage         = Notification.Name("GraderApp.rotatePage")
}

extension Array {
    /// The element `offset` places after `index`, wrapping around at either end.
    func cycled(from index: Int, by offset: Int) -> Element? {
        guard !isEmpty else { return nil }
        return self[((index + offset) % count + count) % count]
    }
}
