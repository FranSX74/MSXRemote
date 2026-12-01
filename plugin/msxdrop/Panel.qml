import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// MSXDrop: send files from this PC to an MSX over UNAPI TCP/IP.
// All state comes from `msxdrop status --json`; every action is a
// `msxdrop` subcommand with fixed arguments (ids are numbers).
Panel {
  id: root
  moduleName: "msxdrop"
  ipcTarget: "msxdrop"
  manageIpc: false

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property string cli: Quickshell.env("HOME") + "/.local/bin/msxdrop"
  property var st: ({ running: false })
  property bool busy: toggleProc.running
  readonly property bool running: st.running === true
  readonly property var msx: running && st.msx ? st.msx : ({ connected: false })
  readonly property var remote: running && st.remote ? st.remote : ({ connected: false })
  readonly property var incoming: running && st.incoming ? st.incoming.slice(0, 6) : []
  readonly property string inbox: running && st.inbox ? String(st.inbox) : ""
  readonly property var queue: running && st.queue ? st.queue : []
  readonly property var history: running && st.history ? st.history.slice(0, 6) : []
  readonly property var current: queue.length > 0 && queue[0].status === "sending" ? queue[0] : null
  readonly property bool receiving: incoming.some(function(u) { return u.status === "receiving" })
  readonly property int percent: current && current.size > 0 ? Math.floor(100 * current.done / current.size) : 0

  // Bar icon, white on transparent, painted in the bar colour.
  //   logo:  MSX logo with a download arrow over the S
  //   text:  MSX logo with DROP spelled out under it, same width
  //   lens:  a drop with the MSX logo seen through it
  //   steam: a thin MSX logo over a drop
  readonly property string iconStyle: "text"
  readonly property var icons: ({
    logo:  { source: "msx-drop.svg",       ratio: 455 / 162 },
    text:  { source: "msx-drop-text.png",  ratio: 371 / 192, height: 6 },
    lens:  { source: "msx-drop-lens.png",  ratio: 89 / 128, height: 3 },
    steam: { source: "msx-drop-steam.png", ratio: 89 / 128, height: 3 }
  })
  readonly property var icon: icons[iconStyle] || icons.logo
  readonly property real logoRatio: icon.ratio

  function refresh() {
    if (!statusProc.running) statusProc.running = true
  }

  function run(args) {
    if (actionProc.running) return
    actionProc.command = [root.cli].concat(args)
    actionProc.running = true
  }

  function toggleRunning() {
    if (toggleProc.running) return
    toggleProc.command = [root.cli, root.running ? "off" : "on"]
    toggleProc.running = true
  }

  function pickFiles() {
    if (!root.running) return
    root.close()
    pickProc.running = true
  }

  // MSXR (the resident agent in BASIC): type the clipboard, or open a console
  function pasteToMsx() {
    if (!root.remote.connected || pasteProc.running) return
    pasteProc.running = true
  }

  function openConsole() {
    if (!root.remote.connected) return
    root.close()
    consoleProc.running = true
  }

  function parseStatus(text) {
    try {
      var s = JSON.parse(text)
      if (s && typeof s === "object") root.st = s
    } catch (e) {
      root.st = { running: false }
    }
  }

  function human(n) {
    n = Number(n) || 0
    if (n < 1024) return Commons.I18n.formatNumber(n) + " B"
    if (n < 1048576) return Commons.I18n.formatNumber(n / 1024, 1) + " KB"
    return Commons.I18n.formatNumber(n / 1048576, 1) + " MB"
  }

  function statusLine() {
    if (!root.running) return strings.t("off")
    if (root.current) return strings.t("sending").arg(root.current.name)
    var rx = root.incoming.filter(function(u) { return u.status === "receiving" })
    if (rx.length > 0) return strings.t("receiving").arg(rx[0].name)
    if (root.msx.connected) return strings.t("connected").arg(String(root.msx.ip || ""))
    return strings.t("waiting")
  }

  function serverAddress() {
    if (!root.running) return ""
    if (root.st.ap && root.st.ap.active && root.st.ap.ip) return String(root.st.ap.ip)
    var a = root.st.addresses || []
    return a.length > 0 ? String(a[0].ip) : ""
  }

  function stateLabel(s) {
    return strings.t("state." + s)
  }

  ShellIpc {
    target: "msxdrop"
    function open() { root.open() }
    function close() { root.close() }
    function show() { root.open() }
    function hide() { root.close() }
    function toggle() { root.toggle() }
    function send() { root.pickFiles() }
  }

  onOpenedChanged: if (opened) refresh()

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Process {
    id: statusProc
    command: [root.cli, "status", "--json"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.parseStatus(text) }
  }

  Process { id: actionProc; onExited: root.refresh() }
  Process { id: toggleProc; onExited: root.refresh() }
  Process { id: pasteProc; command: [root.cli, "remote", "paste"]; onExited: root.refresh() }
  Process {
    id: consoleProc
    command: ["omarchy-launch-or-focus-tui", "--app-id=org.omarchy.msxdrop-console", root.cli, "remote", "console"]
  }
  Process { id: pickProc; command: [root.cli, "pick"]; onExited: root.refresh() }

  Timer {
    interval: root.opened || root.current || root.receiving ? 1000 : 3000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    hasVisualContent: true
    opacity: root.running ? 1.0 : 0.45
    // Extra height over a glyph icon: two-line and drop icons need it to stay legible.
    readonly property real logoHeight: Math.min(Style.bar.iconSize + (root.icon.height || 0),
      vertical ? (Style.bar.iconSlot - Style.space(6)) / root.logoRatio : 1e6)
    readonly property bool showPercent: root.current !== null && !vertical
    slotSize: vertical ? Style.bar.iconSlot
      : logoRow.implicitWidth + Style.space(12)
    tooltipText: ""

    Row {
      id: logoRow
      anchors.centerIn: parent
      spacing: Style.space(4)
      scale: button.pressScale

      MsxLogo {
        anchors.verticalCenter: parent.verticalCenter
        height: button.logoHeight
        color: button.foreground
      }

      Text {
        visible: button.showPercent
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: Commons.I18n.formatNumber(root.percent) + "%"
        color: button.foreground
        font.family: root.bar.fontFamily
        font.pixelSize: Style.bar.iconFont
      }
    }
    onPressed: function(b) {
      if (b === Qt.RightButton) root.toggleRunning()
      else if (b === Qt.MiddleButton) root.pickFiles()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      onActivateRequested: root.pickFiles()
      onCloseRequested: root.close()
      onTabRequested: function(direction) {
        if (root.bar && typeof root.bar.switchPanelFrom === "function") root.bar.switchPanelFrom(root, direction)
      }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(12)

        PanelHero {
          id: hero
          width: parent.width
          title: "MSXDrop"
          meta: root.statusLine()
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          iconOpacity: root.running ? 1.0 : 0.5
          iconComponent: Component {
            MsxLogo { height: Style.font.display * 0.75; color: root.bar.foreground }
          }
          trailingControl: Component {
            ToggleSwitch {
              checked: root.running
              busy: root.busy
              foreground: root.bar.foreground
              onToggled: root.toggleRunning()
            }
          }
        }

        InfoText {
          visible: root.running && root.serverAddress() !== ""
          text: strings.t("hint").arg(root.serverAddress())
        }

        InfoText {
          visible: root.running && !!(root.st.ap && root.st.ap.error)
          text: strings.t("apError").arg(String(root.st.ap && root.st.ap.error ? root.st.ap.error : ""))
        }

        Button {
          width: parent.width
          visible: root.running
          iconText: "󰈔"
          text: strings.t("sendFiles")
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          bordered: true
          onClicked: root.pickFiles()
        }

        PanelSeparator { visible: root.remote.connected; foreground: root.bar.foreground }

        PanelSectionHeader {
          visible: root.remote.connected
          text: strings.t("remote").arg(String(root.remote.ip || ""))
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
        }

        Row {
          visible: root.remote.connected
          width: parent.width
          spacing: Style.space(8)
          Button {
            width: (parent.width - parent.spacing) / 2
            iconText: "󰆒"
            text: pasteProc.running ? strings.t("typing") : strings.t("paste")
            tooltipText: strings.t("pasteHint")
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            bordered: true
            onClicked: root.pasteToMsx()
          }
          Button {
            width: (parent.width - parent.spacing) / 2
            iconText: "󰆍"
            text: strings.t("console")
            tooltipText: strings.t("consoleHint")
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            bordered: true
            onClicked: root.openConsole()
          }
        }

        PanelSeparator { visible: root.queue.length > 0; foreground: root.bar.foreground }

        PanelSectionHeader {
          visible: root.queue.length > 0
          text: strings.t("queue")
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
        }

        Repeater {
          model: root.queue
          Column {
            required property var modelData
            width: column.width
            spacing: Style.space(4)

            Row {
              width: parent.width
              spacing: Style.space(8)
              InfoText {
                width: parent.width - cancelButton.width - parent.spacing
                text: modelData.name + "  ·  " + root.human(modelData.size)
                  + (modelData.retries > 0 ? "  ·  " + strings.tn("retries", modelData.retries).arg(modelData.retries) : "")
                elide: Text.ElideRight
                opacity: 1.0
              }
              Button {
                id: cancelButton
                iconText: "󰅖"
                tooltipText: strings.t("cancel")
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                onClicked: root.run(["cancel", String(modelData.id)])
              }
            }

            Item {
              width: parent.width
              height: Style.space(6)
              Rectangle {
                id: track
                anchors.fill: parent
                radius: height / 2
                color: Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.12)
              }
              Rectangle {
                height: track.height
                radius: track.radius
                color: root.bar.foreground
                width: modelData.size > 0 ? Math.max(track.height, track.width * modelData.done / modelData.size) : 0
                Behavior on width { NumberAnimation { duration: Style.duration(250); easing.type: Easing.OutCubic } }
              }
            }
          }
        }

        // Files the MSX sends with MSXSEND
        PanelSeparator { visible: root.running; foreground: root.bar.foreground }

        Row {
          visible: root.running
          width: parent.width
          spacing: Style.space(8)
          PanelSectionHeader {
            width: parent.width - openInbox.width - pickInbox.width - 2 * parent.spacing
            anchors.verticalCenter: parent.verticalCenter
            text: strings.t("fromMsx")
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
          }
          Button {
            id: openInbox
            iconText: "󰉋"
            tooltipText: strings.t("openInbox")
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            onClicked: { root.close(); root.run(["inbox", "--open"]) }
          }
          Button {
            id: pickInbox
            iconText: "󰉖"
            tooltipText: strings.t("pickInbox")
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            onClicked: { root.close(); root.run(["inbox", "--pick"]) }
          }
        }

        InfoText {
          visible: root.running
          text: root.incoming.length > 0 ? root.inbox : strings.t("inboxHint").arg(root.inbox)
          elide: Text.ElideMiddle
          wrapMode: root.incoming.length > 0 ? Text.NoWrap : Text.Wrap
        }

        Repeater {
          model: root.incoming
          Column {
            required property var modelData
            width: column.width
            spacing: Style.space(4)
            InfoText {
              text: modelData.name + "  ·  " + (modelData.status === "receiving"
                ? root.human(modelData.done) + " / " + root.human(modelData.size)
                : root.human(modelData.size) + "  ·  " + strings.t("in." + modelData.status))
              elide: Text.ElideRight
              wrapMode: Text.NoWrap
              opacity: modelData.status === "ok" ? 0.6 : 1.0
            }
            Item {
              visible: modelData.status === "receiving"
              width: parent.width
              height: Style.space(6)
              Rectangle {
                id: inTrack
                anchors.fill: parent
                radius: height / 2
                color: Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.12)
              }
              Rectangle {
                height: inTrack.height
                radius: inTrack.radius
                color: root.bar.foreground
                width: modelData.size > 0 ? Math.max(inTrack.height, inTrack.width * modelData.done / modelData.size) : 0
                Behavior on width { NumberAnimation { duration: Style.duration(250); easing.type: Easing.OutCubic } }
              }
            }
          }
        }

        PanelSeparator { visible: root.history.length > 0; foreground: root.bar.foreground }

        PanelSectionHeader {
          visible: root.history.length > 0
          text: strings.t("recent")
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
        }

        Repeater {
          model: root.history
          Row {
            required property var modelData
            width: column.width
            spacing: Style.space(8)
            readonly property bool canRetry: modelData.status !== "ok"

            InfoText {
              width: parent.width - (retryButton.visible ? retryButton.width + parent.spacing : 0)
              text: modelData.name + "  ·  " + root.stateLabel(modelData.status)
              elide: Text.ElideRight
              opacity: modelData.status === "ok" ? 0.6 : 1.0
            }
            Button {
              id: retryButton
              visible: parent.canRetry && root.running
              iconText: "󰑐"
              tooltipText: modelData.status === "exist" ? strings.t("overwrite") : strings.t("resend")
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              onClicked: root.run(modelData.status === "exist"
                ? ["resend", String(modelData.id), "--overwrite"]
                : ["resend", String(modelData.id)])
            }
          }
        }
      }
    }
  }

  // The logo painted in any colour: a rectangle masked by the white SVG.
  component MsxLogo: Item {
    property color color: "white"
    width: height * root.logoRatio
    implicitWidth: width
    implicitHeight: height

    Image {
      id: logoMask
      anchors.fill: parent
      source: Qt.resolvedUrl(root.icon.source)
      sourceSize: Qt.size(Math.ceil(width * 3), Math.ceil(height * 3))
      smooth: true
      mipmap: true
      visible: false
      layer.enabled: true
    }
    Rectangle {
      anchors.fill: parent
      color: parent.color
      layer.enabled: true
      layer.effect: MultiEffect {
        maskEnabled: true
        maskSource: logoMask
        maskThresholdMin: 0.5
        maskSpreadAtMin: 1.0
      }
    }
  }

  component InfoText: Text {
    textFormat: Text.PlainText
    width: parent ? parent.width : 0
    wrapMode: Text.Wrap
    color: root.bar.foreground
    opacity: 0.7
    font.family: root.bar.fontFamily
    font.pixelSize: Style.font.bodySmall
  }
}
