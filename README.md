# Grader.app

A native macOS app for annotating and grading student PDF submissions. Built with SwiftUI, PDFKit, and SwiftData.

## Features

**Course bundles.** All data for a course lives in a single `.gradercourse` package: student PDFs, rubrics, scores, and the roster. Open, copy, and back up a course by moving one file. Older courses are migrated automatically when opened.

**Assignments and rubrics.** Create assignments, define rubric problems with point values, and choose Homework or Quiz. In a quiz, a grade stamp placed for one student appears in the same spot for every student. Each problem can have its own score buttons (Edit Rubric, or right-click the buttons in the score panel).

**Importing PDFs.** Use Import PDFs… in an assignment's menu, or drag PDFs onto the assignment in the sidebar. File names are matched to the roster. On import, pages are scaled to letter size, scanner rotation is baked in, and pages with handwriting, typed answers, or form fields are flattened so nothing the student wrote is lost. Existing files are never overwritten: two files with the same name each get their own copy.

**PDF annotation tools.** Shortcuts are the defaults and can be changed in Settings → Shortcuts.

| Tool | Shortcut | Description |
|------|----------|-------------|
| Select | M | Click to select, drag to move, ⌫ or right-click to delete; double-click a comment to edit it |
| Grade stamp | G | Click the PDF to place a score stamp for the targeted problem |
| Comment | C | Click to add a text comment; click a comment to select, move, or resize it; double-click to edit |
| Highlight | H | Drag a box over the area to highlight |
| Handwriting | Z | Drag to draw freehand ink |
| Delete | D | Click any annotation to remove it |
| Rotate page | R | Rotate the current page 90° |
| ✅ / ❌ / 🆗 / ❓ | V / X / K / Q | Emoji stamps for correct, incorrect, partial credit, and questions |

**Grade summary.** A summary box on page 1 lists each problem's score and the total. It updates as scores change and resizes to fit. Right-click it to make it transparent or opaque.

**Score panel.** The right sidebar shows the rubric for the current student. Click anywhere in a problem's row to target it. Type a score in the field, click a score button, or type digits with the PDF focused. The total updates live (green ≥ 90%, red < 70%).

**Keyboard grading.** With the PDF focused, digits and "." enter the targeted problem's score, ⌫ edits it, and Escape clears it (Escape first clears a selection, if there is one). Keyboard score changes can be undone with Cmd+Z. A pause, or a digit that would go past the maximum, starts a new score.

**D2L integration.** Import a D2L Classlist Export, a D2L grade export, or a simple First Name, Last Name, Email CSV into the roster. Export Grades for D2L… writes a CSV with the assignment's D2L column header. Students with nothing graded are left blank, so D2L keeps its existing value. Students are matched to the roster entry chosen at import, or by email.

**Exports.**
- Export Graded PDFs… (File menu, ⇧⌘E, or the assignment menu) copies every annotated PDF to a folder.
- Export Grades… / File → Export Grades as CSV… writes a full breakdown with one column per problem.
- Export PDF… (right-click a student) exports one PDF.

**Settings.** Annotation font size (comments, grade stamps, and the summary) and the tool shortcuts.

## Keyboard Shortcuts

| Action | Shortcut |
|--------|----------|
| Next / previous student | Cmd+Down / Cmd+Up |
| Next / previous problem | Cmd+Option+Down / Cmd+Option+Up |
| Enter / edit / clear score | digits and . / ⌫ / Escape |
| Focus PDF view | Cmd+Space |
| Export graded PDFs | Shift+Cmd+E |
| Toggle left sidebar | Ctrl+[ |
| Toggle score panel | Ctrl+] |
| Comment editor: save / cancel | Cmd+Return / Escape |

## Requirements

- macOS 14 (Sonoma) or later
- Xcode 15+ to build from source

## Building

Open `GraderApp.xcodeproj` in Xcode and build the `GraderApp` scheme, or:

```bash
xcodebuild -project GraderApp.xcodeproj -scheme GraderApp -configuration Release build
```

Every build increments `CFBundleVersion` in `GraderApp/Resources/Info.plist` (the number in parentheses in About Grader), so that file changes after each build. `project.yml` describes the project for XcodeGen and is kept in sync with the Xcode project by hand.

## Workflow

1. **Create a course:** File → New Course, or open an existing `.gradercourse` bundle.
2. **Add the roster:** click the roster button at the bottom of the sidebar and import a D2L Classlist Export.
3. **Add an assignment:** click New Assignment, then Edit Rubric… in its menu to add problems.
4. **Import PDFs:** drag submissions onto the assignment, check the roster matches, and import.
5. **Grade:** select a student, target a problem, place its stamp with G, and type the score. Use C for comments and the emoji stamps for quick marks. Cmd+Down moves to the next student.
6. **Export:** Export Grades for D2L… for the gradebook, and Export Graded PDFs… to return work.

## File Format

A `.gradercourse` bundle is a macOS package directory:

```
CourseName.gradercourse/
├── course.sqlite          # SwiftData store (assignments, rubrics, scores, roster)
├── course.sqlite-wal      # SQLite journal files
├── course.sqlite-shm
└── PDFs/
    └── AssignmentName/
        ├── student1.pdf   # annotated student PDF (annotations written directly to the file)
        └── student2.pdf
```

Annotations are embedded in the PDF files themselves, so a graded PDF can be opened in any PDF viewer. The store schema is versioned (`SchemaV1.swift`, `Models.swift`), and older stores migrate when a course opens.
