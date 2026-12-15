#!/usr/bin/env bash
set -uo pipefail

# Usage: launch-stream.sh <stream_name> <max_videos> <per_channel_limit> <name|url>...
if [ "$#" -lt 4 ]; then
  exit 2
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
STREAM_NAME="$1"
MAX_VIDEOS="$2"
PER_CHANNEL="$3"
shift 3

# Dependency checks
if ! command -v yt-dlp >/dev/null 2>&1; then
  exit 10
fi
if ! command -v mpv >/dev/null 2>&1; then
  exit 11
fi

# Validate numeric bounds
if ! [[ "$MAX_VIDEOS" =~ ^[0-9]+$ ]] || [ "$MAX_VIDEOS" -lt 10 ] || [ "$MAX_VIDEOS" -gt 2000 ]; then
  MAX_VIDEOS=600
fi
if ! [[ "$PER_CHANNEL" =~ ^[0-9]+$ ]] || [ "$PER_CHANNEL" -lt 5 ] || [ "$PER_CHANNEL" -gt 500 ]; then
  PER_CHANNEL=150
fi

# Sanitize stream title for window title
STREAM_NAME="${STREAM_NAME//[$'\r\n\t']/ }"
STREAM_NAME="${STREAM_NAME:0:48}"

TMP_DIR=$(mktemp -d "${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/channeled-tv.XXXXXX")
chmod 700 "$TMP_DIR"
PLAYLIST_FILE="$TMP_DIR/playlist.m3u"
PLAYLIST_JSON="$TMP_DIR/playlist.json"
IPC_SOCKET="$TMP_DIR/mpv.sock"
MPV_PID=""
OBS_PID=""

cleanup() {
  if [ -n "$OBS_PID" ] && kill -0 "$OBS_PID" 2>/dev/null; then
    kill "$OBS_PID" 2>/dev/null || true
    wait "$OBS_PID" 2>/dev/null || true
  fi
  if [ -n "$MPV_PID" ] && kill -0 "$MPV_PID" 2>/dev/null; then
    kill "$MPV_PID" 2>/dev/null || true
    wait "$MPV_PID" 2>/dev/null || true
  fi
  local bg_pids
  bg_pids=$(jobs -p 2>/dev/null || true)
  if [ -n "$bg_pids" ]; then
    kill $bg_pids 2>/dev/null || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT INT TERM

URL_REGEX='^https://(www\.|m\.)?youtube\.com/(@[A-Za-z0-9._-]{2,64}(/(videos|streams|shorts))?/?|channel/UC[A-Za-z0-9_-]{16,40}(/(videos|streams|shorts))?/?|(c|user)/[A-Za-z0-9._-]{2,64}(/(videos|streams|shorts))?/?|playlist\?list=[A-Za-z0-9_-]{8,64})$'

idx=0
max_channels=30
for spec in "$@"; do
  if [ "$idx" -ge "$max_channels" ]; then
    break
  fi
  name="${spec%%|*}"
  url="${spec#*|}"
  if [ "$name" = "$spec" ] || [ -z "$url" ]; then
    continue
  fi
  if ! [[ "$url" =~ $URL_REGEX ]]; then
    continue
  fi
  name="${name//[$'\r\n\t']/ }"
  name="${name:0:48}"
  yt-dlp \
    --flat-playlist \
    --no-warnings \
    --socket-timeout 10 \
    --playlist-end "$PER_CHANNEL" \
    --print "#EXTINF:-1,[$name] %(title)s	%(url)s" \
    -- "$url" \
    > "$TMP_DIR/ch_${idx}.txt" 2>/dev/null &
  idx=$((idx + 1))
done
wait

if [ "$idx" -eq 0 ]; then
  exit 12
fi

ENTRIES_FILE="$TMP_DIR/entries.txt"
cat "$TMP_DIR"/ch_*.txt 2>/dev/null \
  | grep -E $'\thttps://(www\\.|m\\.)?(youtube\\.com|youtu\\.be)/' \
  | awk -F'\t' '!seen[$2]++' \
  | shuf \
  | head -n "$MAX_VIDEOS" \
  > "$ENTRIES_FILE"

if [ ! -s "$ENTRIES_FILE" ]; then
  exit 12
fi

VIDEO_COUNT=$(wc -l < "$ENTRIES_FILE" | tr -d '[:space:]')

{
  printf '#EXTM3U\n'
  awk -F'\t' 'NF >= 2 { printf "%s\n%s\n", $1, $2 }' "$ENTRIES_FILE"
} > "$PLAYLIST_FILE"

# Export playlist titles as JSON for the bar playlist drawer
if command -v python3 >/dev/null 2>&1; then
  python3 - "$ENTRIES_FILE" "$PLAYLIST_JSON" <<'PYEOF'
import json, sys
entries_path, out_path = sys.argv[1], sys.argv[2]
items = []
with open(entries_path, "r", encoding="utf-8", errors="replace") as f:
    for i, line in enumerate(f):
        parts = line.rstrip("\n").split("\t")
        if len(parts) < 2:
            continue
        extinf = parts[0]
        title = extinf.split(",", 1)[1] if "," in extinf else extinf
        title = title.replace("\r", " ").replace("\t", " ").strip()[:140]
        items.append({"index": i, "title": title})
with open(out_path, "w", encoding="utf-8") as out:
    json.dump(items, out, ensure_ascii=False)
PYEOF
fi

printf 'STATUS:SOCKET:%s\n' "$IPC_SOCKET"
printf 'STATUS:PLAYLIST:%s\n' "$PLAYLIST_JSON"
printf 'STATUS:PLAYING:%s\n' "$VIDEO_COUNT"

mpv \
  --force-window=yes \
  --input-ipc-server="$IPC_SOCKET" \
  --title="Channeled TV — ${STREAM_NAME}" \
  --cache=yes \
  --cache-secs=15 \
  --demuxer-readahead-secs=15 \
  --ytdl-format="bestvideo[height<=1080][protocol^=m3u8]+bestaudio[protocol^=m3u8]/best[height<=1080][protocol^=m3u8]/bestvideo[height<=1080]+bestaudio/best[height<=1080]" \
  --loop-playlist=inf \
  --playlist="$PLAYLIST_FILE" &
MPV_PID=$!

if command -v python3 >/dev/null 2>&1 && [ -f "$SCRIPT_DIR/mpv-ctl.py" ]; then
  python3 "$SCRIPT_DIR/mpv-ctl.py" "$IPC_SOCKET" observe &
  OBS_PID=$!
fi

wait "$MPV_PID"
