import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Left-click popup: one row per device with a charge bar, then the mouse
// DPI picker. The bar widget owns the helper processes; this file only
// renders their state and forwards picks.
Panel {
  id: root
  moduleName: "auxxed.mouse-battery"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color dimmed: Util.alpha(foreground, 0.6)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property bool canOpen: bar !== null && anchorItem !== null

  readonly property var devices: hostWidget ? hostWidget.devices : []
  readonly property int dpi: hostWidget ? hostWidget.dpi : -1
  readonly property var dpiOptions: hostWidget ? hostWidget.dpiOptions : []
  readonly property bool dpiBusy: hostWidget ? hostWidget.dpiBusy === true : false
  readonly property bool hostMode: hostWidget ? hostWidget.dpiOnboard === 0 : false
  readonly property string dpiState: hostWidget ? hostWidget.dpiState : ""
  // The picker shows only while a Logitech mouse with adjustable DPI
  // answers; other mice never see it. A sleeping one keeps its presets in
  // Settings, and its device row says it is asleep.
  readonly property bool showDpi: dpiState === "ready"
  readonly property bool hasDpiMouse: dpiState === "ready" || dpiState === "off"
  readonly property string dpiNote: dpiBusy ? "Talking to the mouse\u2026" : ""
  readonly property string accelProfile: hostWidget ? hostWidget.accelProfile : ""
  readonly property bool accelKnown: accelProfile === "flat" || accelProfile === "adaptive"
  readonly property bool accelOn: accelProfile === "adaptive"
  readonly property bool accelBusy: hostWidget ? hostWidget.accelBusy === true : false
  readonly property bool needsAccess: hostWidget ? hostWidget.needsAccess === true : false
  readonly property bool waitingForAccess: hostWidget ? hostWidget.setupWatchRunning === true : false
  property bool showSettings: false

  // Common sensor steps offered as DPI presets, plus whatever the settings
  // already hold.
  readonly property var presetChoices: [400, 800, 1000, 1200, 1600, 2000, 2400, 3200,
    4000, 6400, 8000, 12800, 16000, 25600, 32000]
  readonly property var presetOptions: {
    var list = presetChoices.slice()
    var current = hostWidget ? hostWidget.dpiPresets : []
    for (var i = 0; i < current.length; i++)
      if (list.indexOf(current[i]) < 0) list.push(current[i])
    list.sort(function(a, b) { return a - b })
    var opts = []
    for (var j = 0; j < list.length; j++)
      opts.push({ value: String(list[j]), label: list[j] + " DPI" })
    return opts
  }
  readonly property var presetValues: {
    var current = hostWidget ? hostWidget.dpiPresets : []
    var out = []
    for (var i = 0; i < current.length; i++) out.push(String(current[i]))
    return out
  }
  readonly property var lowOptions: {
    var list = [10, 15, 20, 25, 30]
    var current = hostWidget ? hostWidget.lowPercent : 20
    if (list.indexOf(current) < 0) list.push(current)
    list.sort(function(a, b) { return a - b })
    var opts = []
    for (var i = 0; i < list.length; i++)
      opts.push({ value: String(list[i]), label: list[i] + "%" })
    return opts
  }
  readonly property bool popupOpen: dpiDropdown.popupOpen || lowDropdown.popupOpen || presetSelect.popupOpen

  function open() {
    if (!canOpen) return
    if (hostWidget) {
      hostWidget.refreshDpi()
      hostWidget.refreshAccel()
      hostWidget.refreshHeadset()
      hostWidget.refreshController()
    }
    root.controller.show()
  }

  function close() {
    dpiDropdown.close()
    lowDropdown.close()
    presetSelect.close()
    root.controller.hide()
  }

  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.barIdentity, direction)
    return false
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(280))
    contentHeight: panel.fittedContentHeight(content.implicitHeight, Style.space(720))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: root.popupOpen
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onActivateRequested: if (dpiDropdown.visible && dpiDropdown.enabled) dpiDropdown.open()

      Column {
        id: content
        width: parent.width
        spacing: Style.space(10)

        PanelSectionHeader {
          width: parent.width
          text: "Mouse, headset & controller"
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        Text {
          width: parent.width
          visible: root.devices.length === 0
          textFormat: Text.PlainText
          text: "Nothing is reporting. Move the mouse or switch the headset or controller on, and it shows up here."
          color: root.dimmed
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          wrapMode: Text.Wrap
        }

        Repeater {
          model: root.devices

          delegate: Column {
            id: row
            required property var modelData
            readonly property bool live: modelData.percent >= 0
            readonly property color tone: modelData.low ? Commons.Color.urgent : root.foreground
            width: content.width
            spacing: Style.space(4)

            Item {
              width: parent.width
              height: Math.max(nameText.implicitHeight, pctText.implicitHeight)

              Text {
                id: nameText
                anchors.left: parent.left
                anchors.right: pctText.left
                anchors.rightMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: row.modelData.glyph + "  " + row.modelData.name
                elide: Text.ElideRight
                color: row.live ? root.foreground : root.dimmed
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }

              Text {
                id: pctText
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: row.live ? row.modelData.percent + "%" : ""
                color: row.tone
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                font.bold: true
              }
            }

            Rectangle {
              visible: row.live
              width: parent.width
              height: Style.space(4)
              radius: height / 2
              color: Util.alpha(root.foreground, 0.15)

              Rectangle {
                width: parent.width * Math.max(0, Math.min(100, row.modelData.percent)) / 100
                height: parent.height
                radius: parent.radius
                color: row.modelData.charging && !row.modelData.low ? Commons.Color.accent : row.tone
              }
            }

            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: row.modelData.status
              color: row.modelData.low ? Commons.Color.urgent : root.dimmed
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.Wrap
            }
          }
        }

        Button {
          width: parent.width
          visible: root.needsAccess && root.hostWidget && root.hostWidget.canRunSetup
          enabled: !root.waitingForAccess
          opacity: enabled ? 1 : 0.5
          bordered: true
          iconText: "\u{F0306}"
          text: root.waitingForAccess ? "Waiting for access\u2026" : "Allow access\u2026"
          foreground: root.foreground
          fontFamily: root.fontFamily
          onClicked: if (root.hostWidget) root.hostWidget.runSetup()
        }

        Text {
          width: parent.width
          visible: root.needsAccess
          textFormat: Text.PlainText
          text: "Opens a terminal that installs the udev rules for the HS80 and the Logitech receiver. It asks for your password once."
          color: root.dimmed
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.Wrap
        }

        PanelSeparator { width: parent.width; foreground: root.foreground; visible: root.showDpi || root.accelKnown }

        Dropdown {
          id: dpiDropdown
          width: parent.width
          visible: root.showDpi
          label: "Mouse DPI"
          enabled: root.dpi > 0 && root.dpiOptions.length > 0 && !root.dpiBusy
          opacity: enabled ? 1 : 0.5
          foreground: root.foreground
          fontFamily: root.fontFamily
          options: root.dpiOptions
          value: root.dpi > 0 ? String(root.dpi) : ""
          onChanged: function(v) { if (root.hostWidget) root.hostWidget.setDpi(Number(v)) }
        }

        Text {
          width: parent.width
          visible: root.showDpi && root.hostMode && !root.dpiBusy
          textFormat: Text.PlainText
          text: "Set from here, so the mouse's saved profile is paused until it power-cycles."
          color: root.dimmed
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.Wrap
        }

        Button {
          visible: root.showDpi && root.hostMode
          enabled: !root.dpiBusy
          opacity: enabled ? 1 : 0.5
          bordered: true
          text: "Use the mouse's own profile"
          foreground: root.foreground
          fontFamily: root.fontFamily
          onClicked: if (root.hostWidget) root.hostWidget.restoreOnboard()
        }

        Text {
          width: parent.width
          visible: root.showDpi && text !== ""
          textFormat: Text.PlainText
          text: root.dpiNote
          color: root.dimmed
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.Wrap
        }

        Toggle {
          width: parent.width
          visible: root.accelKnown
          enabled: !root.accelBusy
          opacity: enabled ? 1 : 0.5
          label: "Mouse acceleration"
          description: root.accelOn ? "Adaptive (faster moves go farther)" : "Off (flat 1:1 pointer movement)"
          checked: root.accelOn
          foreground: root.foreground
          fontFamily: root.fontFamily
          onClicked: if (root.hostWidget) root.hostWidget.toggleAccel()
        }

        PanelSeparator { width: parent.width; foreground: root.foreground }

        Button {
          width: parent.width
          leftAlign: true
          iconText: root.showSettings ? "\u{F0140}" : "\u{F0142}"
          text: "Settings"
          foreground: root.foreground
          fontFamily: root.fontFamily
          onClicked: root.showSettings = !root.showSettings
        }

        Column {
          width: parent.width
          visible: root.showSettings
          spacing: Style.space(8)

          Toggle {
            width: parent.width
            label: "Low battery alert"
            description: "Once per discharge, off the charger"
            checked: root.hostWidget ? root.hostWidget.notifyLow : true
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: if (root.hostWidget) root.hostWidget.saveSettings({ notifyLow: !root.hostWidget.notifyLow })
          }

          Dropdown {
            id: lowDropdown
            width: parent.width
            label: "Low battery at"
            foreground: root.foreground
            fontFamily: root.fontFamily
            options: root.lowOptions
            value: root.hostWidget ? String(root.hostWidget.lowPercent) : "20"
            onChanged: function(v) { if (root.hostWidget) root.hostWidget.saveSettings({ lowPercent: Number(v) }) }
          }

          Toggle {
            width: parent.width
            label: "Charged alert"
            description: "When a charging device reaches full"
            checked: root.hostWidget ? root.hostWidget.notifyFull : true
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: if (root.hostWidget) root.hostWidget.saveSettings({ notifyFull: !root.hostWidget.notifyFull })
          }

          MultiSelect {
            id: presetSelect
            width: parent.width
            visible: root.hasDpiMouse
            label: "DPI presets"
            foreground: root.foreground
            fontFamily: root.fontFamily
            options: root.presetOptions
            values: root.presetValues
            noSelectionText: "Current DPI only"
            onChanged: function(values) { if (root.hostWidget) root.hostWidget.saveDpiPresets(values) }
          }
        }
      }
    }
  }
}
