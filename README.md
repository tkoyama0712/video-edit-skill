# /video-edit - 動画編集自動化

素材動画を渡すだけで、書き起こし → 無音カット → テロップ生成 → 出力まで自動で処理します。

2つのモードがあります:
- Claude Code版: `/video-edit` コマンドで対話的に使う (テロップの修正指示も日本語でOK)
- スタンドアロン版: `video-edit.sh` でClaude Codeなしでも使える

## セットアップ (macOS)

```bash
# 1. このフォルダをダウンロード
git clone https://github.com/tkoyama0712/video-edit-skill.git
cd video-edit-skill

# 2. セットアップスクリプトを実行
chmod +x setup.sh
./setup.sh
```

セットアップスクリプトが以下を自動でインストールします:

| ツール | 用途 | サイズ |
|---|---|---|
| FFmpeg (libass版) | 動画処理・字幕焼き付け | ~100MB |
| whisper-cli | 音声→テキスト変換 (Metal GPU) | ~20MB |
| ggml-base.bin | Whisper高速モデル | 141MB |
| ggml-large-v3.bin | Whisper高精度モデル (推奨) | 2.9GB |
| openai-whisper | フォールバック (オプション) | ~1GB |

## 前提条件

- macOS (Apple Silicon推奨、Metal GPU加速)
- Homebrew
- Claude Code (https://claude.ai/claude-code)

## 使い方

Claude Code を起動して:

```
/video-edit /path/to/動画.mp4
```

### 処理の流れ

```
動画.mp4
  |  音声抽出
  |  Whisper書き起こし
  |  Claude がテロップを校正
  |  ← ここで確認。修正指示を出せる
  |  無音カット + テロップ焼き付け
  v
完成動画
```

### 出力ファイル

```
動画_edited/
  transcript.srt     テロップ (編集可能)
  final_long.mp4     横長の完成動画
  final_short.mp4    縦型ショート (オプション)
```

### テロップの修正

Claudeがテロップを提示したら、日本語で指示するだけ:

```
「3番目、佐藤京に直して」
「フィラー全部消して」
「ここのテロップ削除して」
```

SRTファイルを直接編集して再焼き付けもできます:

```
/video-edit burn /path/to/edited.srt /path/to/cut.mp4
```

### オプション

```
「英語の動画です」          → 英語モードで書き起こし
「ショート動画も作って」     → 縦型9:16も出力
「テロップは黄色で」        → テロップ色変更
「無音カットはOFFで」       → カットなし
「BGMをつけて」             → BGMファイル指定で合成
```

## 処理時間の目安 (Apple Silicon)

| 動画の長さ | large-v3モデル | baseモデル |
|---|---|---|
| 2分 | ~20秒 | ~2.5秒 |
| 10分 | ~2分 | ~15秒 |
| 30分 | ~6分 | ~45秒 |

上記は書き起こし時間のみ。全体の処理時間はエンコードを含めて2-3倍程度。

## スタンドアロン版 (Claude Codeなし)

Claude Codeを持っていない人は `video-edit.sh` を直接使えます:

```bash
# 基本
./video-edit.sh input.mp4

# 英語の動画
./video-edit.sh input.mp4 --lang en

# 高速モード (精度は下がる)
./video-edit.sh input.mp4 --model base

# 無音カットなし
./video-edit.sh input.mp4 --no-silence-cut

# ショート動画も生成
./video-edit.sh input.mp4 --short

# テロップの色を黄色に
./video-edit.sh input.mp4 --font-color FFFF00

# テロップだけ再焼き付け (SRTを手動編集した後)
./video-edit.sh burn transcript.srt cut.mp4
```

### テロップのAI校正 (オプション)

ANTHROPIC_API_KEYを設定すると、テロップをClaude APIで自動校正します:

```bash
export ANTHROPIC_API_KEY="sk-ant-..."
./video-edit.sh input.mp4
```

APIキーがない場合はAI校正をスキップし、Whisperの生出力をそのまま使います。
テロップはSRTファイルをテキストエディタで手動編集して再焼き付けできます。

## 手動セットアップ (Linux / Windows WSL)

macOS以外の場合はセットアップスクリプトが使えないため、手動でインストールしてください:

```bash
# 1. FFmpeg (libass有効)
# Ubuntu/Debian
sudo apt install ffmpeg libass-dev

# 2. whisper.cpp をビルド
git clone https://github.com/ggerganov/whisper.cpp.git
cd whisper.cpp && make -j

# 3. モデルをダウンロード
mkdir -p ~/Models/whisper
curl -L https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3.bin \
     -o ~/Models/whisper/ggml-large-v3.bin

# 4. スキルファイルを配置
mkdir -p ~/.claude/skills/video-edit
cp SKILL.md ~/.claude/skills/video-edit/
```

注意: Linux/WindowsではMetal GPU加速が使えないため、CUDAまたはCPUで動作します。
SKILL.mdのwhisper-cliパスを環境に合わせて修正してください。

## トラブルシューティング

### テロップが表示されない
FFmpegのlibassが無効の可能性:
```bash
ffmpeg -filters 2>&1 | grep "subtitles"
# 何も出なければlibass版を再インストール
brew tap homebrew-ffmpeg/ffmpeg
brew reinstall homebrew-ffmpeg/ffmpeg/ffmpeg
```

### 黒画面が出る
無音カットの方式に問題:
- `-c copy` + concat方式 → 黒画面の原因
- select/aselect方式 → 正常 (SKILL.mdのデフォルト)

### whisper-cliが遅い
baseモデルを使う (精度は下がるがテロップは後で手動修正可能):
```
「baseモデルで高速処理して」
```

### フォントが見つからない
```bash
fc-list | grep -i hiragino   # macOS
fc-list | grep -i noto        # Linux (Noto Sans CJK推奨)
```
