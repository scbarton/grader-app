import AppKit
import Foundation

// MARK: - CSV reading and writing

enum CSVCodec {
    /// Parses CSV text (RFC 4180): quoted fields may contain commas, line breaks and doubled
    /// quotes (""). Blank lines are dropped. A leading byte-order mark is ignored.
    static func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var chars = text.hasPrefix("\u{FEFF}") ? Substring(text.dropFirst()) : Substring(text)
        func endRow() {
            row.append(field); field = ""
            if !(row.count == 1 && row[0].trimmingCharacters(in: .whitespaces).isEmpty) { rows.append(row) }
            row = []
        }
        while let ch = chars.popFirst() {
            if inQuotes {
                if ch == "\"" {
                    if chars.first == "\"" { field.append("\""); chars.removeFirst() } else { inQuotes = false }
                } else {
                    field.append(ch)
                }
            } else {
                switch ch {
                case "\"": inQuotes = true
                case ",": row.append(field); field = ""
                case "\r\n", "\n", "\r": endRow()
                default: field.append(ch)
                }
            }
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }

    static func encode(_ rows: [[String]]) -> String {
        rows.map { row in
            row.map { cell in
                cell.contains(",") || cell.contains("\"") || cell.contains("\n") || cell.contains("\r")
                    ? "\"\(cell.replacingOccurrences(of: "\"", with: "\"\""))\""
                    : cell
            }.joined(separator: ",")
        }.joined(separator: "\n")
    }

    /// Header names lowercased and trimmed, for column lookups.
    static func normalizedHeader(_ row: [String]) -> [String] {
        row.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
    }
}

enum D2L {
    /// D2L prefixes OrgDefinedId and Username with "#" so spreadsheets keep them as text.
    static func stripHash(_ value: String) -> String {
        let v = value.trimmingCharacters(in: .whitespaces)
        return v.hasPrefix("#") ? String(v.dropFirst()) : v
    }

    static func addHash(_ value: String) -> String {
        let v = stripHash(value)
        return v.isEmpty ? "" : "#\(v)"
    }
}

// MARK: - Grade exports

enum CSVExporter {
    /// Full grade breakdown: identity columns, one column per rubric item, then the totals.
    /// Not a D2L import file: D2L only accepts columns matching existing grade items.
    static func exportGrades(assignment: Assignment, roster: [RosterEntry]) {
        let rubric = assignment.sortedRubricItems
        let maxPoints = assignment.maxPoints

        var rows: [[String]] = []
        var header = ["OrgDefinedId", "Username", "Last Name", "First Name", "Email"]
        header += rubric.map(\.name)
        header += ["Total", "Max", "Pct"]
        rows.append(header)

        for student in assignment.sortedStudents {
            let (orgId, uname) = identity(of: student, roster: roster)
            let (last, first) = splitName(student.name)
            var row = [orgId, uname, last, first, student.email]
            for item in rubric {
                // Ungraded stays blank rather than 0, so it reads differently from a real zero.
                row.append(student.score(for: item)?.points.map(\.pointsText) ?? "")
            }
            let total = assignment.total(for: student)
            let pct = maxPoints > 0 ? String(format: "%.1f%%", total / maxPoints * 100) : ""
            row += [total.pointsText, maxPoints.pointsText, pct]
            rows.append(row)
        }

        save(rows: rows, suggestedName: "\(assignment.name) Grades.csv")
    }

    // MARK: - D2L ID import

    /// Parse a D2L grade export CSV and populate orgDefinedId/username on matching roster entries (by email).
    @discardableResult
    static func importD2LIds(into roster: [RosterEntry], from url: URL) -> (matched: Int, skipped: Int) {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return (0, 0) }
        let rows = CSVCodec.parse(raw)
        guard rows.count >= 2 else { return (0, 0) }

        let header = CSVCodec.normalizedHeader(rows[0])
        guard let idIdx    = header.firstIndex(of: "orgdefinedid"),
              let userIdx  = header.firstIndex(of: "username"),
              let emailIdx = header.firstIndex(of: "email") else { return (0, 0) }

        var matched = 0, skipped = 0
        for cols in rows.dropFirst() {
            guard cols.count > max(idIdx, userIdx, emailIdx) else { continue }
            let orgId = D2L.stripHash(cols[idIdx])
            let email = cols[emailIdx].trimmingCharacters(in: .whitespaces)
            guard !email.isEmpty, !orgId.isEmpty else { continue }
            if let entry = RosterMatch.uniqueEntry(withEmail: email, in: roster) {
                entry.orgDefinedId = orgId
                entry.username     = D2L.stripHash(cols[userIdx])
                matched += 1
            } else {
                skipped += 1
            }
        }
        return (matched, skipped)
    }

    // MARK: - D2L grade export

    /// Total score only. D2L rejects the file when unrecognized per-problem columns are
    /// present, so problem breakdowns live in `exportGrades` instead.
    ///
    /// A student with no problems graded gets a blank cell, which D2L leaves unchanged, rather
    /// than a 0 that would overwrite the gradebook. Partly graded students are listed afterwards.
    static func exportD2L(assignment: Assignment, roster: [RosterEntry], columnHeader: String) {
        var rows: [[String]] = []
        rows.append(["OrgDefinedId", "Username", "Last Name", "First Name", "Email", columnHeader, "End-of-Line Indicator"])

        let problemCount = assignment.rubricItems.count
        var blank: [String] = [], partial: [String] = [], unidentified: [String] = []
        for student in assignment.sortedStudents {
            let (orgId, uname) = identity(of: student, roster: roster)
            if orgId.isEmpty && uname.isEmpty { unidentified.append(student.name) }
            let (last, first) = splitName(student.name)
            let graded = assignment.gradedCount(for: student)
            let cell: String
            if graded == 0 {
                cell = ""
                blank.append(student.name)
            } else {
                cell = assignment.total(for: student).pointsText
                if graded < problemCount { partial.append(student.name) }
            }
            rows.append([D2L.addHash(orgId), D2L.addHash(uname), last, first, student.email, cell, "#"])
        }

        guard save(rows: rows, suggestedName: "\(assignment.name) D2L Grades.csv") else { return }

        var notes: [String] = []
        if !blank.isEmpty {
            notes.append("Left blank (nothing graded): \(blank.joined(separator: ", ")).")
        }
        if !partial.isEmpty {
            notes.append("Partly graded, so the total counts ungraded problems as 0: \(partial.joined(separator: ", ")).")
        }
        if !unidentified.isEmpty {
            notes.append("No OrgDefinedId or Username, so D2L can't match them: \(unidentified.joined(separator: ", ")). Link them in the roster.")
        }
        if !notes.isEmpty {
            let alert = NSAlert()
            alert.messageText = "D2L Export Saved"
            alert.informativeText = notes.joined(separator: "\n\n")
            alert.alertStyle = .warning
            alert.runModal()
        }
    }

    // MARK: - Helpers

    /// D2L identity: from the linked (or uniquely email-matched) roster entry, else the copy
    /// stored on the student at import. Never matches on an empty email.
    private static func identity(of student: Student, roster: [RosterEntry]) -> (orgId: String, username: String) {
        let entry = student.rosterIdentity(in: roster)
        let orgId = entry.map(\.orgDefinedId).flatMap { $0.isEmpty ? nil : $0 } ?? student.orgDefinedId
        let uname = entry.map(\.username).flatMap { $0.isEmpty ? nil : $0 } ?? student.username
        return (orgId, uname)
    }

    /// Asks for a destination and writes the CSV. Returns false if cancelled; a failed write
    /// shows an alert.
    @discardableResult
    private static func save(rows: [[String]], suggestedName: String) -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = suggestedName
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do {
            try CSVCodec.encode(rows).write(to: url, atomically: true, encoding: .utf8)
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    private static func splitName(_ name: String) -> (last: String, first: String) {
        let parts = name.trimmingCharacters(in: .whitespaces)
            .components(separatedBy: " ").filter { !$0.isEmpty }
        if parts.count <= 1 { return (name, "") }
        return (parts.last!, parts.dropLast().joined(separator: " "))
    }
}
