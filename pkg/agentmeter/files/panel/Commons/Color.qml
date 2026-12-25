pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// The palette. Omarchy reads its theme files here; on NomOS the colours, font and corners come
// from the active yami look (~/.config/yami/style.json), with Graphite as the fallback.
QtObject {
  id: root

  property color foreground: "#d4d4d4"
  property color background: "#161616"
  property color accent: "#a3a3a3"
  property color urgent: "#e07a73"
  property color muted: "#b0b0b0"
  property color border: "#303030"
  property color surface: "#1f1f1f"

  // Border.qml looks up optional per-surface overrides here; NomOS has none.
  readonly property var shellValues: ({})

  readonly property QtObject popups: QtObject {
    property color background: root.background
    property color border: root.border
  }
  readonly property QtObject tooltip: QtObject {
    property color background: root.surface
    property color text: root.foreground
    property color border: root.border
  }

  function load(raw) {
    var look = {}
    try { look = JSON.parse(String(raw || "{}")) } catch (e) { return }
    var colors = look.colors || {}
    function pick(name, fallback) {
      return /^#[0-9A-Fa-f]{6}$/.test(String(colors[name] || "")) ? colors[name] : fallback
    }
    foreground = pick("text", foreground)
    background = pick("panel", background)
    accent = pick("accent", accent)
    urgent = pick("warn", urgent)
    muted = pick("textDim", muted)
    border = pick("border", border)
    surface = pick("surface", surface)
    Style.applyLook(look)
  }

  property FileView lookFile: FileView {
    path: (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config") + "/yami/style.json"
    blockLoading: true
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.load(text())
  }
}
