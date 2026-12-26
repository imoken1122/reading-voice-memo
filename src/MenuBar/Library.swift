import Foundation

struct ReadingSession: Codable {
    var id = UUID()
    var startedAt = Date()
    var endedAt: Date?
}

struct Book: Codable {
    var id = UUID()
    var title: String
    var sessions: [ReadingSession] = []
}

struct ReadingLibrary: Codable {
    var books: [Book] = []
    var bookID: UUID?
    var sessionID: UUID?

    var bookIndex: Int? { books.firstIndex { $0.id == bookID } }
    var book: Book? { bookIndex.map { books[$0] } }
    var session: ReadingSession? { book?.sessions.first { $0.id == sessionID } }

    mutating func selectBook(_ id: UUID) {
        bookID = id
        sessionID = book?.sessions.last { $0.endedAt == nil }?.id
    }
}

struct LibraryStore {
    let root: URL

    private var index: URL { root.appendingPathComponent("library.json") }

    func load() throws -> ReadingLibrary {
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(ReadingLibrary.self, from: Data(contentsOf: index))
        } catch CocoaError.fileReadNoSuchFile {
            return ReadingLibrary()
        }
    }

    func save(_ library: ReadingLibrary) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(library).write(to: index, options: .atomic)
    }

    func audioDirectory(bookID: UUID, sessionID: UUID) -> URL {
        root.appendingPathComponent("books/\(bookID.uuidString)/sessions/\(sessionID.uuidString)/audio")
    }
}
