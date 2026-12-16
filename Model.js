.pragma library

var SCHEMA_VERSION = 1
var MAX_STREAMS = 24
var MAX_CHANNELS = 30
var MIN_VIDEOS = 10
var MAX_VIDEOS = 2000
var DEFAULT_VIDEOS = 600
var MAX_NAME_LEN = 48
var MAX_CHANNEL_NAME_LEN = 48
var MAX_URL_LEN = 240
var MAX_STATE_BYTES = 131072

function toList(value) {
  if (!value || typeof value !== "object") return []
  if (Array.isArray(value)) return value
  if (typeof value.length === "number" && value.length >= 0) {
    var out = []
    for (var i = 0; i < value.length; i++) out.push(value[i])
    return out
  }
  return []
}

function sanitizeText(value, maxLen) {
  if (value === null || value === undefined) return ""
  var limit = (typeof maxLen === "number" && maxLen > 0) ? maxLen : 120
  var s = String(value)
    .replace(/[\u0000-\u001F\u007F]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
  if (s.length > limit) s = s.slice(0, limit).trim()
  return s
}

// Neutralize HTML/Qt rich-text characters before passing dynamic text to
// shared sinks whose TextFormat the plugin cannot control (tooltips, notifications).
function neutralizeMarkup(value, maxLen) {
  var s = sanitizeText(value, maxLen)
  return s
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
}

function clampVideos(value) {
  var n = parseInt(value, 10)
  if (isNaN(n)) return DEFAULT_VIDEOS
  if (n < MIN_VIDEOS) return MIN_VIDEOS
  if (n > MAX_VIDEOS) return MAX_VIDEOS
  return n
}

function perChannelLimit(maxVideos, channelCount) {
  var total = clampVideos(maxVideos)
  var count = Math.max(1, parseInt(channelCount, 10) || 1)
  // Fetch slightly above an even split so shuffle has variety even if one
  // channel has fewer uploads, while staying strictly bounded.
  var per = Math.ceil((total * 1.25) / count)
  if (per < 5) per = 5
  if (per > 500) per = 500
  return per
}

function slugId(prefix) {
  var rand = Math.floor(Math.random() * 1000000).toString(36)
  var ts = Date.now().toString(36)
  return (prefix || "stream") + "-" + ts + "-" + rand
}

function sanitizeId(value, fallbackPrefix) {
  var raw = sanitizeText(value, 64).replace(/[^a-zA-Z0-9_-]/g, "")
  return raw.length > 0 ? raw : slugId(fallbackPrefix)
}

function isValidYoutubeUrl(url) {
  if (typeof url !== "string") return false
  if (url.length === 0 || url.length > MAX_URL_LEN) return false
  if (/[\s"'`\\$;|&<>(){}\[\]]/.test(url)) return false
  var m = url.match(/^https:\/\/(?:www\.|m\.)?youtube\.com\/(.+)$/)
  if (!m) return false
  var rest = m[1]
  // Allow @handles, /channel/UC..., /c/..., /user/..., or /playlist?list=...
  if (/^@[A-Za-z0-9._-]{2,64}(?:\/(?:videos|streams|shorts))?\/?$/.test(rest)) return true
  if (/^channel\/UC[A-Za-z0-9_-]{16,40}(?:\/(?:videos|streams|shorts))?\/?$/.test(rest)) return true
  if (/^(?:c|user)\/[A-Za-z0-9._-]{2,64}(?:\/(?:videos|streams|shorts))?\/?$/.test(rest)) return true
  if (/^playlist\?list=[A-Za-z0-9_-]{8,64}$/.test(rest)) return true
  return false
}

function deriveChannelName(url) {
  var m = url.match(/^https:\/\/(?:www\.|m\.)?youtube\.com\/(@[A-Za-z0-9._-]+)/)
  if (m) return sanitizeText(m[1].slice(1), MAX_CHANNEL_NAME_LEN)
  var c = url.match(/^https:\/\/(?:www\.|m\.)?youtube\.com\/(?:c|user)\/([A-Za-z0-9._-]+)/)
  if (c) return sanitizeText(c[1], MAX_CHANNEL_NAME_LEN)
  var ch = url.match(/^https:\/\/(?:www\.|m\.)?youtube\.com\/channel\/(UC[A-Za-z0-9_-]+)/)
  if (ch) return sanitizeText(ch[1], MAX_CHANNEL_NAME_LEN)
  var pl = url.match(/[?&]list=([A-Za-z0-9_-]+)/)
  if (pl) return sanitizeText("Playlist " + pl[1].slice(0, 12), MAX_CHANNEL_NAME_LEN)
  return "Channel"
}

function normalizeChannelUrl(rawInput) {
  var s = sanitizeText(rawInput, MAX_URL_LEN)
  if (!s) return ""
  // Reject whitespace or shell metacharacters early (allow & only for query params)
  if (/[\s"'`\\$;|<>(){}\[\]]/.test(s)) return ""

  // Allow shorthand @Handle
  if (/^@[A-Za-z0-9._-]{2,64}$/.test(s)) {
    return "https://www.youtube.com/" + s + "/videos"
  }

  // Strip trailing slashes and query params except playlist?list=
  if (/^youtube\.com\//i.test(s) || /^www\.youtube\.com\//i.test(s)) {
    s = "https://" + s
  }

  if (!/^https:\/\//i.test(s)) return ""

  // Normalize host to https://www.youtube.com
  s = s.replace(/^https:\/\/(?:www\.|m\.)?youtube\.com/i, "https://www.youtube.com")

  // Playlist URL: keep only list= parameter
  var plMatch = s.match(/^https:\/\/www\.youtube\.com\/playlist\?(.*)$/)
  if (plMatch) {
    var listMatch = plMatch[1].match(/(?:^|&)list=([A-Za-z0-9_-]{8,64})(?:&|$)/)
    if (!listMatch) return ""
    var plUrl = "https://www.youtube.com/playlist?list=" + listMatch[1]
    return isValidYoutubeUrl(plUrl) ? plUrl : ""
  }

  // Strip query string / fragment for channel URLs
  s = s.split("?")[0].split("#")[0].replace(/\/+$/, "")

  // Append /videos for bare channel URLs so yt-dlp fetches uploads cleanly
  if (/^https:\/\/www\.youtube\.com\/(?:@[A-Za-z0-9._-]{2,64}|channel\/UC[A-Za-z0-9_-]{16,40}|(?:c|user)\/[A-Za-z0-9._-]{2,64})$/.test(s)) {
    s = s + "/videos"
  }

  return isValidYoutubeUrl(s) ? s : ""
}

function parseChannelInput(rawInput, optionalName) {
  var url = normalizeChannelUrl(rawInput)
  if (!url) return null
  var name = sanitizeText(optionalName, MAX_CHANNEL_NAME_LEN)
  if (!name) name = deriveChannelName(url)
  // Pipe character is reserved as delimiter in launcher specs; replace it
  name = name.replace(/\|/g, "-").trim()
  if (!name) name = "Channel"
  return {
    name: name,
    url: url
  }
}

function displayChannelHandle(url) {
  if (typeof url !== "string") return ""
  var m = url.match(/^https:\/\/(?:www\.|m\.)?youtube\.com\/(@[A-Za-z0-9._-]+)/)
  if (m) return m[1]
  var c = url.match(/^https:\/\/(?:www\.|m\.)?youtube\.com\/((?:c|user|channel)\/[A-Za-z0-9._-]+)/)
  if (c) return c[1]
  var pl = url.match(/[?&]list=([A-Za-z0-9_-]+)/)
  if (pl) return "playlist:" + pl[1]
  return sanitizeText(url, 48)
}

function defaultSkateStream() {
  return {
    id: "skate-tv",
    name: "Skate TV",
    maxVideos: DEFAULT_VIDEOS,
    channels: [
      { name: "Thrasher", url: "https://www.youtube.com/@ThrasherMag/videos" },
      { name: "TransWorld", url: "https://www.youtube.com/@TransWorldSKATEboarding/videos" },
      { name: "The Berrics", url: "https://www.youtube.com/@berrics/videos" },
      { name: "Crailtap", url: "https://www.youtube.com/@crailtap/videos" },
      { name: "Free Skate Mag", url: "https://www.youtube.com/@Freeskatemagazine/videos" },
      { name: "Jenkem", url: "https://www.youtube.com/@JenkemMag/videos" }
    ]
  }
}

function defaultState() {
  return {
    schemaVersion: SCHEMA_VERSION,
    streams: [defaultSkateStream()]
  }
}

function sanitizeChannel(raw) {
  if (!raw || typeof raw !== "object") return null
  return parseChannelInput(raw.url, raw.name)
}

function sanitizeStream(raw, fallbackIndex) {
  if (!raw || typeof raw !== "object") return null
  var name = sanitizeText(raw.name, MAX_NAME_LEN)
  if (!name) name = "Stream " + ((fallbackIndex || 0) + 1)
  var rawChannels = toList(raw.channels)
  var channels = []
  var seen = {}
  for (var i = 0; i < rawChannels.length && channels.length < MAX_CHANNELS; i++) {
    var ch = sanitizeChannel(rawChannels[i])
    if (!ch) continue
    var key = ch.url.toLowerCase()
    if (seen[key]) continue
    seen[key] = true
    channels.push(ch)
  }
  return {
    id: sanitizeId(raw.id, "stream"),
    name: name,
    maxVideos: clampVideos(raw.maxVideos),
    channels: channels
  }
}

function parseStateFile(rawText) {
  if (typeof rawText !== "string" || rawText.length === 0 || rawText.length > MAX_STATE_BYTES) {
    return defaultState()
  }
  try {
    var data = JSON.parse(rawText)
    if (!data || typeof data !== "object") return defaultState()
    var rawStreams = toList(data.streams)
    var streams = []
    var seenIds = {}
    for (var i = 0; i < rawStreams.length && streams.length < MAX_STREAMS; i++) {
      var st = sanitizeStream(rawStreams[i], i)
      if (!st) continue
      if (seenIds[st.id]) st.id = slugId("stream")
      seenIds[st.id] = true
      streams.push(st)
    }
    if (streams.length === 0) return defaultState()
    return {
      schemaVersion: SCHEMA_VERSION,
      streams: streams
    }
  } catch (e) {
    return defaultState()
  }
}

function cloneStream(stream) {
  var channels = []
  var src = stream ? toList(stream.channels) : []
  for (var i = 0; i < src.length; i++) {
    channels.push({ name: src[i].name, url: src[i].url })
  }
  return {
    id: stream ? stream.id : slugId("stream"),
    name: stream ? stream.name : "",
    maxVideos: stream ? clampVideos(stream.maxVideos) : DEFAULT_VIDEOS,
    channels: channels
  }
}

function duplicateStream(stream, copySuffix) {
  var copy = cloneStream(stream)
  copy.id = slugId("stream")
  var suffix = sanitizeText(copySuffix || "Copy", 16)
  copy.name = sanitizeText((copy.name || "Stream") + " (" + suffix + ")", MAX_NAME_LEN)
  return copy
}

function createEmptyStream(defaultName) {
  return {
    id: slugId("stream"),
    name: sanitizeText(defaultName || "New Stream", MAX_NAME_LEN),
    maxVideos: DEFAULT_VIDEOS,
    channels: []
  }
}

function generateSessionNonce() {
  var chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
  var out = ""
  for (var i = 0; i < 24; i++) {
    out += chars.charAt(Math.floor(Math.random() * chars.length))
  }
  return out
}

function isValidSessionDir(dirPath, runtimeDir, tmpDir) {
  if (typeof dirPath !== "string" || dirPath.length === 0 || dirPath.length > 256) return false
  if (/[\u0000-\u001F\u007F]/.test(dirPath)) return false
  if (dirPath.indexOf("..") !== -1 || dirPath.indexOf("//") !== -1) return false

  var allowedBases = []
  var candidates = [runtimeDir, tmpDir, "/tmp"]
  for (var i = 0; i < candidates.length; i++) {
    var b = typeof candidates[i] === "string" ? candidates[i].replace(/\/+$/, "") : ""
    if (b.length > 0 && b.charAt(0) === "/" && allowedBases.indexOf(b) === -1) {
      allowedBases.push(b)
    }
  }

  for (var j = 0; j < allowedBases.length; j++) {
    var prefix = allowedBases[j] + "/"
    if (dirPath.indexOf(prefix) === 0) {
      var leaf = dirPath.slice(prefix.length)
      if (/^channeled-tv\.[A-Za-z0-9]{6}$/.test(leaf)) {
        return true
      }
    }
  }
  return false
}

function parseControlLine(line, expectedNonce) {
  if (typeof line !== "string" || typeof expectedNonce !== "string" || expectedNonce.length < 8) {
    return null
  }
  var prefix = "CTL:" + expectedNonce + ":"
  var trimmed = line.replace(/\r$/, "")
  if (trimmed.indexOf(prefix) !== 0) return null
  var rest = trimmed.slice(prefix.length)
  var sep = rest.indexOf(":")
  if (sep <= 0) return null
  var type = rest.slice(0, sep)
  var value = rest.slice(sep + 1)
  if (type === "SESSION_DIR" || type === "PLAYING" || type === "PAUSED" || type === "POS") {
    return { type: type, value: value }
  }
  return null
}

function buildLauncherArgs(scriptPath, sessionNonce, stream) {
  if (typeof sessionNonce !== "string" || !/^[A-Za-z0-9_-]{8,64}$/.test(sessionNonce)) {
    return null
  }
  var srcChannels = stream ? toList(stream.channels) : []
  if (!stream || srcChannels.length === 0) {
    return null
  }
  var cleanName = sanitizeText(stream.name, MAX_NAME_LEN) || "Channeled TV"
  var maxVideos = clampVideos(stream.maxVideos)
  var perCh = perChannelLimit(maxVideos, srcChannels.length)
  var args = [scriptPath, sessionNonce, cleanName, String(maxVideos), String(perCh)]
  var validCount = 0
  for (var i = 0; i < srcChannels.length && validCount < MAX_CHANNELS; i++) {
    var ch = sanitizeChannel(srcChannels[i])
    if (!ch) continue
    args.push(ch.name + "|" + ch.url)
    validCount++
  }
  return validCount > 0 ? args : null
}

var MAX_PLAYLIST_BYTES = 1048576

function parsePlaylistFile(rawText) {
  if (typeof rawText !== "string" || rawText.length === 0 || rawText.length > MAX_PLAYLIST_BYTES) {
    return []
  }
  try {
    var data = JSON.parse(rawText)
    var list = toList(data)
    var out = []
    for (var i = 0; i < list.length && out.length < MAX_VIDEOS; i++) {
      var item = list[i]
      if (!item || typeof item !== "object") continue
      var idx = parseInt(item.index, 10)
      if (isNaN(idx) || idx < 0 || idx > MAX_VIDEOS) continue
      var title = sanitizeText(item.title, 140)
      if (!title) title = "Video " + (idx + 1)
      out.push({ index: idx, title: title })
    }
    return out
  } catch (e) {
    return []
  }
}

function filterPlaylist(items, query) {
  var list = toList(items)
  var q = sanitizeText(query, 64).toLowerCase()
  if (!q) return list
  var out = []
  for (var i = 0; i < list.length; i++) {
    var item = list[i]
    if (item && typeof item.title === "string" && item.title.toLowerCase().indexOf(q) !== -1) {
      out.push(item)
    }
  }
  return out
}

var EXPORT_TYPE = "channeled-tv-export"

function normalizeStreamNameKey(name) {
  return sanitizeText(name, MAX_NAME_LEN).toLowerCase()
}

function buildExportPayload(streams, selectedIds, nowIso) {
  var list = toList(streams)
  var filterMap = null
  if (selectedIds !== null && selectedIds !== undefined) {
    var ids = toList(selectedIds)
    filterMap = {}
    for (var i = 0; i < ids.length; i++) {
      filterMap[String(ids[i])] = true
    }
  }

  var exported = []
  for (var j = 0; j < list.length && exported.length < MAX_STREAMS; j++) {
    var st = list[j]
    if (!st || typeof st !== "object") continue
    if (filterMap && !filterMap[String(st.id)]) continue
    var clean = sanitizeStream(st, j)
    if (!clean) continue
    exported.push({
      name: clean.name,
      maxVideos: clean.maxVideos,
      channels: clean.channels
    })
  }

  return {
    schemaVersion: SCHEMA_VERSION,
    type: EXPORT_TYPE,
    exportedAt: (typeof nowIso === "string" && nowIso.length > 0) ? nowIso : new Date().toISOString(),
    streams: exported
  }
}

function buildExportFilename(selectedStreams, nowDate) {
  var list = toList(selectedStreams)
  if (list.length === 1 && list[0] && typeof list[0].name === "string") {
    var slug = list[0].name
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, "-")
      .replace(/^-+|-+$/g, "")
      .slice(0, 32)
    return "channeled-tv-" + (slug || "stream") + ".json"
  }
  var d = (nowDate && typeof nowDate.getFullYear === "function") ? nowDate : new Date()
  var yyyy = String(d.getFullYear())
  var mm = ("0" + (d.getMonth() + 1)).slice(-2)
  var dd = ("0" + d.getDate()).slice(-2)
  return "channeled-tv-streams-" + yyyy + "-" + mm + "-" + dd + ".json"
}

function isStreamLike(raw) {
  if (!raw || typeof raw !== "object") return false
  if (Array.isArray(raw.channels)) return true
  if (raw.channels && typeof raw.channels === "object" && typeof raw.channels.length === "number") return true
  return false
}

function parseImportPayload(rawText) {
  if (typeof rawText !== "string" || rawText.length === 0) {
    return { ok: false, error: "empty", streams: [] }
  }
  if (rawText.length > MAX_STATE_BYTES) {
    return { ok: false, error: "tooLarge", streams: [] }
  }
  var data
  try {
    data = JSON.parse(rawText)
  } catch (e) {
    return { ok: false, error: "invalid", streams: [] }
  }
  if (!data || typeof data !== "object") {
    return { ok: false, error: "invalid", streams: [] }
  }

  var rawStreams = []
  if (Array.isArray(data)) {
    rawStreams = data
  } else if (data.streams !== undefined) {
    rawStreams = toList(data.streams)
  } else if (isStreamLike(data)) {
    rawStreams = [data]
  } else {
    return { ok: false, error: "noValidStreams", streams: [] }
  }

  var streams = []
  var seenNames = {}
  for (var i = 0; i < rawStreams.length && streams.length < MAX_STREAMS; i++) {
    var candidate = rawStreams[i]
    if (!isStreamLike(candidate)) continue
    var st = sanitizeStream(candidate, i)
    if (!st) continue
    st.id = slugId("stream")
    var key = normalizeStreamNameKey(st.name)
    if (seenNames[key]) continue
    seenNames[key] = true
    streams.push(st)
  }

  if (streams.length === 0) {
    return { ok: false, error: "noValidStreams", streams: [] }
  }

  return { ok: true, error: "", streams: streams }
}

function findImportConflicts(existingStreams, importedStreams) {
  var existing = toList(existingStreams)
  var imported = toList(importedStreams)
  var existingByKey = {}
  for (var i = 0; i < existing.length; i++) {
    var ex = existing[i]
    if (!ex) continue
    var key = normalizeStreamNameKey(ex.name)
    if (key && !existingByKey[key]) existingByKey[key] = ex
  }

  var nonConflicting = []
  var conflicts = []
  for (var j = 0; j < imported.length; j++) {
    var imp = imported[j]
    if (!imp) continue
    var impKey = normalizeStreamNameKey(imp.name)
    if (impKey && existingByKey[impKey]) {
      conflicts.push({ imported: imp, existing: existingByKey[impKey] })
    } else {
      nonConflicting.push(imp)
    }
  }

  return { nonConflicting: nonConflicting, conflicts: conflicts }
}

function uniqueCopyName(baseName, usedKeys, copySuffix) {
  var suffix = sanitizeText(copySuffix || "Copy", 16) || "Copy"
  var base = sanitizeText(baseName || "Stream", MAX_NAME_LEN) || "Stream"
  var tag = " (" + suffix + ")"
  var maxBase = Math.max(1, MAX_NAME_LEN - tag.length)
  var candidate = base.slice(0, maxBase).trim() + tag
  if (!usedKeys[normalizeStreamNameKey(candidate)]) return candidate

  for (var n = 2; n <= 99; n++) {
    var numTag = " (" + suffix + " " + n + ")"
    var maxNumBase = Math.max(1, MAX_NAME_LEN - numTag.length)
    candidate = base.slice(0, maxNumBase).trim() + numTag
    if (!usedKeys[normalizeStreamNameKey(candidate)]) return candidate
  }
  return candidate
}

function mergeStreamChannels(existingStream, importedStream) {
  var merged = cloneStream(existingStream)
  var seen = {}
  for (var i = 0; i < merged.channels.length; i++) {
    seen[merged.channels[i].url.toLowerCase()] = true
  }
  var incoming = importedStream ? toList(importedStream.channels) : []
  for (var j = 0; j < incoming.length && merged.channels.length < MAX_CHANNELS; j++) {
    var ch = sanitizeChannel(incoming[j])
    if (!ch) continue
    var key = ch.url.toLowerCase()
    if (seen[key]) continue
    seen[key] = true
    merged.channels.push(ch)
  }
  return merged
}

function applyImport(existingStreams, importedStreams, resolution, copySuffix) {
  var existing = toList(existingStreams)
  var imported = toList(importedStreams)
  var next = []
  var usedKeys = {}

  for (var i = 0; i < existing.length; i++) {
    var c = cloneStream(existing[i])
    next.push(c)
    usedKeys[normalizeStreamNameKey(c.name)] = true
  }

  var added = 0
  var updated = 0
  var skipped = 0
  var capped = false

  for (var j = 0; j < imported.length; j++) {
    var imp = imported[j]
    if (!imp) continue
    var key = normalizeStreamNameKey(imp.name)
    var matchIdx = -1
    for (var k = 0; k < next.length; k++) {
      if (normalizeStreamNameKey(next[k].name) === key) {
        matchIdx = k
        break
      }
    }

    if (matchIdx === -1) {
      if (next.length >= MAX_STREAMS) {
        capped = true
        skipped++
        continue
      }
      var fresh = cloneStream(imp)
      fresh.id = slugId("stream")
      next.push(fresh)
      usedKeys[normalizeStreamNameKey(fresh.name)] = true
      added++
    } else if (resolution === "replace") {
      var replacement = cloneStream(imp)
      replacement.id = next[matchIdx].id
      next[matchIdx] = replacement
      updated++
    } else if (resolution === "merge") {
      next[matchIdx] = mergeStreamChannels(next[matchIdx], imp)
      updated++
    } else if (resolution === "copy") {
      if (next.length >= MAX_STREAMS) {
        capped = true
        skipped++
        continue
      }
      var copied = cloneStream(imp)
      copied.id = slugId("stream")
      copied.name = uniqueCopyName(imp.name, usedKeys, copySuffix)
      next.push(copied)
      usedKeys[normalizeStreamNameKey(copied.name)] = true
      added++
    } else {
      skipped++
    }
  }

  return {
    streams: next,
    added: added,
    updated: updated,
    skipped: skipped,
    capped: capped
  }
}
