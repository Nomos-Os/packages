import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The window around the panel: a card at the end of the bar where the agents module sits, closed
// by a click anywhere else. Takes the place of Omarchy's KeyboardPanel, which needs Omarchy's bar.
PanelWindow {
  id: root

  property bool open: false
  property int contentWidth: 380
  property int contentHeight: 200
  property bool barAtBottom: false
  readonly property int gap: Style.space(8)
  readonly property int padding: Style.spacing.popupPadding
  default property alias content: holder.data

  signal dismissed()
  signal hidden()

  visible: open || card.opacity > 0
  onVisibleChanged: if (!visible) hidden()
  color: "transparent"
  // Respect the bar's reserved strip: the card starts right below it, and the bar stays clickable.
  exclusionMode: ExclusionMode.Normal
  exclusiveZone: 0
  anchors { top: true; bottom: true; left: true; right: true }

  WlrLayershell.namespace: "agentmeter"
  WlrLayershell.layer: WlrLayer.Overlay
  WlrLayershell.keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

  FileView {
    path: (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config") + "/yami/shell.json"
    printErrors: false
    onLoaded: {
      try { root.barAtBottom = JSON.parse(text()).barPos === "bottom" } catch (e) {}
    }
  }

  MouseArea {
    anchors.fill: parent
    enabled: root.open
    acceptedButtons: Qt.AllButtons
    onPressed: root.dismissed()
  }

  // The same for a click on another screen.
  Variants {
    model: root.open && root.screen ? Quickshell.screens.filter(s => s.name !== root.screen.name) : []

    PanelWindow {
      required property var modelData
      screen: modelData
      color: "transparent"
      exclusionMode: ExclusionMode.Normal
      exclusiveZone: 0
      anchors { top: true; bottom: true; left: true; right: true }
      WlrLayershell.namespace: "agentmeter-dismiss"
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

      MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        onPressed: root.dismissed()
      }
    }
  }

  BorderSurface {
    id: card
    readonly property int inset: (root.padding + 1) * 2

    width: Math.min(root.contentWidth + inset, root.width - root.gap * 2)
    height: Math.min(root.contentHeight + inset, root.height - root.gap * 2)
    x: root.width - width - root.gap
    y: root.barAtBottom ? root.height - height - root.gap : root.gap
    color: Commons.Color.popups.background
    borderSpec: Border.flat(Commons.Color.popups.border, 1)
    radius: Style.cornerRadius
    opacity: root.open ? 1 : 0

    Behavior on opacity {
      NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
    }

    // Clicks on the card stay on the card.
    MouseArea {
      anchors.fill: parent
      acceptedButtons: Qt.AllButtons
    }

    Item {
      id: holder
      anchors.fill: parent
      anchors.margins: card.inset / 2
    }
  }
}
