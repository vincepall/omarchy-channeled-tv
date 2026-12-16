import assert from "node:assert/strict"
import fs from "node:fs"
import vm from "node:vm"
import path from "node:path"
import { fileURLToPath } from "node:url"

const __dirname = path.dirname(fileURLToPath(import.meta.url))
const modelPath = path.join(__dirname, "..", "Model.js")
const rawSource = fs.readFileSync(modelPath, "utf8").replace(/^\.pragma library\s*/, "")

const context = vm.createContext({ Math, Date, parseInt, isNaN, Array, Object, String, JSON })
vm.runInContext(rawSource, context)

// 1. Markup neutralization for shared sinks (tooltips / notifications)
assert.equal(
  context.neutralizeMarkup('<img src="https://example.invalid/tracker"> Skate & TV', 120),
  "&lt;img src=\"https://example.invalid/tracker\"&gt; Skate &amp; TV"
)
assert.equal(
  context.neutralizeMarkup("Line1\n\t<b>Bold</b>", 120),
  "Line1 &lt;b&gt;Bold&lt;/b&gt;"
)

// 2. YouTube channel input normalization & allowlisting
const handleParsed = context.parseChannelInput("@ThrasherMag", "")
assert.equal(handleParsed.name, "ThrasherMag")
assert.equal(handleParsed.url, "https://www.youtube.com/@ThrasherMag/videos")

const bareUrlParsed = context.parseChannelInput("https://youtube.com/@theberrics/", "The Berrics")
assert.equal(bareUrlParsed.name, "The Berrics")
assert.equal(bareUrlParsed.url, "https://www.youtube.com/@theberrics/videos")

const playlistParsed = context.parseChannelInput("https://www.youtube.com/playlist?list=PL1234567890abcdef&si=trackme", "")
assert.equal(playlistParsed.url, "https://www.youtube.com/playlist?list=PL1234567890abcdef")

// 3. Reject non-YouTube, non-HTTPS, and shell-injection payloads
const badInputs = [
  "http://www.youtube.com/@ThrasherMag",
  "https://evil.example/@ThrasherMag",
  "https://www.youtube.com/@ThrasherMag;rm -rf /",
  "https://www.youtube.com/@ThrasherMag$(whoami)",
  "https://www.youtube.com/@ThrasherMag`id`",
  "https://www.youtube.com/@ThrasherMag | cat /etc/passwd",
  "javascript:alert(1)",
  "file:///etc/passwd",
  ""
]
for (const bad of badInputs) {
  assert.equal(context.parseChannelInput(bad, ""), null, `Should reject: ${bad}`)
}

// 4. Playlist count clamping and per-channel limits
assert.equal(context.clampVideos(600), 600)
assert.equal(context.clampVideos(2), 10)
assert.equal(context.clampVideos(99999), 2000)
assert.equal(context.clampVideos("not-a-number"), 600)
assert.equal(context.perChannelLimit(600, 6), 125)
assert.equal(context.perChannelLimit(2000, 1), 500)

// 5. State file parsing sanitizes bad entries and bounds collections
const corruptedState = JSON.stringify({
  streams: [
    {
      id: "bad id;rm -rf",
      name: "<b>Skate</b> TV",
      maxVideos: 50000,
      channels: [
        { name: "Good|Pipe", url: "@ThrasherMag" },
        { name: "Duplicate", url: "https://www.youtube.com/@ThrasherMag/videos" },
        { name: "Evil", url: "https://evil.example/videos" }
      ]
    }
  ]
})
const parsedState = context.parseStateFile(corruptedState)
assert.equal(parsedState.streams.length, 1)
assert.equal(parsedState.streams[0].id, "badidrm-rf")
assert.equal(parsedState.streams[0].maxVideos, 2000)
assert.equal(parsedState.streams[0].channels.length, 1)
assert.equal(parsedState.streams[0].channels[0].name, "Good-Pipe")
assert.equal(parsedState.streams[0].channels[0].url, "https://www.youtube.com/@ThrasherMag/videos")

// 6. Stream duplication (spin-off)
const original = context.defaultSkateStream()
const copy = context.duplicateStream(original, "Copy")
assert.notEqual(copy.id, original.id)
assert.equal(copy.name, "Skate TV (Copy)")
assert.equal(copy.channels.length, original.channels.length)

// 7. Launcher args builder (including Qt QVariantList-like array objects)
const nonce = context.generateSessionNonce()
assert.match(nonce, /^[A-Za-z0-9]{24}$/)
const args = context.buildLauncherArgs("/tmp/launch-stream.sh", nonce, original)
assert.ok(Array.isArray(args))
assert.equal(args[0], "/tmp/launch-stream.sh")
assert.equal(args[1], nonce)
assert.equal(args[2], "Skate TV")
assert.equal(args[3], "600")
assert.equal(args.length, 5 + original.channels.length)

const qtLikeStream = {
  id: "skate-tv",
  name: "Skate TV",
  maxVideos: 600,
  channels: { 0: original.channels[0], 1: original.channels[1], length: 2 }
}
assert.equal(Array.isArray(qtLikeStream.channels), false)
assert.equal(context.toList(qtLikeStream.channels).length, 2)
const qtArgs = context.buildLauncherArgs("/tmp/launch-stream.sh", nonce, qtLikeStream)
assert.ok(Array.isArray(qtArgs))
assert.equal(qtArgs.length, 7)

// 8. Control-stream nonce isolation & session dir validation
const ctlMsg = context.parseControlLine(`CTL:${nonce}:SESSION_DIR:/run/user/1000/channeled-tv.Ab12Cd`, nonce)
assert.equal(ctlMsg.type, "SESSION_DIR")
assert.equal(ctlMsg.value, "/run/user/1000/channeled-tv.Ab12Cd")
assert.equal(context.parseControlLine("STATUS:SOCKET:/tmp/evil.sock", nonce), null)
assert.equal(context.parseControlLine(`CTL:wrongnonce123:PLAYING:10`, nonce), null)
assert.equal(context.parseControlLine(`CTL:${nonce}:EXEC:evil`, nonce), null)

assert.equal(context.isValidSessionDir("/run/user/1000/channeled-tv.Ab12Cd", "/run/user/1000", "/tmp"), true)
assert.equal(context.isValidSessionDir("/tmp/channeled-tv.XyZ987", "/run/user/1000", "/tmp"), true)
assert.equal(context.isValidSessionDir("/etc/channeled-tv.Ab12Cd", "/run/user/1000", "/tmp"), false)
assert.equal(context.isValidSessionDir("/run/user/1000/../tmp/channeled-tv.Ab12Cd", "/run/user/1000", "/tmp"), false)
assert.equal(context.isValidSessionDir("/run/user/1000/channeled-tv.Ab12Cd/sub", "/run/user/1000", "/tmp"), false)

// 9. Playlist parsing & filtering
const rawPl = JSON.stringify([
  { index: 0, title: "[Thrasher] <b>Rough Cut</b>\tPart 1" },
  { index: 1, title: "[Jenkem] Street Session" },
  { index: -5, title: "Invalid negative index" }
])
const parsedPl = context.parsePlaylistFile(rawPl)
assert.equal(parsedPl.length, 2)
assert.equal(parsedPl[0].title, "[Thrasher] <b>Rough Cut</b> Part 1")
assert.equal(context.filterPlaylist(parsedPl, "jenkem").length, 1)
assert.equal(context.filterPlaylist(parsedPl, "").length, 2)

// 10. Export payload & filename generation
const skateStream = context.defaultSkateStream()
const surfStream = {
  id: "surf-tv",
  name: "Surf TV",
  maxVideos: 300,
  channels: [{ name: "WSL", url: "https://www.youtube.com/@wsl/videos" }]
}
const exportedOne = context.buildExportPayload([skateStream, surfStream], ["surf-tv"], "2026-12-16T12:00:00.000Z")
assert.equal(exportedOne.type, "channeled-tv-export")
assert.equal(exportedOne.streams.length, 1)
assert.equal(exportedOne.streams[0].name, "Surf TV")
assert.equal(exportedOne.streams[0].id, undefined)
assert.equal(context.buildExportFilename([surfStream]), "channeled-tv-surf-tv.json")
assert.equal(context.buildExportFilename([skateStream, surfStream], new Date(2026, 11, 16)), "channeled-tv-streams-2026-12-16.json")

// 11. Import parsing & validation (rejects non-stream JSON and malicious URLs)
assert.equal(context.parseImportPayload("").error, "empty")
assert.equal(context.parseImportPayload("{not json").error, "invalid")
assert.equal(context.parseImportPayload(JSON.stringify({ hello: "world" })).error, "noValidStreams")
assert.equal(context.parseImportPayload("x".repeat(context.MAX_STATE_BYTES + 10)).error, "tooLarge")

const importPayload = JSON.stringify({
  schemaVersion: 1,
  type: "channeled-tv-export",
  streams: [
    {
      name: "Skate TV",
      maxVideos: 800,
      channels: [
        { name: "Thrasher", url: "https://www.youtube.com/@ThrasherMag/videos" },
        { name: "Nine Club", url: "@TheNineClub" },
        { name: "Bad", url: "https://evil.example/@bad" }
      ]
    },
    {
      name: "Coding Talks",
      maxVideos: 250,
      channels: [{ name: "Fireship", url: "@Fireship" }]
    }
  ]
})
const parsedImport = context.parseImportPayload(importPayload)
assert.equal(parsedImport.ok, true)
assert.equal(parsedImport.streams.length, 2)
assert.equal(parsedImport.streams[0].channels.length, 2) // evil URL dropped
assert.equal(parsedImport.streams[1].channels[0].url, "https://www.youtube.com/@Fireship/videos")

// 12. Conflict detection & all 4 resolution strategies
const conflictCheck = context.findImportConflicts([skateStream], parsedImport.streams)
assert.equal(conflictCheck.conflicts.length, 1)
assert.equal(conflictCheck.conflicts[0].imported.name, "Skate TV")
assert.equal(conflictCheck.nonConflicting.length, 1)

const resCopy = context.applyImport([skateStream], parsedImport.streams, "copy", "Copy")
assert.equal(resCopy.streams.length, 3)
assert.equal(resCopy.added, 2)
assert.equal(resCopy.streams[1].name, "Skate TV (Copy)")
assert.equal(resCopy.streams[2].name, "Coding Talks")

const resMerge = context.applyImport([skateStream], parsedImport.streams, "merge", "Copy")
assert.equal(resMerge.streams.length, 2)
assert.equal(resMerge.updated, 1)
assert.equal(resMerge.added, 1)
assert.equal(resMerge.streams[0].id, "skate-tv")
assert.equal(resMerge.streams[0].channels.length, skateStream.channels.length + 1) // Thrasher deduped, Nine Club added

const resReplace = context.applyImport([skateStream], parsedImport.streams, "replace", "Copy")
assert.equal(resReplace.streams.length, 2)
assert.equal(resReplace.updated, 1)
assert.equal(resReplace.streams[0].id, "skate-tv")
assert.equal(resReplace.streams[0].maxVideos, 800)
assert.equal(resReplace.streams[0].channels.length, 2)

const resSkip = context.applyImport([skateStream], parsedImport.streams, "skip", "Copy")
assert.equal(resSkip.streams.length, 2)
assert.equal(resSkip.skipped, 1)
assert.equal(resSkip.added, 1)
assert.equal(resSkip.streams[0].channels.length, skateStream.channels.length)

console.log("All Channeled TV model & safety tests passed.")
