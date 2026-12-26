# 音声読書メモ (ReadingVoiceMemo)

macOSのメニューバーに常駐し、Appleのオンデバイス音声認識（`SpeechAnalyzer`）で日本語のリアルタイム文字起こしを行うアプリです。読書メモの録音・編集に加えて、他のアプリのテキストカーソル位置へ話しながら逐次入力することもできます。

## 主な機能

- **他アプリのカーソルへリアルタイム逐次入力**：ブラウザ、メモ帳、Notion、エディタなど任意の入力欄にカーソルを置いたままショートカットを押すと、話している途中の認識結果も含めて差分ベースで順次入力されます。カーソル直下に小さなマイクアイコンだけを表示し、クリップボードの元の内容は自動で復元します。
- **本・セッション単位の音声読書メモ**：書名と読書セッションごとに録音音声（16 kHz WAV）と文字起こしテキストを整理して保存します。
- **ライブ文字起こし一体型のキーボード編集**：1つのメモ画面内で音声認識結果とキーボード入力を同時に扱えます。日本語IMEの変換を妨げずに自動保存され、録音していないセッションでもキーボードだけでメモを書けます。
- **完全オンデバイス動作と控えめな通知音**：録音・文字起こしはすべてMac上でローカル処理します。録音開始時は少し高め、停止時は少し低めの短い合成音が鳴ります。

## 動作要件

| 項目 | 要件 |
|---|---|
| OS / SDK | macOS 26 以降、対応する Xcode Command Line Tools（Swift 6） |
| 音声認識モデル | Apple `SpeechAnalyzer` 日本語モデル（初回利用時のみ自動ダウンロードのためネット接続が必要） |
| マイク権限 | 録音に必要（初回録音時にシステムダイアログで許可） |
| アクセシビリティ権限 | 他アプリへの逐次入力およびカーソル追従アイコンに必要（任意） |

## クイックスタート

### 1. ビルドと起動

```sh
sh scripts/build-menubar.sh
open build/ReadingVoiceMemo.app
```

起動するとメニューバーに本のアイコンが表示されます。

### 2. 権限の設定

- **マイク**：初回録音時に表示されるダイアログで許可します。
- **アクセシビリティ（他アプリへの逐次入力を使う場合）**：メニューバーのアイコンから **「アクセシビリティを許可…」** を選び、「システム設定 → プライバシーとセキュリティ → アクセシビリティ（デバイスの制御とデータへのアクセス）」で `ReadingVoiceMemo.app` を許可します。

> [!NOTE]
> `scripts/build-menubar.sh` はアドホック署名（`codesign --force --sign -`）を行うため、再ビルドすると署名ハッシュが更新されます。再ビルド後にカーソル付近のアイコンがオレンジの斜線マイクになる場合は、アクセシビリティ一覧から `ReadingVoiceMemo` を一度「−」で削除し、「＋」で追加し直してください。

### 3. 基本操作

#### 他アプリの入力欄へ音声入力する

1. メニューバーの **「他アプリのカーソルへ逐次入力」** がオン（既定）になっていることを確認します。
2. 任意のアプリのテキストボックスにカーソルを置きます。
3. **Option + Shift + Space** で開始し、話し終えたら同じキーで停止します。
   - 進行中の本・セッションが選択されていれば、カーソル入力と同時に音声・テキストのセッション保存も行います。
   - 本・セッションが未選択でもカーソル入力のみ利用できます。

#### 読書メモとして記録・編集する

1. メニューバーから **「本を登録…」** で書名を作成し、**「新しいセッションを開始」** を選びます。
2. **「セッションのメモを開く」** でメモ画面を開きます。
3. メモ画面が前面にある状態で **Option + Shift + Space** を押すと、同じ画面内にライブ文字起こしが追記されます。録音中・停止後を問わず、画面内の文字はいつでもキーボードで直接編集できます。

## ショートカット

### グローバル操作

| 操作 | 既定ショートカット | 備考 |
|---|---|---|
| 録音の開始 / 停止 | `Option + Shift + Space` | メニューから `Control + Option + Space` に変更可能 |

### メモ画面の編集操作

| 操作 | ショートカット |
|---|---|
| 即時保存 | `⌘S`（入力停止から約0.6秒後・フォーカス移動時・終了時にも自動保存） |
| 取り消す / やり直す | `⌘Z` / `⇧⌘Z` |
| カット / コピー / ペースト / 全選択 | `⌘X` / `⌘C` / `⌘V`（プレーンテキスト貼り付け） / `⌘A` |
| 検索バーを開く | `⌘F` |
| ウィンドウを閉じる | `⌘W` |

## データ保存構造

既定の保存先は `~/Library/Application Support/ReadingVoiceMemo/` です。保存先を変更する場合はアプリを終了してから `--data-dir` を指定して起動します。

```sh
open build/ReadingVoiceMemo.app --args --data-dir "/絶対パス"
```

```text
<data-dir>/
├── library.json                                # 本・セッション一覧と選択状態
└── books/
    └── <BookUUID>/
        └── sessions/
            └── <SessionUUID>/
                ├── audio/
                │   ├── .<timestamp>_<uuid>.partial.wav  # 録音中の一時ファイル
                │   └── <timestamp>_<uuid>.wav           # 確定済み音声（16 kHz / Mono / 16-bit PCM）
                ├── transcripts/
                │   └── <timestamp>_<uuid>.txt           # 録音ごとの元の文字起こし（UTF-8）
                └── memo.txt                             # キーボード編集後のセッション本文（UTF-8）
```

- **録音ファイル**：録音中は `.partial.wav` として書き込み、停止時にフレーム数を検証してから `.wav` へ確定します。文字起こしが失敗しても確定済みの音声は保持されます。
- **`transcripts/*.txt` と `memo.txt` の関係**：未編集のセッションは `transcripts/*.txt` を時系列に連結して表示します。キーボードで一度編集するとセッション本文が `memo.txt` に保存され、元の `transcripts/*.txt` はそのまま残ります。編集後に同じセッションへ新しく録音した文字起こしは `memo.txt` にも自動で追記されます。

## アーキテクチャと構成

```mermaid
flowchart LR
    HotKey["GlobalHotKey (Carbon HotKey)"] --> App["ReadingMemoApp (main.swift)"]
    App --> Capture["MemoCapture (16kHz PCM)"]
    Capture --> WAV["audio/*.wav"]
    Capture --> Speech["LiveSpeech (SpeechAnalyzer)"]
    Speech -->|"メモ画面が前面 / 逐次入力オフ"| MemoWin["MemoWindow (統合エディタ + 自動保存)"]
    Speech -->|"他アプリが前面 + 逐次入力オン"| Typer["CursorTyper (差分削除 + ⌘V + 復元)"]
    Speech -->|"他アプリが前面 + 逐次入力オン"| Overlay["LiveOverlay (AXキャレット追従)"]
    MemoWin --> Files["transcripts/*.txt & memo.txt"]
    Typer --> OtherApp["前面アプリのテキストカーソル"]
```

### ディレクトリ構成

| パス | 役割 |
|---|---|
| `scripts/build-menubar.sh` | メニューバーアプリ（`build/ReadingVoiceMemo.app`）のビルドと署名 |
| `src/MenuBar/main.swift` | アプリ本体、メニューバーUI、録音・文字起こし・保存のライフサイクル制御 |
| `src/MenuBar/Capture.swift` | `AVAudioEngine` による 16 kHz PCM 録音、`MemoLocation` によるファイル永続化 |
| `src/MenuBar/LiveSpeech.swift` | Apple `SpeechAnalyzer` / `SpeechTranscriber` を用いた日本語ライブ文字起こし |
| `src/MenuBar/MemoWindow.swift` | ライブ文字起こしとキーボード編集を統合したメモウィンドウ（IME対応・自動保存） |
| `src/MenuBar/CursorTyper.swift` | 前面アプリへのリアルタイム差分入力（Backspace補正・`⌘V`送信・クリップボード復元） |
| `src/MenuBar/LiveOverlay.swift` | アクセシビリティAPIでキャレット座標を取得し追従するワンアイコン表示 |
| `src/MenuBar/HotKey.swift` | Carbon `RegisterEventHotKey` によるグローバルショートカット登録 |
| `src/MenuBar/Library.swift` | 本・読書セッションのデータモデルと `library.json` の読み書き |
| `src/MenuBar/SoundCue.swift` | 録音開始・停止時の控えめなPCM合成サウンド |
| `src/MenuBar/Info.plist` | メニューバーアプリ用バンドル設定（`LSUIElement = true`） |
| `src/Record.swift` | Phase 0 用の単体CLI録音ツール（1〜120秒） |
| `src/benchmark.py` | Phase 0 の合成音声生成・`whisper.cpp` 評価スクリプト |
| `fixtures/ja.tsv` | ベンチマーク用の架空の日本語読書メモ20本と評価キーワード |
| `tests/` | スモークテスト一式（`MemoEditSmoke` / `LibrarySmoke` / `LiveSpeechSmoke`） |

## テストと検証

各スモークテストはリポジトリルートから実行できます。

### メモ編集・差分入力・サウンドの検証

```sh
arch=$(uname -m)
swiftc -target "$arch-apple-macos26.0" -module-cache-path "$PWD/build/swift-cache" \
  src/MenuBar/Capture.swift src/MenuBar/MemoWindow.swift src/MenuBar/CursorTyper.swift src/MenuBar/SoundCue.swift \
  tests/MemoEditSmoke.swift -o build/memo-edit-smoke
tmp=$(mktemp -d) && build/memo-edit-smoke "$tmp" && rm -rf "$tmp"
```

### ライブラリ永続化の検証

```sh
arch=$(uname -m)
swiftc -target "$arch-apple-macos26.0" -module-cache-path "$PWD/build/swift-cache" \
  src/MenuBar/Library.swift tests/LibrarySmoke.swift -o build/library-smoke
tmp=$(mktemp -d) && build/library-smoke "$tmp" && rm -rf "$tmp"
```

### ライブ文字起こしの検証

Phase 0 のベンチマーク音声（`python3 src/benchmark.py --prepare` で生成）を100 ms単位で流し込み、録音中の途中結果とWAV/テキストの保存を検証します。

```sh
arch=$(uname -m)
swiftc -target "$arch-apple-macos26.0" -module-cache-path "$PWD/build/swift-cache" \
  src/MenuBar/Capture.swift src/MenuBar/LiveSpeech.swift src/MenuBar/MemoWindow.swift \
  tests/LiveSpeechSmoke.swift -o build/live-speech-smoke
tmp=$(mktemp -d) && build/live-speech-smoke runs/fixtures/01.wav "$tmp" && rm -rf "$tmp"
```

## 付録：ローカルASRベンチマーク（Phase 0 PoC）

保存済みWAVをオフラインの `whisper.cpp` で再文字起こし・モデル比較するためのPoCツールも同梱しています。

<details>
<summary>セットアップ・単体録音・ベンチマーク手順を展開</summary>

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

### 単体録音と文字起こし

```sh
build/ReadingMemoRecord.app/Contents/MacOS/ReadingMemoRecord runs/memo.wav 15
build/whisper/bin/whisper-cli -m models/ggml-small.bin -f runs/memo.wav -l ja -t 4 -otxt -of runs/memo
```

### モデル比較ベンチマークの再現

`fixtures/ja.tsv` の架空の日本語読書メモ20本をmacOSのKyoko音声で合成し、重要語一致率と30秒入力の処理時間（モデル読込込み・Metal 4スレッド）を計測します。

```sh
python3 src/benchmark.py --prepare
python3 src/benchmark.py --smoke
python3 src/benchmark.py
```

別モデルを比較する場合はモデルを取得し `--model` を指定します。

```sh
# Medium Q5_0
curl -fsSL -o models/ggml-medium-q5_0.bin.part https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium-q5_0.bin
printf '%s  %s\n' '19fea4b380c3a618ec4723c3eef2eb785ffba0d0538cf43f8f235e7b3b34220f' 'models/ggml-medium-q5_0.bin.part' | shasum -a 256 -c &&
  mv models/ggml-medium-q5_0.bin.part models/ggml-medium-q5_0.bin
python3 src/benchmark.py --model models/ggml-medium-q5_0.bin

# Large v3 Turbo Q5_0
curl -fsSL -o models/ggml-large-v3-turbo-q5_0.bin.part https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin
printf '%s  %s\n' '394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2' 'models/ggml-large-v3-turbo-q5_0.bin.part' | shasum -a 256 -c &&
  mv models/ggml-large-v3-turbo-q5_0.bin.part models/ggml-large-v3-turbo-q5_0.bin
python3 src/benchmark.py --model models/ggml-large-v3-turbo-q5_0.bin
```

### 合成音声セットでの評価結果（Apple M2 / Metal）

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
