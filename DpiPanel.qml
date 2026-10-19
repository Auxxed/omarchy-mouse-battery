import QtQuick
import qs.Commons
import qs.Ui

// Left-click popup: battery lines plus a DPI dropdown. The bar widget owns
// the helper process; this file only renders its state and forwards picks.
Panel {
  id: root
  moduleName: "auxxed.mouse-battery"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root
  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property bool canOpen: bar !== null && anchorItem !== null

  readonly property int dpi: hostWidget ? hostWidget.dpi : -1
  readonly property var dpiOptions: hostWidget ? hostWidget.dpiOptions : []

  function open() {
    if (!canOpen) return
    if (hostWidget) hostWidget.refreshDpi()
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
    contentWidth: panel.fittedContentWidth(Style.space(260))
    contentHeight: panel.fittedContentHeight(content.implicitHeight, Style.space(420))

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
          textFormat: Text.PlainText
          text: root.hostWidget && root.hostWidget.tip !== "" ? root.hostWidget.tip : "No devices reporting"
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          wrapMode: Text.Wrap
        }

        PanelSeparator { width: parent.width; foreground: root.foreground }

        Dropdown {
          id: dpiDropdown
          width: parent.width
          label: "Mouse DPI"
          enabled: root.dpi > 0 && root.dpiOptions.length > 0
          opacity: enabled ? 1 : 0.5
          foreground: root.foreground
          fontFamily: root.fontFamily
          options: root.dpiOptions
          value: root.dpi > 0 ? String(root.dpi) : ""
          onChanged: function(v) { if (root.hostWidget) root.hostWidget.setDpi(Number(v)) }
        }

        Text {
          width: parent.width
          visible: text !== ""
          textFormat: Text.PlainText
          text: root.hostWidget ? root.hostWidget.dpiNote : ""
          color: Qt.darker(root.foreground, 1.4)
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.Wrap
        }
      }
    }
  }
}
