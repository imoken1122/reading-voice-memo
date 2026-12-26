import Foundation

@main
struct LibrarySmoke {
    static func main() throws {
        let arguments = CommandLine.arguments
        precondition(arguments.count == 2, "Provide an isolated, new library directory.")
        let root = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let store = LibraryStore(root: root)
        var library = try store.load()
        precondition(library.books.isEmpty)

        let first = Book(title: "同じ書名", sessions: [ReadingSession(), ReadingSession()])
        let second = Book(title: "同じ書名", sessions: [ReadingSession()])
        library.books = [first, second]
        library.selectBook(first.id)
        precondition(library.sessionID == first.sessions.last?.id)
        let original = store.audioDirectory(bookID: first.id, sessionID: library.session!.id)
        library.selectBook(second.id)
        let newSelection = store.audioDirectory(bookID: second.id, sessionID: library.session!.id)
        precondition(original != newSelection)
        precondition(original.path.contains(first.id.uuidString))
        precondition(original.path.contains(first.sessions[1].id.uuidString))

        library.books[1].sessions[0].endedAt = Date()
        library.selectBook(second.id)
        precondition(library.sessionID == nil)
        library.selectBook(first.id)
        library.sessionID = first.sessions[0].id
        try store.save(library)

        let reopened = try store.load()
        precondition(reopened.books.count == 2)
        precondition(reopened.sessionID == first.sessions[0].id)
        precondition(reopened.books[1].sessions[0].endedAt != nil)
        print("Library smoke test passed")
    }
}
