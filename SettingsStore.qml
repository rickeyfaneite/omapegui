import QtQuick
import Quickshell
import Quickshell.Io
import "Settings.js" as Settings

// OmaPegui's settings: its own entry in ~/.config/omarchy/shell.json.
//
// Read with a read-only FileView (the shell offers plugins no read API), written
// only through the shell's own entry updater (shell.updateEntryInline), and a
// write counts as saved only once the file is seen to hold it. shell.json itself
// is never written from here.
QtObject {
  id: store

  property string pluginId: "io.github.rickeyfaneite.omapegui"
  property var shell: null

  // The entry as last read from disk, and whether the file could be read at all.
  property var diskEntry: null
  property bool readable: false
  // Changes asked for but not yet handed over, and the write waiting to be seen on disk.
  property var pending: ({})
  property var inFlight: null

  readonly property var entry: {
    var e = {}
    var src = [store.diskEntry, store.inFlight, store.pending]
    for (var i = 0; i < src.length; i++) {
      var s = src[i]
      if (!s) continue
      for (var k in s) e[k] = s[k]
    }
    // A key an in-flight or pending write removed (set back to its default) must
    // read as the default now, not as the old disk value.
    var gone = store.inFlight
    if (gone && store.diskEntry) {
      for (var d in Settings.defaults) if (!(d in gone) && !(d in store.pending)) delete e[d]
    }
    return e
  }
  readonly property bool writable: store.readable && !!store.shell && typeof store.shell.updateEntryInline === "function"

  signal saveFailed()

  readonly property string path: Quickshell.env("HOME") + "/.config/omarchy/shell.json"

  function set(key, value) {
    if (!store.writable) return false
    var p = {}
    for (var k in store.pending) p[k] = store.pending[k]
    p[key] = value
    store.pending = p
    Qt.callLater(store.flush)
    return true
  }

  function flush() {
    if (store.inFlight || !store.writable) return
    var any = false
    for (var k in store.pending) any = true
    if (!any) return
    var next = Settings.mergeForWrite(store.diskEntry, store.pending)
    store.inFlight = next
    store.pending = {}
    try { store.shell.updateEntryInline(store.pluginId, next) } catch (e) { console.warn("omapegui settings: " + e) }
    confirmTimer.restart()
    Qt.callLater(function() { file.reload() })
  }

  function loaded(text) {
    var r = Settings.entryFromShellJson(text, store.pluginId)
    store.readable = r.readable
    store.diskEntry = r.entry
    if (store.inFlight && r.readable && Settings.sameEntry(r.entry, store.inFlight)) {
      store.inFlight = null
      confirmTimer.stop()
      store.flush()
    }
  }

  property Timer confirmTimer: Timer {
    interval: 2000
    onTriggered: {
      store.inFlight = null
      store.pending = {}
      store.saveFailed()
      file.reload()
    }
  }

  property FileView file: FileView {
    id: file
    path: store.path
    watchChanges: true
    printErrors: false
    onFileChanged: Qt.callLater(function() { file.reload() })
    onLoaded: store.loaded(text())
    onLoadFailed: {
      store.readable = false
      store.diskEntry = null
    }
  }
}
