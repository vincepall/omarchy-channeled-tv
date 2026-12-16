# Channeled TV (`vince.channeled-tv`)

An Omarchy shell bar-widget plugin that turns your favorite sets of public YouTube channels into **24/7 shuffled TV-style streams** played in a full `mpv` window — complete with multiple customizable streams, per-stream channel & playlist-size settings, and live playback controls right in your bar.

Comes pre-loaded with **Skate TV** (6 skateboarding channels, 600 shuffled videos) so you can watch right away, customize its channels, or spin off as many new TV streams as you want (music, surf, coding talks, documentaries, etc.).

## Screenshots

### Stream Picker (Skate TV)
Click the TV icon (`󰔂`) in the bar to pick a stream, click the gear icon (`󰒓`) next to any stream to edit its YouTube channels and video count, or click **+ New Stream** to create another channel lineup:

![Channeled TV stream picker showing Skate TV](screenshots/stream-list.png)

### Live Bar Playback Controls
Once a stream starts playing in `mpv`, compact playback controls appear right next to the TV icon in your bar — **Playlist drawer (`󰍜`)**, **Previous (`󰅁`)**, **Play/Pause (`󰏤`/`󰐊`)**, and **Next (`󰅂`)**:

![Channeled TV live playback controls in the Omarchy bar](screenshots/bar-playing.png)

## Features

- **Multiple TV Streams:** Switch between as many custom streams as you like from the bar popup.
- **Per-Stream Settings (`󰒓`):** Customize each stream's name, playlist video limit (`10`–`2000`, default `600`), and YouTube sources (accepts `@handle`, channel URLs, or playlist URLs).
- **Spin Off Streams (`󰆏`):** Duplicate any existing stream into a new one to tweak its channel list, or create a fresh stream with **+ New Stream**.
- **Export & Import (`󰈇` / `󰋺`):** Select streams with checkboxes (all selected by default) and save them as a `.json` file anywhere via the native Files dialog, or import a `.json` export from any folder with interactive conflict resolution (keep both, merge channels, replace, or skip).
- **Full-Window `mpv` Playback:** Fetches video links in parallel with `yt-dlp`, deduplicates and shuffles them into a looping `.m3u` playlist, and opens a full `mpv` player window.
- **In-Bar Controls & Searchable Playlist:** Control `mpv` directly from the bar (Previous, Play/Pause, Next) or open the **Playlist drawer (`󰍜`)** to filter videos and jump straight to any video in the queue.
- **Native Theme & Live Translations:** Matches your Omarchy theme automatically and supports live language switching (`en` and `nl` included).

## Installation

> **Manual Setup Required:** Channeled TV uses `mpv` and `yt-dlp` to fetch and play YouTube streams. Neither package is included in Omarchy's default package list, so install them first in Step 1 below.

### 1. Install `mpv` and `yt-dlp`
```bash
omarchy pkg add mpv yt-dlp
```

### 2. Install and enable the plugin
```bash
omarchy plugin add https://github.com/vincepall/omarchy-channeled-tv --enable
```

### 3. Add it to your bar
```bash
omarchy bar put vince.channeled-tv --section right
```

## Updating

```bash
omarchy plugin update vince.channeled-tv
omarchy-restart-shell
```

## Removal

```bash
omarchy plugin remove vince.channeled-tv
rm -f ~/.local/state/omarchy/channeled-tv.json
```

## External Dependencies

- `mpv` (**separate install required**, not included in Omarchy's default package list) — plays the shuffled video stream in a dedicated window (Arch repositories)
- `yt-dlp` (**separate install required**, not included in Omarchy's default package list) — fetches public video links from your configured YouTube channels (Arch repositories)
- `python3` (included with Omarchy) — communicates with `mpv`'s local UNIX IPC socket for bar playback controls, handles bounded state/export file I/O, and opens the native `xdg-desktop-portal` file chooser (with `zenity` fallback)
- `omarchy-notification-send` (included with Omarchy) — notifies when a playlist is being built or streams are exported/imported

No elevated privileges are required.

## Network & Privacy

- **Zero background activity:** The plugin makes no network requests while idle; `yt-dlp` and `mpv` only contact YouTube when you explicitly click a stream to watch.
- **Local-only playlists:** No videos are downloaded, hosted, or redistributed — playlists are built locally in a private (`chmod 700`) temporary directory and deleted automatically when playback stops.
- **Safe input handling:** Only validated HTTPS YouTube channel/playlist URLs are accepted, no user input is interpolated into shell commands, and all dynamic text is rendered as plain text.
- **Local state:** Your custom streams and channel lists are saved locally in `~/.local/state/omarchy/channeled-tv.json`.

## License

Licensed under the [MIT License](LICENSE).
