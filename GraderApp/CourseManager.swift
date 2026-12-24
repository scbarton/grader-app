import AppKit
import SwiftData
import UniformTypeIdentifiers
import os

@MainActor
@Observable
final class CourseManager {
    var bundleURL: URL?
    var modelContainer: ModelContainer?
    /// New for every open, even of the same course, so the window rebuilds its views instead of
    /// keeping selections that point into the previous course's container.
    private(set) var sessionID = UUID()
    var isOpen: Bool { bundleURL != nil && modelContainer != nil }

    private static let log = Logger(subsystem: "org.powrbox.grader", category: "course")
    private(set) var recentURLs: [URL] = []

    private static let recentsKey = "GraderApp.recentCourses"
    private static let maxRecents = 10

    // Track whether we hold an active security scope that needs to be stopped on close
    private var securityScopedURL: URL?
    private var securityScopedAccessing = false

    init() {
        recentURLs = resolveBookmarks()
    }

    // MARK: - Create / Open

    func newCourse() {
        let panel = NSSavePanel()
        panel.message = "Choose a location for your new course"
        panel.nameFieldStringValue = "My Course"
        panel.allowedContentTypes = [.gradercourse]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK else { return }

        var url = panel.url!
        if url.pathExtension.lowercased() != "gradercourse" {
            url = url.appendingPathExtension("gradercourse")
        }

        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try open(url: url)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    func openExisting() {
        let panel = NSOpenPanel()
        panel.message = "Open a Grader course"
        panel.allowedContentTypes = [.gradercourse]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try open(url: url) } catch { NSAlert(error: error).runModal() }
    }

    func open(url: URL) throws {
        closeCourse()

        // Start security scope (needed when URL comes from a stored bookmark;
        // returns false but is harmless for NSOpenPanel/file-association URLs)
        let accessing = url.startAccessingSecurityScopedResource()
        securityScopedURL = url
        securityScopedAccessing = accessing

        let container: ModelContainer
        do {
            container = try Self.makeContainer(storeURL: url.appendingPathComponent("course.sqlite"))
        } catch {
            if accessing { url.stopAccessingSecurityScopedResource() }
            securityScopedURL = nil
            securityScopedAccessing = false
            throw error
        }
        modelContainer = container
        bundleURL = url
        sessionID = UUID()

        // Ensure PDFs directory exists
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent("PDFs"),
            withIntermediateDirectories: true
        )

        addToRecents(url)
    }

    /// Opens the store, migrating it to the current schema. A store last saved by a build older
    /// than schema V1 (for example, before score buttons existed) matches no version in the plan,
    /// so it is first brought up to V1 with an inferred migration and the plan then runs again.
    static func makeContainer(storeURL: URL) throws -> ModelContainer {
        let schema = Schema(versionedSchema: GraderSchemaV2.self)
        let config = ModelConfiguration(schema: schema, url: storeURL)
        do {
            return try ModelContainer(for: schema, migrationPlan: GraderMigrationPlan.self, configurations: config)
        } catch {
            log.notice("Staged migration failed (\(error.localizedDescription, privacy: .public)); upgrading to V1 first")
            do {
                let v1 = Schema(versionedSchema: GraderSchemaV1.self)
                let legacy = try ModelContainer(for: v1, configurations: ModelConfiguration(schema: v1, url: storeURL))
                try legacy.mainContext.save()
            }
            return try ModelContainer(for: schema, migrationPlan: GraderMigrationPlan.self, configurations: config)
        }
    }

    /// Writes pending SwiftData changes now rather than waiting for autosave.
    func save() {
        guard let context = modelContainer?.mainContext, context.hasChanges else { return }
        do { try context.save() } catch {
            Self.log.error("Course save failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Recents (security-scoped bookmarks for sandbox compatibility)

    private func addToRecents(_ url: URL) {
        guard let bookmark = try? url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) else { return }

        var bookmarks = storedBookmarks()
        // Remove stale entry for same path
        bookmarks = bookmarks.filter { data in
            var stale = false
            let existing = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                                    relativeTo: nil, bookmarkDataIsStale: &stale)
            return existing?.path != url.path
        }
        bookmarks.insert(bookmark, at: 0)
        if bookmarks.count > Self.maxRecents { bookmarks = Array(bookmarks.prefix(Self.maxRecents)) }
        UserDefaults.standard.set(bookmarks, forKey: Self.recentsKey)
        recentURLs = resolve(bookmarks)
    }

    private func resolveBookmarks() -> [URL] {
        resolve(storedBookmarks())
    }

    private func storedBookmarks() -> [Data] {
        (UserDefaults.standard.array(forKey: Self.recentsKey) as? [Data]) ?? []
    }

    private func resolve(_ bookmarks: [Data]) -> [URL] {
        bookmarks.compactMap { data in
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                                     relativeTo: nil, bookmarkDataIsStale: &stale),
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            return url
        }
    }

    func clearRecents() {
        UserDefaults.standard.removeObject(forKey: Self.recentsKey)
        recentURLs = []
    }

    /// Saves, releases the store, and only then gives up file access, so the final write
    /// happens while the course folder is still reachable under the sandbox.
    func closeCourse() {
        save()
        modelContainer = nil
        bundleURL = nil
        if securityScopedAccessing {
            securityScopedURL?.stopAccessingSecurityScopedResource()
        }
        securityScopedURL = nil
        securityScopedAccessing = false
    }
}
