import QtQuick
import Quickshell.Io

// One agent's usage record, read from the file that `collect` maintains.
// From Omarchy 4.0.6 (shell/plugins/agents/Agent.qml), MIT, see LICENSE.omarchy. Changed for NomOS.
Item {
  id: root
  visible: false

  property string agentId: ""
  property string path: ""
  property var record: null

  FileView {
    path: root.path
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.parse(text())
    onLoadFailed: root.record = null
  }

  function parse(content) {
    try {
      var parsed = JSON.parse(String(content || ""))
      root.record = parsed && typeof parsed === "object" ? parsed : null
    } catch (e) {
      console.warn("agentmeter", "Ignoring bad usage record", root.path, e)
      root.record = null
    }
  }
}
