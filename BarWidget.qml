import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

BarWidget {
  id: root
  moduleName: "vince.channeled-tv"
  implicitWidth: barRow.implicitWidth
  implicitHeight: barRow.implicitHeight

  // Optional preview state for `omarchy agent look plugin --set previewMode=...`
  // Values: "" (live), "open", "playing", "playlist", "editor"
  property string previewMode: ""

  // KeyboardPanel / Bar.findPanelWidget contract
  property bool opened: previewMode !== ""
  property bool popoutSwitchClosing: false

  // Persisted configuration (never named `state` — collides with Item.state)
  property var pluginConfig: Model.defaultState()
  property bool configLoaded: false

  // Runtime playback state
  property string activeStreamId: (previewMode === "playing" || previewMode === "playlist") ? "skate-tv" : ""
  property string activeStreamName: (previewMode === "playing" || previewMode === "playlist") ? "Skate TV" : ""
  property bool fetchingPlaylist: false
  property bool playingStream: previewMode === "playing" || previewMode === "playlist"
  property bool isPaused: false
  property int playingVideoCount: (previewMode === "playing" || previewMode === "playlist") ? 600 : 0
  property int currentVideoIndex: (previewMode === "playing" || previewMode === "playlist") ? 0 : -1
  property string sessionNonce: ""
  property string sessionDir: ""
  readonly property string ipcSocketPath: sessionDir !== "" ? (sessionDir + "/mpv.sock") : ""
  readonly property string playlistFilePath: sessionDir !== "" ? (sessionDir + "/playlist.json") : ""
  property var playlistItems: previewMode === "playlist" ? [
    { index: 0, title: "[Thrasher] Preview Skate Part 1" },
    { index: 1, title: "[Crailtap] Preview Skate Part 2" },
    { index: 2, title: "[Jenkem] Preview Skate Part 3" }
  ] : []
  property string playlistQuery: ""
  property string errorMessage: ""
  property bool hasMpv: true
  property bool hasYtdlp: true

  // Sub-view state inside the panel
  property bool editorOpen: previewMode === "editor"
  property bool playlistOpen: previewMode === "playlist"
  property bool editorIsNew: false
  property var editorDraft: previewMode === "editor" ? Model.cloneStream(Model.defaultSkateStream()) : null
  property string channelInputError: ""

  readonly property string statePath: Quickshell.env("HOME") + "/.local/state/omarchy/channeled-tv.json"
  readonly property string runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || ""
  readonly property string tmpDir: Quickshell.env("TMPDIR") || "/tmp"
  readonly property string launcherScript: Qt.resolvedUrl("scripts/launch-stream.sh").toString().replace(/^file:\/\//, "")
  readonly property string mpvCtlScript: Qt.resolvedUrl("scripts/mpv-ctl.py").toString().replace(/^file:\/\//, "")
  readonly property string stateIoScript: Qt.resolvedUrl("scripts/state-io.py").toString().replace(/^file:\/\//, "")
  readonly property var streams: Model.toList(pluginConfig && pluginConfig.streams)
  readonly property var filteredPlaylist: Model.filterPlaylist(playlistItems, playlistQuery)
  readonly property bool streamBusy: fetchingPlaylist || playingStream
  readonly property bool depsMissing: !hasMpv || !hasYtdlp

  readonly property string barTooltip: {
    if (fetchingPlaylist && activeStreamName) {
      return Model.neutralizeMarkup(
        strings.t("bar.tooltipFetching").arg(activeStreamName),
        120
      )
    }
    if (playingStream && activeStreamName) {
      return Model.neutralizeMarkup(
        strings.t("bar.tooltipPlaying").arg(activeStreamName),
        120
      )
    }
    return Model.neutralizeMarkup(strings.t("bar.tooltipIdle"), 120)
  }

  function open() {
    popoutSwitchClosing = false
    opened = true
    if (previewMode === "") checkDeps()
  }

  function close() {
    popoutSwitchClosing = false
    opened = false
    editorOpen = false
    playlistOpen = false
    channelInputError = ""
  }

  function closeForPopoutSwitch() {
    popoutSwitchClosing = true
    opened = false
    editorOpen = false
    playlistOpen = false
    channelInputError = ""
  }

  function toggleStreamsPanel() {
    if (opened && !playlistOpen) {
      close()
    } else {
      playlistOpen = false
      editorOpen = false
      channelInputError = ""
      open()
    }
  }

  function togglePlaylistPanel() {
    if (opened && playlistOpen) {
      close()
    } else {
      editorOpen = false
      playlistOpen = true
      playlistQuery = ""
      playlistSearchField.text = ""
      open()
      Qt.callLater(scrollPlaylistToCurrent)
    }
  }

  function scrollPlaylistToCurrent() {
    if (!playlistOpen || currentVideoIndex < 0 || playlistQuery !== "") return
    if (currentVideoIndex < playlistView.count) {
      playlistView.positionViewAtIndex(currentVideoIndex, ListView.Center)
    }
  }

  function toggle() {
    toggleStreamsPanel()
  }

  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root, direction)
    return false
  }

  function checkDeps() {
    if (depsProc.running) return
    depsProc.running = true
  }

  function mpvControl(action, argValue) {
    if (!root.ipcSocketPath || !root.playingStream) return
    var cmd = ["python3", root.mpvCtlScript, root.ipcSocketPath, action]
    if (argValue !== undefined && argValue !== null) {
      cmd.push(String(argValue))
    }
    ctlProc.running = false
    ctlProc.command = cmd
    ctlProc.running = true
  }

  Component.onCompleted: {
    if (previewMode === "") {
      loadStateBounded()
    }
  }

  function loadStateBounded() {
    stateReadProc.running = false
    stateReadProc.command = [
      "python3", root.stateIoScript, "read", root.statePath, String(Model.MAX_STATE_BYTES)
    ]
    stateReadProc.running = true
  }

  function loadPlaylistBounded() {
    if (!root.sessionDir || !root.playlistFilePath) return
    playlistReadProc.running = false
    playlistReadProc.command = [
      "python3", root.stateIoScript, "read", root.playlistFilePath,
      String(Model.MAX_PLAYLIST_BYTES), root.sessionDir
    ]
    playlistReadProc.running = true
  }

  function saveStreams(nextStreams) {
    var payloadObj = {
      schemaVersion: Model.SCHEMA_VERSION,
      streams: nextStreams
    }
    root.pluginConfig = payloadObj
    var jsonText = JSON.stringify(payloadObj, null, 2) + "\n"
    saveProc.running = false
    saveProc.command = [
      "python3", root.stateIoScript, "write", root.statePath,
      String(Model.MAX_STATE_BYTES), jsonText
    ]
    saveProc.running = true
  }

  function sendNotification(titleText, bodyText) {
    var safeTitle = Model.neutralizeMarkup(titleText, 64)
    var safeBody = Model.neutralizeMarkup(bodyText, 160)
    notifyProc.running = false
    notifyProc.command = ["omarchy-notification-send", safeTitle, safeBody]
    notifyProc.running = true
  }

  function streamMetaText(stream) {
    var chCount = stream ? Model.toList(stream.channels).length : 0
    if (chCount === 0) return strings.t("stream.emptyChannels")
    var chPart = strings.tn("stream.channels", chCount).arg(Commons.I18n.formatNumber(chCount))
    var vidCount = Model.clampVideos(stream.maxVideos)
    var vidPart = strings.tn("stream.videos", vidCount).arg(Commons.I18n.formatNumber(vidCount))
    return strings.t("stream.meta").arg(chPart).arg(vidPart)
  }

  function resetPlaybackState() {
    root.fetchingPlaylist = false
    root.playingStream = false
    root.isPaused = false
    root.activeStreamId = ""
    root.activeStreamName = ""
    root.playingVideoCount = 0
    root.currentVideoIndex = -1
    root.sessionNonce = ""
    root.sessionDir = ""
    root.playlistItems = []
    root.playlistQuery = ""
    if (root.playlistOpen) root.playlistOpen = false
  }

  function stopStream() {
    if (streamProc.running) {
      streamProc.userStopped = true
      streamProc.running = false
    }
    root.resetPlaybackState()
  }

  function startStream(stream) {
    if (!stream) return
    root.errorMessage = ""

    if (root.depsMissing) {
      root.errorMessage = root.missingDepsMessage()
      return
    }

    var nonce = Model.generateSessionNonce()
    var args = Model.buildLauncherArgs(root.launcherScript, nonce, stream)
    if (!args) {
      root.errorMessage = strings.t("error.noChannelsToPlay").arg(Model.sanitizeText(stream.name, 48))
      return
    }

    if (streamProc.running) {
      streamProc.userStopped = true
      streamProc.running = false
    }

    root.resetPlaybackState()
    root.sessionNonce = nonce
    root.activeStreamId = stream.id
    root.activeStreamName = Model.sanitizeText(stream.name, 48)
    root.fetchingPlaylist = true

    streamProc.userStopped = false
    streamProc.command = ["bash"].concat(args)
    streamProc.running = true

    root.sendNotification(
      strings.t("app.title"),
      strings.t("notify.fetching").arg(root.activeStreamName)
    )
  }

  function toggleStream(stream) {
    if (!stream) return
    if (root.streamBusy && root.activeStreamId === stream.id) {
      root.stopStream()
    } else {
      root.startStream(stream)
    }
  }

  function missingDepsMessage() {
    if (!root.hasMpv && !root.hasYtdlp) return strings.t("error.missingDeps")
    if (!root.hasMpv) return strings.t("error.missingMpv")
    if (!root.hasYtdlp) return strings.t("error.missingYtdlp")
    return ""
  }

  function openEditorForStream(stream) {
    if (!stream) return
    root.editorDraft = Model.cloneStream(stream)
    root.editorIsNew = false
    root.channelInputError = ""
    root.errorMessage = ""
    root.playlistOpen = false
    root.editorOpen = true
    nameField.text = root.editorDraft.name
    videosField.value = root.editorDraft.maxVideos
    channelInputField.text = ""
  }

  function openNewStreamEditor() {
    if (root.streams.length >= Model.MAX_STREAMS) {
      root.errorMessage = strings.t("editor.maxStreams").arg(Commons.I18n.formatNumber(Model.MAX_STREAMS))
      return
    }
    root.editorDraft = Model.createEmptyStream(strings.t("stream.defaultNewName"))
    root.editorIsNew = true
    root.channelInputError = ""
    root.errorMessage = ""
    root.playlistOpen = false
    root.editorOpen = true
    nameField.text = root.editorDraft.name
    videosField.value = root.editorDraft.maxVideos
    channelInputField.text = ""
  }

  function spinOffCurrentStream() {
    if (!root.editorDraft) return
    if (root.streams.length >= Model.MAX_STREAMS) {
      root.channelInputError = strings.t("editor.maxStreams").arg(Commons.I18n.formatNumber(Model.MAX_STREAMS))
      return
    }
    var base = Model.cloneStream(root.editorDraft)
    base.name = Model.sanitizeText(nameField.text, Model.MAX_NAME_LEN) || base.name
    base.maxVideos = Model.clampVideos(videosField.value)
    var copy = Model.duplicateStream(base, strings.t("stream.copySuffix"))
    var next = root.streams.slice()
    next.push(copy)
    root.saveStreams(next)
    root.openEditorForStream(copy)
  }

  function addDraftChannel() {
    if (!root.editorDraft) return
    var raw = channelInputField.text
    if (!raw || raw.trim() === "") return

    var existing = Model.toList(root.editorDraft.channels)
    if (existing.length >= Model.MAX_CHANNELS) {
      root.channelInputError = strings.t("editor.maxChannels").arg(Commons.I18n.formatNumber(Model.MAX_CHANNELS))
      return
    }

    var parsed = Model.parseChannelInput(raw, "")
    if (!parsed) {
      root.channelInputError = strings.t("editor.invalidChannel")
      return
    }

    var needle = parsed.url.toLowerCase()
    for (var i = 0; i < existing.length; i++) {
      if (existing[i].url.toLowerCase() === needle) {
        root.channelInputError = strings.t("editor.duplicateChannel")
        return
      }
    }

    var nextDraft = Model.cloneStream(root.editorDraft)
    nextDraft.name = nameField.text
    nextDraft.maxVideos = Model.clampVideos(videosField.value)
    nextDraft.channels.push(parsed)
    root.editorDraft = nextDraft
    root.channelInputError = ""
    channelInputField.text = ""
  }

  function removeDraftChannel(index) {
    if (!root.editorDraft) return
    var current = Model.toList(root.editorDraft.channels)
    if (index < 0 || index >= current.length) return
    var nextDraft = Model.cloneStream(root.editorDraft)
    nextDraft.name = nameField.text
    nextDraft.maxVideos = Model.clampVideos(videosField.value)
    nextDraft.channels.splice(index, 1)
    root.editorDraft = nextDraft
    root.channelInputError = ""
  }

  function commitEditor(andWatch) {
    if (!root.editorDraft) return
    var finalStream = Model.cloneStream(root.editorDraft)
    var trimmedName = Model.sanitizeText(nameField.text, Model.MAX_NAME_LEN)
    finalStream.name = trimmedName || strings.t("stream.defaultNewName")
    finalStream.maxVideos = Model.clampVideos(videosField.value)

    if (andWatch && finalStream.channels.length === 0) {
      root.channelInputError = strings.t("editor.noChannels")
      return
    }

    var next = []
    var replaced = false
    for (var i = 0; i < root.streams.length; i++) {
      if (root.streams[i].id === finalStream.id) {
        next.push(finalStream)
        replaced = true
      } else {
        next.push(root.streams[i])
      }
    }
    if (!replaced) {
      next.push(finalStream)
    }

    root.saveStreams(next)
    root.editorOpen = false
    root.channelInputError = ""
    if (andWatch) {
      root.startStream(finalStream)
    }
  }

  function deleteEditingStream() {
    if (!root.editorDraft) return
    var targetId = root.editorDraft.id
    if (root.activeStreamId === targetId && root.streamBusy) {
      root.stopStream()
    }
    var next = []
    for (var i = 0; i < root.streams.length; i++) {
      if (root.streams[i].id !== targetId) next.push(root.streams[i])
    }
    if (next.length === 0) {
      next = [Model.defaultSkateStream()]
    }
    root.saveStreams(next)
    root.editorOpen = false
    root.channelInputError = ""
  }

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  Process {
    id: stateReadProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (text.length > 0) {
          root.pluginConfig = Model.parseStateFile(text)
          root.configLoaded = true
        }
      }
    }
    onExited: function(exitCode) {
      if (exitCode !== 0 && !root.configLoaded) {
        root.pluginConfig = Model.defaultState()
        root.configLoaded = true
      }
    }
  }

  Timer {
    id: stateReadDeadline
    interval: 3000
    running: stateReadProc.running
    onTriggered: {
      stateReadProc.running = false
      if (!root.configLoaded) {
        root.pluginConfig = Model.defaultState()
        root.configLoaded = true
      }
    }
  }

  Process {
    id: playlistReadProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (text.length > 0) {
          root.playlistItems = Model.parsePlaylistFile(text)
        }
      }
    }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.playlistItems = []
      }
    }
  }

  Timer {
    id: playlistReadDeadline
    interval: 3000
    running: playlistReadProc.running
    onTriggered: playlistReadProc.running = false
  }

  Process { id: saveProc }
  Timer {
    id: saveDeadline
    interval: 5000
    running: saveProc.running
    onTriggered: saveProc.running = false
  }

  Process { id: notifyProc }
  Process { id: ctlProc }
  Timer {
    id: ctlDeadline
    interval: 3000
    running: ctlProc.running
    onTriggered: ctlProc.running = false
  }

  Process {
    id: depsProc
    command: ["sh", "-c", "command -v mpv >/dev/null 2>&1 && echo MPV=1 || echo MPV=0; command -v yt-dlp >/dev/null 2>&1 && echo YTDLP=1 || echo YTDLP=0"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.hasMpv = text.indexOf("MPV=1") !== -1
        root.hasYtdlp = text.indexOf("YTDLP=1") !== -1
      }
    }
  }

  Timer {
    id: depsDeadline
    interval: 3000
    running: depsProc.running
    onTriggered: depsProc.running = false
  }

  Process {
    id: streamProc
    property bool userStopped: false
    stdout: SplitParser {
      onRead: function(line) {
        var msg = Model.parseControlLine(line, root.sessionNonce)
        if (!msg) return
        if (msg.type === "SESSION_DIR") {
          // Accept session directory only once per session and only within allowed runtime/tmp roots
          if (root.sessionDir === "" && Model.isValidSessionDir(msg.value, root.runtimeDir, root.tmpDir)) {
            root.sessionDir = msg.value
            root.loadPlaylistBounded()
          }
        } else if (msg.type === "PLAYING") {
          var count = parseInt(msg.value, 10)
          root.fetchingPlaylist = false
          root.playingStream = true
          root.isPaused = false
          root.playingVideoCount = isNaN(count) ? 0 : count
          root.currentVideoIndex = 0
        } else if (msg.type === "PAUSED") {
          root.isPaused = msg.value === "1"
        } else if (msg.type === "POS") {
          var pos = parseInt(msg.value, 10)
          if (!isNaN(pos) && pos >= 0) root.currentVideoIndex = pos
        }
      }
    }
    onExited: function(exitCode) {
      var wasStoppedByUser = streamProc.userStopped
      var failedName = root.activeStreamName
      root.resetPlaybackState()
      streamProc.userStopped = false

      if (wasStoppedByUser || exitCode === 0) return
      if (exitCode === 10) {
        root.hasYtdlp = false
        root.errorMessage = strings.t("error.missingYtdlp")
      } else if (exitCode === 11) {
        root.hasMpv = false
        root.errorMessage = strings.t("error.missingMpv")
      } else if (exitCode === 12) {
        root.errorMessage = strings.t("error.noVideos").arg(failedName || strings.t("app.title"))
      } else {
        root.errorMessage = strings.t("error.launchFailed").arg(Commons.I18n.formatNumber(exitCode))
      }
    }
  }

  // Bar strip: TV icon + inline playback controls when a stream is playing
  Row {
    id: barRow
    spacing: 0

    WidgetButton {
      id: button
      bar: root.bar
      text: "󰔂"
      active: (root.opened && !root.playlistOpen) || root.streamBusy
      tooltipText: root.barTooltip
      onPressed: function(mouseButton) {
        if (mouseButton === Qt.RightButton) {
          if (root.streamBusy) root.stopStream()
          else root.toggleStreamsPanel()
        } else {
          root.toggleStreamsPanel()
        }
      }
    }

    WidgetButton {
      id: playlistBtn
      visible: root.playingStream
      bar: root.bar
      text: "󰍜"
      active: root.opened && root.playlistOpen
      tooltipText: Model.neutralizeMarkup(strings.t("controls.playlistTooltip"), 64)
      onPressed: function(mouseButton) {
        if (mouseButton === Qt.LeftButton) root.togglePlaylistPanel()
      }
    }

    WidgetButton {
      id: prevBtn
      visible: root.playingStream
      bar: root.bar
      text: Commons.I18n.rightToLeft ? "󰅂" : "󰅁"
      tooltipText: Model.neutralizeMarkup(strings.t("controls.prevTooltip"), 64)
      onPressed: function(mouseButton) {
        if (mouseButton === Qt.LeftButton) root.mpvControl("prev")
      }
    }

    WidgetButton {
      id: playPauseBtn
      visible: root.playingStream
      bar: root.bar
      text: root.isPaused ? "󰐊" : "󰏤"
      active: root.isPaused
      tooltipText: Model.neutralizeMarkup(
        root.isPaused ? strings.t("controls.playTooltip") : strings.t("controls.pauseTooltip"),
        64
      )
      onPressed: function(mouseButton) {
        if (mouseButton === Qt.LeftButton) root.mpvControl("toggle")
      }
    }

    WidgetButton {
      id: nextBtn
      visible: root.playingStream
      bar: root.bar
      text: Commons.I18n.rightToLeft ? "󰅁" : "󰅂"
      tooltipText: Model.neutralizeMarkup(strings.t("controls.nextTooltip"), 64)
      onPressed: function(mouseButton) {
        if (mouseButton === Qt.LeftButton) root.mpvControl("next")
      }
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.playlistOpen && playlistBtn.visible ? playlistBtn : button
    bar: root.bar
    owner: root
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(368))
    contentHeight: panel.fittedContentHeight(
      root.editorOpen
        ? editorColumn.implicitHeight
        : (root.playlistOpen ? playlistColumn.implicitHeight : mainColumn.implicitHeight),
      Style.space(560)
    )

    FocusScope {
      id: keyCatcher
      anchors.fill: parent
      focus: true

      Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape) {
          if (root.editorOpen) {
            root.editorOpen = false
            root.channelInputError = ""
          } else if (root.playlistOpen) {
            root.playlistOpen = false
          } else {
            root.close()
          }
          event.accepted = true
          return
        }
        if (nameField.activeFocus || channelInputField.activeFocus || videosField.field.activeFocus || playlistSearchField.activeFocus) {
          return
        }
        var navKey = Util.readingKey(event)
        if (navKey === Qt.Key_Left || event.key === Qt.Key_H) {
          if (root.switchPanel(-1)) event.accepted = true
        } else if (navKey === Qt.Key_Right || event.key === Qt.Key_L) {
          if (root.switchPanel(1)) event.accepted = true
        }
      }

      // --- VIEW 1: STREAM LIST ---
      Column {
        id: mainColumn
        width: parent.width
        visible: !root.editorOpen && !root.playlistOpen
        spacing: Style.space(8)

        // Header
        RowLayout {
          width: parent.width
          spacing: Style.space(8)

          PlainText {
            text: "󰔂  " + strings.t("app.title")
            font.pixelSize: Style.font.subtitle
            font.bold: true
            Layout.fillWidth: true
          }

          Button {
            visible: root.streamBusy
            iconText: "󰓛"
            text: strings.t("status.stop")
            bordered: true
            active: true
            onClicked: root.stopStream()
          }
        }

        // Active status banner
        Rectangle {
          visible: root.streamBusy
          width: parent.width
          implicitHeight: statusRow.implicitHeight + Style.space(12)
          radius: Style.cornerRadius
          color: Style.selectionFillFor(Commons.Color.foreground, Commons.Color.accent)

          RowLayout {
            id: statusRow
            anchors.fill: parent
            anchors.margins: Style.space(6)
            spacing: Style.space(8)

            PlainText {
              text: root.fetchingPlaylist ? "󰑐" : (root.isPaused ? "󰏤" : "󰐊")
              color: Commons.Color.accent
              font.pixelSize: Style.font.icon
            }

            PlainText {
              text: root.fetchingPlaylist
                ? strings.t("status.fetching").arg(root.activeStreamName)
                : strings.t("status.playing").arg(root.activeStreamName)
              font.pixelSize: Style.font.bodySmall
              Layout.fillWidth: true
            }
          }
        }

        // Dependency warning or runtime error banner
        Rectangle {
          visible: root.depsMissing || root.errorMessage !== ""
          width: parent.width
          implicitHeight: errRow.implicitHeight + Style.space(12)
          radius: Style.cornerRadius
          color: Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.16)
          border.width: 1
          border.color: Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.45)

          RowLayout {
            id: errRow
            anchors.fill: parent
            anchors.margins: Style.space(6)
            spacing: Style.space(8)

            PlainText {
              text: "󰀦"
              color: Commons.Color.urgent
              font.pixelSize: Style.font.icon
              Layout.alignment: Qt.AlignTop
            }

            PlainText {
              text: root.errorMessage !== "" ? root.errorMessage : root.missingDepsMessage()
              color: Commons.Color.popups.text
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.WordWrap
              elide: Text.ElideNone
              Layout.fillWidth: true
            }
          }
        }

        PanelSeparator { width: parent.width }

        // Streams list
        Flickable {
          id: streamListFlick
          width: parent.width
          height: Math.min(streamListCol.implicitHeight, Style.space(320))
          contentWidth: width
          contentHeight: streamListCol.implicitHeight
          clip: true
          boundsBehavior: Flickable.StopAtBounds

          Column {
            id: streamListCol
            width: parent.width
            spacing: Style.space(6)

            Repeater {
              model: root.streams

              delegate: RowLayout {
                id: streamRow
                width: streamListCol.width
                spacing: Style.space(6)

                readonly property bool isThisActive: root.streamBusy && root.activeStreamId === modelData.id

                // Clickable stream launch button
                BorderSurface {
                  id: launchTile
                  Layout.fillWidth: true
                  implicitHeight: tileRow.implicitHeight + Style.space(12)
                  borderSpec: Border.controlSpec(
                    tileMouse.pressed ? "focus"
                      : (tileMouse.containsMouse ? "hover-cursor"
                        : (streamRow.isThisActive ? "selected" : "normal")),
                    Commons.Color.foreground,
                    Commons.Color.accent
                  )
                  radius: Style.cornerRadius
                  color: streamRow.isThisActive
                    ? Style.selectionFillFor(Commons.Color.foreground, Commons.Color.accent)
                    : (tileMouse.containsMouse
                      ? Style.hoverFillFor(Commons.Color.foreground, Commons.Color.accent)
                      : "transparent")

                  RowLayout {
                    id: tileRow
                    anchors.fill: parent
                    anchors.leftMargin: Style.space(10)
                    anchors.rightMargin: Style.space(10)
                    anchors.topMargin: Style.space(6)
                    anchors.bottomMargin: Style.space(6)
                    spacing: Style.space(10)

                    PlainText {
                      text: streamRow.isThisActive ? "󰓛" : "󰐊"
                      color: streamRow.isThisActive ? Commons.Color.accent : Commons.Color.popups.text
                      font.pixelSize: Style.font.icon
                    }

                    Column {
                      Layout.fillWidth: true
                      spacing: Style.space(2)

                      PlainText {
                        width: parent.width
                        text: modelData.name
                        font.bold: true
                        color: streamRow.isThisActive ? Commons.Color.accent : Commons.Color.popups.text
                      }

                      PlainText {
                        width: parent.width
                        text: root.streamMetaText(modelData)
                        font.pixelSize: Style.font.bodySmall
                        color: Qt.darker(Commons.Color.popups.text, 1.35)
                      }
                    }
                  }

                  MouseArea {
                    id: tileMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.toggleStream(modelData)
                  }
                }

                // Settings gear button for this stream
                Button {
                  iconText: "󰒓"
                  bordered: true
                  tooltipText: Model.neutralizeMarkup(strings.t("stream.settingsTooltip"), 96)
                  Layout.preferredHeight: launchTile.implicitHeight
                  onClicked: root.openEditorForStream(modelData)
                }
              }
            }
          }
        }

        PanelSeparator { width: parent.width }

        // Footer: + New Stream
        Button {
          width: parent.width
          iconText: "󰐕"
          text: strings.t("stream.newButton")
          bordered: true
          onClicked: root.openNewStreamEditor()
        }
      }

      // --- VIEW 2: PLAYLIST DRAWER ---
      Column {
        id: playlistColumn
        width: parent.width
        visible: root.playlistOpen && !root.editorOpen
        spacing: Style.space(8)

        // Playlist header
        RowLayout {
          width: parent.width
          spacing: Style.space(6)

          Button {
            iconText: Commons.I18n.rightToLeft ? "󰁔" : "󰁍"
            bordered: true
            tooltipText: Model.neutralizeMarkup(strings.t("editor.backTooltip"), 64)
            onClicked: root.playlistOpen = false
          }

          Column {
            Layout.fillWidth: true
            spacing: Style.space(1)

            PlainText {
              width: parent.width
              text: root.activeStreamName || strings.t("playlist.title")
              font.pixelSize: Style.font.subtitle
              font.bold: true
            }

            PlainText {
              width: parent.width
              text: strings.t("playlist.position")
                .arg(Commons.I18n.formatNumber(Math.max(1, root.currentVideoIndex + 1)))
                .arg(Commons.I18n.formatNumber(root.playlistItems.length || root.playingVideoCount))
              font.pixelSize: Style.font.caption
              color: Qt.darker(Commons.Color.popups.text, 1.35)
            }
          }

          Button {
            iconText: "󰓛"
            bordered: true
            active: true
            tooltipText: Model.neutralizeMarkup(strings.t("status.stop"), 64)
            onClicked: root.stopStream()
          }
        }

        // Search filter
        TextField {
          id: playlistSearchField
          width: parent.width
          maximumLength: 64
          placeholderText: strings.t("playlist.searchPlaceholder")
          onTextChanged: root.playlistQuery = text
        }

        PanelSeparator { width: parent.width }

        // Virtualized playlist ListView
        ListView {
          id: playlistView
          width: parent.width
          height: Style.space(360)
          clip: true
          spacing: Style.space(4)
          boundsBehavior: Flickable.StopAtBounds
          model: root.filteredPlaylist

          delegate: BorderSurface {
            id: plRow
            width: playlistView.width
            implicitHeight: plRowLayout.implicitHeight + Style.space(10)
            radius: Style.cornerRadius

            readonly property bool isCurrent: modelData.index === root.currentVideoIndex

            borderSpec: Border.controlSpec(
              plMouse.pressed ? "focus"
                : (plMouse.containsMouse ? "hover-cursor"
                  : (plRow.isCurrent ? "selected" : "normal")),
              Commons.Color.foreground,
              Commons.Color.accent
            )
            color: plRow.isCurrent
              ? Style.selectionFillFor(Commons.Color.foreground, Commons.Color.accent)
              : (plMouse.containsMouse
                ? Style.hoverFillFor(Commons.Color.foreground, Commons.Color.accent)
                : "transparent")

            RowLayout {
              id: plRowLayout
              anchors.fill: parent
              anchors.leftMargin: Style.space(8)
              anchors.rightMargin: Style.space(8)
              anchors.topMargin: Style.space(5)
              anchors.bottomMargin: Style.space(5)
              spacing: Style.space(8)

              PlainText {
                text: plRow.isCurrent
                  ? (root.isPaused ? "󰏤" : "󰐊")
                  : Commons.I18n.formatNumber(modelData.index + 1)
                color: plRow.isCurrent ? Commons.Color.accent : Qt.darker(Commons.Color.popups.text, 1.45)
                font.pixelSize: plRow.isCurrent ? Style.font.icon : Style.font.caption
                Layout.preferredWidth: Style.space(28)
                horizontalAlignment: Text.AlignHCenter
              }

              PlainText {
                text: modelData.title
                font.pixelSize: Style.font.bodySmall
                font.bold: plRow.isCurrent
                color: plRow.isCurrent ? Commons.Color.accent : Commons.Color.popups.text
                Layout.fillWidth: true
              }
            }

            MouseArea {
              id: plMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.mpvControl("jump", modelData.index)
            }
          }
        }
      }

      // --- VIEW 3: STREAM EDITOR ---
      Column {
        id: editorColumn
        width: parent.width
        visible: root.editorOpen
        spacing: Style.space(8)

        // Editor header
        RowLayout {
          width: parent.width
          spacing: Style.space(6)

          Button {
            iconText: Commons.I18n.rightToLeft ? "󰁔" : "󰁍"
            bordered: true
            tooltipText: Model.neutralizeMarkup(strings.t("editor.backTooltip"), 64)
            onClicked: {
              root.editorOpen = false
              root.channelInputError = ""
            }
          }

          PlainText {
            text: root.editorIsNew ? strings.t("editor.newTitle") : strings.t("editor.title")
            font.pixelSize: Style.font.subtitle
            font.bold: true
            Layout.fillWidth: true
          }

          Button {
            visible: !root.editorIsNew
            iconText: "󰆏"
            bordered: true
            tooltipText: Model.neutralizeMarkup(strings.t("editor.duplicateTooltip"), 64)
            onClicked: root.spinOffCurrentStream()
          }

          Button {
            visible: !root.editorIsNew && root.streams.length > 1
            iconText: "󰆴"
            bordered: true
            foreground: Commons.Color.urgent
            tooltipText: Model.neutralizeMarkup(strings.t("editor.deleteTooltip"), 64)
            onClicked: root.deleteEditingStream()
          }
        }

        PanelSeparator { width: parent.width }

        // Stream Name + Playlist Video Count
        RowLayout {
          width: parent.width
          spacing: Style.space(8)

          Column {
            Layout.fillWidth: true
            spacing: Style.space(4)

            PlainText {
              text: strings.t("editor.nameLabel")
              font.pixelSize: Style.font.bodySmall
              color: Qt.darker(Commons.Color.popups.text, 1.35)
            }

            TextField {
              id: nameField
              width: parent.width
              maximumLength: Model.MAX_NAME_LEN
              placeholderText: strings.t("editor.namePlaceholder")
            }
          }

          NumberField {
            id: videosField
            label: strings.t("editor.videosLabel")
            from: Model.MIN_VIDEOS
            to: Model.MAX_VIDEOS
            stepSize: 50
            value: Model.DEFAULT_VIDEOS
            fieldWidth: Style.space(108)
          }
        }

        // Channels section header
        PlainText {
          width: parent.width
          text: strings.t("editor.channelsLabel")
          font.pixelSize: Style.font.bodySmall
          color: Qt.darker(Commons.Color.popups.text, 1.35)
        }

        // Add channel input row
        RowLayout {
          width: parent.width
          spacing: Style.space(6)

          TextField {
            id: channelInputField
            Layout.fillWidth: true
            maximumLength: Model.MAX_URL_LEN
            placeholderText: strings.t("editor.channelPlaceholder")
            onAccepted: root.addDraftChannel()
          }

          Button {
            iconText: "󰐕"
            text: strings.t("editor.addChannel")
            bordered: true
            onClicked: root.addDraftChannel()
          }
        }

        // Inline channel validation error
        PlainText {
          visible: root.channelInputError !== ""
          width: parent.width
          text: root.channelInputError
          color: Commons.Color.urgent
          font.pixelSize: Style.font.bodySmall
          wrapMode: Text.WordWrap
          elide: Text.ElideNone
        }

        // Channel list
        Flickable {
          id: channelListFlick
          width: parent.width
          height: Math.min(Math.max(channelListCol.implicitHeight, Style.space(44)), Style.space(220))
          contentWidth: width
          contentHeight: channelListCol.implicitHeight
          clip: true
          boundsBehavior: Flickable.StopAtBounds

          Column {
            id: channelListCol
            width: parent.width
            spacing: Style.space(4)

            PlainText {
              visible: !root.editorDraft || Model.toList(root.editorDraft.channels).length === 0
              width: parent.width
              text: strings.t("editor.noChannels")
              font.pixelSize: Style.font.bodySmall
              color: Qt.darker(Commons.Color.popups.text, 1.45)
              wrapMode: Text.WordWrap
              elide: Text.ElideNone
            }

            Repeater {
              model: root.editorDraft ? Model.toList(root.editorDraft.channels) : []

              delegate: BorderSurface {
                width: channelListCol.width
                implicitHeight: chRow.implicitHeight + Style.space(8)
                radius: Style.cornerRadius
                color: "transparent"
                borderSpec: Border.controlSpec("normal", Commons.Color.foreground, Commons.Color.accent)

                RowLayout {
                  id: chRow
                  anchors.fill: parent
                  anchors.leftMargin: Style.space(8)
                  anchors.rightMargin: Style.space(4)
                  anchors.topMargin: Style.space(4)
                  anchors.bottomMargin: Style.space(4)
                  spacing: Style.space(6)

                  Column {
                    Layout.fillWidth: true
                    spacing: Style.space(1)

                    PlainText {
                      width: parent.width
                      text: modelData.name
                      font.bold: true
                      font.pixelSize: Style.font.bodySmall
                    }

                    PlainText {
                      width: parent.width
                      text: Model.displayChannelHandle(modelData.url)
                      font.pixelSize: Style.font.caption
                      color: Qt.darker(Commons.Color.popups.text, 1.45)
                    }
                  }

                  Button {
                    iconText: "󰅖"
                    tooltipText: Model.neutralizeMarkup(strings.t("editor.removeChannelTooltip"), 64)
                    onClicked: root.removeDraftChannel(index)
                  }
                }
              }
            }
          }
        }

        PanelSeparator { width: parent.width }

        // Save / Save & Watch footer
        RowLayout {
          width: parent.width
          spacing: Style.space(6)

          Button {
            text: strings.t("editor.save")
            iconText: "󰄬"
            bordered: true
            Layout.fillWidth: true
            onClicked: root.commitEditor(false)
          }

          Button {
            text: strings.t("editor.saveAndWatch")
            iconText: "󰐊"
            bordered: true
            active: true
            Layout.fillWidth: true
            onClicked: root.commitEditor(true)
          }
        }
      }
    }
  }
}
