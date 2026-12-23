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

// MARK: - SwiftData models

@Model final class Assignment {
    var id: UUID = UUID()
    var name: String = ""
    var createdAt: Date = Date()
    var d2lColumnHeader: String = ""
    var categoryRaw: String = "homework"

    @Relationship(deleteRule: .cascade) var rubricItems: [RubricItem] = []
    @Relationship(deleteRule: .cascade) var students: [Student] = []

    var maxPoints: Double { rubricItems.reduce(0) { $0 + $1.maxPoints } }
    var category: AssignmentCategory {
        get { AssignmentCategory(rawValue: categoryRaw) ?? .homework }
        set { categoryRaw = newValue.rawValue }
    }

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

    init(name: String, maxPoints: Double, order: Int) {
        self.name = name; self.maxPoints = maxPoints; self.order = order
    }

    var defaultQuickScores: [Double] {
        if maxPoints <= 5 { return stride(from: 0, through: maxPoints, by: 1).map { $0 } }
        return [0, 0.5, 0.75, 0.9, 1].map { $0 * maxPoints }
    }

    var quickScores: [Double] {
        let custom = RubricItem.parseQuickScores(quickScoresText, max: maxPoints)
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

@Model final class Student {
    var id: UUID = UUID()
    var name: String = ""
    var email: String = ""
    var fileName: String = ""
    var pdfRelativePath: String = ""
    var orgDefinedId: String = ""
    var username: String = ""

    @Relationship(deleteRule: .cascade) var scores: [Score] = []

    var totalScore: Double { scores.compactMap(\.points).reduce(0, +) }

    init(name: String, email: String = "", fileName: String) {
        self.name = name; self.email = email; self.fileName = fileName
    }
}

@Model final class Score {
    var id: UUID = UUID()
    var rubricItemID: UUID = UUID()
    var points: Double?
    var comment: String = ""

    init(rubricItemID: UUID) { self.rubricItemID = rubricItemID }
}

@Model final class RosterEntry {
    var id: UUID = UUID()
    var lastName: String = ""
    var firstName: String = ""
    var email: String = ""
    var orgDefinedId: String = ""
    var username: String = ""

    var fullName: String { "\(firstName) \(lastName)" }
    var sortKey: String { "\(lastName), \(firstName)" }

    init(firstName: String, lastName: String, email: String) {
        self.firstName = firstName; self.lastName = lastName; self.email = email
    }
}
