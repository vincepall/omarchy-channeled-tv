#!/usr/bin/env bash
set -uo pipefail

# Usage: launch-stream.sh <session_nonce> <stream_name> <max_videos> <per_channel_limit> <name|url>...
if [ "$#" -lt 5 ]; then
  exit 2
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SESSION_NONCE="$1"
STREAM_NAME="$2"
MAX_VIDEOS="$3"
PER_CHANNEL="$4"
shift 4

if ! [[ "$SESSION_NONCE" =~ ^[A-Za-z0-9_-]{8,64}$ ]]; then
  exit 2
fi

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

# Require successful creation of a private session directory before deriving paths
BASE_DIR=""
if [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -d "$XDG_RUNTIME_DIR" ] && [ ! -L "$XDG_RUNTIME_DIR" ] && [ -w "$XDG_RUNTIME_DIR" ]; then
  BASE_DIR="$XDG_RUNTIME_DIR"
elif [ -n "${TMPDIR:-}" ] && [ -d "$TMPDIR" ] && [ ! -L "$TMPDIR" ] && [ -w "$TMPDIR" ]; then
  BASE_DIR="$TMPDIR"
elif [ -d "/tmp" ] && [ ! -L "/tmp" ] && [ -w "/tmp" ]; then
  BASE_DIR="/tmp"
else
  exit 1
fi

TMP_DIR=$(mktemp -d "${BASE_DIR}/channeled-tv.XXXXXX") || exit 1
if [ -z "$TMP_DIR" ] || [ ! -d "$TMP_DIR" ] || [ -L "$TMP_DIR" ]; then
  exit 1
fi
if ! chmod 700 "$TMP_DIR"; then
  rmdir "$TMP_DIR" 2>/dev/null || true
  exit 1
fi

PLAYLIST_FILE="${TMP_DIR}/playlist.m3u"
PLAYLIST_JSON="${TMP_DIR}/playlist.json"
IPC_SOCKET="${TMP_DIR}/mpv.sock"
MPV_PID=""
OBS_PID=""
FETCH_PIDS=()

stop_pid() {
  local pid="$1"
  [ -n "$pid" ] || return 0
  if ! kill -0 "$pid" 2>/dev/null; then
    wait "$pid" 2>/dev/null || true
    return 0
  fi
  kill -TERM "$pid" 2>/dev/null || true
  local ticks=0
  while kill -0 "$pid" 2>/dev/null && [ "$ticks" -lt 20 ]; do
    sleep 0.1
    ticks=$((ticks + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -KILL "$pid" 2>/dev/null || true
  fi
  wait "$pid" 2>/dev/null || true
}

cleanup() {
  stop_pid "$OBS_PID"
  stop_pid "$MPV_PID"
  local pid
  for pid in "${FETCH_PIDS[@]}"; do
    stop_pid "$pid"
  done
  if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ] && [ ! -L "$TMP_DIR" ]; then
    rm -rf -- "$TMP_DIR"
  fi
}
trap cleanup EXIT INT TERM

URL_REGEX='^https://(www\.|m\.)?youtube\.com/(@[A-Za-z0-9._-]{2,64}(/(videos|streams|shorts))?/?|channel/UC[A-Za-z0-9_-]{16,40}(/(videos|streams|shorts))?/?|(c|user)/[A-Za-z0-9._-]{2,64}(/(videos|streams|shorts))?/?|playlist\?list=[A-Za-z0-9_-]{8,64})$'

MAX_CHANNELS=30
MAX_WORKERS=4
PER_EXTRACTOR_TIMEOUT=20
TOTAL_FETCH_TIMEOUT=45
FETCH_DEADLINE=$((SECONDS + TOTAL_FETCH_TIMEOUT))
HAS_TIMEOUT=0
if command -v timeout >/dev/null 2>&1; then
  HAS_TIMEOUT=1
fi

count_alive_fetchers() {
  local alive=0
  local pid
  for pid in "${FETCH_PIDS[@]}"; do
    if kill -0 "$pid" 2>/dev/null; then
      alive=$((alive + 1))
    fi
  done
  printf '%s' "$alive"
}

idx=0
for spec in "$@"; do
  if [ "$idx" -ge "$MAX_CHANNELS" ] || [ "$SECONDS" -ge "$FETCH_DEADLINE" ]; then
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

  # Enforce bounded worker pool and total discovery deadline
  while [ "$(count_alive_fetchers)" -ge "$MAX_WORKERS" ] && [ "$SECONDS" -lt "$FETCH_DEADLINE" ]; do
    sleep 0.1
  done
  if [ "$SECONDS" -ge "$FETCH_DEADLINE" ]; then
    break
  fi

  if [ "$HAS_TIMEOUT" -eq 1 ]; then
    timeout --kill-after=5s "${PER_EXTRACTOR_TIMEOUT}s" \
      yt-dlp \
        --flat-playlist \
        --no-warnings \
        --socket-timeout 10 \
        --playlist-end "$PER_CHANNEL" \
        --print "#EXTINF:-1,[$name] %(title)s	%(url)s" \
        -- "$url" \
        > "${TMP_DIR}/ch_${idx}.txt" 2>/dev/null &
  else
    yt-dlp \
      --flat-playlist \
      --no-warnings \
      --socket-timeout 10 \
      --playlist-end "$PER_CHANNEL" \
      --print "#EXTINF:-1,[$name] %(title)s	%(url)s" \
      -- "$url" \
      > "${TMP_DIR}/ch_${idx}.txt" 2>/dev/null &
  fi
  FETCH_PIDS+=("$!")
  idx=$((idx + 1))
done

# Wait for remaining extractors up to the total deadline, then terminate stragglers
while [ "$(count_alive_fetchers)" -gt 0 ] && [ "$SECONDS" -lt "$FETCH_DEADLINE" ]; do
  sleep 0.1
done
for pid in "${FETCH_PIDS[@]}"; do
  stop_pid "$pid"
done
FETCH_PIDS=()

if [ "$idx" -eq 0 ]; then
  exit 12
fi

ENTRIES_FILE="${TMP_DIR}/entries.txt"
cat "${TMP_DIR}"/ch_*.txt 2>/dev/null \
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

# Emit nonce-authenticated control messages (mpv output is isolated to /dev/null)
printf 'CTL:%s:SESSION_DIR:%s\n' "$SESSION_NONCE" "$TMP_DIR"
printf 'CTL:%s:PLAYING:%s\n' "$SESSION_NONCE" "$VIDEO_COUNT"

mpv \
  --force-window=yes \
  --input-ipc-server="$IPC_SOCKET" \
  --title="Channeled TV — ${STREAM_NAME}" \
  --cache=yes \
  --cache-secs=15 \
  --demuxer-readahead-secs=15 \
  --ytdl-format="bestvideo[height<=1080][protocol^=m3u8]+bestaudio[protocol^=m3u8]/best[height<=1080][protocol^=m3u8]/bestvideo[height<=1080]+bestaudio/best[height<=1080]" \
  --loop-playlist=inf \
  --playlist="$PLAYLIST_FILE" \
  >/dev/null 2>&1 &
MPV_PID=$!

if command -v python3 >/dev/null 2>&1 && [ -f "${SCRIPT_DIR}/mpv-ctl.py" ]; then
  python3 "${SCRIPT_DIR}/mpv-ctl.py" "$IPC_SOCKET" observe "$SESSION_NONCE" 2>/dev/null &
  OBS_PID=$!
fi

wait "$MPV_PID"
