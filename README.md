# ReadingVoiceMemo

macOSのメニューバーに常駐し、Appleのオンデバイス音声認識（`SpeechAnalyzer`）で話した日本語を**任意のアプリのテキストカーソル位置へリアルタイムに逐次入力**する軽量アプリです。

## 主な機能

- **どの入力欄でもリアルタイム逐次入力**：ブラウザ、メモ帳、Notion、エディタ、チャットなど任意のテキストボックスにカーソルを置いたままショートカットを押すと、話している途中の認識結果も含めて差分ベースで順次入力されます。
- **最小限のカーソル追従アイコン**：入力中はカーソルのすぐ下に小さな丸いマイクアイコン（30×30pt）だけを表示し、作業画面の邪魔をしません。
- **クリップボード自動復元**：ペースト送信時に一時利用したクリップボードは元の内容へ自動復元し、履歴ツールに残らない属性（`TransientType`）を付与します。
- **完全オンデバイス動作と控えめな通知音**：音声処理はすべてMac上でローカル実行し、音声ファイルやログをディスクに残しません。開始時は少し高め、停止時は少し低めの控えめな合成音が鳴ります。

## 動作要件

| 項目 | 要件 |
|---|---|
| OS / SDK | macOS 26 以降、対応する Xcode Command Line Tools（Swift 6） |
| 音声認識モデル | Apple `SpeechAnalyzer` 日本語モデル（初回利用時のみ自動ダウンロードのためネット接続が必要） |
| マイク権限 | 音声取得に必要（初回開始時にシステムダイアログで許可） |
| アクセシビリティ権限 | 前面アプリのカーソル位置取得およびキー送信に必要 |

## クイックスタート

### 1. ビルドと起動

```sh
sh scripts/build-menubar.sh
open build/ReadingVoiceMemo.app
```

起動するとメニューバーにマイクアイコンが表示されます。

### 2. 権限の設定

1. **アクセシビリティ**：メニューバーのアイコンから **「アクセシビリティを許可…」** を選び、「システム設定 → プライバシーとセキュリティ → アクセシビリティ（デバイスの制御とデータへのアクセス）」で `ReadingVoiceMemo.app` を許可します。
2. **マイク**：初回開始時に表示されるダイアログで許可します。

> [!NOTE]
> `scripts/build-menubar.sh` はアドホック署名（`codesign --force --sign -`）を行うため、再ビルドすると署名ハッシュが更新されます。再ビルド後にアイコンがオレンジの斜線マイクになる場合は、アクセシビリティ一覧から `ReadingVoiceMemo` を一度「−」で削除し、「＋」で追加し直してください。

### 3. 使い方

1. 任意のアプリのテキストボックスにカーソルを置きます。
2. **Option + Shift + Space** を押すと控えめな高めの音が鳴り、カーソル下に青いマイクアイコンが表示されます。
3. そのまま話すと、認識された文字がリアルタイムにカーソル位置へ入力されます。
4. 話し終えたらもう一度 **Option + Shift + Space** を押すと低めの音が鳴って終了します。

## ショートカット

| 操作 | 既定ショートカット | 備考 |
|---|---|---|
| 音声入力の開始 / 停止 | `Option + Shift + Space` | メニューから `Control + Option + Space` に変更可能 |

## アーキテクチャと構成

```mermaid
flowchart LR
    HotKey["GlobalHotKey (Carbon HotKey)"] --> App["VoiceInputApp (main.swift)"]
    App --> Sound["SoundCue (開始/停止サウンド)"]
    App --> Capture["LiveCapture (AVAudioEngine 16kHz PCM)"]
    Capture --> Speech["LiveSpeech (SpeechAnalyzer)"]
    Speech --> Typer["CursorTyper (差分削除 + ⌘V + クリップボード復元)"]
    Speech --> Overlay["LiveOverlay (AXキャレット追従アイコン)"]
    Typer --> Target["前面アプリのテキストカーソル"]
```

### ディレクトリ構成

| パス | 役割 |
|---|---|
| `scripts/build-menubar.sh` | メニューバーアプリ（`build/ReadingVoiceMemo.app`）のビルドと署名 |
| `src/MenuBar/main.swift` | アプリ本体、メニューバーUI、音声入力セッションの制御 |
| `src/MenuBar/Capture.swift` | `AVAudioEngine` による 16 kHz モノラル PCM ストリーム取得 |
| `src/MenuBar/LiveSpeech.swift` | Apple `SpeechAnalyzer` / `SpeechTranscriber` による日本語ライブ文字起こし |
| `src/MenuBar/CursorTyper.swift` | 前面アプリへのリアルタイム差分入力（Backspace補正・`⌘V`送信・クリップボード復元） |
| `src/MenuBar/LiveOverlay.swift` | アクセシビリティAPI（`AXManualAccessibility` / `AXSelectedTextMarkerRange` / `AXSelectedTextRange`）によるキャレット追従アイコン |
| `src/MenuBar/HotKey.swift` | Carbon `RegisterEventHotKey` によるグローバルショートカット登録 |
| `src/MenuBar/SoundCue.swift` | 開始（740 Hz）・停止（523.25 Hz）の控えめなPCM合成サウンド |
| `src/MenuBar/Info.plist` | メニューバーアプリ用バンドル設定（`LSUIElement = true`） |
| `tests/DictationSmoke.swift` | 差分計算・通知音合成のスモークテスト |
| `tests/LiveSpeechSmoke.swift` | `SpeechAnalyzer` ライブ文字起こしのスモークテスト |
| `src/Record.swift` / `src/benchmark.py` / `fixtures/ja.tsv` | ローカルASR評価用 PoC ツール（下記付録） |

## テストと検証

### 差分入力・通知音の検証

```sh
arch=$(uname -m)
swiftc -target "$arch-apple-macos26.0" -module-cache-path "$PWD/build/swift-cache" \
  src/MenuBar/CursorTyper.swift src/MenuBar/SoundCue.swift \
  tests/DictationSmoke.swift -o build/dictation-smoke
build/dictation-smoke
```

### ライブ文字起こしの検証

評価用音声（`python3 src/benchmark.py --prepare` で生成）を100 ms単位で流し込み、途中結果が届くことを検証します。

```sh
arch=$(uname -m)
swiftc -target "$arch-apple-macos26.0" -module-cache-path "$PWD/build/swift-cache" \
  src/MenuBar/Capture.swift src/MenuBar/LiveSpeech.swift \
  tests/LiveSpeechSmoke.swift -o build/live-speech-smoke
build/live-speech-smoke runs/fixtures/01.wav
```

## 付録：ローカルASRベンチマーク（Phase 0 PoC）

`whisper.cpp` による日本語音声認識の精度・処理時間を比較するためのPoCスクリプトも同梱しています。

<details>
<summary>セットアップ・ベンチマーク手順を展開</summary>

### セットアップ（whisper.cpp v1.8.3 + CLI録音ツール）

```sh
mkdir -p models runs
git clone --depth 1 --branch v1.8.3 https://github.com/ggml-org/whisper.cpp.git vendor/whisper.cpp
curl -fsSL -o models/ggml-small.bin.part https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin
printf '%s  %s\n' '1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b' 'models/ggml-small.bin.part' | shasum -a 256 -c &&
  mv models/ggml-small.bin.part models/ggml-small.bin
cmake -S vendor/whisper.cpp -B build/whisper -DCMAKE_BUILD_TYPE=Release \
  -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=ON -DGGML_CCACHE=OFF \
  -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON
cmake --build build/whisper --target whisper-cli --parallel 8

mkdir -p build/ReadingMemoRecord.app/Contents/MacOS build/swift-cache
cp src/Info.plist build/ReadingMemoRecord.app/Contents/Info.plist
swiftc -module-cache-path "$PWD/build/swift-cache" src/Record.swift \
  -o build/ReadingMemoRecord.app/Contents/MacOS/ReadingMemoRecord
```

### モデル比較ベンチマークの再現

```sh
python3 src/benchmark.py --prepare
python3 src/benchmark.py --smoke
python3 src/benchmark.py
```

| モデル | 重要語（ページ番号を除く） | ページ表記 | 30秒入力の処理時間（中央値・5本） |
|---|---:|---:|---:|
| Small FP16 | 25/40 (62.5%) | 20/20 | 2.11秒 |
| Medium Q5_0 | 29/40 (72.5%) | 19/20 | 5.12秒 |
| Large v3 Turbo Q5_0 | 33/40 (82.5%) | 20/20 | 3.10秒 |

</details>

## 参照資料

- [Apple SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer)
- [Apple AVAudioRecorder](https://developer.apple.com/documentation/avfaudio/avaudiorecorder)
- [whisper.cpp v1.8.3](https://github.com/ggml-org/whisper.cpp/tree/v1.8.3)
- [whisper.cpp 用 GGML モデル](https://huggingface.co/ggerganov/whisper.cpp)
