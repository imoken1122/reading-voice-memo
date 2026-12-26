import AppKit
import Foundation

private func check(_ condition: Bool, _ message: String = "") {
    precondition(condition, message)
}

@main
struct MemoEditSmoke {
    @MainActor
    static func main() throws {
        let arguments = CommandLine.arguments
        precondition(arguments.count == 2, "Provide an isolated, new directory.")
        let root = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let fm = FileManager.default

        // 1. Keyboard-only memo on a brand-new session (no audio/transcripts directory yet)
        let sessionA = MemoLocation(audioDirectory: root.appendingPathComponent("sessionA/audio"))
        check(try sessionA.archive().isEmpty)
        try sessionA.saveMemo("キーボードで入力したメモ")
        check(try sessionA.archive() == "キーボードで入力したメモ")
        check(fm.fileExists(atPath: sessionA.memoFile.path))

        // 2. Fallback to transcripts/*.txt before any edit, then edit + append new transcript
        let sessionB = MemoLocation(audioDirectory: root.appendingPathComponent("sessionB/audio"))
        try fm.createDirectory(at: sessionB.audioDirectory, withIntermediateDirectories: true)
        let rec1 = sessionB.audioDirectory.appendingPathComponent("01.wav")
        let rec2 = sessionB.audioDirectory.appendingPathComponent("02.wav")
        let rec3 = sessionB.audioDirectory.appendingPathComponent("03.wav")
        let rec4 = sessionB.audioDirectory.appendingPathComponent("04.wav")
        for url in [rec1, rec2, rec3, rec4] {
            try Data("wav".utf8).write(to: url)
        }
        try sessionB.save(text: "最初の音声", for: rec1)
        try sessionB.save(text: "2番目の音声", for: rec2)
        check(!fm.fileExists(atPath: sessionB.memoFile.path))
        check(try sessionB.archive() == "最初の音声\n\n2番目の音声")

        try sessionB.saveMemo("最初の音声（修正）\n\n2番目の音声\n")
        check(try sessionB.archive() == "最初の音声（修正）\n\n2番目の音声\n")
        check(try String(contentsOf: sessionB.transcript(for: rec1), encoding: .utf8) == "最初の音声")

        try sessionB.save(text: "3番目の音声", for: rec3)
        check(try sessionB.archive() == "最初の音声（修正）\n\n2番目の音声\n\n3番目の音声")

        try sessionB.save(text: "", for: rec4)
        check(try sessionB.archive() == "最初の音声（修正）\n\n2番目の音声\n\n3番目の音声")

        try sessionB.saveMemo("")
        check(try sessionB.archive().isEmpty)
        let rec5 = sessionB.audioDirectory.appendingPathComponent("05.wav")
        try Data("wav".utf8).write(to: rec5)
        try sessionB.save(text: "再開始メモ", for: rec5)
        check(try sessionB.archive() == "再開始メモ")

        // 3. Single unified MemoWindow: inline live speech + simultaneous keyboard editing
        _ = NSApplication.shared
        let window = MemoWindow()
        var savedCount = 0
        window.onSave = { location, text in
            try location.saveMemo(text)
            savedCount += 1
        }
        window.display(location: sessionA, title: "A", archive: try sessionA.archive(),
                       editable: true, message: "ready")

        let mirror = Mirror(reflecting: window)
        let textView = mirror.children.first { $0.label == "text" }?.value as! NSTextView
        check(textView.isEditable)
        check(textView.string == "キーボードで入力したメモ")

        textView.string = "キーボードで編集後のメモ"
        window.textDidChange(Notification(name: NSText.didChangeNotification, object: textView))

        // Switching to sessionB flushes sessionA's edits to sessionA
        window.display(location: sessionB, title: "B", archive: try sessionB.archive(),
                       editable: true, message: "ready")
        check(savedCount == 1)
        check(try sessionA.archive() == "キーボードで編集後のメモ")
        check(textView.string == "再開始メモ")

        // Start recording in sessionB: live text appears inline in the SAME textView
        let rec6 = sessionB.audioDirectory.appendingPathComponent("06.wav")
        try Data("wav".utf8).write(to: rec6)
        window.beginLive(recording: rec6, location: sessionB)
        window.updateLive(recording: rec6, location: sessionB, confirmed: "", draft: "話している", message: "録音中")
        check(textView.isEditable)
        check(textView.string == "再開始メモ\n\n話している")

        // User edits text BEFORE the live draft while still recording!
        textView.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 5), with: "修正したメモ")
        textView.setSelectedRange(NSRange(location: 6, length: 0))
        window.textDidChange(Notification(name: NSText.didChangeNotification, object: textView))
        check(textView.string == "修正したメモ\n\n話している")

        // Auto-save during recording saves committed text WITHOUT volatile gray draft
        check(window.flushEdits(commitMarkedText: false))
        check(try sessionB.archive() == "修正したメモ\n\n")

        // Live speech confirms first phrase and starts second draft; user's edit & cursor stay intact!
        window.updateLive(recording: rec6, location: sessionB, confirmed: "話している。", draft: "続き", message: "録音中")
        check(textView.string == "修正したメモ\n\n話している。続き")
        check(textView.selectedRange() == NSRange(location: 6, length: 0))

        // User directly edits the already-confirmed live sentence while still recording!
        let confirmedRange = (textView.string as NSString).range(of: "話している。")
        textView.textStorage?.replaceCharacters(in: confirmedRange, with: "話した。")
        window.textDidChange(Notification(name: NSText.didChangeNotification, object: textView))
        check(textView.string == "修正したメモ\n\n話した。続き")

        // Live finishes with second phrase; user's edit to first phrase is preserved and no text is duplicated!
        try sessionB.save(text: "話している。続きです。", for: rec6, updateMemo: false)
        window.finishLive(recording: rec6, location: sessionB, finalText: "話している。続きです。", mustSaveMemo: true)
        check(textView.string == "修正したメモ\n\n話した。続きです。")
        check(try sessionB.archive() == "修正したメモ\n\n話した。続きです。")
        // Raw transcript remains untouched
        check(try String(contentsOf: sessionB.transcript(for: rec6), encoding: .utf8) == "話している。続きです。")

        // 4. CursorTyper live diff computation & SoundCue WAV synthesis
        let d1 = CursorTyper.diff(from: "", to: "42ページ")
        check(d1.deleteCount == 0 && d1.addition == "42ページ")
        let d2 = CursorTyper.diff(from: "42ページ", to: "42ページ仮説")
        check(d2.deleteCount == 0 && d2.addition == "仮説")
        let d3 = CursorTyper.diff(from: "観察する", to: "観察した方法")
        check(d3.deleteCount == 2 && d3.addition == "した方法")
        let d4 = CursorTyper.diff(from: "同じ", to: "同じ")
        check(d4.deleteCount == 0 && d4.addition.isEmpty)

        let startWav = SoundCue.makeToneData(frequency: 740, duration: 0.13, volume: 0.18)
        let stopWav = SoundCue.makeToneData(frequency: 523.25, duration: 0.14, volume: 0.18)
        check(startWav.starts(with: Data("RIFF".utf8)) && startWav.count > 44)
        check(stopWav.starts(with: Data("RIFF".utf8)) && stopWav.count > 44)

        print("Memo edit smoke test passed")
    }
}
