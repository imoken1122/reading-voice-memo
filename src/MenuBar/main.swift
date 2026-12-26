import AppKit
import AVFoundation

private struct MemoContext {
    let location: MemoLocation
    let title: String
}

@MainActor
final class ReadingMemoApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store: LibraryStore
    private var library: ReadingLibrary?
    private let capture = MemoCapture()
    private let cursorTyper = CursorTyper()
    private let soundCue = SoundCue()
    private lazy var liveOverlay = LiveOverlay()
    private var memoWindow: MemoWindow?
    private var activeRecording: UUID?
    private var finalizing: [UUID: LiveMemo] = [:]
    private var waitingToQuit = false
    private var cursorInputEnabled: Bool = {
        if UserDefaults.standard.object(forKey: "cursorInputEnabled") == nil { return true }
        return UserDefaults.standard.bool(forKey: "cursorInputEnabled")
    }()

    private final class LiveMemo {
        let id: UUID
        let recording: URL?
        let context: MemoContext?
        let streamToCursor: Bool
        let cursorSession: UUID?
        var archive: String
        var confirmed = ""
        var draft = ""
        var message = "録音中"
        var task: Task<Void, Never>?

        init(id: UUID, recording: URL?, context: MemoContext?, streamToCursor: Bool, cursorSession: UUID?, archive: String) {
            self.id = id
            self.recording = recording
            self.context = context
            self.streamToCursor = streamToCursor
            self.cursorSession = cursorSession
            self.archive = archive
        }
    }
    private let traceHotKey = ProcessInfo.processInfo.environment["READING_MEMO_TEST_TRACE"] == "1"
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var hotKey: GlobalHotKey!
    private var shortcut: RecordingShortcut?
    private var requestingAccess = false
    private var feedback: String?

    init(store: LibraryStore) { self.store = store }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.menu = menu
        menu.delegate = self
        capture.onFailure = { [weak self] message in
            guard let self else { return }
            if let activeRecording { finalizing[activeRecording]?.task?.cancel() }
            activeRecording = nil
            setFeedback(message)
        }
        cursorTyper.onFailure = { [weak self] message in
            self?.setFeedback(message)
        }
        cursorTyper.onDidPaste = { [weak self] in
            self?.refreshOverlay(forceReposition: true)
        }

        do { library = try store.load() }
        catch { setFeedback("読書メモの一覧を開けませんでした。\(error.localizedDescription)") }

        hotKey = GlobalHotKey { [weak self] in
            guard let self else { return }
            if self.traceHotKey {
                let foreground = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"
                NSLog("Test shortcut: foreground=%@ recording=%d", foreground, self.capture.isRecording ? 1 : 0)
            }
            self.toggleRecording()
        }
        let saved = UserDefaults.standard.string(forKey: "recordingShortcut")
            .flatMap(RecordingShortcut.init(rawValue:)) ?? .optionShiftSpace
        selectShortcut(saved)
        refreshIcon()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        _ = memoWindow?.flushEdits()
        if capture.isRecording { stopCapture() }
        guard !finalizing.isEmpty else { return .terminateNow }
        waitingToQuit = true
        return .terminateLater
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        addDisabled(capture.isRecording ? "録音中" : requestingAccess ? "マイクの許可を待っています" : "音声読書メモ", to: menu)
        if let feedback { addDisabled(feedback, to: menu) }
        menu.addItem(.separator())

        if let library {
            let books = NSMenu()
            for book in library.books {
                let item = add(book.title, action: #selector(selectBook(_:)), to: books)
                item.representedObject = book.id
                item.state = library.bookID == book.id ? .on : .off
            }
            if !library.books.isEmpty { books.addItem(.separator()) }
            add("本を登録…", action: #selector(addBook), to: books)
            addSubmenu(library.book.map { "本　\($0.title)" } ?? "本を選択", submenu: books)

            if let book = library.book {
                let sessions = NSMenu()
                for session in book.sessions.reversed() {
                    let description = sessionTitle(session) + (session.endedAt == nil ? "" : "（終了）")
                    let item = add(description, action: #selector(selectSession(_:)), to: sessions)
                    item.representedObject = session.id
                    item.state = library.sessionID == session.id ? .on : .off
                }
                if !book.sessions.isEmpty { sessions.addItem(.separator()) }
                add("新しいセッションを開始", action: #selector(startSession), to: sessions)
                if library.session?.endedAt == nil, library.session != nil {
                    add("選択中のセッションを終了", action: #selector(endSession), to: sessions)
                }
                addSubmenu(library.session.map { "セッション　\(sessionTitle($0))" } ?? "セッションを選択",
                           submenu: sessions)
            }

            if library.session != nil {
                add("セッションのメモを開く", action: #selector(openMemo), to: menu)
            }

            let title = capture.isRecording ? "録音を停止" : "録音を開始"
            let hasActiveSession = library.session != nil && library.session?.endedAt == nil
            if capture.isRecording || ((hasActiveSession || cursorInputEnabled) && !requestingAccess) {
                add(title, action: #selector(toggleRecording), to: menu)
            } else {
                addDisabled(title, to: menu)
            }
        }

        menu.addItem(.separator())
        let cursorItem = add("他アプリのカーソルへ逐次入力", action: #selector(toggleCursorInput), to: menu)
        cursorItem.state = cursorInputEnabled ? .on : .off
        if cursorInputEnabled && !CursorTyper.isAccessibilityTrusted {
            add("アクセシビリティを許可…", action: #selector(requestAccessibility), to: menu)
        }

        let shortcuts = NSMenu()
        for choice in RecordingShortcut.allCases {
            let item = add(choice.title, action: #selector(changeShortcut(_:)), to: shortcuts)
            item.representedObject = choice.rawValue
            item.state = shortcut == choice ? .on : .off
        }
        addSubmenu(shortcut.map { "ショートカット　\($0.title)" } ?? "ショートカットを設定", submenu: shortcuts)
        menu.addItem(.separator())
        add("終了", action: #selector(quit), to: menu)
    }

    @objc private func addBook() {
        let alert = NSAlert()
        alert.messageText = "本を登録"
        alert.informativeText = "書名を入力してください。"
        alert.addButton(withTitle: "登録")
        alert.addButton(withTitle: "キャンセル")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 290, height: 24))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { setFeedback("書名を入力してください。"); return }
        update { library in
            let book = Book(title: title)
            library.books.append(book)
            library.selectBook(book.id)
        }
    }

    @objc private func selectBook(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        if library?.bookID != id { update { $0.selectBook(id) } }
    }

    @objc private func startSession() {
        update { library in
            guard let index = library.bookIndex else { return }
            let session = ReadingSession()
            library.books[index].sessions.append(session)
            library.sessionID = session.id
        }
    }

    @objc private func selectSession(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        update { $0.sessionID = id }
    }

    @objc private func endSession() {
        update { library in
            guard let index = library.bookIndex,
                  let sessionIndex = library.books[index].sessions.firstIndex(where: { $0.id == library.sessionID })
            else { return }
            library.books[index].sessions[sessionIndex].endedAt = Date()
        }
    }

    @objc private func toggleCursorInput() {
        cursorInputEnabled.toggle()
        UserDefaults.standard.set(cursorInputEnabled, forKey: "cursorInputEnabled")
        if cursorInputEnabled && !CursorTyper.isAccessibilityTrusted {
            _ = CursorTyper.promptAccessibilityIfNeeded()
        }
        refreshIcon()
    }

    @objc private func requestAccessibility() {
        if !CursorTyper.promptAccessibilityIfNeeded() {
            CursorTyper.openAccessibilitySettings()
        }
    }

    @objc private func toggleRecording() {
        if capture.isRecording {
            stopCapture()
            return
        }
        guard !requestingAccess else { return }

        let streamToCursor = cursorInputEnabled && !NSApp.isActive
        let context: MemoContext?
        if let book = library?.book, let session = library?.session, session.endedAt == nil {
            context = memoContext(book: book, session: session)
        } else if streamToCursor {
            context = nil
        } else {
            setFeedback("本と進行中のセッションを選んでください。")
            return
        }

        if streamToCursor && !CursorTyper.isAccessibilityTrusted {
            _ = CursorTyper.promptAccessibilityIfNeeded()
        }

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            beginCapture(context: context, streamToCursor: streamToCursor)
        case .notDetermined:
            requestingAccess = true
            refreshIcon()
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] allowed in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.requestingAccess = false
                    if allowed { self.beginCapture(context: context, streamToCursor: streamToCursor) }
                    else { self.showPermissionFailure() }
                }
            }
        default:
            showPermissionFailure()
        }
    }

    private func memoContext(book: Book, session: ReadingSession) -> MemoContext {
        MemoContext(location: MemoLocation(audioDirectory: store.audioDirectory(bookID: book.id, sessionID: session.id)),
                    title: "\(book.title) — \(sessionTitle(session))")
    }

    private var selectedMemo: MemoContext? {
        guard let book = library?.book, let session = library?.session else { return nil }
        return memoContext(book: book, session: session)
    }

    private func ensureMemoWindow() -> MemoWindow {
        if let memoWindow { return memoWindow }
        let window = MemoWindow()
        window.onSave = { [weak self] location, text in
            try location.saveMemo(text)
            guard let self else { return }
            for live in self.finalizing.values where live.context?.location == location {
                live.archive = text
            }
            self.feedback = nil
            self.refreshIcon()
        }
        window.onSaveError = { [weak self] message in
            self?.feedback = message
            self?.refreshIcon()
        }
        memoWindow = window
        return window
    }

    @objc private func openMemo() {
        let window = ensureMemoWindow()
        refreshMemoWindow()
        window.show(activate: true)
    }

    @objc private func saveMemo() {
        _ = memoWindow?.flushEdits(commitMarkedText: true, forceSave: true)
    }

    private func refreshMemoWindow() {
        guard let memoWindow else { return }
        let live = activeRecording.flatMap { finalizing[$0] }.flatMap { $0.streamToCursor ? nil : $0 } ??
            finalizing.values.first { !$0.streamToCursor && $0.context?.location == selectedMemo?.location }
        guard let context = live?.context ?? selectedMemo else {
            memoWindow.display(location: nil, title: "音声読書メモ", archive: "",
                               editable: false, message: "本と読書セッションを選んでください。")
            return
        }
        let defaultMessage: String
        if let live {
            defaultMessage = live.message
        } else if let feedback {
            defaultMessage = feedback
        } else if library?.session?.endedAt != nil {
            defaultMessage = "終了したセッション（キーボードで編集できます）"
        } else {
            defaultMessage = "キーボードで編集できます・読み上げるには録音を開始"
        }
        do {
            let archive = try live?.archive ?? context.location.archive()
            memoWindow.display(location: context.location, title: context.title, archive: archive,
                               editable: true, message: defaultMessage)
            if let live, let recording = live.recording {
                memoWindow.updateLive(recording: recording, location: context.location,
                                      confirmed: live.confirmed, draft: live.draft, message: live.message)
            }
        } catch {
            memoWindow.display(location: nil, title: context.title, archive: "",
                               editable: false,
                               message: "保存済みのメモを開けませんでした。\(error.localizedDescription)")
        }
    }

    private func refreshOverlay(forceReposition: Bool = false) {
        let cursorLive = activeRecording.flatMap { finalizing[$0] }.flatMap { $0.streamToCursor ? $0 : nil } ??
            finalizing.values.first { $0.streamToCursor }
        guard let live = cursorLive else {
            liveOverlay.hide()
            return
        }
        let isRecording = activeRecording == live.id
        liveOverlay.show(isRecording: isRecording,
                         accessibilityTrusted: CursorTyper.isAccessibilityTrusted,
                         forceReposition: forceReposition)
    }

    private func beginCapture(context: MemoContext?, streamToCursor: Bool) {
        if !streamToCursor, let memoWindow, !memoWindow.flushEdits(commitMarkedText: false) { return }
        do {
            let destination: URL?
            let stream: AsyncStream<AVAudioPCMBuffer>
            if let context {
                let started = try capture.start(in: context.location)
                destination = started.0
                stream = started.1
            } else {
                destination = nil
                stream = try capture.startLiveOnly()
            }
            let liveID = UUID()
            let cursorSession = streamToCursor ? cursorTyper.beginSession() : nil
            let archive = context.flatMap { try? $0.location.archive() } ?? ""
            let live = LiveMemo(id: liveID, recording: destination, context: context,
                                streamToCursor: streamToCursor, cursorSession: cursorSession, archive: archive)
            activeRecording = liveID
            finalizing[liveID] = live
            soundCue.playStart()
            if traceHotKey { NSLog("Test microphone capture started") }
            setFeedback(nil)
            if streamToCursor {
                refreshOverlay()
            } else {
                let window = ensureMemoWindow()
                refreshMemoWindow()
                if let destination, let context {
                    window.beginLive(recording: destination, location: context.location)
                }
                window.show(activate: false)
            }
            live.task = Task { [weak self] in
                guard let self else { return }
                await transcribe(stream, live: live)
            }
        } catch { setFeedback("録音を開始できませんでした。\(error.localizedDescription)") }
    }

    private func stopCapture() {
        let currentID = activeRecording
        activeRecording = nil
        soundCue.playStop()
        do {
            let file = try capture.stop()
            if let currentID, let live = finalizing[currentID] {
                live.message = file != nil ? "音声を保存しました。文字起こしを確定中…" : "文字起こしを確定中…"
                if live.streamToCursor { refreshOverlay() }
                setFeedback(live.message)
            } else if file != nil {
                setFeedback("音声を保存しました。文字起こし結果はありません。")
            }
            if let file { NSLog("Saved recording %@", file.path) }
        } catch {
            if let currentID { finalizing[currentID]?.task?.cancel() }
            setFeedback("録音を保存できませんでした。\(error.localizedDescription)")
        }
    }

    private func transcribe(_ stream: AsyncStream<AVAudioPCMBuffer>, live: LiveMemo) async {
        var finishedLiveInWindow = false
        var finishedCursorSession = false
        defer {
            if !finishedLiveInWindow, !live.streamToCursor, let recording = live.recording, let context = live.context {
                memoWindow?.finishLive(recording: recording, location: context.location,
                                       finalText: nil, mustSaveMemo: false)
            }
            if !finishedCursorSession, let cursorSession = live.cursorSession {
                cursorTyper.cancelSession(cursorSession)
            }
            live.task = nil
            finalizing[live.id] = nil
            refreshOverlay()
            refreshMemoWindow()
            if finalizing.isEmpty && waitingToQuit {
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        do {
            let text = try await LiveSpeech.transcribe(stream, onLoading: {
                live.message = "日本語の文字起こしを準備中…"
                if live.streamToCursor { refreshOverlay() } else { refreshMemoWindow() }
            }, onReady: {
                if self.activeRecording == live.id {
                    live.message = "録音中"
                    if live.streamToCursor { refreshOverlay() } else { refreshMemoWindow() }
                }
            }, onUpdate: { confirmed, draft in
                if self.traceHotKey && live.confirmed.isEmpty && live.draft.isEmpty && !(confirmed + draft).isEmpty {
                    NSLog("Test transcription result: recording=%d", self.activeRecording == live.id ? 1 : 0)
                }
                live.confirmed = confirmed
                live.draft = draft
                if self.activeRecording == live.id { live.message = "録音中" }
                if live.streamToCursor {
                    if let cursorSession = live.cursorSession {
                        cursorTyper.updateLiveText(confirmed + draft, session: cursorSession)
                    }
                    refreshOverlay()
                } else {
                    refreshMemoWindow()
                }
            })

            if live.streamToCursor {
                if let cursorSession = live.cursorSession {
                    cursorTyper.finishSession(cursorSession, finalText: text)
                    finishedCursorSession = true
                }
                if let context = live.context, let recording = live.recording {
                    try context.location.save(text: text, for: recording)
                    if let archive = try? context.location.archive() {
                        for (id, other) in finalizing where id != live.id && other.context?.location == context.location {
                            other.archive = archive
                        }
                    }
                    setFeedback(text.isEmpty ? "音声を保存しました。発話は検出されませんでした。" : "カーソルへ入力し、セッションにも保存しました")
                } else {
                    setFeedback(text.isEmpty ? "発話は検出されませんでした。" : "カーソルへ入力しました")
                }
            } else if let context = live.context, let recording = live.recording {
                if let memoWindow, memoWindow.isTrackingLive(recording: recording, location: context.location) {
                    try context.location.save(text: text, for: recording, updateMemo: false)
                    let hasMemoFile = FileManager.default.fileExists(atPath: context.location.memoFile.path)
                    memoWindow.finishLive(recording: recording, location: context.location,
                                          finalText: text, mustSaveMemo: hasMemoFile)
                    finishedLiveInWindow = true
                } else {
                    try context.location.save(text: text, for: recording)
                }
                if let archive = try? context.location.archive() {
                    for (id, other) in finalizing where id != live.id && other.context?.location == context.location {
                        other.archive = archive
                    }
                }
                setFeedback(text.isEmpty ? "音声を保存しました。発話は検出されませんでした。" : "音声とテキストを保存しました")
            }
            if traceHotKey { NSLog("Test transcript saved: %d UTF-8 bytes", text.utf8.count) }
        } catch is CancellationError {
            return
        } catch {
            if activeRecording == live.id {
                capture.stopSpeechInput()
                setFeedback("文字起こしに失敗しました。録音は継続中です。\(error.localizedDescription)")
            } else {
                setFeedback("文字起こしを保存できませんでした。\(error.localizedDescription)")
            }
        }
    }

    private func showPermissionFailure() {
        setFeedback("「システム設定」→「プライバシーとセキュリティ」→「マイク」で録音を許可してください。")
    }

    @objc private func changeShortcut(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let choice = RecordingShortcut(rawValue: raw), choice != shortcut else { return }
        selectShortcut(choice)
    }

    private func selectShortcut(_ choice: RecordingShortcut) {
        do {
            try hotKey.register(choice)
            shortcut = choice
            if traceHotKey { NSLog("Test shortcut registered: %@", choice.title) }
            UserDefaults.standard.set(choice.rawValue, forKey: "recordingShortcut")
        } catch {
            if traceHotKey { NSLog("Test shortcut registration failed: %@", error.localizedDescription) }
            setFeedback("\(choice.title) を登録できませんでした（\((error as NSError).code)）。")
        }
    }

    private func update(_ edit: (inout ReadingLibrary) -> Void) {
        _ = memoWindow?.flushEdits()
        guard var changed = library else { return }
        edit(&changed)
        do {
            try store.save(changed)
            library = changed
            setFeedback(nil)
        } catch { setFeedback("読書メモの一覧を保存できませんでした。\(error.localizedDescription)") }
    }

    private func setFeedback(_ message: String?) {
        feedback = message
        refreshIcon()
        if memoWindow?.isVisible == true { refreshMemoWindow() }
    }

    private func refreshIcon() {
        let isRecording = capture.isRecording
        let symbol = isRecording ? "record.circle.fill" : "book"
        let label = isRecording ? "音声読書メモ 録音中" : "音声読書メモ"
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        statusItem.button?.contentTintColor = isRecording ? .systemRed : nil
        statusItem.button?.toolTip = feedback ?? label
    }

    private func sessionTitle(_ session: ReadingSession) -> String {
        session.startedAt.formatted(date: .abbreviated, time: .standard)
    }

    private func addSubmenu(_ title: String, submenu: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        menu.addItem(item)
    }

    @discardableResult
    private func add(_ title: String, action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    private func addDisabled(_ title: String, to menu: NSMenu) {
        menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "音声読書メモを終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "ファイル")
        let saveItem = NSMenuItem(title: "保存", action: #selector(saveMemo), keyEquivalent: "s")
        saveItem.target = self
        fileMenu.addItem(saveItem)
        fileMenu.addItem(withTitle: "閉じる", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "編集")
        editMenu.addItem(withTitle: "取り消す", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "やり直す", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "カット", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        let find = editMenu.addItem(withTitle: "検索…", action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: "f")
        find.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

let defaultRoot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("ReadingVoiceMemo")
let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.isEmpty || (arguments.count == 2 && arguments[0] == "--data-dir" && !arguments[1].isEmpty) else {
    fputs("Usage: ReadingVoiceMemo [--data-dir PATH]\n", stderr)
    exit(2)
}
let root = arguments.isEmpty ? defaultRoot : URL(fileURLWithPath: arguments[1], isDirectory: true)
MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = ReadingMemoApp(store: LibraryStore(root: root))
    app.delegate = delegate
    app.run()
}
