#!/bin/bash
# =============================================================
#  video-edit.sh - スタンドアロン動画編集パイプライン
#  Claude Codeがなくても使える版
# =============================================================
#
#  使い方:
#    ./video-edit.sh input.mp4
#    ./video-edit.sh input.mp4 --no-silence-cut
#    ./video-edit.sh input.mp4 --lang en
#    ./video-edit.sh input.mp4 --model base
#    ./video-edit.sh burn edited.srt cut.mp4
#
#  環境変数:
#    ANTHROPIC_API_KEY  - 設定するとテロップをClaude APIで自動校正
#    WHISPER_MODEL      - whisperモデルパス (デフォルト: ~/Models/whisper/ggml-large-v3.bin)
#
# =============================================================

set -e

# --- 色定義 ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

info()    { echo -e "${BLUE}[INFO]${NC}  $1"; }
success() { echo -e "${GREEN}[OK]${NC}    $1"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $1"; }
error()   { echo -e "${RED}[ERROR]${NC} $1"; }
step()    { echo -e "\n${CYAN}========== Step $1: $2 ==========${NC}\n"; }

# --- デフォルト設定 ---
LANG_OPT="ja"
SILENCE_CUT=true
WHISPER_MODEL_SIZE="large-v3"
SILENCE_THRESHOLD="-30dB"
SILENCE_DURATION="0.5"
FONT="Hiragino Sans"
FONT_SIZE=52
FONT_COLOR="FFFFFF"
OUTLINE_COLOR="000000"
OUTLINE_WIDTH=3

# --- 引数パース ---
if [ $# -eq 0 ]; then
    echo "使い方: $0 <input.mp4> [options]"
    echo ""
    echo "オプション:"
    echo "  --lang <ja|en|auto>      言語 (デフォルト: ja)"
    echo "  --no-silence-cut         無音カットをスキップ"
    echo "  --model <base|large-v3>  Whisperモデル (デフォルト: large-v3)"
    echo "  --font-color <hex>       テロップ色 (デフォルト: FFFFFF)"
    echo "  --font-size <num>        テロップサイズ (デフォルト: 52)"
    echo "  --short                  縦型ショート動画も生成"
    echo ""
    echo "再焼き付け:"
    echo "  $0 burn <edited.srt> <cut.mp4>"
    exit 1
fi

# burn モード
if [ "$1" = "burn" ]; then
    if [ $# -lt 3 ]; then
        error "使い方: $0 burn <edited.srt> <cut.mp4>"
        exit 1
    fi
    SRT_FILE="$2"
    VIDEO_FILE="$3"
    OUTPUT_DIR="$(dirname "$VIDEO_FILE")"
    ASS_FILE="${SRT_FILE%.srt}.ass"

    info "SRT → ASS 変換中..."
    # SRT to ASS は後述の関数で処理
    GENERATE_SHORT=false
    BURN_ONLY=true
    # fallthrough して Step 6 だけ実行
fi

GENERATE_SHORT=false
BURN_ONLY=${BURN_ONLY:-false}

if [ "$BURN_ONLY" = false ]; then
    INPUT="$1"
    shift

    if [ ! -f "$INPUT" ]; then
        error "ファイルが見つかりません: $INPUT"
        exit 1
    fi

    while [ $# -gt 0 ]; do
        case "$1" in
            --lang)       LANG_OPT="$2"; shift 2 ;;
            --no-silence-cut) SILENCE_CUT=false; shift ;;
            --model)      WHISPER_MODEL_SIZE="$2"; shift 2 ;;
            --font-color) FONT_COLOR="$2"; shift 2 ;;
            --font-size)  FONT_SIZE="$2"; shift 2 ;;
            --short)      GENERATE_SHORT=true; shift ;;
            *)            warn "不明なオプション: $1"; shift ;;
        esac
    done

    # 出力ディレクトリ
    BASENAME="$(basename "$INPUT" .mp4)"
    BASENAME="$(basename "$BASENAME" .mov)"
    BASENAME="$(basename "$BASENAME" .mkv)"
    OUTPUT_DIR="$(dirname "$INPUT")/${BASENAME}_edited"
    mkdir -p "$OUTPUT_DIR"

    # モデルパス
    if [ -n "$WHISPER_MODEL" ]; then
        MODEL_PATH="$WHISPER_MODEL"
    elif [ "$WHISPER_MODEL_SIZE" = "base" ]; then
        MODEL_PATH="$HOME/Models/whisper/ggml-base.bin"
    else
        MODEL_PATH="$HOME/Models/whisper/ggml-large-v3.bin"
    fi
fi

# --- SRT → ASS 変換関数 ---
srt_to_ass() {
    local srt_file="$1"
    local ass_file="$2"
    local font_name="${3:-Hiragino Sans}"
    local font_size="${4:-52}"
    local font_color="${5:-FFFFFF}"
    local outline_color="${6:-000000}"

    cat > "$ass_file" << ASSHEADER
[Script Info]
Title: Auto Generated
ScriptType: v4.00+
PlayResX: 1920
PlayResY: 1080
WrapStyle: 0

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,${font_name},${font_size},&H00${font_color},&H000000FF,&H00${outline_color},&H80000000,1,0,0,0,100,100,0,0,1,${OUTLINE_WIDTH},1,2,30,30,40,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
ASSHEADER

    # SRT → ASS イベント変換
    local state="index"
    local start_time="" end_time="" text=""

    while IFS= read -r line || [ -n "$line" ]; do
        line="$(echo "$line" | tr -d '\r')"

        case "$state" in
            index)
                if [[ "$line" =~ ^[0-9]+$ ]]; then
                    state="time"
                fi
                ;;
            time)
                if [[ "$line" =~ ([0-9]{2}):([0-9]{2}):([0-9]{2}),([0-9]{3})\ --\>\ ([0-9]{2}):([0-9]{2}):([0-9]{2}),([0-9]{3}) ]]; then
                    start_time="${BASH_REMATCH[1]}:${BASH_REMATCH[2]}:${BASH_REMATCH[3]}.${BASH_REMATCH[4]:0:2}"
                    end_time="${BASH_REMATCH[5]}:${BASH_REMATCH[6]}:${BASH_REMATCH[7]}.${BASH_REMATCH[8]:0:2}"
                    state="text"
                    text=""
                fi
                ;;
            text)
                if [ -z "$line" ]; then
                    # 空行 = エントリ終了
                    if [ -n "$text" ]; then
                        # 改行を \N に変換
                        local ass_text="${text//$'\n'/\\N}"
                        echo "Dialogue: 0,${start_time},${end_time},Default,,0,0,0,,${ass_text}" >> "$ass_file"
                    fi
                    state="index"
                else
                    if [ -n "$text" ]; then
                        text="${text}\n${line}"
                    else
                        text="$line"
                    fi
                fi
                ;;
        esac
    done < "$srt_file"

    # 最後のエントリ（ファイル末尾に空行がない場合）
    if [ -n "$text" ] && [ "$state" = "text" ]; then
        local ass_text="${text//$'\n'/\\N}"
        echo "Dialogue: 0,${start_time},${end_time},Default,,0,0,0,,${ass_text}" >> "$ass_file"
    fi
}

# --- Claude API でテロップ校正 ---
llm_correct_srt() {
    local srt_file="$1"
    local output_file="$2"

    if [ -z "$ANTHROPIC_API_KEY" ]; then
        warn "ANTHROPIC_API_KEY が未設定のため、LLM校正をスキップします"
        warn "テロップを手動で編集してください: $srt_file"
        cp "$srt_file" "$output_file"
        return
    fi

    info "Claude API でテロップを校正中..."

    local srt_content
    srt_content="$(cat "$srt_file")"

    local prompt="以下のSRT字幕ファイルを校正してください。修正ルール:
- フィラー（えー、あのー、まー）を除去
- 固有名詞の表記を統一（例: ai→AI, nisa→NISA）
- 途切れた文を結合
- 不自然な句読点を修正
- 短い相づち（うん、はい）を適切に処理
- タイムコードは変更しない
- SRT形式のまま出力（説明文は不要、SRTのみ出力）

$srt_content"

    # Claude API を curl で叩く
    local response
    response=$(curl -s https://api.anthropic.com/v1/messages \
        -H "content-type: application/json" \
        -H "x-api-key: $ANTHROPIC_API_KEY" \
        -H "anthropic-version: 2023-06-01" \
        -d "$(jq -n \
            --arg prompt "$prompt" \
            '{
                model: "claude-sonnet-4-20250514",
                max_tokens: 8192,
                messages: [{role: "user", content: $prompt}]
            }')")

    # レスポンスからテキスト抽出
    local corrected
    corrected=$(echo "$response" | jq -r '.content[0].text // empty')

    if [ -n "$corrected" ]; then
        echo "$corrected" > "$output_file"
        success "LLM校正完了"
    else
        warn "LLM校正に失敗。元のSRTを使用します"
        local err_msg
        err_msg=$(echo "$response" | jq -r '.error.message // "不明なエラー"')
        warn "エラー: $err_msg"
        cp "$srt_file" "$output_file"
    fi
}

# =============================================================
# burn モード: SRT再焼き付けのみ
# =============================================================
if [ "$BURN_ONLY" = true ]; then
    step "B" "テロップ再焼き付け"

    ASS_FILE="${SRT_FILE%.srt}.ass"
    srt_to_ass "$SRT_FILE" "$ASS_FILE" "$FONT" "$FONT_SIZE" "$FONT_COLOR" "$OUTLINE_COLOR"
    success "ASS生成: $ASS_FILE"

    FINAL_OUTPUT="${VIDEO_FILE%.mp4}_reburned.mp4"
    info "テロップ焼き付け中..."
    ffmpeg -y -i "$VIDEO_FILE" \
        -vf "ass=$ASS_FILE" \
        -c:v libx264 -preset fast -crf 23 \
        -c:a copy \
        "$FINAL_OUTPUT" 2>/dev/null

    success "完成: $FINAL_OUTPUT"
    exit 0
fi

# =============================================================
# フルパイプライン
# =============================================================

echo ""
echo -e "${CYAN}=====================================================${NC}"
echo -e "${CYAN}  video-edit: 動画自動編集パイプライン${NC}"
echo -e "${CYAN}=====================================================${NC}"
echo ""
info "入力:     $INPUT"
info "出力先:   $OUTPUT_DIR"
info "言語:     $LANG_OPT"
info "モデル:   $WHISPER_MODEL_SIZE"
info "無音カット: $([ "$SILENCE_CUT" = true ] && echo "ON" || echo "OFF")"
info "LLM校正: $([ -n "$ANTHROPIC_API_KEY" ] && echo "ON (Claude API)" || echo "OFF")"
echo ""

# --- Step 1: 素材分析 ---
step 1 "素材分析"

ffprobe -v quiet -print_format json -show_format -show_streams "$INPUT" > "$OUTPUT_DIR/metadata.json"

DURATION=$(jq -r '.format.duration' "$OUTPUT_DIR/metadata.json")
RESOLUTION=$(jq -r '.streams[] | select(.codec_type=="video") | "\(.width)x\(.height)"' "$OUTPUT_DIR/metadata.json" | head -1)

success "解像度: $RESOLUTION / 長さ: ${DURATION}秒"

# --- Step 2: 音声抽出 ---
step 2 "音声抽出"

AUDIO_FILE="$OUTPUT_DIR/audio.wav"
ffmpeg -y -i "$INPUT" -vn -acodec pcm_s16le -ar 16000 -ac 1 "$AUDIO_FILE" 2>/dev/null
success "音声抽出完了: $AUDIO_FILE"

# --- Step 3: 文字起こし ---
step 3 "文字起こし (Whisper $WHISPER_MODEL_SIZE)"

RAW_SRT="$OUTPUT_DIR/transcript_raw"

if ! [ -f "$MODEL_PATH" ]; then
    error "Whisperモデルが見つかりません: $MODEL_PATH"
    error "setup.sh を実行してモデルをダウンロードしてください"
    exit 1
fi

WHISPER_START=$(date +%s)

if command -v whisper-cli &> /dev/null; then
    info "whisper-cli (Metal GPU) で処理中..."
    whisper-cli -m "$MODEL_PATH" -l "$LANG_OPT" -osrt -of "$RAW_SRT" "$AUDIO_FILE" 2>/dev/null
else
    error "whisper-cliが見つかりません。setup.sh を実行してください"
    exit 1
fi

WHISPER_END=$(date +%s)
WHISPER_TIME=$((WHISPER_END - WHISPER_START))

if [ -f "${RAW_SRT}.srt" ]; then
    success "書き起こし完了 (${WHISPER_TIME}秒)"
else
    error "書き起こしに失敗しました"
    exit 1
fi

# --- Step 4: LLM校正 ---
step 4 "テロップ校正"

CORRECTED_SRT="$OUTPUT_DIR/transcript.srt"
llm_correct_srt "${RAW_SRT}.srt" "$CORRECTED_SRT"

# テロップ確認プロンプト
echo ""
echo -e "${YELLOW}=================================================${NC}"
echo -e "${YELLOW}  テロップを確認してください${NC}"
echo -e "${YELLOW}=================================================${NC}"
echo ""
echo "  ファイル: $CORRECTED_SRT"
echo ""
echo "  テキストエディタで開いて修正できます:"
echo "    open $CORRECTED_SRT"
echo "    code $CORRECTED_SRT"
echo "    nano $CORRECTED_SRT"
echo ""
read -p "  編集が完了したらEnterを押してください (スキップ: s): " -r
echo ""

if [[ "$REPLY" =~ ^[Ss]$ ]]; then
    info "テロップ確認をスキップ"
fi

# --- Step 5: 無音カット ---
if [ "$SILENCE_CUT" = true ]; then
    step 5 "無音カット"

    CUT_VIDEO="$OUTPUT_DIR/cut.mp4"

    info "無音区間を検出中..."
    SILENCE_LOG="$OUTPUT_DIR/silence.log"
    ffmpeg -i "$INPUT" -af "silencedetect=noise=$SILENCE_THRESHOLD:d=$SILENCE_DURATION" -f null - 2>&1 | grep "silencedetect" > "$SILENCE_LOG"

    # 無音区間から発話区間を算出
    SPEECH_SEGMENTS=""
    PREV_END="0"

    while IFS= read -r line; do
        if [[ "$line" =~ silence_start:\ ([0-9.]+) ]]; then
            SILENCE_START="${BASH_REMATCH[1]}"
            if (( $(echo "$SILENCE_START > $PREV_END + 0.1" | bc -l) )); then
                if [ -n "$SPEECH_SEGMENTS" ]; then
                    SPEECH_SEGMENTS="${SPEECH_SEGMENTS}+"
                fi
                SPEECH_SEGMENTS="${SPEECH_SEGMENTS}between(t\\,${PREV_END}\\,${SILENCE_START})"
            fi
        fi
        if [[ "$line" =~ silence_end:\ ([0-9.]+) ]]; then
            PREV_END="${BASH_REMATCH[1]}"
        fi
    done < "$SILENCE_LOG"

    # 最後の発話区間（最後の無音終了〜動画終了）
    if [ -n "$SPEECH_SEGMENTS" ]; then
        SPEECH_SEGMENTS="${SPEECH_SEGMENTS}+between(t\\,${PREV_END}\\,${DURATION})"
    else
        SPEECH_SEGMENTS="between(t\\,${PREV_END}\\,${DURATION})"
    fi

    SEGMENT_COUNT=$(echo "$SPEECH_SEGMENTS" | grep -o "between" | wc -l | tr -d ' ')
    info "発話区間: ${SEGMENT_COUNT}セグメント"

    info "再エンコード中 (select/aselectフィルタ)..."
    ffmpeg -y -i "$INPUT" \
        -vf "select='${SPEECH_SEGMENTS}',setpts=N/FRAME_RATE/TB" \
        -af "aselect='${SPEECH_SEGMENTS}',asetpts=N/SR/TB" \
        -c:v libx264 -preset fast -crf 23 \
        -c:a aac -b:a 128k \
        "$CUT_VIDEO" 2>/dev/null

    CUT_DURATION=$(ffprobe -v quiet -show_entries format=duration -of csv=p=0 "$CUT_VIDEO")
    SAVED=$(echo "$DURATION - $CUT_DURATION" | bc)
    success "無音カット完了: ${DURATION}秒 → ${CUT_DURATION}秒 (${SAVED}秒削減)"
else
    CUT_VIDEO="$INPUT"
    info "無音カットをスキップ"
fi

# --- Step 6: テロップ焼き付け ---
step 6 "テロップ焼き付け"

ASS_FILE="$OUTPUT_DIR/transcript.ass"
srt_to_ass "$CORRECTED_SRT" "$ASS_FILE" "$FONT" "$FONT_SIZE" "$FONT_COLOR" "$OUTLINE_COLOR"
success "ASS生成完了"

FINAL_LONG="$OUTPUT_DIR/final_long.mp4"
info "テロップ焼き付け中..."
ffmpeg -y -i "$CUT_VIDEO" \
    -vf "ass=$ASS_FILE" \
    -c:v libx264 -preset fast -crf 23 \
    -c:a copy \
    "$FINAL_LONG" 2>/dev/null

success "完成: $FINAL_LONG"

# --- Step 7: ショート動画 (オプション) ---
if [ "$GENERATE_SHORT" = true ]; then
    step 7 "ショート動画変換 (9:16)"

    FINAL_SHORT="$OUTPUT_DIR/final_short.mp4"
    ffmpeg -y -i "$FINAL_LONG" \
        -vf "crop=ih*9/16:ih,scale=1080:1920" \
        -c:v libx264 -preset fast -crf 23 \
        -c:a copy \
        -t 60 \
        "$FINAL_SHORT" 2>/dev/null

    success "ショート動画: $FINAL_SHORT"
fi

# --- 完了 ---
echo ""
echo -e "${GREEN}=====================================================${NC}"
echo -e "${GREEN}  完了${NC}"
echo -e "${GREEN}=====================================================${NC}"
echo ""
echo "出力ファイル:"
echo "  $OUTPUT_DIR/"
ls -lh "$OUTPUT_DIR/" | grep -v "^total" | awk '{print "    " $NF " (" $5 ")"}'
echo ""
echo "テロップを修正したい場合:"
echo "  1. $CORRECTED_SRT をテキストエディタで編集"
echo "  2. $0 burn $CORRECTED_SRT $CUT_VIDEO"
echo ""
