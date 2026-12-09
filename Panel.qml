import QtQuick
import QtQuick.Controls
import Quickshell.Io
import qs.Ui
import qs.Commons
import "Model.js" as Model

Panel {
  id: root
  moduleName: "io.github.osmanonurcan.soundcore"
  ipcTarget: "io.github.osmanonurcan.soundcore"

  readonly property string statusScript: Model.localPath(Qt.resolvedUrl("soundcore-status"))
  readonly property string setScript: Model.localPath(Qt.resolvedUrl("soundcore-set"))

  // The headphones' status as last read, with the changes to its lists the
  // panel shows ahead of a read; and what the panel shows: that, with the
  // writes not yet confirmed laid over it.
  property var device: ({ connected: false })
  property var status: ({ connected: false })
  property var pendingBands: []
  // The headphones `pendingBands` were read from.
  property string bandsMac: ""
  property var draggingFlags: [false, false, false, false, false, false, false, false]
  readonly property bool anyDragging: draggingFlags.indexOf(true) !== -1

  // Writes not yet confirmed by the device, in the order they're sent.
  // Queued ones wait for the in-flight soundcore-set to finish, then go out
  // together in one call. Each is for the headphones connected when it was
  // made, and goes to them alone: if others connect in the meantime, the
  // queued ones are dropped and the in-flight one's result is set aside.
  property var queuedWrites: []
  property var inflightWrites: []
  property string writeError: ""
  // A device asked to be forgotten, { id, mac, headphones }, until a full
  // read of those headphones after the request shows whether they did; and
  // the devices the headphones at `keptBy` kept anyway, by address.
  property var pendingForget: null
  property var keptDevices: []
  property string keptBy: ""
  property bool refreshQueued: false

  // The bands each preset and saved profile sets, as the headphones at
  // `knownBandsMac` reported them, so picking one again moves the sliders
  // without waiting. Saved profiles are each headset's own, so two of the
  // same model can give one name different bands.
  property var knownBands: ({})
  property string knownBandsMac: ""
  // The headphones the panel last showed, "" for none.
  property string shownMac: ""

  // Settings drawn as rows. Reassigned only when the rows change, so a status
  // update doesn't rebuild them under the pointer.
  property var soundRowIds: []
  property var eqRowIds: []
  // The device's other categories, each a section that starts collapsed:
  // [{ id, title, rows }].
  property var sectionList: []
  property var expandedSections: ({})
  property int openPopups: 0

  property bool namingProfile: false
  property bool deleteArmed: false

  readonly property bool connected: !!status.connected
  readonly property bool detailed: !!status.detailed
  readonly property string readError: status.error || ""
  readonly property string errorText: writeError !== ""
    ? "Couldn't change the setting: " + writeError
    : (readError !== "" ? "Couldn't read the headphones' settings: " + readError : "")
  readonly property var schemaList: status.schema || []
  readonly property var values: status.values || {}
  readonly property string deviceName: status.name || "Soundcore"
  readonly property string unrecognized: status.unrecognized || ""
  readonly property bool missingCli: status.missing === "openscq30-cli"
  readonly property var batteryList: Model.batteries(values)
  // The model's name, if it's known and the device's own name doesn't
  // already say it.
  readonly property string modelName: {
    var name = Model.friendlyModel(status.model)
    return name !== "" && deviceName.toLowerCase().indexOf(name.toLowerCase()) === -1 ? name : ""
  }

  readonly property var eqSetting: Model.findSetting(schemaList, "volumeAdjustments")
  readonly property var customSetting: Model.findSetting(schemaList, "customEqualizerProfile")
  readonly property string customValue: values.customEqualizerProfile || ""
  readonly property var profileOptions: Model.profileOptions(customSetting, customValue)
  readonly property bool eqReadOnly: Model.eqReadOnly(schemaList)

  readonly property bool hasSoundModes: soundRowIds.length > 0
  readonly property bool hasEqualizer: eqRowIds.length > 0 || !!customSetting || !!eqSetting
  readonly property bool hasControls: hasSoundModes || hasEqualizer || sectionList.length > 0

  function settingFor(id) { return Model.findSetting(schemaList, id) }

  function refresh() {
    if (statusProc.running) {
      root.refreshQueued = true
      return
    }
    // Reading settings means connecting to the headphones, and openscq30
    // allows one connection at a time. While the panel is closed the bar icon
    // only needs to know whether they're connected, so don't hold the device.
    statusProc.command = root.opened ? [root.statusScript] : [root.statusScript, "--quick"]
    statusProc.running = true
  }

  function refreshSoon() {
    refreshTimer.restart()
  }

  function updateStatus(raw) {
    var parsed = Model.parseStatus(raw)
    if (parsed.detailed && !parsed.error) learnBands(parsed.mac, parsed.values)
    if (parsed.detailed && !parsed.error) checkForget(parsed)
    root.device = Model.mergeStatus(root.device, parsed)
    dropOtherDevices()
    showStatus()
  }

  // The address of the headphones the panel shows, or "" with none connected.
  function deviceMac() {
    return root.device.connected && root.device.mac ? root.device.mac : ""
  }

  // Forget what was pending for headphones that are no longer the ones
  // connected, so none of it reaches, or shows on, others.
  function dropOtherDevices() {
    var mac = deviceMac()
    if (mac !== root.shownMac) {
      root.shownMac = mac
      disarm()
    }
    root.queuedWrites = Model.writesFor(root.queuedWrites, mac)
    if (root.pendingForget && root.pendingForget.headphones !== mac) root.pendingForget = null
    if (mac !== "" && mac !== root.keptBy) {
      root.keptDevices = []
      root.keptBy = mac
    }
  }

  function showStatus() {
    var mac = deviceMac()
    root.status = Model.withPendingWrites(root.device,
      Model.writesFor(root.inflightWrites, mac), Model.writesFor(root.queuedWrites, mac))
    syncBands()
  }

  // Only from values the device reported, never from what the panel shows
  // ahead of it.
  function learnBands(mac, values) {
    if (mac !== root.knownBandsMac) {
      root.knownBands = ({})
      root.knownBandsMac = mac || ""
    }
    root.knownBands = Model.learnBands(root.knownBands, values)
  }

  function syncBands() {
    var bands = root.status.values ? root.status.values.volumeAdjustments : null
    if (!Array.isArray(bands) || root.anyDragging) return
    root.pendingBands = bands.slice()
    root.bandsMac = deviceMac()
  }

  // Other headphones are now shown: a change begun on the last ones, a
  // second click that would confirm it included, mustn't carry over. Rows
  // do the same for their own (SettingControl.headphones).
  function disarm() {
    root.writeError = ""
    root.deleteArmed = false
    if (root.namingProfile) stopNaming()
    profileDropdown.close()
  }

  function syncRows() {
    // Read from `status` itself: the bindings derived from it may not have
    // caught up yet when this runs.
    var schema = root.status.schema || []
    var values = root.status.values || {}
    var sound = Model.rowIds(schema, "soundModes", values)
    if (sound.join("\n") !== root.soundRowIds.join("\n")) root.soundRowIds = sound
    var eq = Model.rowIds(schema, "equalizer", values, ["customEqualizerProfile", "volumeAdjustments"])
    if (eq.join("\n") !== root.eqRowIds.join("\n")) root.eqRowIds = eq
    var sections = Model.sections(schema, values)
    if (JSON.stringify(sections) !== JSON.stringify(root.sectionList)) root.sectionList = sections
  }

  // In a terminal, where the AUR helper can ask for the password. The next
  // status read finds it once it's installed.
  function installOpenscq30() {
    root.bar.run("omarchy-launch-floating-terminal-with-presentation omarchy-pkg-aur-add openscq30-cli-bin")
    root.close()
  }

  function toggleSection(id) {
    var next = Object.assign({}, root.expandedSections)
    next[id] = !next[id]
    root.expandedSections = next
  }

  onStatusChanged: syncRows()

  // Shows the change right away, then writes it once nothing else is being
  // written, so quick successive changes coalesce instead of being dropped.
  function setSetting(id, value) {
    if (!root.connected || !root.status.mac) return
    var setting = settingFor(id)
    if (!setting || Model.sameValue(root.values[id], value)) return
    enqueue(Model.writeEntry(setting, value, root.knownBands, root.device.model))
  }

  // Shows the device gone right away; the next full read confirms it.
  function forgetDevice(id, mac) {
    var setting = settingFor(id)
    if (!setting || !root.connected) return
    root.pendingForget = { id: id, mac: mac, headphones: deviceMac() }
    root.keptDevices = root.keptDevices.filter(function(kept) { return kept !== mac })
    root.device = Model.withOptionRemoved(root.device, id, mac)
    enqueue(Model.forgetCommand(setting, mac))
  }

  // Some headphones acknowledge a forget and keep the device anyway; the
  // device's row says so rather than let it quietly come back. Only a read
  // made after the request went out counts.
  function checkForget(parsed) {
    var pending = root.pendingForget
    if (!pending || parsed.mac !== pending.headphones) return
    if (root.inflightWrites.length > 0 || root.queuedWrites.length > 0) return
    root.pendingForget = null
    if (Model.remembers(parsed.schema, pending.id, pending.mac)) root.keptDevices = root.keptDevices.concat([pending.mac])
  }

  function enqueue(entry) {
    var mac = deviceMac()
    if (mac === "") return
    root.queuedWrites = Model.queueWrite(root.queuedWrites, Model.forDevice(entry, mac))
    showStatus()
    flushWrites()
  }

  function flushWrites() {
    if (setProc.running) return
    var mac = deviceMac()
    var writes = Model.writesFor(root.queuedWrites, mac)
    root.queuedWrites = []
    if (writes.length === 0) return
    root.inflightWrites = writes
    // Read every setting back over the same connection: a write can change
    // others, like a preset changing the bands.
    setProc.command = [root.setScript, mac]
      .concat(Model.getArgs(Model.readableIds(root.schemaList)))
      .concat(Model.setArgs(root.inflightWrites))
    setProc.running = true
  }

  function finishWrite(exitCode, exitStatus) {
    var ok = exitCode === 0 && exitStatus === 0
    var sent = root.inflightWrites
    root.inflightWrites = []
    // Headphones that are no longer connected: what they read back, or why
    // the write failed, says nothing about the ones the panel shows now.
    if (sent.length === 0 || sent[0].mac !== deviceMac()) {
      root.writeError = ""
      showStatus()
      flushWrites()
      return
    }
    var readBack = ok ? Model.parseValues(setOut.text) : null
    root.writeError = ok ? "" : Model.errorMessage(setErr.text, exitCode)
    if (readBack) learnBands(root.device.mac, readBack)
    root.device = Model.afterWrite(root.device, sent, readBack)
    showStatus()
    if (root.queuedWrites.length > 0) flushWrites()
    // A failed write may have gone through anyway (one that timed out, say),
    // and saving or deleting a profile changes the list; read the device
    // again for both.
    else if (!readBack || Object.keys(readBack).length === 0 || Model.hasCommand(sent)) refreshSoon()
  }

  function startNaming() {
    root.deleteArmed = false
    root.namingProfile = true
    profileName.text = ""
    profileName.forceActiveFocus()
  }

  function stopNaming() {
    root.namingProfile = false
    keyCatcher.forceActiveFocus()
  }

  function saveProfile(text) {
    var name = Model.cleanProfileName(text)
    if (name === "" || !root.connected) return
    stopNaming()
    root.device = Model.withProfileChange(root.device, name, false)
    enqueue(Model.profileCommand(name, false, root.values))
  }

  // Deleting takes a second click, since a saved profile can't be recovered.
  function deleteProfile() {
    var name = root.customValue
    if (name === "" || !root.connected) return
    if (!root.deleteArmed) {
      root.deleteArmed = true
      disarmTimer.restart()
      return
    }
    root.deleteArmed = false
    root.device = Model.withProfileChange(root.device, name, true)
    enqueue(Model.profileCommand(name, true, root.values))
  }

  function notePopup(open) {
    root.openPopups = Math.max(0, root.openPopups + (open ? 1 : -1))
  }

  function setDragging(index, dragging) {
    var next = draggingFlags.slice()
    next[index] = dragging
    draggingFlags = next
  }

  function bandValue(index) {
    return root.pendingBands.length > index ? root.pendingBands[index] : 0
  }

  function moveBand(index, rawValue) {
    var next = root.pendingBands.slice()
    next[index] = rawValue
    root.pendingBands = next
  }

  // Only to the headphones the bands came from: the other seven are theirs.
  // A drag held while other headphones connected is dropped, and theirs
  // shown. PanelSlider ends the drag before it reports the release, so the
  // bands can't be synced any earlier than here.
  function commitBands() {
    if (root.bandsMac !== deviceMac()) {
      syncBands()
      return
    }
    setSetting("volumeAdjustments", root.pendingBands.slice())
  }

  onOpenedChanged: {
    root.namingProfile = false
    root.deleteArmed = false
    if (!opened) return
    root.writeError = ""
    refresh()
  }

  Component.onCompleted: refresh()

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Process {
    id: statusProc
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.updateStatus(text) }
    onExited: {
      if (!root.refreshQueued) return
      root.refreshQueued = false
      root.refresh()
    }
  }

  Process {
    id: setProc
    stdout: StdioCollector { id: setOut; waitForEnd: true }
    stderr: StdioCollector { id: setErr; waitForEnd: true }
    onExited: function(exitCode, exitStatus) { root.finishWrite(exitCode, exitStatus) }
  }

  Timer {
    id: refreshTimer
    interval: 500
    repeat: false
    onTriggered: root.refresh()
  }

  Timer {
    id: disarmTimer
    interval: 4000
    repeat: false
    onTriggered: root.deleteArmed = false
  }

  // Paused while a slider is held so a status read can't hold the device
  // when the drag's value is written.
  Timer {
    interval: 12000
    running: !root.anyDragging
    repeat: true
    onTriggered: root.refresh()
  }

  Component {
    id: settingRow

    SettingControl {
      id: row
      required property string modelData
      width: parent ? parent.width : 0
      setting: root.settingFor(modelData)
      value: root.values[modelData]
      label: Model.label(modelData)
      bar: root.bar
      adapter: root.status.adapter || ""
      kept: root.keptDevices
      headphones: root.shownMac
      flickable: scrollArea.contentItem
      onEdited: function(v) { root.setSetting(row.modelData, v) }
      onForget: function(mac) { root.forgetDevice(row.modelData, mac) }
      onPopupOpenChanged: root.notePopup(popupOpen)
      Component.onDestruction: if (popupOpen) root.notePopup(false)
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰋋"
    dimmed: !root.connected
    tooltipText: root.connected ? root.deviceName
      : root.missingCli ? "OpenSCQ30 isn't installed"
      : (root.unrecognized !== "" ? root.unrecognized + ": model not recognized by OpenSCQ30" : "No Soundcore headphones connected")
    onPressed: function(b) { root.toggle() }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    // Wider by the scroll bar's room when it shows, so the content keeps its
    // width: a row of choices can't shrink to fit.
    contentWidth: panel.fittedContentWidth(Style.space(360) + scrollArea.barRoom)
    contentHeight: panel.fittedContentHeight(panelColumn.implicitHeight, Style.space(560))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      // Let an open dropdown or the profile name field have the keys.
      blocked: root.openPopups > 0 || profileDropdown.popupOpen || profileName.activeFocus
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      ScrollView {
        id: scrollArea
        anchors.fill: parent
        clip: true
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
        // Shown for as long as there's more to scroll to, not only while
        // scrolling, so it's clear the panel goes on below. It's drawn over
        // the content, so the content keeps clear of it.
        readonly property bool overflows: panelColumn.implicitHeight > height
        readonly property real barRoom: overflows ? ScrollBar.vertical.width + Style.space(8) : 0
        rightPadding: barRoom
        ScrollBar.vertical.policy: overflows ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff

        // The scroll area clips at its own edges, and on a fractionally
        // scaled screen that edge rounds to whole pixels; a control's 1px
        // border right on it is cut away or kept depending on where the panel
        // happens to sit. The content keeps a little clear of both edges.
        readonly property real edgeInset: Style.space(2)
        contentWidth: availableWidth

        Column {
          id: panelColumn
          x: scrollArea.edgeInset
          width: scrollArea.availableWidth - 2 * scrollArea.edgeInset
          spacing: Style.space(14)

          PanelHero {
            width: parent.width
            title: root.deviceName
            meta: root.connected ? root.modelName : "Disconnected"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            iconComponent: Component {
              Text {
                textFormat: Text.PlainText
                text: "󰋋"
                color: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.display
                opacity: root.connected ? 1.0 : 0.4
              }
            }
          }

          // Each battery as an icon, its name and a percentage, like
          // Omarchy's own battery indicator; red when it's running low.
          Flow {
            visible: root.connected && root.batteryList.length > 0
            width: parent.width
            spacing: Style.space(18)

            Repeater {
              model: root.connected ? root.batteryList : []

              Row {
                required property var modelData
                spacing: Style.space(6)

                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  text: modelData.icon
                  color: modelData.low ? root.bar.urgent : root.bar.foreground
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.body
                }

                Text {
                  visible: modelData.name !== ""
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  text: modelData.name
                  color: Qt.darker(root.bar.foreground, 1.3)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }

                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  text: modelData.text
                  color: modelData.low ? root.bar.urgent : root.bar.foreground
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }
              }
            }
          }

          Text {
            visible: !root.connected
            width: parent.width
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            text: root.missingCli
              ? "This widget talks to your headphones through OpenSCQ30, which isn't installed."
              : root.unrecognized !== ""
              ? "“" + root.unrecognized + "” is connected, but OpenSCQ30 doesn't recognize its model, so it can't be controlled here."
              : "Connect your Soundcore headphones over Bluetooth to control them here."
            color: Qt.darker(root.bar.foreground, 1.3)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          Button {
            visible: !root.connected && root.missingCli
            text: "Install OpenSCQ30"
            bordered: true
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            onClicked: root.installOpenscq30()
          }

          Text {
            visible: root.connected && root.errorText !== ""
            width: parent.width
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            text: root.errorText
            color: root.bar.urgent
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          Text {
            visible: root.connected && !root.detailed && root.readError === ""
            width: parent.width
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            text: "Reading settings from your headphones…"
            color: Qt.darker(root.bar.foreground, 1.3)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          Text {
            visible: root.connected && root.detailed && !root.hasControls && root.readError === ""
            width: parent.width
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            text: "This model doesn't have any settings OpenSCQ30 can change yet."
            color: Qt.darker(root.bar.foreground, 1.3)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          // ---------- Sound mode ----------
          PanelSeparator {
            visible: root.connected && root.hasSoundModes
            foreground: root.bar.foreground
          }

          Column {
            visible: root.connected && root.hasSoundModes
            width: parent.width
            spacing: Style.space(12)

            Repeater {
              model: root.soundRowIds
              delegate: settingRow
            }
          }

          // ---------- Equalizer ----------
          PanelSeparator {
            visible: root.connected && root.hasEqualizer
            foreground: root.bar.foreground
          }

          Column {
            visible: root.connected && root.hasEqualizer
            width: parent.width
            spacing: Style.space(12)

            Repeater {
              model: root.eqRowIds
              delegate: settingRow
            }

            Column {
              visible: !!root.customSetting
              width: parent.width
              spacing: Style.space(6)

              PanelSectionHeader {
                text: "MY EQ PROFILES"
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
              }

              Dropdown {
                id: profileDropdown
                visible: root.profileOptions.length > 0 && !root.namingProfile
                width: parent.width
                showLabel: false
                options: root.profileOptions
                value: root.customValue
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                onChanged: function(v) {
                  if (v !== "") root.setSetting("customEqualizerProfile", v)
                  // Dropdown assigns its own `value` when an option is picked,
                  // which would otherwise break the binding above for good.
                  profileDropdown.value = Qt.binding(function() { return root.customValue })
                }
              }

              Row {
                visible: !root.namingProfile
                spacing: Style.space(8)

                Button {
                  text: "Save current EQ…"
                  bordered: true
                  foreground: root.bar.foreground
                  fontFamily: root.bar.fontFamily
                  onClicked: root.startNaming()
                }

                Button {
                  visible: root.customValue !== ""
                  text: root.deleteArmed ? "Delete “" + root.customValue + "”?" : "Delete"
                  bordered: true
                  foreground: root.deleteArmed ? root.bar.urgent : root.bar.foreground
                  fontFamily: root.bar.fontFamily
                  onClicked: root.deleteProfile()
                }
              }

              Row {
                visible: root.namingProfile
                width: parent.width
                spacing: Style.space(8)

                PlainTextField {
                  id: profileName
                  width: parent.width - saveButton.width - cancelButton.width - 2 * parent.spacing
                  placeholderText: "Profile name"
                  maximumLength: 64
                  foreground: root.bar.foreground
                  fontFamily: root.bar.fontFamily
                  onAccepted: root.saveProfile(text)
                  onEscapePressed: root.stopNaming()
                }

                Button {
                  id: saveButton
                  text: "Save"
                  bordered: true
                  foreground: root.bar.foreground
                  fontFamily: root.bar.fontFamily
                  onClicked: root.saveProfile(profileName.text)
                }

                Button {
                  id: cancelButton
                  text: "Cancel"
                  bordered: true
                  foreground: root.bar.foreground
                  fontFamily: root.bar.fontFamily
                  onClicked: root.stopNaming()
                }
              }
            }

            // Collapsed like the sections below, since its eight bands are
            // most of the panel's height.
            Column {
              id: customEq
              readonly property bool expanded: !!root.expandedSections.customEq
              visible: !!root.eqSetting
              width: parent.width
              spacing: Style.space(10)

              SectionHeader {
                title: root.eqReadOnly ? "EQ bands" : "Custom EQ"
                expanded: customEq.expanded
                bar: root.bar
                onToggled: root.toggleSection("customEq")
              }

              Text {
                visible: customEq.expanded && root.eqReadOnly
                width: parent.width
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                text: "This model only has presets, so the bands show the active one and can't be changed."
                color: Qt.darker(root.bar.foreground, 1.3)
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.bodySmall
              }

              Repeater {
                model: root.eqSetting && customEq.expanded ? root.eqSetting.setting.bandHz.length : 0

                Column {
                  id: bandRow
                  required property int index
                  width: panelColumn.width
                  spacing: Style.space(2)

                  readonly property real fd: root.eqSetting.setting.fractionDigits
                  readonly property real stepsPerDb: Math.pow(10, fd)
                  readonly property real rawValue: root.bandValue(index)

                  Row {
                    width: parent.width

                    Text {
                      textFormat: Text.PlainText
                      text: Model.formatBandLabel(root.eqSetting.setting.bandHz[bandRow.index])
                      color: root.bar.foreground
                      font.family: root.bar.fontFamily
                      font.pixelSize: Style.font.caption
                      width: parent.width - dbLabel.implicitWidth
                    }

                    Text {
                      id: dbLabel
                      textFormat: Text.PlainText
                      text: (bandRow.rawValue / bandRow.stepsPerDb).toFixed(bandRow.fd) + " dB"
                      color: Qt.darker(root.bar.foreground, 1.3)
                      font.family: root.bar.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }

                  PanelSlider {
                    bar: root.bar
                    width: parent.width
                    enabled: !root.eqReadOnly
                    opacity: root.eqReadOnly ? 0.5 : 1.0
                    minimum: root.eqSetting.setting.min
                    maximum: root.eqSetting.setting.max
                    step: 1
                    integer: true
                    value: bandRow.rawValue

                    onMoved: function(v) { root.moveBand(bandRow.index, v) }
                    onDraggingChanged: root.setDragging(bandRow.index, dragging)
                    onReleased: function(v) {
                      root.moveBand(bandRow.index, v)
                      root.commitBands()
                    }

                    WheelScroll {
                      flickable: scrollArea.contentItem
                    }
                  }
                }
              }
            }
          }

          // ---------- Other categories ----------
          Repeater {
            model: root.connected ? root.sectionList : []

            Column {
              id: section
              required property var modelData
              readonly property bool expanded: !!root.expandedSections[modelData.id]
              width: panelColumn.width
              spacing: Style.space(12)

              PanelSeparator {
                foreground: root.bar.foreground
              }

              SectionHeader {
                title: section.modelData.title
                expanded: section.expanded
                bar: root.bar
                onToggled: root.toggleSection(section.modelData.id)
              }

              Column {
                visible: section.expanded
                width: parent.width
                spacing: Style.space(12)

                Repeater {
                  model: section.expanded ? section.modelData.rows : []
                  delegate: settingRow
                }
              }
            }
          }
        }
      }
    }
  }
}
