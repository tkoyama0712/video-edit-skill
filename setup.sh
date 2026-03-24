#!/bin/bash
# =============================================================
#  /video-edit セットアップスクリプト
#  Claude Code で動画編集を自動化するための環境構築
# =============================================================

set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

ok()   { echo -e "  ${GREEN}OK${NC}  $1"; }
skip() { echo -e "  ${YELLOW}SKIP${NC} $1 (既にインストール済み)"; }
fail() { echo -e "  ${RED}FAIL${NC} $1"; }
info() { echo -e "  ${BLUE}INFO${NC} $1"; }
step() { echo -e "\n${BLUE}[$1/$TOTAL_STEPS]${NC} $2"; }

TOTAL_STEPS=5
ERRORS=()

# =============================================================
# 事前チェック
# =============================================================
echo ""
echo "======================================================"
echo "  /video-edit セットアップ"
echo "  Claude Code 動画編集自動化パイプライン"
echo "======================================================"
echo ""

# macOS チェック
if [[ "$(uname)" != "Darwin" ]]; then
    echo -e "${RED}エラー: このスクリプトはmacOS専用です${NC}"
    echo "Linux/Windowsの場合はREADME.mdの手動セットアップ手順を参照してください"
    exit 1
fi

# Homebrew チェック
if ! command -v brew &> /dev/null; then
    echo -e "${RED}エラー: Homebrewが見つかりません${NC}"
    echo "先にHomebrewをインストールしてください:"
    echo '  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
    exit 1
fi

# Claude Code チェック
if ! command -v claude &> /dev/null; then
    echo -e "${YELLOW}警告: Claude Codeが見つかりません${NC}"
    echo "https://claude.ai/claude-code からインストールしてください"
    echo "セットアップは続行しますが、スキルの実行にはClaude Codeが必要です"
    echo ""
fi

# =============================================================
# Step 1: FFmpeg (libass有効版)
# =============================================================
step 1 "FFmpeg のインストール (libass/字幕対応版)"

NEED_FFMPEG=false

if command -v ffmpeg &> /dev/null; then
    # libass が有効か確認
    if ffmpeg -filters 2>&1 | grep -q "subtitles"; then
        skip "ffmpeg (libass有効)"
    else
        info "ffmpegはあるがlibassが無効。再インストールします"
        NEED_FFMPEG=true
    fi
else
    NEED_FFMPEG=true
fi

if [ "$NEED_FFMPEG" = true ]; then
    info "homebrew-ffmpeg tap版をインストールします (libass有効)"
    brew tap homebrew-ffmpeg/ffmpeg 2>/dev/null || true

    # 既存のcore版があれば削除
    if brew list ffmpeg &>/dev/null; then
        info "既存のffmpegを削除中..."
        brew uninstall ffmpeg 2>/dev/null || true
    fi

    brew install homebrew-ffmpeg/ffmpeg/ffmpeg

    # 確認
    if ffmpeg -filters 2>&1 | grep -q "subtitles"; then
        ok "ffmpeg (libass有効)"
    else
        fail "ffmpegのlibassが有効になっていません"
        ERRORS+=("ffmpegのlibass有効化に失敗")
    fi
fi

# ffprobe もチェック
if command -v ffprobe &> /dev/null; then
    ok "ffprobe"
else
    fail "ffprobeが見つかりません"
    ERRORS+=("ffprobe未検出")
fi

# =============================================================
# Step 2: whisper.cpp (whisper-cli)
# =============================================================
step 2 "whisper.cpp のインストール (Metal GPU高速処理)"

if command -v whisper-cli &> /dev/null; then
    skip "whisper-cli"
else
    info "whisper.cppをインストールします..."
    brew install whisper-cpp

    if command -v whisper-cli &> /dev/null; then
        ok "whisper-cli"
    else
        fail "whisper-cliのインストールに失敗"
        ERRORS+=("whisper-cliインストール失敗")
    fi
fi

# =============================================================
# Step 3: Whisperモデルのダウンロード
# =============================================================
step 3 "Whisperモデルのダウンロード"

MODEL_DIR="$HOME/Models/whisper"
mkdir -p "$MODEL_DIR"

# base モデル (高速用、141MB)
BASE_MODEL="$MODEL_DIR/ggml-base.bin"
if [ -f "$BASE_MODEL" ]; then
    skip "ggml-base.bin (高速用, 141MB)"
else
    info "baseモデルをダウンロード中 (141MB)..."
    WHISPER_MODELS_DIR=$(brew --prefix whisper-cpp 2>/dev/null)/share/whisper-cpp/models 2>/dev/null || true

    # Hugging Faceから直接DL
    curl -L "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin" \
         -o "$BASE_MODEL" \
         --progress-bar

    if [ -f "$BASE_MODEL" ]; then
        ok "ggml-base.bin"
    else
        fail "baseモデルのダウンロードに失敗"
        ERRORS+=("ggml-base.binダウンロード失敗")
    fi
fi

# large-v3 モデル (高精度用、2.9GB)
LARGE_MODEL="$MODEL_DIR/ggml-large-v3.bin"
if [ -f "$LARGE_MODEL" ]; then
    skip "ggml-large-v3.bin (高精度用, 2.9GB)"
else
    echo ""
    echo -e "  ${YELLOW}large-v3モデル (2.9GB) をダウンロードしますか?${NC}"
    echo "  テロップの精度が大幅に向上します (推奨)"
    echo ""
    read -p "  ダウンロードする? [Y/n]: " -n 1 -r
    echo ""

    if [[ ! $REPLY =~ ^[Nn]$ ]]; then
        info "large-v3モデルをダウンロード中 (2.9GB、数分かかります)..."
        curl -L "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3.bin" \
             -o "$LARGE_MODEL" \
             --progress-bar

        if [ -f "$LARGE_MODEL" ]; then
            ok "ggml-large-v3.bin"
        else
            fail "large-v3モデルのダウンロードに失敗"
            ERRORS+=("ggml-large-v3.binダウンロード失敗")
        fi
    else
        info "large-v3モデルのダウンロードをスキップ (baseモデルで動作します)"
    fi
fi

# =============================================================
# Step 4: openai-whisper (高精度フォールバック、オプション)
# =============================================================
step 4 "openai-whisper のセットアップ (オプション、高精度フォールバック)"

WHISPER_VENV="$HOME/venvs/whisper"

if [ -f "$WHISPER_VENV/bin/whisper" ]; then
    skip "openai-whisper (Python)"
else
    echo ""
    echo -e "  ${YELLOW}openai-whisper (Python版) をインストールしますか?${NC}"
    echo "  whisper-cliが失敗した時のフォールバックとして使用します"
    echo "  通常はwhisper-cliだけで十分です"
    echo ""
    read -p "  インストールする? [y/N]: " -n 1 -r
    echo ""

    if [[ $REPLY =~ ^[Yy]$ ]]; then
        info "Python仮想環境を作成中..."

        # Python3 チェック
        if ! command -v python3 &> /dev/null; then
            fail "python3が見つかりません。brew install python3 してください"
            ERRORS+=("python3未検出")
        else
            mkdir -p "$HOME/venvs"
            python3 -m venv "$WHISPER_VENV"
            "$WHISPER_VENV/bin/pip" install --upgrade pip
            "$WHISPER_VENV/bin/pip" install openai-whisper

            if [ -f "$WHISPER_VENV/bin/whisper" ]; then
                ok "openai-whisper"
            else
                fail "openai-whisperのインストールに失敗"
                ERRORS+=("openai-whisperインストール失敗")
            fi
        fi
    else
        info "openai-whisperのインストールをスキップ"
    fi
fi

# =============================================================
# Step 5: スキルファイルの配置
# =============================================================
step 5 "スキルファイルの配置"

SKILL_DIR="$HOME/.claude/skills/video-edit"
SKILL_FILE="$SKILL_DIR/SKILL.md"

if [ -f "$SKILL_FILE" ]; then
    skip "SKILL.md (既に配置済み)"
else
    mkdir -p "$SKILL_DIR"

    # スクリプトと同じディレクトリにSKILL.mdがあるか確認
    SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
    if [ -f "$SCRIPT_DIR/SKILL.md" ]; then
        cp "$SCRIPT_DIR/SKILL.md" "$SKILL_FILE"
        ok "SKILL.md を ~/.claude/skills/video-edit/ に配置"
    else
        fail "SKILL.mdが見つかりません。setup.shと同じフォルダにSKILL.mdを置いてください"
        ERRORS+=("SKILL.md未検出")
    fi
fi

# =============================================================
# 結果サマリー
# =============================================================
echo ""
echo "======================================================"
echo "  セットアップ完了"
echo "======================================================"
echo ""

# 環境情報
echo "インストール済みツール:"
command -v ffmpeg &>/dev/null  && echo "  ffmpeg:      $(ffmpeg -version 2>&1 | head -1 | awk '{print $3}')"
command -v ffprobe &>/dev/null && echo "  ffprobe:     OK"
command -v whisper-cli &>/dev/null && echo "  whisper-cli: $(whisper-cli --version 2>&1 | head -1 || echo 'OK')"
[ -f "$WHISPER_VENV/bin/whisper" ] && echo "  whisper(py): $WHISPER_VENV/bin/whisper"

echo ""
echo "Whisperモデル:"
[ -f "$BASE_MODEL" ]  && echo "  base:     $BASE_MODEL ($(du -h "$BASE_MODEL" | awk '{print $1}'))"
[ -f "$LARGE_MODEL" ] && echo "  large-v3: $LARGE_MODEL ($(du -h "$LARGE_MODEL" | awk '{print $1}'))"

echo ""

if [ ${#ERRORS[@]} -eq 0 ]; then
    echo -e "${GREEN}全てのセットアップが正常に完了しました${NC}"
    echo ""
    echo "使い方:"
    echo "  1. Claude Code を起動"
    echo "  2. /video-edit /path/to/動画.mp4 と入力"
    echo "  3. 自動で編集が始まります"
    echo ""
    echo "テロップの手動編集:"
    echo "  出力フォルダの transcript.srt をテキストエディタで編集後、"
    echo "  /video-edit burn /path/to/transcript.srt /path/to/cut.mp4"
    echo "  で再焼き付けできます"
else
    echo -e "${RED}以下のエラーが発生しました:${NC}"
    for err in "${ERRORS[@]}"; do
        echo "  - $err"
    done
    echo ""
    echo "上記を手動で解決してから、再度このスクリプトを実行してください"
fi

echo ""
