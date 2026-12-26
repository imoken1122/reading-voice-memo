import AppKit
import AVFoundation

@MainActor
final class VoiceInputApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private final class LiveSession {
        let id: UUID
        let cursorSession: UUID
        var task: Task<Void, Never>?

        init(id: UUID, cursorSession: UUID) {
            self.id = id
            self.cursorSession = cursorSession
        }
    }

    private let capture = LiveCapture()
    private let cursorTyper = CursorTyper()
    private let soundCue = SoundCue()
    private lazy var liveOverlay = LiveOverlay()

    private var activeSessionID: UUID?
    private var sessions: [UUID: LiveSession] = [:]
    private var waitingToQuit = false

    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var hotKey: GlobalHotKey!
    private var shortcut: RecordingShortcut?
    private var requestingAccess = false
    private var feedback: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.menu = menu
        menu.delegate = self

        capture.onFailure = { [weak self] message in
            guard let self else { return }
            if let activeSessionID { sessions[activeSessionID]?.task?.cancel() }
            activeSessionID = nil
            setFeedback(message)
            refreshOverlay()
        }
        cursorTyper.onFailure = { [weak self] message in
            self?.setFeedback(message)
        }
        cursorTyper.onDidPaste = { [weak self] in
            self?.refreshOverlay(forceReposition: true)
        }

        hotKey = GlobalHotKey { [weak self] in
            self?.toggleDictation()
        }
        let saved = UserDefaults.standard.string(forKey: "recordingShortcut")
            .flatMap(RecordingShortcut.init(rawValue:)) ?? .optionShiftSpace
        selectShortcut(saved)
        refreshIcon()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if capture.isRecording { stopDictation() }
        guard !sessions.isEmpty else { return .terminateNow }
        waitingToQuit = true
        return .terminateLater
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let stateTitle = capture.isRecording ? "音声入力中" : requestingAccess ? "マイクの許可を待っています" : "音声入力"
        addDisabled(stateTitle, to: menu)
        if let feedback { addDisabled(feedback, to: menu) }
        menu.addItem(.separator())

        let actionTitle = capture.isRecording ? "音声入力を停止" : "音声入力を開始"
        if capture.isRecording || !requestingAccess {
            add(actionTitle, action: #selector(toggleDictation), to: menu)
        } else {
            addDisabled(actionTitle, to: menu)
        }

        if !CursorTyper.isAccessibilityTrusted {
            add("アクセシビリティを許可…", action: #selector(requestAccessibility), to: menu)
        }

        menu.addItem(.separator())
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

    @objc private func requestAccessibility() {
        if !CursorTyper.promptAccessibilityIfNeeded() {
            CursorTyper.openAccessibilitySettings()
        }
    }

    @objc private func toggleDictation() {
        if capture.isRecording {
            stopDictation()
            return
        }
        guard !requestingAccess else { return }

        if !CursorTyper.isAccessibilityTrusted {
            _ = CursorTyper.promptAccessibilityIfNeeded()
        }

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            beginDictation()
        case .notDetermined:
            requestingAccess = true
            refreshIcon()
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] allowed in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.requestingAccess = false
                    if allowed { self.beginDictation() }
                    else { self.showMicrophonePermissionFailure() }
                }
            }
        default:
            showMicrophonePermissionFailure()
        }
    }

    private func beginDictation() {
        do {
            let stream = try capture.start()
            let id = UUID()
            let cursorSession = cursorTyper.beginSession()
            let session = LiveSession(id: id, cursorSession: cursorSession)
            activeSessionID = id
            sessions[id] = session
            soundCue.playStart()
            setFeedback(nil)
            refreshOverlay(forceReposition: true)
            session.task = Task { [weak self] in
                guard let self else { return }
                await transcribe(stream, session: session)
            }
        } catch {
            setFeedback("音声入力を開始できませんでした。\(error.localizedDescription)")
        }
    }

    private func stopDictation() {
        activeSessionID = nil
        soundCue.playStop()
        capture.stop()
        refreshIcon()
        refreshOverlay()
    }

    private func transcribe(_ stream: AsyncStream<AVAudioPCMBuffer>, session: LiveSession) async {
        var finishedCursor = false
        defer {
            if !finishedCursor {
                cursorTyper.cancelSession(session.cursorSession)
            }
            session.task = nil
            sessions[session.id] = nil
            refreshIcon()
            refreshOverlay()
            if sessions.isEmpty && waitingToQuit {
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        do {
            let text = try await LiveSpeech.transcribe(stream, onLoading: {
                setFeedback("日本語モデルを準備中…")
            }, onReady: {
                if self.activeSessionID == session.id {
                    setFeedback(nil)
                }
            }, onUpdate: { confirmed, draft in
                cursorTyper.updateLiveText(confirmed + draft, session: session.cursorSession)
                refreshOverlay()
            })
            cursorTyper.finishSession(session.cursorSession, finalText: text)
            finishedCursor = true
            setFeedback(nil)
        } catch is CancellationError {
            return
        } catch {
            if activeSessionID == session.id {
                activeSessionID = nil
                capture.stop()
            }
            setFeedback("文字起こしに失敗しました。\(error.localizedDescription)")
        }
    }

    private func refreshOverlay(forceReposition: Bool = false) {
        guard !sessions.isEmpty else {
            liveOverlay.hide()
            return
        }
        let isRecording = activeSessionID != nil
        liveOverlay.show(
            isRecording: isRecording,
            accessibilityTrusted: CursorTyper.isAccessibilityTrusted,
            forceReposition: forceReposition
        )
    }

    private func showMicrophonePermissionFailure() {
        setFeedback("「システム設定」→「プライバシーとセキュリティ」→「マイク」で許可してください。")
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
            UserDefaults.standard.set(choice.rawValue, forKey: "recordingShortcut")
        } catch {
            setFeedback("\(choice.title) を登録できませんでした（\((error as NSError).code)）。")
        }
    }

    private func setFeedback(_ message: String?) {
        feedback = message
        refreshIcon()
    }

    private func refreshIcon() {
        let isRecording = capture.isRecording
        let symbol = isRecording ? "record.circle.fill" : "mic"
        let label = isRecording ? "音声入力中" : "音声入力"
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        statusItem.button?.contentTintColor = isRecording ? .systemRed : nil
        statusItem.button?.toolTip = feedback ?? label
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

    @objc private func quit() { NSApp.terminate(nil) }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = VoiceInputApp()
    app.delegate = delegate
    app.run()
}
