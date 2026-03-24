---
name: video-edit
description: 動画編集の自動化パイプライン。素材を投入するだけで書き起こし→無音カット→テロップ生成→合成→出力まで一気通貫で処理する。
user_invocable: true
---

# 動画自動編集スキル

素材動画を投入すると、以下のパイプラインを自動実行する:

1. 素材分析 (FFprobe)
2. 音声抽出 (FFmpeg)
3. 文字起こし (Whisper)
4. LLM校正 (Claude) ← ユーザー確認ステップ
5. 無音区間検出・カット (FFmpeg select/aselect)
6. テロップ(字幕)焼き付け (FFmpeg + libass)
7. ショート/ロング出力

## 前提ツール

- `ffmpeg` / `ffprobe`: /opt/homebrew/bin/ (homebrew-ffmpeg/ffmpeg tap版、libass/libfreetype/libfontconfig有効)
- `whisper-cli`: /opt/homebrew/bin/whisper-cli (whisper.cpp, Metal GPU対応、高速)
- `whisper` (Python): ~/venvs/whisper/bin/whisper (openai-whisper, 高精度フォールバック)
- Whisperモデル: ~/Models/whisper/ggml-base.bin (141MB、高速用)、~/Models/whisper/ggml-large-v3.bin (2.9GB、高精度用、DL済み)
- 性能目安: base 2分動画→2.5秒 / large-v3 2分動画→20秒（Metal GPU）

### ffmpegインストール手順(libass有効版)
```bash
brew tap homebrew-ffmpeg/ffmpeg
brew uninstall ffmpeg  # core版を削除
brew install homebrew-ffmpeg/ffmpeg/ffmpeg
# 確認: ffmpeg -filters 2>&1 | grep "subtitles\|drawtext\|ass"
# ass, drawtext, subtitles の3つが表示されればOK
```

## 使い方

```
/video-edit /path/to/raw_video.mp4
```

### オプション（ユーザーに確認）

- 出力形式: ショート（縦9:16, 60秒以内）/ ロング（横16:9）/ 両方
- テロップスタイル: デフォルト / カスタム（フォント、色、サイズ）
- 無音カット: ON / OFF（デフォルトON）
- 無音しきい値: デフォルト -30dB, 0.5秒以上
- BGM: なし / 指定ファイル
- 画像オーバーレイ: なし / 指定ファイル＋位置
- 既存字幕ファイル: VTT/SRTがあればそれを優先使用
- 言語: ja（日本語、デフォルト）/ en（英語）/ auto（自動検出）

## パイプライン詳細

### Step 1: 素材分析

```bash
ffprobe -v quiet -print_format json -show_format -show_streams INPUT
```

動画の解像度、長さ、コーデック、音声チャンネルを確認。

### Step 2: 音声抽出

```bash
ffmpeg -i INPUT -vn -acodec pcm_s16le -ar 16000 -ac 1 OUTPUT.wav
```

Whisperが要求する16kHz mono WAVを生成。

### Step 3: 文字起こし

3つの字幕ソースを優先度順に使う:

1. 既存字幕（Descript VTT等）がある場合 → クリーンアップして使用
2. whisper-cli（高速、2分の動画を2.5秒で処理）
3. openai-whisper（フォールバック、高精度）

```bash
# whisper.cpp（高速、Metal GPU）
# 日本語: -l ja / 英語: -l en / 自動検出: -l auto
whisper-cli -m ~/Models/whisper/ggml-large-v3.bin -l ja -osrt -of OUTPUT_PREFIX INPUT.wav
whisper-cli -m ~/Models/whisper/ggml-large-v3.bin -l en -osrt -of OUTPUT_PREFIX INPUT.wav

# 高速モード: base（精度は落ちるが20倍速い）
# whisper-cli -m ~/Models/whisper/ggml-base.bin -l ja -osrt -of OUTPUT_PREFIX INPUT.wav

# openai-whisper（高精度フォールバック）
~/venvs/whisper/bin/whisper INPUT.wav --model large-v3 --language ja --output_format srt --output_dir OUTPUT_DIR
~/venvs/whisper/bin/whisper INPUT.wav --model large-v3 --language en --output_format srt --output_dir OUTPUT_DIR
```

言語別テロップスタイル:
- 日本語: Hiragino Sans（macOS標準）
- 英語: Helvetica Neue または SF Pro Display（macOS標準）

既存VTTのクリーンアップ処理:
- スピーカーラベル行（duration < 0.01s）を除去
- 日本語間の不要スペースを除去
- 短すぎるエントリ（1秒以下かつ5文字以下）を前後に結合
- 長すぎるエントリ（45文字超）を句読点で分割

### Step 4: LLM校正（重要）

Whisperの書き起こしには以下の典型的なエラーが含まれる。Claudeが自動校正する:

- 人名の誤認識（例: 「佐藤今日」→「佐藤京」）
- フィラー除去（「えー」「あのー」「まー」→ 削除または整理）
- 固有名詞の表記統一（「nisa」→「NISA」、「ai」→「AI」）
- 途切れた文の結合（セグメント境界で分断された文を復元）
- 不自然な句読点の修正
- 短い相づち（「うん」「はい」）の適切な処理

校正後のSRTをユーザーに提示し、確認を得てから次に進む。
ユーザーがさらに手動で修正したい場合は、SRTファイルを直接編集してもらい、
編集済みSRTで再焼き付けコマンドを実行する。

### Step 5: 無音区間検出・カット

注意:
- `-c copy` でのセグメント切り出し+concat方式は、キーフレーム境界の不一致で黒画面が発生する
- select/aselectフィルタは短い動画（10分以下）には有効だが、長い動画（セグメント30超）ではメモリ不足になる

短い動画: select/aselectフィルタで1パス再エンコード
長い動画: TSセグメント方式（各セグメントを再エンコードしてmpegts出力→concat結合）

```bash
# 無音検出
ffmpeg -i INPUT -af silencedetect=noise=-30dB:d=0.5 -f null - 2>&1 | grep silencedetect
```

出力から発話区間を算出し、select フィルタで1パス処理:

```bash
# between条件で発話区間を連結
ffmpeg -y -i INPUT \
  -vf "select='between(t\,0\,53.86)+between(t\,54.40\,78.79)+...',setpts=N/FRAME_RATE/TB" \
  -af "aselect='between(t\,0\,53.86)+between(t\,54.40\,78.79)+...',asetpts=N/SR/TB" \
  -c:v libx264 -preset fast -crf 23 \
  -c:a aac -b:a 128k \
  OUTPUT_CUT.mp4
```

この方式のメリット:
- 1パスで処理完了（中間ファイル不要）
- 黒画面が発生しない（全フレーム再エンコード）
- 音声と映像の同期が保たれる

### Step 6: テロップ焼き付け

SRTをASS形式に変換してスタイルを適用し、焼き付ける:

```
[V4+ Styles]
Style: Default,Hiragino Sans,52,&H00FFFFFF,&H000000FF,&H00000000,&H80000000,1,0,0,0,100,100,0,0,1,3,1,2,30,30,40,1
```

デフォルトスタイル:
- フォント: Hiragino Sans（macOS標準）
- サイズ: 52
- 色: 白、黒縁取り3px、影1px
- 位置: 下部中央

```bash
ffmpeg -y -i INPUT_CUT.mp4 -vf "ass=OUTPUT.ass" -c:v libx264 -preset fast -crf 23 -c:a copy OUTPUT_SUBBED.mp4
```

### Step 7: ショート動画変換（オプション）

横→縦変換（9:16クロップ、中央合わせ）:

```bash
ffmpeg -i INPUT -vf "crop=ih*9/16:ih,scale=1080:1920" -c:v libx264 -preset fast -crf 23 -c:a copy -t 60 OUTPUT_SHORT.mp4
```

### Step 8: BGM合成（オプション）

```bash
ffmpeg -i VIDEO -i BGM.mp3 -filter_complex "[1:a]volume=0.15[bgm];[0:a][bgm]amix=inputs=2:duration=first" -c:v copy OUTPUT.mp4
```

### Step 9: 画像オーバーレイ（オプション）

```bash
ffmpeg -i VIDEO -i OVERLAY.png -filter_complex "overlay=x:y" -c:a copy OUTPUT.mp4
```

## テロップ編集ワークフロー

パイプラインの中で最も人間の判断が必要なのはテロップ。以下の3段階で品質を上げる:

### Phase 1: 自動生成
Whisper（またはDescript VTT）→ 生のSRT出力

### Phase 2: LLM校正
Claude が SRT を読み、以下を自動修正:
- フィラー除去・整文
- 固有名詞統一
- 文の分割/結合の最適化
- 明らかな誤認識の修正
修正後のSRTをユーザーに提示

### Phase 3: ユーザー確認・手動修正
ユーザーが修正済みSRTを確認。必要に応じて手動編集。
編集後、以下のコマンドで再焼き付け:

```
/video-edit burn /path/to/edited.srt /path/to/cut_video.mp4
```

このコマンドはSRT→ASS変換+テロップ焼き付けのみを実行する（書き起こし・カット工程をスキップ）。

## 出力

作業ディレクトリ: 素材と同じディレクトリに `_edited/` フォルダを作成

```
INPUT_edited/
├── audio.wav              # 抽出音声
├── transcript_raw.srt     # Whisper生出力
├── transcript.srt         # LLM校正済みSRT ← ユーザーが編集するファイル
├── transcript.ass         # スタイル付き字幕（自動生成）
├── cut.mp4                # 無音カット済み（テロップなし）
├── final_long.mp4         # 最終出力（横長）
├── final_short.mp4        # 最終出力（縦長、オプション）
└── metadata.json          # 処理メタデータ
```

## エラーハンドリング

- whisper-cli が失敗した場合 → openai-whisper にフォールバック
- フォント未検出 → `fc-list` で利用可能フォントを確認し代替提案
- 動画が長すぎる（30分超） → ユーザーに分割を提案
- メモリ不足 → Whisperモデルをtinyに切り替え
- 黒画面 → select/aselectフィルタ方式を使用（-c copy方式は禁止）

## 注意事項

- 処理中の一時ファイルは完了後に削除するか確認
- 元素材は絶対に上書きしない
- 出力ファイル名が既存と衝突する場合はサフィックスを付与
- 無音カットは必ず再エンコード方式（select/aselect）で行う。-c copy + concatは黒画面の原因になる
