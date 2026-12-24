import SwiftData
import Foundation

// MARK: - Schema V1 (frozen)
//
// The store layout shipped through version 0.7. Do not edit: the migration plan identifies a
// course's store by comparing it with these exact stored properties and relationships.
// The current models live in Models.swift (GraderSchemaV2).

enum GraderSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    static var models: [any PersistentModel.Type] {
        [Assignment.self, RubricItem.self, Student.self, Score.self, RosterEntry.self]
    }

    @Model final class Assignment {
        var id: UUID = UUID()
        var name: String = ""
        var createdAt: Date = Date()
        var d2lColumnHeader: String = ""
        var categoryRaw: String = "homework"

        @Relationship(deleteRule: .cascade) var rubricItems: [RubricItem] = []
        @Relationship(deleteRule: .cascade) var students: [Student] = []

        init(name: String) { self.name = name }
    }

    @Model final class RubricItem {
        var id: UUID = UUID()
        var name: String = ""
        var maxPoints: Double = 10
        var order: Int = 0
        var stampPageIndex: Int? = nil
        var stampX: Double? = nil
        var stampY: Double? = nil
        var quickScoresText: String = ""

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
        var orgDefinedId: String = ""
        var username: String = ""

        @Relationship(deleteRule: .cascade) var scores: [Score] = []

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

        init(firstName: String, lastName: String, email: String) {
            self.firstName = firstName; self.lastName = lastName; self.email = email
        }
    }
}

// MARK: - Migration plan

enum GraderMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [GraderSchemaV1.self, GraderSchemaV2.self] }
    static var stages: [MigrationStage] { [v1ToV2] }

    /// V2 adds Score → RubricItem and Student → RosterEntry relationships, a fixed PDF folder per
    /// assignment, and drops the never-used Score.comment. The new relationships are filled in
    /// from the IDs and emails V1 already stored.
    static var v1ToV2: MigrationStage {
        .custom(fromVersion: GraderSchemaV1.self, toVersion: GraderSchemaV2.self,
                willMigrate: nil,
                didMigrate: { context in
                    try GraderSchemaV2.linkRelationships(in: context)
                })
    }
}

extension GraderSchemaV2 {
    /// Links each score to its rubric item and each student to the roster entry with the same
    /// (non-empty, unique) email. Safe to run more than once: it only fills links that are nil.
    static func linkRelationships(in context: ModelContext) throws {
        let items = try context.fetch(FetchDescriptor<RubricItem>())
        let itemsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for score in try context.fetch(FetchDescriptor<Score>()) where score.rubricItem == nil {
            score.rubricItem = itemsByID[score.rubricItemID]
        }
        let roster = try context.fetch(FetchDescriptor<RosterEntry>())
        for student in try context.fetch(FetchDescriptor<Student>()) where student.rosterEntry == nil {
            student.rosterEntry = RosterMatch.uniqueEntry(withEmail: student.email, in: roster)
        }
        try context.save()
    }
}
