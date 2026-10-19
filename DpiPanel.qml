import QtQuick
import qs.Commons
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
  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property color dimmed: Util.alpha(foreground, 0.6)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property bool canOpen: bar !== null && anchorItem !== null

  readonly property var devices: hostWidget ? hostWidget.devices : []
  readonly property int dpi: hostWidget ? hostWidget.dpi : -1
  readonly property var dpiOptions: hostWidget ? hostWidget.dpiOptions : []
  readonly property bool dpiBusy: hostWidget ? hostWidget.dpiBusy === true : false
  readonly property bool hostMode: hostWidget ? hostWidget.dpiOnboard === 0 : false

  function open() {
    if (!canOpen) return
    if (hostWidget) {
      hostWidget.refreshDpi()
      hostWidget.refreshHeadset()
    }
    root.controller.show()
  }

  function close() {
    dpiDropdown.close()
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
    contentHeight: panel.fittedContentHeight(content.implicitHeight, Style.space(480))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: dpiDropdown.popupOpen
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onActivateRequested: if (dpiDropdown.enabled) dpiDropdown.open()

      Column {
        id: content
        width: parent.width
        spacing: Style.space(10)

        PanelSectionHeader {
          width: parent.width
          text: "Batteries"
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        Text {
          width: parent.width
          visible: root.devices.length === 0
          textFormat: Text.PlainText
          text: "No devices reporting"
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
            readonly property color tone: modelData.low ? Color.urgent : root.foreground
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
                color: row.modelData.charging && !row.modelData.low ? Color.accent : row.tone
              }
            }

            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: row.modelData.status
              color: row.modelData.low ? Color.urgent : root.dimmed
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.Wrap
            }
          }
        }

        PanelSeparator { width: parent.width; foreground: root.foreground }

        Dropdown {
          id: dpiDropdown
          width: parent.width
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
          visible: root.hostMode && !root.dpiBusy
          textFormat: Text.PlainText
          text: "Set from here, so the mouse's saved profile is paused until it power-cycles."
          color: root.dimmed
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.Wrap
        }

        Button {
          visible: root.hostMode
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
          visible: text !== ""
          textFormat: Text.PlainText
          text: root.dpiBusy
            ? "Talking to the mouse…"
            : (root.hostWidget ? root.hostWidget.dpiNote : "")
          color: root.dimmed
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.Wrap
        }
      }
    }
  }
}
