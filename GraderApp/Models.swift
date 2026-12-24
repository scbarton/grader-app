import SwiftData
import Foundation
import UniformTypeIdentifiers

// MARK: - Course bundle UTType

extension UTType {
    static let gradercourse = UTType(exportedAs: "org.powrbox.gradercourse")
}

// MARK: - Assignment category

enum AssignmentCategory: String {
    case homework
    case quiz
}

// MARK: - Current models
//
// The app uses the latest schema version through these aliases. Older versions, frozen for
// migration, live in SchemaV1.swift.

typealias Assignment  = GraderSchemaV2.Assignment
typealias RubricItem  = GraderSchemaV2.RubricItem
typealias Student     = GraderSchemaV2.Student
typealias Score       = GraderSchemaV2.Score
typealias RosterEntry = GraderSchemaV2.RosterEntry

enum GraderSchemaV2: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(2, 0, 0) }
    static var models: [any PersistentModel.Type] {
        [Assignment.self, RubricItem.self, Student.self, Score.self, RosterEntry.self]
    }

    @Model final class Assignment {
        var id: UUID = UUID()
        var name: String = ""
        var createdAt: Date = Date()
        var d2lColumnHeader: String = ""
        var categoryRaw: String = "homework"
        /// Folder under PDFs/ that new imports go to. Fixed at the first import, so renaming the
        /// assignment never moves files and look-alike names ("HW1", "hw1") never share a folder.
        var pdfFolder: String = ""

        @Relationship(deleteRule: .cascade) var rubricItems: [RubricItem] = []
        @Relationship(deleteRule: .cascade) var students: [Student] = []

        init(name: String) { self.name = name }
    }

    @Model final class RubricItem {
        var id: UUID = UUID()
        var name: String = ""
        var maxPoints: Double = 10
        var order: Int = 0
        // Quiz: shared stamp position in PDF page coordinates (nil = not yet placed)
        var stampPageIndex: Int? = nil
        var stampX: Double? = nil
        var stampY: Double? = nil
        // Comma-separated score-button values; empty = defaults derived from maxPoints
        var quickScoresText: String = ""

        /// Every student's score for this problem; deleting the problem deletes them.
        @Relationship(deleteRule: .cascade, inverse: \Score.rubricItem) var scores: [Score] = []

        init(name: String, maxPoints: Double, order: Int) {
            self.name = name; self.maxPoints = maxPoints; self.order = order
        }
    }

    @Model final class Student {
        var id: UUID = UUID()
        var name: String = ""
        var email: String = ""
        var fileName: String = ""
        var pdfRelativePath: String = ""
        /// D2L identity copied from the roster entry at import; the export falls back to these
        /// when the roster entry has since been deleted.
        var orgDefinedId: String = ""
        var username: String = ""

        @Relationship(deleteRule: .cascade) var scores: [Score] = []
        /// The roster entry chosen at import (or matched by email during migration).
        var rosterEntry: RosterEntry?

        init(name: String, email: String = "", fileName: String) {
            self.name = name; self.email = email; self.fileName = fileName
        }
    }

    @Model final class Score {
        var id: UUID = UUID()
        /// Kept alongside `rubricItem` for lookups and for stores linked before V2.
        var rubricItemID: UUID = UUID()
        var points: Double?
        var rubricItem: RubricItem?

        init(rubricItemID: UUID) { self.rubricItemID = rubricItemID }
    }

    @Model final class RosterEntry {
        var id: UUID = UUID()
        var lastName: String = ""
        var firstName: String = ""
        var email: String = ""
        var orgDefinedId: String = ""
        var username: String = ""

        @Relationship(deleteRule: .nullify, inverse: \Student.rosterEntry) var students: [Student] = []

        init(firstName: String, lastName: String, email: String) {
            self.firstName = firstName; self.lastName = lastName; self.email = email
        }
    }
}

// MARK: - Assignment helpers

extension GraderSchemaV2.Assignment {
    var maxPoints: Double { rubricItems.reduce(0) { $0 + $1.maxPoints } }

    var category: AssignmentCategory {
        get { AssignmentCategory(rawValue: categoryRaw) ?? .homework }
        set { categoryRaw = newValue.rawValue }
    }

    var sortedRubricItems: [RubricItem] { rubricItems.sorted { $0.order < $1.order } }

    /// Natural order, so "Smith 2" sorts before "Smith 10" and case doesn't matter.
    var sortedStudents: [Student] {
        students.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Points earned on this assignment's current problems. Scores left behind by a deleted
    /// problem never count.
    func total(for student: Student) -> Double {
        rubricItems.reduce(0) { $0 + (student.score(for: $1)?.points ?? 0) }
    }

    /// Number of current problems with a score entered.
    func gradedCount(for student: Student) -> Int {
        rubricItems.filter { student.score(for: $0)?.points != nil }.count
    }

    // MARK: PDF folder

    static func sanitizedFolderName(_ name: String) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Assignment" : cleaned
    }

    /// The folder under PDFs/ for new imports, chosen (and stored) the first time it is needed.
    /// Reuses the folder this assignment's PDFs are already in, unless another assignment uses
    /// the same folder (compared case-insensitively, as APFS does).
    func resolvePDFFolder(among all: [Assignment]) -> String {
        if !pdfFolder.isEmpty { return pdfFolder }
        let taken = Set(all.filter { $0.id != id }.flatMap { other in
            [other.pdfFolder] + other.students.compactMap(\.pdfFolderComponent)
        }.filter { !$0.isEmpty }.map { $0.lowercased() })
        var folder = students.compactMap(\.pdfFolderComponent).first ?? Self.sanitizedFolderName(name)
        if taken.contains(folder.lowercased()) {
            folder += " " + id.uuidString.prefix(8)
        }
        pdfFolder = folder
        return folder
    }
}

// MARK: - Student helpers

extension GraderSchemaV2.Student {
    func score(for item: RubricItem) -> Score? {
        scores.first { $0.rubricItemID == item.id }
    }

    /// The student's score for `item`, created (ungraded) if it doesn't exist yet, for example
    /// for a problem added after the student was imported.
    @discardableResult
    func ensureScore(for item: RubricItem) -> Score {
        if let existing = score(for: item) { return existing }
        let score = Score(rubricItemID: item.id)
        scores.append(score)   // inserts it into the student's context
        score.rubricItem = item
        return score
    }

    /// "PDFs/HW1/smith.pdf" → "HW1"
    var pdfFolderComponent: String? {
        let parts = pdfRelativePath.split(separator: "/")
        guard parts.count >= 3, parts[0] == "PDFs" else { return nil }
        return String(parts[1])
    }

    /// The roster entry that identifies this student for D2L: the one linked at import, or
    /// else the only roster entry with the same non-empty email.
    func rosterIdentity(in roster: [RosterEntry]) -> RosterEntry? {
        rosterEntry ?? RosterMatch.uniqueEntry(withEmail: email, in: roster)
    }
}

// MARK: - Rubric item helpers

extension GraderSchemaV2.RubricItem {
    var defaultQuickScores: [Double] {
        if maxPoints <= 5 { return stride(from: 0, through: maxPoints, by: 1).map { $0 } }
        return [0, 0.5, 0.75, 0.9, 1].map { $0 * maxPoints }
    }

    var quickScores: [Double] {
        let custom = Self.parseQuickScores(quickScoresText, max: maxPoints)
        return custom.isEmpty ? defaultQuickScores : custom
    }

    /// Parses "0, 2.5 5" into sorted, de-duplicated values clamped to 0...max.
    static func parseQuickScores(_ text: String, max: Double) -> [Double] {
        let values = text.split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .compactMap { Double($0) }
            .map { Swift.min(Swift.max(0, $0), max) }
        return Array(Set(values)).sorted()
    }
}

// MARK: - Roster entry helpers

extension GraderSchemaV2.RosterEntry {
    var fullName: String { "\(firstName) \(lastName)" }
    var sortKey: String { "\(lastName), \(firstName)" }
}

enum RosterMatch {
    /// The only roster entry whose email matches `email` (case-insensitive). Nil when the email
    /// is empty or several entries share it, so a blank email never matches anyone.
    static func uniqueEntry(withEmail email: String, in roster: [RosterEntry]) -> RosterEntry? {
        let key = email.trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty else { return nil }
        let matches = roster.filter { $0.email.trimmingCharacters(in: .whitespaces).lowercased() == key }
        return matches.count == 1 ? matches[0] : nil
    }
}

// MARK: - Points formatting and grade text

extension Double {
    /// Points for display and export: whole numbers without a decimal point, otherwise up to
    /// two decimals ("5", "7.5", "5.25").
    var pointsText: String {
        let rounded = (self * 100).rounded() / 100
        if rounded == rounded.rounded(), abs(rounded) < 1e15 { return String(Int(rounded)) }
        var text = String(format: "%.2f", rounded)
        while text.hasSuffix("0") { text.removeLast() }
        return text
    }
}

enum GradeText {
    /// Grade stamp text: "P1\n7.5 / 10"
    static func stamp(item: RubricItem, points: Double?) -> String {
        "\(item.name)\n\(points?.pointsText ?? "—") / \(item.maxPoints.pointsText)"
    }

    /// Grade summary text for the box on page 1.
    static func summary(rubric: [RubricItem], student: Student) -> String {
        var lines = ["Grade Summary"]
        var earned = 0.0, max = 0.0
        for item in rubric {
            let points = student.score(for: item)?.points
            earned += points ?? 0
            max += item.maxPoints
            lines.append("\(item.name): \(points?.pointsText ?? "—")/\(item.maxPoints.pointsText)")
        }
        lines.append("─────────────")
        let pct = max > 0 ? String(format: " (%.0f%%)", earned / max * 100) : ""
        lines.append("Total: \(earned.pointsText)/\(max.pointsText)\(pct)")
        return lines.joined(separator: "\n")
    }
}
