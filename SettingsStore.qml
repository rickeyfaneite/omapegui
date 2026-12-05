import QtQuick
import Quickshell
import Quickshell.Io
import "Settings.js" as Settings

// OmaPegui's settings: its own entry in ~/.config/omarchy/shell.json.
//
// Read through the bounded reader the panel hands in (`reader`: one helper process, opened once, regular
// files only, capped; the shell offers plugins no read API), written
// only through the shell's own entry updater (shell.updateEntryInline), and a
// write counts as saved only once the file is seen to hold it. shell.json itself
// is never written from here.
//
// A change is merged into the entry as it is read at that moment (in the load
// callback), never into an older copy, so another writer's changes and unknown
// keys survive. If the file stops being readable, whatever was waiting is dropped
// and the values fall back to the defaults.
QtObject {
  id: store

  property string pluginId: "io.github.rickeyfaneite.omapegui"
  property var shell: null

  // Whether shell.json could be read, and the settings it held when last read.
  property bool readable: false
  property var diskKnown: ({})
  // Changes asked for but not yet written, and the write waiting to be seen on disk
  // (as canonical text, plus the settings it holds).
  property var pending: ({})
  property string inFlightText: ""
  property var inFlightKnown: null

  // What the panel should act on: the file's settings, or the write that is waiting
  // for confirmation, with unwritten changes on top. Only the known keys, so an
  // odd key in the entry can never act as a setting. Defaults while unreadable.
  readonly property var entry: {
    var e = {}
    if (!store.readable) return e
    var base = store.inFlightKnown !== null ? store.inFlightKnown : store.diskKnown
    var bk = Object.keys(base)
    for (var i = 0; i < bk.length; i++) e[bk[i]] = base[bk[i]]
    var pk = Object.keys(store.pending)
    for (var j = 0; j < pk.length; j++) e[pk[j]] = store.pending[pk[j]]
    return e
  }
  readonly property bool writable: store.readable && !!store.shell && typeof store.shell.updateEntryInline === "function"

  signal saveFailed()

  readonly property string path: Quickshell.env("HOME") + "/.config/omarchy/shell.json"

  function hasPending() {
    return Object.keys(store.pending).length > 0
  }

  function set(key, value) {
    if (!store.writable) return false
    var p = {}
    var pk = Object.keys(store.pending)
    for (var i = 0; i < pk.length; i++) p[pk[i]] = store.pending[pk[i]]
    p[key] = value
    store.pending = p
    // The write itself is made from the file as it is read now (see loaded).
    Qt.callLater(function() { if (store.inFlightText === "") store.reload() })
    return true
  }

  function giveUp() {
    var had = store.hasPending() || store.inFlightText !== ""
    store.pending = {}
    store.inFlightText = ""
    store.inFlightKnown = null
    confirmTimer.stop()
    if (had) store.saveFailed()
  }

  function writeFrom(entry) {
    var next = Settings.mergeForWrite(entry, store.pending)
    store.inFlightText = Settings.entryText(next)
    store.inFlightKnown = Settings.knownKeys(next)
    store.pending = {}
    try { store.shell.updateEntryInline(store.pluginId, next) } catch (e) { console.warn("omapegui settings: " + e) }
    confirmTimer.restart()
    Qt.callLater(function() { store.reload() })
  }

  function loaded(text) {
    var r = Settings.entryFromShellJson(text, store.pluginId)
    store.readable = r.readable
    if (!r.readable) {
      store.diskKnown = ({})
      store.giveUp()
      return
    }
    store.diskKnown = Settings.knownKeys(r.entry)
    if (store.inFlightText !== "") {
      // Still waiting for the shell to write it; the next load will tell.
      if (Settings.entryText(r.entry) !== store.inFlightText) return
      store.inFlightText = ""
      store.inFlightKnown = null
      confirmTimer.stop()
    }
    if (store.hasPending() && store.writable) store.writeFrom(r.entry)
  }

  property Timer confirmTimer: Timer {
    interval: 2000
    onTriggered: {
      store.inFlightText = ""
      store.inFlightKnown = null
      store.pending = {}
      store.saveFailed()
      store.reload()
    }
  }

  // The panel's bounded reader: reader(cb) calls cb({ state, text, sig }) (see readstate.sh).
  property var reader: null
  property bool active: false
  property string lastSig: ""
  property bool busy: false

  // A forced read (after a change was asked for or written) never skips an unchanged file.
  function reload() { store.readNow(true) }

  function readNow(force) {
    if (!store.reader) return
    if (store.busy) { store.again = true; return }
    store.busy = true
    store.reader(force ? "" : store.lastSig, function(r) {
      store.busy = false
      if (r.state === "unchanged") {
        // nothing new on disk
      } else if (r.state === "ok") {
        store.lastSig = r.sig
        store.loaded(r.text)
      } else {
        store.lastSig = ""
        store.readable = false
        store.diskKnown = ({})
        store.giveUp()
      }
      if (store.again) { store.again = false; store.readNow(true) }
    })
  }
  property bool again: false

  // Changes made by someone else while the panel is open are picked up by a light poll (an unchanged file
  // is not read at all).
  property Timer pollTimer: Timer {
    interval: 2500
    repeat: true
    running: store.active && store.reader !== null
    onTriggered: store.readNow(false)
  }
  Component.onCompleted: Qt.callLater(function() { store.readNow(true) })
}
