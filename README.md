# 音声読書メモ

## メニューバー録音とライブ文字起こし

```sh
sh scripts/build-menubar.sh
open build/ReadingVoiceMemo.app
```

ライブ文字起こし付きのビルドにはmacOS 26以降と対応するSDKが必要。メニューバーの本のアイコンを開き、「本を登録…」で書名を入力する。本の一覧から対象を選び、「新しいセッションを開始」または既存の進行中のセッションを選ぶ。録音は **Option + Shift + Space** で開始し、同じキーで停止する。録音中はアイコンが赤くなる。メニューからも開始・停止でき、ショートカットは Control + Option + Space に変更できる。初回録音時にmacOSが求めるマイクへのアクセスを許可する。

録音を始めると選択中の本・セッションのメモ画面が開き、話している途中の認識結果を同じメモ画面内に薄い色で表示する。結果が確定すると通常の色になり、そのままメモの一部として残る。メモ画面の文字は録音中を含めいつでもキーボードで直接編集でき、変更は自動保存される（Command + S で即時保存、コピー・ペースト・取り消し・検索などの標準ショートカットにも対応）。録音をしていないセッションでもキーボードだけでメモを書ける。

メニューの「他アプリのカーソルへ逐次入力」が有効な状態で他のアプリ（メモ帳、ブラウザ、Notion、エディタなど）が前面にあるままショートカットを押すと、カーソル付近に小さなマイクアイコンだけを表示しつつ、話している途中の認識結果も含めて前面アプリのテキストカーソル位置へリアルタイムに差分入力される（元のクリップボード内容は自動復元される）。録音の開始時は少し高め、停止時は少し低めの控えめな通知音が鳴る。初回のみ「システム設定」→「プライバシーとセキュリティ」→「アクセシビリティ」で `ReadingVoiceMemo` の許可が必要。進行中の本・セッションが選ばれていれば音声とテキストのセッション保存も同時に行い、未選択でもカーソル入力だけ利用できる。

文字起こしはAppleのSpeechAnalyzerを使い、このMac上で処理する。初回は日本語モデルの取得にネット接続と準備時間が必要な場合がある。準備中も音声は保存される。発話が検出されなければ空の文字起こしを保存する。文字起こし自体が失敗した場合は理由を表示し、確定した音声は保持する。

録音開始時点の本とセッションが保存先になる。録音中にメニューで別の本やセッションを選択すると、その選択は次の録音から有効になる。終了したセッションは一覧で確認できる。新しく録音するには進行中のセッションを選ぶ。

データの既定の保存先は `~/Library/Application Support/ReadingVoiceMemo/`。別の保存先を使うときは、アプリを終了後に `open build/ReadingVoiceMemo.app --args --data-dir "/絶対パス"` で起動する。書名・セッション・選択状態は `library.json` に、16 kHzモノラル16ビットPCMの録音は `books/<本ID>/sessions/<セッションID>/audio/` に保存する。同じ名前のUTF-8テキストを同じセッションの `transcripts/` に保存する。キーボードで編集したセッション全体のメモは同じセッションの `memo.txt` にUTF-8で保存し、元の `transcripts/` はそのまま保持する（編集後に同じセッションへ新しく録音した文字起こしは `memo.txt` にも追記される）。録音中のファイルは同じフォルダで `.partial.wav` として保持し、停止してデータを確認した後に確定する。

### ライブ文字起こしの検証

録音と同じ処理にPhase 0の日本語音声を100 msずつ送り、入力が終わる前に途中結果が届くことと、保存したWAVとテキストを読み戻せることを確認した。

```sh
arch=$(uname -m)
swiftc -target "$arch-apple-macos26.0" -module-cache-path "$PWD/build/swift-cache" \
    src/MenuBar/Capture.swift src/MenuBar/LiveSpeech.swift src/MenuBar/MemoWindow.swift \
    tests/LiveSpeechSmoke.swift -o build/live-speech-smoke
build/live-speech-smoke runs/fixtures/01.wav "$(mktemp -d "$PWD/runs/live-speech.XXXXXX")"
```

### Phase 1 実機確認

- M2 Mac、macOS 27.0.1。Codexが前面のまま、既定のショートカットを物理キーで押して録音を開始・停止した。アプリがキーを受けてから録音開始まで209 ms、停止キーを受けてから保存完了まで4 ms。1回の測定値。
- 5.57秒のWAVが選択中の本・セッションのIDのフォルダに1件保存され、指定PCM形式で読み戻せた。
- ライブラリのテストで、同名の本のIDによる区別、セッションの切り替え、終了状態と選択の再読み込みを確認した。検証用の本とセッションは専用の保存先に用意した。メニューを通した一連の画面操作、録音中に切り替える実機試験、30回連続試験、代替ショートカットの実機試験は未実施。
- 保存済みWAVを別のモデルで再認識したい場合は、下記のPhase 0のCLIも利用できる。

## Phase 0 録音と文字起こしPoC

macOSのマイク入力をWAVに保存し、whisper.cppで日本語をローカル文字起こしするPoC。録音先と文字起こし結果の保存先は個別に指定する。録音が確定すると指定先に移動し、文字起こし後も録音ファイルを保持する。

## 実機とバージョン

- MacBook Air、Apple M2、16 GB、macOS 27.0.1 (26A434)
- Xcode Command Line Tools、macOS SDK 27.3、Apple Swift 6.4.4
- CMake 3.24.2、FFmpeg 8.0、Python 3.13.0a1
- whisper.cpp v1.8.3、コミット `2eeeba56e9edd762b4b38467bab96c2517163158`
- 多言語 Whisper small FP16、SHA-256 `1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b`
- Metal、4スレッド、言語 `ja`。この実行環境ではMetalとマイクに通常のターミナル相当の権限が必要だった。

## セットアップ

リポジトリのルートで実行する。ビルド・モデル取得後は録音と文字起こしをオフラインで実行できる。

```sh
mkdir -p models runs
git clone --depth 1 --branch v1.8.3 https://github.com/ggml-org/whisper.cpp.git vendor/whisper.cpp
git -C vendor/whisper.cpp rev-parse HEAD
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

## 録音と文字起こし

新規WAVのパスと録音秒数（1〜120秒）を指定する。macOSが求めた場合はマイクへのアクセスを許可する。

```sh
build/ReadingMemoRecord.app/Contents/MacOS/ReadingMemoRecord runs/memo.wav 15
build/whisper/bin/whisper-cli -m models/ggml-small.bin -f runs/memo.wav \
    -l ja -t 4 -otxt -of runs/memo
```

上の手順はSmallを使う。比較で選んだLarge v3 Turboを使う場合は次節でモデルを取得し、文字起こしの `-m` に `models/ggml-large-v3-turbo-q5_0.bin` を指定する。

出力は16 kHz、モノラル、16ビットPCMの `runs/memo.wav` と、文字起こしの `runs/memo.txt`。Metalを使えない環境では文字起こしのコマンドに `-ng` を付ける。

## 他モデルとの比較を再現する

比較に使ったモデルは多言語 Whisper medium-q5_0 と large-v3-turbo-q5_0。以下のコマンドは同じ入力を使い、モデルごとに結果を保存する。先に次節の `--prepare` を実行する。

```sh
curl -fsSL -o models/ggml-medium-q5_0.bin.part https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium-q5_0.bin
printf '%s  %s\n' '19fea4b380c3a618ec4723c3eef2eb785ffba0d0538cf43f8f235e7b3b34220f' 'models/ggml-medium-q5_0.bin.part' | shasum -a 256 -c &&
    mv models/ggml-medium-q5_0.bin.part models/ggml-medium-q5_0.bin
python3 src/benchmark.py --model models/ggml-medium-q5_0.bin

curl -fsSL -o models/ggml-large-v3-turbo-q5_0.bin.part https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin
printf '%s  %s\n' '394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2' 'models/ggml-large-v3-turbo-q5_0.bin.part' | shasum -a 256 -c &&
    mv models/ggml-large-v3-turbo-q5_0.bin.part models/ggml-large-v3-turbo-q5_0.bin
python3 src/benchmark.py --model models/ggml-large-v3-turbo-q5_0.bin
```

## 評価を再現する

```sh
python3 src/benchmark.py --prepare
python3 src/benchmark.py --smoke
python3 src/benchmark.py
```

入力は `fixtures/ja.tsv` に記録した架空の日本語読書メモ20本と、各メモのページ番号・重要語。macOSのKyoko音声で合成し、10〜30秒、16 kHzモノラル16ビットPCMを確認してから実行する。処理時間用の5本は、異なる2件の原稿をつなぎ、再生速度を調整して約30秒の発話を入れる。WAVは30秒にそろえる。文字起こしは各ファイルにつきCLIを1回起動し、経過時間にモデル読み込みを含める。

重要語の照合では、Unicode NFKC正規化後に記号と空白を除いてから、文字起こし中の一致を数える。ページ番号は別集計する。表記ゆれや同義語は一致に含めない。集計・個々の文字起こし・所要時間は `runs/metal/report.json`、バックエンドと推論時間は同じフォルダの各ログに記録される。

このPoCではローカルASRのみを使用した。Codex CLIやLLM APIによる整理の実行と、Notionへの書き込みはPhase 0の範囲外。

## 評価結果

| モデル | 重要語（ページ番号を除く） | ページ表記 | 30秒入力の処理時間（中央値、5本） |
|---|---:|---:|---:|
| Small FP16 | 25/40（62.5%） | 20/20 | 2.11秒 |
| Medium Q5_0 | 29/40（72.5%） | 19/20 | 5.12秒 |
| Large v3 Turbo Q5_0 | 33/40（82.5%） | 20/20 | 3.10秒 |

Large v3 Turbo Q5_0を次フェーズの初期候補とする。この合成音声セットでは重要語80%以上・30秒入力の処理時間中央値10秒以下を達成した。「一次資料」「母集団」などは誤認識した。Mediumのページ表記の不一致は「166テージ」で、数字の166は出力されていた。

各結果は `runs/metal/report.json`、`runs/metal-ggml-medium-q5_0/report.json`、`runs/metal-ggml-large-v3-turbo-q5_0/report.json`。Metal初期化キャッシュ作成後に計測した値で、最初の起動には追加時間がかかり得る。

## 実機で確認したこと

- 3秒のマイク録音を確定し、48,000サンプルの16 kHzモノラル16ビットPCMとして読み戻せた。
- マイクへのアクセスを得られない場合に案内を表示した。既存のWAVを出力先に指定した場合に上書きを拒否した。
- サンドボックス内でCPUモードの日本語文字起こしを1本実行した。外部音声サービスへの接続は不要だった。
- 精度の評価はKyokoの合成音声1話者で行った。肉声の読書メモでの認識精度は未検証。

## 参照資料

- [whisper.cpp v1.8.3](https://github.com/ggml-org/whisper.cpp/tree/v1.8.3)
- [whisper.cpp用GGMLモデル](https://huggingface.co/ggerganov/whisper.cpp)
- [Apple SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer)
- [Apple AVAudioRecorder](https://developer.apple.com/documentation/avfaudio/avaudiorecorder)
