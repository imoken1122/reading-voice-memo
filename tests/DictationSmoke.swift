import Foundation

private func check(_ condition: Bool, _ message: String = "") {
    precondition(condition, message)
}

@main
struct DictationSmoke {
    @MainActor
    static func main() {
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

        print("Dictation smoke test passed")
    }
}
