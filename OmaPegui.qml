import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "ClipboardHistory.js" as ClipboardHistory
import "Classify.js" as Classify
import "Categories.js" as Categories
import "Grab.js" as Grab
import "Settings.js" as Settings

// OmaPegui: a bottom-edge strip of clipboard cards.
//
// History comes from the file Omarchy's own clipboard plugin (omarchy.clipboard)
// writes; nothing here captures. Saved clips ("categories") live in this
// plugin's own folder, as their own copies.
//
// Every action works on a snapshot of the entry taken when the action was
// chosen (its identity and its full content). Clipboard text reaches the
// helper script on stdin, never as an argument or a history index.
Item {
  id: root

  // Handed in by the shell's plugin loader.
  property string omarchyPath: Quickshell.env("OMARCHY_PATH")
  property var shell: null
  property var manifest: null

  readonly property string home: Quickshell.env("HOME")
  readonly property string pluginDir: (root.manifest && root.manifest.__sourceDir) ? String(root.manifest.__sourceDir) : root.home + "/.config/omarchy/plugins/io.github.rickeyfaneite.omapegui"
  readonly property string putScript: root.pluginDir + "/put.sh"
  readonly property string imgScript: root.pluginDir + "/img-save.sh"
  readonly property string imgRmScript: root.pluginDir + "/img-rm.sh"
  readonly property string imgPutScript: root.pluginDir + "/img-put.sh"
  readonly property string grabScript: root.pluginDir + "/grab.sh"
  readonly property string setupScript: root.pluginDir + "/setup.sh"
  readonly property string readScript: root.pluginDir + "/readstate.sh"
  readonly property string imgPreviewScript: root.pluginDir + "/img-preview.sh"
  readonly property string previewCacheDir: root.stateDir + "/preview-cache"
  readonly property string stockImagesDir: root.home + "/.local/state/omarchy/clipboard-images"
  readonly property string historyPath: root.home + "/.local/state/omarchy/clipboard-history.json"
  readonly property string stateDir: root.home + "/.local/state/omarchy/omapegui"
  readonly property string imagesDir: root.stateDir + "/images"
  readonly property string categoriesPath: root.stateDir + "/categories.json"
  readonly property string timesPath: root.stateDir + "/times.json"
  readonly property string themeColorsPath: root.home + "/.local/state/omarchy/current/theme/colors.toml"

  // ---------------------------------------------------------------- state
  property bool opened: false
  property int openGen: 0
  property string filterText: ""
  property int selectedIndex: 0
  property var history: []
  property var historyKeys: []
  property var rows: []
  property var times: ({})
  property bool timesLoaded: false
  property bool historySeen: false
  property string lastTopKey: ""
  property var imageMeta: ({})
  property double now: Date.now()
  property bool caretOn: true

  // The plugin's private state folder: `stateReady` once the setup helper has run,
  // `stateOK` only if it found the folder safe (a real directory we own, mode
  // 0700). Until then nothing is read from or written to it. The salt keys the
  // timestamp labels; without a safe folder a throwaway one is used.
  property string salt: ""
  property bool stateReady: false
  property bool stateOK: false

  // Saved clips and the open tab ("history" or a category id). When the file
  // cannot be read, nothing is allowed to write over it.
  // (Not named "data": that is the default property of every Item, and a property
  // of that name never took its initial value.)
  property var store: Categories.emptyData()
  property bool catsWritable: false
  property string catsError: ""
  property string tab: "history"
  // "strip" (the cards) or "settings"; the strip's tab, search and selection stay as they are meanwhile.
  property string view: "strip"
  property string lastTab: "history"
  signal focusCategory(string id)

  // Settings: OmaPegui's own entry in shell.json (see SettingsStore.qml).
  SettingsStore {
    id: settingsStore
    active: root.opened
    reader: function(sig, cb) { root.readState("shell", 1048576, sig, cb) }
    shell: root.shell
    pluginId: (root.manifest && root.manifest.id) ? String(root.manifest.id) : "io.github.rickeyfaneite.omapegui"
    onSaveFailed: root.showNotice("Settings could not be saved to shell.json.")
  }
  readonly property var settings: Settings.normalize(settingsStore.entry)
  readonly property alias settingsApi: settingsStore
  readonly property alias slideItem: slide
  readonly property string settingSize: root.settings.size
  readonly property int settingLimit: root.settings.cardLimit
  onSettingSizeChanged: Qt.callLater(function() { if (root.opened) root.scrollToSelected(false) })
  onSettingLimitChanged: Qt.callLater(function() { root.rebuildIfOpen() })
  readonly property var activeCat: root.tab === "history" ? null : Categories.find(root.store, root.tab)
  readonly property bool inCategory: root.activeCat !== null

  // Modal state: "" | "menu" | "name" | "confirm".
  property string modal: ""
  property string menuKind: "card"       // "card" | "tab"
  property var menuTarget: null          // entry snapshot (card) or category id (tab)
  property var menuItems: []
  property int menuCursor: 0
  property var subItems: []
  property int subCursor: 0
  property int subFor: -1
  property bool subOpen: false
  property real menuAnchorX: 0
  property real menuAnchorBottom: 0      // distance from the screen's bottom edge
  property string nameMode: ""           // "new" | "rename"
  property string nameInput: ""
  property var nameTarget: null          // category id for rename, entry snapshot for new-and-save
  property string confirmText: ""
  property string confirmAction: ""
  property var confirmTarget: null

  // "Copied" / "Saved to X" confirmation shown on a card, found by the entry's
  // complete content (or saved-clip id), never by a fingerprint.
  property var flashT: null
  property string flashText: ""

  // Rows are replaced only when nothing is mid-interaction: not while a menu or
  // dialog is open, nor while a mouse button is down on a card. `rowsGen` counts
  // replacements, so a press can tell whether the cards changed under it.
  property int rowsGen: 0
  property double rowsStamp: 0
  property bool rebuildPending: false
  property bool pressActive: false
  property int pendingSelect: -1

  property bool historyMissing: false
  property bool setupRunning: false
  property string storeText: ""
  property string notice: ""
  property string commitReason: ""

  // The helper process of a paste that has not fired yet.
  property var pendingPut: null

  // ---------------------------------------------------------------- tokens
  readonly property color panelColor: Commons.Color.menu.background
  readonly property color textColor: Commons.Color.menu.text
  readonly property color accent: Commons.Color.accent
  readonly property color cardColor: Qt.tint(panelColor, Util.alpha(textColor, 0.075))
  readonly property string fontFamily: Style.font.menuFamily
  readonly property string monoFamily: "monospace"
  readonly property var borderSpec: Border.surfaceSpec("menu", "border", Commons.Color.menu.border, Math.max(1, Style.space(1)))
  readonly property int panelRadius: Math.max(Style.cornerRadius, Style.space(14))
  readonly property int cardRadius: Math.max(Style.cornerRadius, Style.space(9))

  readonly property int panelHeight: Style.space(Settings.sizeSpec(root.settingSize).panelHeight)
  readonly property int sidePad: Style.space(18)
  readonly property int cardWidth: Style.space(Settings.sizeSpec(root.settingSize).cardWidth)
  readonly property int cardGap: Style.space(14)
  readonly property int cardStep: cardWidth + cardGap
  readonly property int topRowHeight: Style.space(34)
  readonly property int displayLimit: root.settingLimit

  // Palette: the theme's own colour roles, read from the current theme file.
  property var palette: ({})
  function rotated(hueShift, sat, light) {
    var h = (accent.hslHue + hueShift) % 1
    if (h < 0) h += 1
    return Qt.hsla(h, sat, light, 1)
  }
  function roleColor(name) {
    var v = root.palette[name]
    if (v) return v
    var fallbacks = { blue: rotated(0.58, 0.45, 0.50), cyan: rotated(0.46, 0.45, 0.55), green: rotated(0.33, 0.45, 0.45),
      orange: accent, yellow: rotated(0.12, 0.60, 0.55), magenta: rotated(0.80, 0.40, 0.45), red: Commons.Color.urgent,
      brown: rotated(0.05, 0.35, 0.30), foreground: Commons.Color.foreground }
    return fallbacks[name] || accent
  }
  // Kind header colours: roles that differ in hue or lightness in the shipped themes.
  readonly property var kindColors: ({
    text: roleColor("foreground"), link: roleColor("cyan"), image: roleColor("green"),
    colour: roleColor("orange"), code: roleColor("red"), file: roleColor("brown")
  })
  function catColor(cat) {
    return cat ? roleColor(cat.color) : accent
  }
  function headerTextFor(c) {
    var lum = Classify.luminance(c.r, c.g, c.b)
    return lum > 0.32 ? Qt.rgba(0, 0, 0, 0.82) : Qt.rgba(1, 1, 1, 0.94)
  }

  onModalChanged: {
    if (root.modal === "" && root.rebuildPending) root.rebuildIfOpen()
  }

  // ---------------------------------------------------------------- API
  function open(payloadJson) {
    root.openGen++
    closeTimer.stop()
    flashTimer.stop()
    // A paste started by the last session must not land in this one.
    if (root.pendingPut) {
      root.pendingPut.running = false
      root.pendingPut = null
    }
    // Opens on the tab the settings name (History by default), with nothing typed
    // and the first card selected. Only the exact payload view "settings" opens Settings.
    var wantSettings = false
    try { wantSettings = !!payloadJson && JSON.parse(payloadJson).view === "settings" } catch (e) { wantSettings = false }
    var ids = []
    for (var ti = 0; ti < root.store.categories.length; ti++) ids.push(root.store.categories[ti].id)
    root.tab = Settings.resolveOpenOn(root.settings.openOn, root.lastTab, ids)
    root.view = wantSettings ? "settings" : "strip"
    if (wantSettings) settingsView.enter()
    root.filterText = ""
    root.selectedIndex = 0
    root.modal = ""
    root.flashT = null
    root.now = Date.now()
    root.forgetFailedProbes()
    root.reloadTheme()
    // Anything that failed at load gets another try: setup (the state folder),
    // the history (it may have appeared, shrunk, or been fixed) and the categories.
    if (!root.stateOK) root.runSetup()
    root.reloadHistory()
    root.reloadCats()
    root.rebuild(true, true)
    root.targetScreen = root.focusedScreen()
    root.opened = true
    // The rebuild above ran before the panel counted as open, so start the probes now.
    root.startProbe()
    root.startCopy()
    root.verifyCopies()
    list.contentX = -list.leftMargin
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function close() {
    closeTimer.stop()
    root.lastTab = root.tab
    root.probeQueue = []
    root.copyQueue = []
    root.modal = ""
    root.opened = false
  }

  // Opens the panel on Settings, through the shell so its open/closed bookkeeping stays right.
  function openSettingsView() {
    var ok = false
    if (root.shell && typeof root.shell.summon === "function") {
      try { ok = root.shell.summon("io.github.rickeyfaneite.omapegui", '{"view":"settings"}') } catch (e) { ok = false }
    }
    if (!ok) root.open('{"view":"settings"}')
  }

  function toggleSettings() {
    root.modal = ""
    root.view = root.view === "settings" ? "strip" : "settings"
    if (root.view === "settings") settingsView.enter()
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function toggle() {
    if (root.opened) root.close()
    else root.open("{}")
  }


  // ---------------------------------------------------------------- copy to category
  // omarchy-shell io.github.rickeyfaneite.omapegui saveToCategory
  IpcHandler {
    target: "io.github.rickeyfaneite.omapegui"

    function saveToCategory(): string {
      return root.startGrab()
    }

    function openSettings(): string {
      root.openSettingsView()
      return "ok"
    }
  }

  property bool pickOpen: false
  property string pickPhase: "list"      // "list" | "name" | "msg"
  property var pickItem: null
  property string pickFilter: ""
  property string pickName: ""
  property string pickMessage: ""
  property int pickCursor: 0
  property var pickScreen: null
  readonly property var pickListItems: Grab.pickerItems(root.store.categories, root.pickFilter, root.catColor)

  // Asks for a grab: the selection is read, then the picker opens. The grab is a job on
  // the image queue, so it never runs while a cleanup or a save is in progress. The
  // PRIMARY selection (highlighted text) comes first and needs no keystroke. Ctrl+C is
  // only a fallback, only for a window on the allowlist, and only to the window
  // inspected when the job starts.
  function startGrab() {
    if (root.pickOpen || root.opened || root.jobs.hasKind("grab")) return "busy"
    if (!root.catsWritable) {
      root.openPicker(null, "Saved clips are read-only")
      return "blocked"
    }
    root.jobs.push({ kind: "grab" })
    return "started"
  }

  function runGrab(done) {
    if (root.pickOpen || root.opened) { done(); return }
    if (!root.catsWritable) { root.openPicker(null, "Saved clips are read-only"); done(); return }
    // The save is built from the categories as they are on disk now, not from the last time the panel opened
    // (a hand edit would be lost). Writes are off until that read answers; a failed read refuses the save.
    root.reloadCats(function(state) {
      var gate = Grab.freshReadGate(state)
      if (!gate.go) { if (!root.pickOpen && !root.opened) root.openPicker(null, gate.message); done(); return }
      if (root.pickOpen || root.opened) { done(); return }
      root.runGrabRead(done)
    })
  }

  function runGrabRead(done) {
    var finish = function(item, message) {
      // The main panel may have opened while the helper ran: then no picker, and a staged image is cleaned up.
      var outcome = Grab.grabOutcome(root.opened || root.pickOpen, item)
      if (outcome.openPicker) root.openPicker(item, message)
      else if (outcome.cleanup) root.jobs.push({ kind: "gc", names: [item.name] })
      done()
    }
    root.runCapture(["hyprctl", "-j", "activewindow"], 2000, function(ok, text) {
      var decision = Grab.decide(ok ? Grab.parseActiveWindow(text) : null, root.settings.ctrlCClasses)
      root.runCapture([root.grabScript, "primary"], 7000, function(ok1, out1) {
        var g = ok1 ? Grab.parseGrab(out1) : null
        if (!g) { finish(null, "Could not read the selection"); return }
        var step = Grab.nextStep(g, decision.ctrlC)
        if (step === "use") { finish(g, ""); return }
        if (step === "show") { finish(null, Grab.noneMessage(g)); return }
        // Nothing highlighted. Only a window the owner opted in gets a synthetic Ctrl+C;
        // otherwise the current clipboard is offered, labelled as such.
        var mode = step === "ctrlc" ? ["copy", decision.address] : ["clipboard"]
        root.runCapture([root.grabScript].concat(mode), 9000, function(ok2, out2) {
          var c = ok2 ? Grab.parseGrab(out2) : null
          if (!c) finish(null, "Could not read the selection")
          else if (c.kind === "none") finish(null, Grab.noneMessage(c))
          else finish(c, "")
        })
      })
    })
  }

  // Each picker has its own number. Anything that finishes later (an image save, a
  // cleanup, the copy to the clipboard) acts on the item it captured, and touches
  // the picker or the clipboard only if its number is still the current one.
  property int pickGen: 0

  function openPicker(item, message) {
    root.pickGen++
    root.reloadTheme()
    root.pickScreen = root.focusedScreen()
    root.pickItem = item
    root.pickFilter = ""
    root.pickName = ""
    root.pickCursor = 0
    root.pickMessage = message
    root.pickPhase = message ? "msg" : "list"
    root.pickOpen = true
    root.caretOn = true
    if (message) { pickTimer.interval = 1600; pickTimer.restart() }
    Qt.callLater(function() { pickKeys.forceActiveFocus() })
  }

  // Closes the picker. A picked-up image nobody saved is cleaned up again.
  function closePicker() {
    pickTimer.stop()
    var item = root.pickItem
    // Anything still pending from this picker is now out of date.
    root.pickGen++
    root.pickOpen = false
    root.pickItem = null
    if (item && item.kind === "image" && !item.chosen) root.jobs.push({ kind: "gc", names: [item.name] })
    // Staged images nothing refers to, and nothing owns, are removed: one sweep job in line.
    root.jobs.pushSweepOnce()
  }

  function pickMove(delta) {
    var items = root.pickListItems
    var at = root.pickCursor
    for (var n = 0; n < items.length; n++) {
      at = (at + delta + items.length) % items.length
      if (!items[at].separator) break
    }
    root.pickCursor = at
  }

  function pickChoose(index) {
    var item = root.pickListItems[index]
    if (!item || item.separator) return
    if (item.id === "new") {
      root.pickName = root.pickFilter.trim().slice(0, 40)
      root.pickPhase = "name"
    } else if (item.id.indexOf("cat:") === 0) {
      root.pickSave(item.id.substring(4))
    }
  }

  function pickFinishName() {
    var name = root.pickName.trim()
    if (!name) return
    if (root.store.categories.length >= Categories.maxCategories) {
      root.pickResult(null, root.pickGen, "Up to " + Categories.maxCategories + " categories", false)
      return
    }
    var id = root.createCategory(name, null)
    if (!id) root.pickResult(null, root.pickGen, "Could not create the category", false)
    else root.pickSave(id)
  }

  function pickSave(catId) {
    var g = root.pickItem
    if (!g) return
    var gen = root.pickGen
    g.chosen = true
    var isImage = g.kind === "image"
    var t = {
      entryType: isImage ? "image" : "text", text: g.text || "",
      path: isImage ? root.imagesDir + "/" + g.name : "", mime: g.mime
    }
    root.saveTarget(t, catId, function(text, ok) { root.pickResult(g, gen, text, ok) })
  }

  // The outcome of a save, for the item it was started with. The picker shows it for
  // a moment, then closes, and a selection that was only highlighted is copied to the
  // clipboard now that it has been saved: both only while this picker is still the
  // current one. A save that finishes after its picker was dismissed may clean up its
  // own staged image and nothing else.
  function pickResult(g, gen, text, ok) {
    var act = Grab.resultActions(ok, g, gen, root.pickGen)
    if (act.copyToClipboard) root.runCmd([root.putScript, "copy"], g.text, null, 5000)
    if (act.cleanupImage) root.jobs.push({ kind: "gc", names: [g.name] })
    if (!act.ui) {
      if (!ok) console.warn("omapegui: a save for a dismissed picker failed (" + text + ")")
      return
    }
    root.pickMessage = text
    root.pickPhase = "msg"
    pickTimer.interval = ok ? 900 : 1600
    pickTimer.restart()
  }

  Timer {
    id: pickTimer
    onTriggered: root.closePicker()
  }

  Timer {
    interval: 530
    repeat: true
    running: root.pickOpen
    onTriggered: root.caretOn = !root.caretOn
  }

  function pickKey(event) {
    event.accepted = true
    var text = event.text
    var printable = text && text.length === 1 && text.charCodeAt(0) >= 32 && text.charCodeAt(0) !== 127
    var ctrl = (event.modifiers & Qt.ControlModifier) && !(event.modifiers & (Qt.AltModifier | Qt.MetaModifier))
    if (root.pickPhase === "msg") {
      if (event.key === Qt.Key_Escape) root.closePicker()
      return
    }
    if (root.pickPhase === "name") {
      if (event.key === Qt.Key_Escape) root.pickPhase = "list"
      else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) root.pickFinishName()
      else if (event.key === Qt.Key_Backspace) root.pickName = ctrl ? root.pickName.replace(/\s+$/, "").replace(/\S+$/, "") : root.pickName.slice(0, -1)
      else if (!ctrl && printable && root.pickName.length < 40) root.pickName += text
      return
    }
    if (event.key === Qt.Key_Escape) root.closePicker()
    else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) root.pickChoose(root.pickCursor)
    else if (event.key === Qt.Key_Up) root.pickMove(-1)
    else if (event.key === Qt.Key_Down) root.pickMove(1)
    else if (event.key === Qt.Key_Backspace) { root.pickFilter = ctrl ? root.pickFilter.replace(/\s+$/, "").replace(/\S+$/, "") : root.pickFilter.slice(0, -1); root.pickCursor = 0 }
    else if (ctrl && event.key === Qt.Key_U) { root.pickFilter = ""; root.pickCursor = 0 }
    else if (!ctrl && printable && root.pickFilter.length < 40) { root.pickFilter += text; root.pickCursor = 0 }
  }

  // ---------------------------------------------------------------- screen
  property var targetScreen: null

  function focusedScreen() {
    var monitor = Hyprland.focusedMonitor
    var name = monitor ? String(monitor.name || "") : ""
    for (var i = 0; i < Quickshell.screens.length; i++) {
      if (Quickshell.screens[i].name === name) return Quickshell.screens[i]
    }
    return Quickshell.screens.length > 0 ? Quickshell.screens[0] : null
  }

  readonly property var targetMonitor: {
    var monitors = Hyprland.monitors.values
    for (var i = 0; i < monitors.length; i++) {
      if (targetScreen && monitors[i].name === targetScreen.name) return monitors[i]
    }
    return null
  }

  // ---------------------------------------------------------------- history
  // Watched and timestamped even while the strip is hidden; cards are only
  // built when it is open.
  function loadHistory(raw) {
    var parsed = ClipboardHistory.parseHistory(raw)
    // Not a history at all: keep what we had rather than treating it as empty.
    if (parsed === null) return

    var keys = []
    for (var i = 0; i < parsed.length; i++) keys.push(Classify.entryFingerprint(parsed[i], root.salt))
    var previousTop = root.lastTopKey
    var hadHistory = root.historySeen

    root.history = parsed
    root.historyKeys = keys
    root.historySeen = true
    root.lastTopKey = keys.length > 0 ? keys[0] : ""

    // Stamp "copied at" when a new item lands on top. The built-in history
    // keeps no timestamps, so this is observed, not recorded by the capture.
    // Poll cadence: items that land together between two reads are all above the old top and share one stamp.
    if (hadHistory && root.timesLoaded) {
      var fresh = Grab.newTopKeys(previousTop, keys, 10)
      if (fresh.length > 0) root.stampTimes(fresh, Date.now())
    }
    root.pruneTimes()
    root.rebuildIfOpen()
  }

  function stampTimes(newKeys, ms) {
    if (!root.stateOK) return
    var next = {}
    for (var k in root.times) next[k] = root.times[k]
    for (var i = 0; i < newKeys.length; i++) next[newKeys[i]] = ms
    root.times = next
    root.saveTimes()
  }

  function pruneTimes() {
    // Only against a history that was really read, and a times file that was.
    if (!root.historySeen || !root.timesLoaded) return
    var keep = {}
    for (var i = 0; i < root.historyKeys.length; i++) keep[root.historyKeys[i]] = true
    var next = {}
    var dropped = false
    for (var k in root.times) {
      if (keep[k]) next[k] = root.times[k]
      else dropped = true
    }
    if (dropped) {
      root.times = next
      root.saveTimes()
    }
  }

  function saveTimes() {
    if (!root.stateOK || !root.timesArmed) return
    timesFile.setText(JSON.stringify(root.times) + "\n")
    root.tightenSoon()
  }

  // ---------------------------------------------------------------- rows
  function rebuildIfOpen() {
    if (root.opened) root.rebuild(false, false)
  }

  // Whether two rows are the same entry: a saved clip by its id, a history entry
  // by its complete content.
  function rowsSame(a, b) {
    if (!a || !b) return false
    if (a.clipId || b.clipId) return a.clipId === b.clipId
    return ClipboardHistory.sameEntry(a.entry, b.entry)
  }

  // Does the card still describe the entry a confirmation was shown for?
  function flashMatches(row) {
    var f = root.flashT
    if (!f || !row) return false
    if (f.clipId || row.clipId) return !!f.clipId && f.clipId === row.clipId
    var e = row.entry
    if (!e) return false
    if (f.entryType === "image") return e.type === "image" && e.path === f.path
    return e.type === "text" && e.text === f.text
  }

  // A history image is previewed and probed only if its path is inside Omarchy's
  // own image folder and is free of anything that could confuse the probe output.
  function isStockImagePath(p) {
    var path = String(p || "")
    return path.indexOf(root.stockImagesDir + "/") === 0 && path.indexOf("..") < 0 && !/[\u0000-\u001f\u007f]/.test(path)
  }

  // resetSel: start at the first card (a new tab, search or open). Otherwise the
  // selection follows the entry it was on, and is empty if that entry is gone.
  // force: replace the rows even mid-interaction (the caller ended it).
  function rebuild(resetSel, force) {
    if (!force && (root.modal !== "" || root.pressActive)) {
      root.rebuildPending = true
      return
    }
    root.rebuildPending = false
    var prevRow = (!resetSel && root.selectedIndex >= 0 && root.selectedIndex < root.rows.length) ? root.rows[root.selectedIndex] : null
    var out = []
    var wanted = []
    var seenPaths = {}

    if (root.inCategory) {
      var needle = root.filterText.trim().toLowerCase()
      var clips = root.activeCat.clips
      for (var c = 0; c < clips.length; c++) {
        var clip = clips[c]
        if (needle) {
          if (Categories.clipHaystack(clip).indexOf(needle) < 0) continue
        }
        var crow = Categories.clipRow(clip, root.imagesDir)
        crow.previewImage = crow.previewPath ? Util.fileUrl(crow.previewPath) : ""
        crow.kind = Classify.kindOf({ entryType: crow.entryType, fullText: crow.fullText, previewImage: crow.previewImage })
        out.push(crow)
        if (crow.previewPath) {
          seenPaths[crow.previewPath] = true
          if (!root.imageMeta[crow.previewPath]) wanted.push(crow.previewPath)
        }
        if (out.length >= root.displayLimit) break
      }
    } else {
      var raw = ClipboardHistory.displayRows(root.history, root.filterText, root.displayLimit)
      for (var i = 0; i < raw.length; i++) {
        var r = raw[i]
        var row = {
          entryType: r.entryType,
          fullText: r.fullText,
          previewImage: root.isStockImagePath(r.previewImage) ? Util.fileUrl(r.previewImage) : "",
          previewPath: root.isStockImagePath(r.previewImage) ? r.previewImage : "",
          path: r.path,
          mime: r.mime,
          historyIndex: r.index,
          entry: r.source,
          clipId: "",
          savedAt: 0,
          key: root.historyKeys[r.index] || ""
        }
        row.kind = Classify.kindOf(r)
        var source = root.history[r.index]
        row.capped = !!source && source.type === "text" && String(source.text || "").length > r.fullText.length
        out.push(row)
        if (row.previewPath) {
          seenPaths[row.previewPath] = true
          if (!root.imageMeta[row.previewPath]) wanted.push(row.previewPath)
        }
      }
    }
    root.rowsGen++
    root.rowsStamp = Date.now()
    root.rows = out
    root.shownPaths = seenPaths
    root.evictMeta(seenPaths)

    if (out.length === 0) {
      root.selectedIndex = 0
    } else if (resetSel) {
      root.selectedIndex = 0
    } else if (root.pendingSelect >= 0) {
      root.selectedIndex = Math.min(root.pendingSelect, out.length - 1)
    } else if (prevRow) {
      var found = -1
      for (var f = 0; f < out.length; f++) if (root.rowsSame(prevRow, out[f])) { found = f; break }
      root.selectedIndex = found
    } else if (root.selectedIndex >= out.length) {
      root.selectedIndex = out.length - 1
    }
    root.pendingSelect = -1

    if (wanted.length > 0) root.probeImages(wanted)
    // Images whose probe is already known but whose private copy is missing (a failed copy is forgotten on open).
    var again = []
    for (var sp in seenPaths) {
      if (root.isStockImagePath(sp) && !root.previewCopies[sp] && root.metaPreviewable(root.imageMeta[sp]) && root.copyQueue.indexOf(sp) < 0) again.push(sp)
    }
    if (again.length > 0) { root.copyQueue = root.copyQueue.concat(again); root.startCopy() }
  }

  // ---------------------------------------------------------------- images
  property var probeQueue: []
  property bool probeRunning: false
  property var shownPaths: ({})
  // Omarchy's own history images are never handed to the image loader. Each one that passes the probe is
  // first copied (one open, bounded, signature-checked: img-preview.sh) into the plugin's private preview
  // cache, and that copy is probed again; the card decodes the copy only. stock path -> { state, url }.
  property var previewCopies: ({})
  property var copyQueue: []
  property bool copyRunning: false

  // Metadata only for images being shown; anything else is dropped.
  function evictMeta(keep) {
    var cp = {}
    var cpDrop = false
    for (var q in root.previewCopies) { if (keep[q]) cp[q] = root.previewCopies[q]; else cpDrop = true }
    if (cpDrop) root.previewCopies = cp
    var drop = false
    for (var k in root.imageMeta) if (!keep[k]) { drop = true; break }
    if (!drop) return
    var next = {}
    for (var p in root.imageMeta) if (keep[p]) next[p] = root.imageMeta[p]
    root.imageMeta = next
  }

  function invalidateMeta(path) {
    if (root.previewCopies[path]) {
      var cp = {}
      for (var q in root.previewCopies) if (q !== path) cp[q] = root.previewCopies[q]
      root.previewCopies = cp
    }
    if (!root.imageMeta[path]) return
    var next = {}
    for (var p in root.imageMeta) if (p !== path) next[p] = root.imageMeta[p]
    root.imageMeta = next
  }

  // A probe that failed is remembered while the strip stays open (so it is not
  // retried on every rebuild) and forgotten on the next open.
  function forgetFailedProbes() {
    var next = {}
    var changed = false
    for (var p in root.imageMeta) {
      if (root.imageMeta[p].failed) changed = true
      else next[p] = root.imageMeta[p]
    }
    if (changed) root.imageMeta = next
    var cp = {}
    var cpChanged = false
    for (var q in root.previewCopies) {
      if (root.previewCopies[q].state !== "ok") cpChanged = true
      else cp[q] = root.previewCopies[q]
    }
    if (cpChanged) root.previewCopies = cp
    root.copyTries = {}
  }

  function probeImages(paths) {
    var merged = root.probeQueue.slice()
    for (var i = 0; i < paths.length; i++) if (merged.indexOf(paths[i]) < 0) merged.push(paths[i])
    root.probeQueue = merged
    if (!root.probeRunning) root.startProbe()
  }

  function startProbe() {
    // Nothing is probed for a panel that is not showing.
    if (!root.opened || root.probeQueue.length === 0) return
    var batch = root.probeQueue.slice(0, 40)
    root.probeQueue = root.probeQueue.slice(40)
    root.probeRunning = true
    // A probe that overruns its deadline, or fails, leaves its images without a preview.
    root.runCapture(["sh", "-c", Grab.probeScript,
      "probe"].concat(batch), 8000, function(ok, text) {
      root.probeRunning = false
      root.applyProbe(ok ? text : "", batch)
      root.startProbe()
    })
  }

  function applyProbe(text, batch) {
    var next = {}
    for (var k in root.imageMeta) next[k] = root.imageMeta[k]
    var parsed = Grab.parseProbe(text)
    for (var p in parsed) {
      // A result for an image that is no longer shown is dropped, not cached.
      if (root.shownPaths[p]) next[p] = parsed[p]
    }
    for (var j = 0; j < batch.length; j++) {
      if (root.shownPaths[batch[j]] && !next[batch[j]]) next[batch[j]] = { failed: true, bytes: 0, mtime: 0, width: 0, height: 0 }
    }
    root.imageMeta = next
    for (var m in parsed) {
      if (root.shownPaths[m] && root.isStockImagePath(m) && !root.previewCopies[m] && root.metaPreviewable(parsed[m]) && root.copyQueue.indexOf(m) < 0)
        root.copyQueue = root.copyQueue.concat([m])
    }
    root.startCopy()
  }

  // The probe's answer is an image the card would decode (sane size, PNG, JPEG or static WebP by content).
  function metaPreviewable(meta) {
    if (!meta || meta.failed || !meta.width || !meta.height) return false
    if (meta.bytes > root.previewMaxBytes || !Grab.sizeWithinBudget(meta.width, meta.height)) return false
    return Grab.cardPreviewable(meta.desc, meta.head)
  }

  function setCopy(stockPath, value) {
    var next = {}
    for (var k in root.previewCopies) next[k] = root.previewCopies[k]
    if (root.shownPaths[stockPath]) next[stockPath] = value
    root.previewCopies = next
  }

  property var copyTries: ({})

  // A copy that has gone missing (cleaned up, or removed by hand) is asked for again once, and shows "No
  // preview" if that does not work either. The check also touches each copy, so the cache's age rule keeps it.
  function verifyCopies() {
    var files = []
    var byFile = {}
    for (var p in root.previewCopies) {
      var c = root.previewCopies[p]
      if (c.state === "ok" && c.file) { files.push(c.file); byFile[c.file] = p }
    }
    if (files.length === 0) return
    root.runCapture(["sh", "-c", Grab.copyCheckScript, "check"].concat(files), 5000, function(ok, text) {
      if (!ok) return
      var present = {}
      var lines = String(text || "").split("\n")
      for (var i = 0; i < lines.length; i++) present[lines[i]] = true
      for (var f in byFile) if (!present[f]) root.copyLost(byFile[f])
    })
  }

  function copyLost(stockPath) {
    var step = Grab.copyRetry(root.copyTries[stockPath])
    var tries = {}
    for (var k in root.copyTries) tries[k] = root.copyTries[k]
    tries[stockPath] = step.tries
    root.copyTries = tries
    var next = {}
    for (var q in root.previewCopies) if (q !== stockPath) next[q] = root.previewCopies[q]
    if (step.retry) {
      root.previewCopies = next
      if (root.copyQueue.indexOf(stockPath) < 0) root.copyQueue = root.copyQueue.concat([stockPath])
      root.startCopy()
    } else {
      next[stockPath] = { state: "failed", url: "" }
      root.previewCopies = next
    }
  }

  // One copy at a time: copy, then probe the COPY (the budget is decided on the bytes the card will decode).
  // Any failure leaves the card without a preview.
  function startCopy() {
    if (root.copyRunning || !root.opened || root.copyQueue.length === 0) return
    var stockPath = root.copyQueue[0]
    root.copyQueue = root.copyQueue.slice(1)
    if (!root.shownPaths[stockPath]) { root.startCopy(); return }
    root.copyRunning = true
    var done = function(value) {
      root.copyRunning = false
      root.setCopy(stockPath, value)
      root.startCopy()
    }
    root.runCapture([root.imgPreviewScript, stockPath], 8000, function(ok, text) {
      var copy = String(text || "").trim()
      if (!ok || copy.indexOf(root.previewCacheDir + "/") !== 0 || copy.indexOf("..") >= 0 || /[\u0000-\u001f\u007f]/.test(copy)) {
        done({ state: "failed", url: "" })
        return
      }
      root.runCapture(["sh", "-c", Grab.probeScript, "probe", copy], 8000, function(ok2, text2) {
        var meta = ok2 ? Grab.parseProbe(text2)[copy] : null
        if (root.metaPreviewable(meta)) done({ state: "ok", url: Util.fileUrl(copy), file: copy })
        else done({ state: "failed", url: "" })
      })
    })
  }

  // ---------------------------------------------------------------- card text
  function timeFor(row) {
    var ms = row.clipId ? row.savedAt : root.times[row.key]
    if (!ms && row.previewPath) {
      var meta = root.imageMeta[row.previewPath]
      if (meta && meta.mtime) ms = meta.mtime
    }
    return Classify.relativeTime(ms, root.now)
  }

  // Largest image that is decoded for a preview.
  readonly property int previewMaxBytes: 20 * 1024 * 1024

  // The preview URL only once the probe has reported an image of sane size;
  // until then, or for a larger one, the card shows a plain placeholder.
  function previewUrlFor(row) {
    if (!row.previewImage) return ""
    // Omarchy's own images: only the private, re-probed copy is ever decoded.
    if (root.isStockImagePath(row.previewPath)) {
      var copy = root.previewCopies[row.previewPath]
      return (copy && copy.state === "ok") ? copy.url : ""
    }
    var meta = root.imageMeta[row.previewPath]
    if (!meta || meta.failed || !meta.width || !meta.height) return ""
    if (meta.bytes > root.previewMaxBytes || !Grab.sizeWithinBudget(meta.width, meta.height)) return ""
    // Decided from the file's content (what `file` reports), never its name or offered type:
    // only PNG, JPEG and static WebP are decoded inside the shell.
    if (!Grab.cardPreviewable(meta.desc, meta.head)) return ""
    return row.previewImage
  }

  function previewNoteFor(row) {
    if (!row.previewPath && row.kind === "image") return "No preview"
    var meta = root.imageMeta[row.previewPath]
    if (!meta) return ""
    if (meta.failed || !meta.width) return "No preview"
    if (meta.bytes > root.previewMaxBytes || !Grab.sizeWithinBudget(meta.width, meta.height))
      return "Too large to preview\n" + meta.width + " \u00d7 " + meta.height
    if (!Grab.cardPreviewable(meta.desc, meta.head)) return Grab.cardNoPreviewNote(meta.desc, meta.head)
    if (root.isStockImagePath(row.previewPath)) {
      var copy = root.previewCopies[row.previewPath]
      if (copy && copy.state === "failed") return "No preview"
    }
    return ""
  }

  // Cover-crop an image only when its shape is close to the card's body;
  // very wide or tall ones are fitted whole so they stay recognisable.
  function imageCropFor(row) {
    var meta = root.imageMeta[row.previewPath || row.path]
    if (!meta || !meta.width || !meta.height) return true
    var ratio = meta.width / meta.height
    return ratio > 0.7 && ratio < 1.9
  }

  function footerFor(row) {
    if (row.kind === "image") {
      var meta = root.imageMeta[row.previewPath || row.path]
      if (!meta || !meta.width) return "Image"
      var size = Classify.formatBytes(meta.bytes)
      return meta.width + " × " + meta.height + (size ? " · " + size : "")
    }
    if (row.kind === "file") {
      var n = row.fullText ? row.fullText.split("\n").length : 0
      return n + (n === 1 ? " file" : " files")
    }
    if (row.kind === "colour") {
      var c = Classify.parseColor(row.fullText)
      return c ? c.format.toUpperCase() + " color" : "Color"
    }
    return Classify.charsLabel(row.fullText, row.capped)
  }

  // ---------------------------------------------------------------- entry snapshots
  // The identity and full content of a row at this moment, or null if it is
  // already gone. Everything that acts on an entry works from this, never from
  // a row position or an index that a later capture could shift.
  function targetOf(row) {
    if (!row) return null
    var t = {
      key: row.key, clipId: row.clipId || "", catId: row.clipId ? root.tab : "",
      entryType: row.entryType, kind: row.kind, mime: row.mime, path: row.path, text: ""
    }
    if (row.entryType === "image") return t
    if (row.clipId) {
      var clip = row.clip
      if (!clip || clip.type !== "text") return null
      t.text = clip.text
    } else {
      // The entry this card was painted from; its complete content is the identity.
      var e = row.entry
      if (!e || e.type !== "text") return null
      t.text = String(e.text || "")
    }
    return t
  }

  // ---------------------------------------------------------------- processes
  Component {
    id: procComponent
    Process {
      id: proc
      property string payload: ""
      property bool hasPayload: false
      property var finished: null
      property var deadlineTimer: null
      stdinEnabled: hasPayload

      // How it ends (see Grab.makeProcessGate): the caller hears the result once, after
      // the process has exited (or been killed), never at the moment SIGTERM is sent.
      property var gate: Grab.makeProcessGate(function(ok) {
        if (proc.deadlineTimer) proc.deadlineTimer.destroy()
        if (root.pendingPut === proc) root.pendingPut = null
        var f = proc.finished
        proc.finished = null
        if (f) f(ok)
      })
      function act(actions) {
        for (var i = 0; i < actions.length; i++) {
          var a = actions[i]
          if (a === "sigterm") proc.running = false
          else if (a === "startGrace") graceTimer.start()
          else if (a === "sigkill") { if (typeof proc.signal === "function" && proc.running) proc.signal(9) }
          else if (a === "startFinal") finalTimer.start()
          else if (a === "destroy") proc.destroy()
        }
      }
      // The deadline: ask the process to stop (SIGTERM, so its own cleanup runs).
      function expire() { act(gate.deadline()) }
      property Timer graceTimer: Timer {
        interval: 1500
        onTriggered: proc.act(proc.gate.graceElapsed())
      }
      property Timer finalTimer: Timer {
        interval: 1000
        onTriggered: proc.act(proc.gate.finalElapsed())
      }

      onStarted: {
        if (hasPayload) {
          write(payload)
          stdinEnabled = false   // closes stdin: the helper reads until EOF
        }
      }
      onExited: function(code, status) { proc.act(proc.gate.exited(code === 0 && status === 0)) }
      // A process that fails to start emits no exit, only this.
      onRunningChanged: {
        if (!running && gate.state() === "running") Qt.callLater(function() { proc.act(proc.gate.failedToStart()) })
      }
    }
  }

  Component {
    id: deadlineComponent
    Timer {
      property var proc: null
      running: true
      repeat: false
      onTriggered: {
        if (proc) proc.expire()
      }
    }
  }

  // Runs a command, optionally feeding it `text` on stdin; calls back with
  // whether it exited 0.
  function runCmd(command, text, cb, deadlineMs) {
    var p = procComponent.createObject(root, {
      command: command,
      payload: text === null ? "" : text,
      hasPayload: text !== null,
      finished: cb
    })
    // Overran: stop it and count it as failed, so a queue waiting on it moves on.
    if (deadlineMs) p.deadlineTimer = deadlineComponent.createObject(root, { interval: deadlineMs, proc: p })
    p.running = true
    return p
  }

  // ---------------------------------------------------------------- clip actions
  // Hide at once and release the keyboard: the helper types into whichever
  // window gets focus back, so the strip must not linger.
  function closeNow() {
    closeTimer.stop()
    root.lastTab = root.tab
    root.modal = ""
    root.opened = false
    revealAnim.stop()
    root.reveal = 0
  }

  function pasteTarget(t) {
    if (!t) return
    root.closeNow()
    if (t.entryType === "image") root.pendingPut = root.runCmd([root.imgPutScript, t.mime, t.path], null, null)
    else root.pendingPut = root.runCmd([root.putScript, "paste"], t.text, null)
  }

  function pastePlainTarget(t) {
    if (!t || t.entryType === "image") return
    root.closeNow()
    // Copied as text/plain and pasted with the same Shift+Insert as any paste, so
    // a terminal's own paste protection applies; the text is never typed key by key.
    root.pendingPut = root.runCmd([root.putScript, "plain"], t.text, null)
  }

  function copyTarget(t, cb) {
    if (!t) return
    if (t.entryType === "image") root.runCmd([root.imgPutScript, "--copy-only", t.mime, t.path], null, cb)
    else root.runCmd([root.putScript, "copy"], t.text, cb)
  }

  // A click: copy, and only once that really worked say so on the card and close.
  function copyAndClose(t) {
    if (!t) return
    var gen = root.openGen
    root.copyTarget(t, function(ok) {
      if (gen !== root.openGen) return
      root.flash(t, ok ? "Copied" : "Copy failed", ok)
    })
  }

  function flash(t, text, thenClose) {
    root.flashT = t
    root.flashText = text
    flashTimer.interval = 1200
    flashTimer.restart()
    if (thenClose) {
      closeTimer.gen = root.openGen
      closeTimer.restart()
    }
  }

  function openLinkTarget(t) {
    if (!t || t.entryType === "image") return
    // The exact string handed to xdg-open is checked here, not only when the card
    // was classified: http or https, no whitespace, no control characters.
    var url = t.text.trim()
    if (!Classify.isUrl(url)) return
    root.closeNow()
    Quickshell.execDetached(["xdg-open", url])
  }

  function activateIndex(index) {
    if (index < 0 || index >= root.rows.length) return
    root.pasteTarget(root.targetOf(root.rows[index]))
  }

  function removeIndex(index) {
    if (index < 0 || index >= root.rows.length) return
    var t = root.targetOf(root.rows[index])
    root.removeTarget(t)
  }

  // Only saved clips can be removed here. Omarchy's own clipboard history is read-only for
  // OmaPegui (its plugin is the only writer of that file).
  function removeTarget(t) {
    if (!Categories.canDelete(t)) return
    // After a removal the selection goes to the neighbour, not to nothing.
    var keep = root.selectedIndex
    root.removeClipTarget(t)
    root.pendingSelect = keep
    root.rebuildIfOpen()
  }

  // ---------------------------------------------------------------- categories
  // All category writes go through here. Image files follow the category file,
  // never lead it, and only through the serialised queue below.
  property var saveOutcome: null

  function showNotice(text) {
    root.notice = text
    noticeTimer.restart()
  }

  Timer {
    id: noticeTimer
    interval: 4000
    onTriggered: root.notice = ""
  }

  function commitData(next) {
    root.commitReason = ""
    if (!root.catsWritable) {
      root.commitReason = "blocked"
      return false
    }
    var text = Categories.serialize(next)
    // The same store as the one on disk: nothing to write, and not a failure.
    if (text === root.storeText) {
      root.store = next
      return true
    }
    // Refuse a store the plugin would not read back, before anything changes.
    if (Categories.utf8Length(text, Categories.maxStoreBytes) > Categories.maxStoreBytes) {
      root.commitReason = "toolarge"
      root.showNotice("Saved clips are full (12 MiB limit), nothing was saved.")
      return false
    }
    var before = root.store
    root.store = next
    root.saveOutcome = null
    categoriesFile.setText(text)
    // Writes are synchronous, so the outcome is known here. Anything but a
    // confirmed save counts as failed: undo the edit and stop further changes.
    if (root.saveOutcome !== true) {
      root.store = before
      root.catsWritable = false
      root.commitReason = "writefailed"
      root.catsError = "Saved clips could not be written, so changes are blocked until the file can be written."
      root.rebuildIfOpen()
      return false
    }
    root.storeText = text
    root.tightenSoon()
    var orphans = Categories.orphanedImages(before, next)
    if (orphans.length > 0) root.jobs.push({ kind: "gc", names: orphans })
    return true
  }

  // The one queue for everything that touches staged or saved images. See Grab.makeQueue.
  readonly property var jobs: Grab.makeQueue(function(job, done) { root.runJob(job, done) }, {
    watchdogMs: 30000,
    startTimer: function(fn, ms) { return root.startJobTimer(fn, ms) },
    log: function(message) { console.warn("omapegui: " + message) }
  })

  Component {
    id: jobTimerComponent
    Timer {
      property var callback: null
      running: true
      repeat: false
      onTriggered: {
        var f = callback
        callback = null
        destroy()
        if (f) f()
      }
    }
  }
  // A one-shot timer for the queue's per-job watchdog; returns what cancels it.
  function startJobTimer(fn, ms) {
    var t = jobTimerComponent.createObject(root, { interval: ms, callback: fn })
    return function() { if (t) { t.callback = null; t.destroy(); t = null } }
  }

  function runJob(job, done) {
    if (job.kind === "grab") root.runGrab(done)
    else if (job.kind === "save") root.runImageSave(job, done)
    else if (job.kind === "sweep") root.runImageSweep(done)
    else root.runImageGc(job, done)
  }

  // Image files a live picker or a queued save still owns, read when asked (inside a job,
  // after its lookups): the picker's image and the sources of every save waiting in line.
  function ownedNow() {
    var live = (root.pickOpen && root.pickItem && root.pickItem.kind === "image") ? root.pickItem.name : ""
    return Grab.ownedImageNames(live, root.jobs.pending())
  }

  function runImageSave(op, done) {
    root.runCmd([root.imgScript, op.src, op.name], null, function(ok) {
      if (!ok) {
        op.say("Could not save", false)
        done()
        return
      }
      // The file is in place; only now does the category learn about it.
      root.invalidateMeta(root.imagesDir + "/" + op.name)
      var r = Categories.addClip(root.store, op.catId, op.clip)
      if (r.added && root.commitData(r.data)) {
        op.say("Saved to " + op.catName, true)
      } else {
        op.say(r.reason === "duplicate" ? "Already in " + op.catName : "Could not save", false)
        // The copy has no reference: a cleanup job in line decides about the file.
        root.jobs.push({ kind: "gc", names: [op.name] })
      }
      root.rebuildIfOpen()
      done()
    }, 10000)
  }

  // The image names the category file refers to, read now. A verifiably missing file means
  // nothing is referenced; one that cannot be read, is too large or is malformed says
  // nothing, so null: nothing is deleted then.
  function withUsedImages(cb) {
    root.readState("categories", root.maxFileBytes, "", function(r) {
      if (r.state === "missing") { cb({}); return }
      if (r.state !== "ok") { cb(null); return }
      var current = Categories.parse(r.text)
      cb(current === null ? null : Categories.imagesInUse(current))
    })
  }

  // Cleanup of named image files. Runs alone in the queue; ownership is read after the
  // lookup, so what it deletes was unowned and unreferenced at that moment, and nothing
  // can stage or queue anything else until it is done.
  function runImageGc(op, done) {
    root.withUsedImages(function(used) {
      if (used === null) { done(); return }
      var del = Grab.deletableImages(op.names, used, root.ownedNow())
      if (del.length === 0) { done(); return }
      // The helper takes bare file names and deletes only inside the plugin's folder.
      root.runCmd([root.imgRmScript].concat(del), null, function(ok) { done() }, 10000)
    })
  }

  // Sweep of the whole images folder for files nothing refers to or owns. The complete
  // listing is read; only the deletion batch is capped, and another sweep is queued when
  // more remain.
  function runImageSweep(done) {
    root.runCapture(["sh", "-c", "ls -1 -- \"$1\" 2>/dev/null", "sh", root.imagesDir], 5000, function(ok, text) {
      if (!ok) { done(); return }
      root.withUsedImages(function(used) {
        if (used === null) { done(); return }
        var plan = Grab.sweepPlan(String(text).split("\n"), used, root.ownedNow(), 100)
        if (plan.del.length === 0) { done(); return }
        root.runCmd([root.imgRmScript].concat(plan.del), null, function(ok2) {
          if (Grab.sweepAgain(plan, ok2)) root.jobs.pushSweepOnce()
          done()
        }, 10000)
      })
    })
  }

  function setTab(id) {
    if (id !== "history" && !Categories.find(root.store, id)) id = "history"
    if (id === root.tab) return
    root.tab = id
    root.filterText = ""
    root.selectedIndex = 0
    root.modal = ""
    root.rebuild(true, true)
    list.contentX = -list.leftMargin
  }

  function cycleTab(delta) {
    var ids = ["history"]
    for (var i = 0; i < root.store.categories.length; i++) ids.push(root.store.categories[i].id)
    var at = Math.max(0, ids.indexOf(root.tab))
    root.setTab(ids[(at + delta + ids.length) % ids.length])
  }

  function createCategory(name, thenSave) {
    if (!root.catsWritable) return ""
    var r = Categories.addCategory(root.store, name)
    if (r.reason === "toomany") {
      root.showNotice("Up to " + Categories.maxCategories + " categories.")
      return ""
    }
    if (!r.id || !root.commitData(r.data)) return ""
    if (thenSave) root.saveTarget(thenSave, r.id)
    return r.id
  }

  // Saves the entry's own content into a category (a copy that outlives the history).
  // `report` (optional) is told the outcome as (text, ok); by default it is shown
  // on the card the entry came from.
  function saveTarget(t, catId, report) {
    var cat = Categories.find(root.store, catId)
    if (!t || !cat || !root.catsWritable) {
      if (report) report("Could not save", false)
      return
    }
    var say = report || function(text, ok) { root.flash(t, text, false) }
    var clip = { id: Categories.newId("k"), savedAt: Date.now() }
    if (t.entryType === "image") {
      var name = t.path.substring(t.path.lastIndexOf("/") + 1)
      clip.type = "image"
      clip.image = name
      clip.mime = t.mime
      var probe = Categories.addClip(root.store, catId, clip)
      if (!probe.added) {
        say(probe.reason === "duplicate" ? "Already in " + cat.name : "Could not save", false)
        return
      }
      root.jobs.push({ kind: "save", src: t.path, name: name, catId: catId, catName: cat.name, clip: clip, say: say })
      return
    }
    clip.type = "text"
    clip.text = t.text
    var r = Categories.addClip(root.store, catId, clip)
    if (r.added && root.commitData(r.data)) {
      root.rebuildIfOpen()
      say("Saved to " + cat.name, true)
    } else if (r.reason === "toolarge") {
      say("Too large (1 MiB max)", false)
    } else if (root.commitReason === "toolarge") {
      say("Saved clips are full", false)
    } else {
      say(r.reason === "duplicate" ? "Already in " + cat.name : "Could not save", false)
    }
  }

  function removeClipTarget(t) {
    if (!t || !t.clipId || !root.catsWritable) return
    // Gone already: nothing to do.
    if (Categories.clipIndex(root.store, t.catId, t.clipId) < 0) return
    root.commitData(Categories.removeClip(root.store, t.catId, t.clipId))
  }

  function moveClipTarget(t, delta) {
    if (!t || !t.clipId || root.filterText || !root.catsWritable) return
    var at = Categories.clipIndex(root.store, t.catId, t.clipId)
    var cat = Categories.find(root.store, t.catId)
    if (at < 0 || !cat || at + delta < 0 || at + delta >= cat.clips.length) return
    root.commitData(Categories.moveClip(root.store, t.catId, t.clipId, delta))
    root.rebuildIfOpen()
    root.scrollToSelected(true)
  }

  function askDeleteCategory(id) {
    var cat = Categories.find(root.store, id)
    if (!cat || !root.catsWritable) return
    closeTimer.stop()
    root.confirmTarget = id
    root.confirmAction = "deleteCategory"
    root.confirmText = "Delete “" + cat.name + "”" + (cat.clips.length > 0 ? " and its " + cat.clips.length + (cat.clips.length === 1 ? " clip" : " clips") : "") + "?"
    confirmDialog.selectedIndex = 0
    root.modal = "confirm"
  }

  function askName(mode, target, initial) {
    if (!root.catsWritable) return
    closeTimer.stop()
    root.nameMode = mode
    root.nameTarget = target
    root.nameInput = initial || ""
    root.modal = "name"
  }

  // Rename a saved clip: from the menu, or F2 on the selected saved clip.
  function askClipName(catId, clipId) {
    var clip = Categories.findClip(root.store, catId, clipId)
    if (!clip) return
    root.askName("clip", { catId: catId, clipId: clipId }, clip.name || "")
  }

  function finishName() {
    var name = root.nameInput.trim()
    var mode = root.nameMode
    var target = root.nameTarget
    root.modal = ""
    if (mode === "clip") {
      // An empty name clears it.
      if (target && Categories.findClip(root.store, target.catId, target.clipId)) {
        root.commitData(Categories.setClipName(root.store, target.catId, target.clipId, name))
        root.rebuildIfOpen()
      }
      return
    }
    if (!name) return
    if (mode === "rename") {
      if (Categories.find(root.store, target)) root.commitData(Categories.renameCategory(root.store, target, name))
    } else {
      var id = root.createCategory(name, target)
      if (id && root.view === "settings") root.focusCategory(id)
      else if (id && !target) root.setTab(id)
    }
  }

  function finishConfirm() {
    var action = root.confirmAction
    var target = root.confirmTarget
    root.modal = ""
    if (action === "deleteCategory" && Categories.find(root.store, target)) {
      if (root.tab === target) root.setTab("history")
      root.commitData(Categories.deleteCategory(root.store, target))
      root.rebuildIfOpen()
    }
  }

  // ---------------------------------------------------------------- menus
  function cardMenuItems(t) {
    var items = [{ id: "paste", label: "Paste", hint: "Enter" }, { id: "copy", label: "Copy", hint: "Click" }]
    if (t.entryType !== "image" && t.kind !== "file") items.push({ id: "plain", label: "Paste as plain text" })
    if (t.kind === "link") items.push({ id: "open", label: "Open link" })
    if (root.catsWritable) items.push({ id: "save", label: "Save to category", sub: true })
    items.push({ separator: true })
    if (t.clipId) {
      if (root.catsWritable) items.push({ id: "renameclip", label: "Rename…", hint: "F2" })
      var at = Categories.clipIndex(root.store, t.catId, t.clipId)
      var cat = Categories.find(root.store, t.catId)
      var count = cat ? cat.clips.length : 0
      if (!root.filterText && at > 0) items.push({ id: "left", label: "Move left", hint: "Shift+←" })
      if (!root.filterText && at >= 0 && at < count - 1) items.push({ id: "right", label: "Move right", hint: "Shift+→" })
      items.push({ id: "remove", label: "Remove from this category" })
    }
    if (Categories.canDelete(t)) items.push({ id: "delete", label: "Delete", hint: "Del", danger: true })
    return items
  }

  function saveSubItems() {
    var items = []
    for (var i = 0; i < root.store.categories.length; i++) {
      var c = root.store.categories[i]
      if (root.inCategory && c.id === root.tab) continue
      items.push({ id: "cat:" + c.id, label: c.name, swatch: root.catColor(c) })
    }
    if (items.length > 0) items.push({ separator: true })
    items.push({ id: "newcat", label: "New category…" })
    return items
  }

  function colourSubItems(catId) {
    var cat = Categories.find(root.store, catId)
    var names = { blue: "Blue", orange: "Orange", green: "Teal", foreground: "Cream", cyan: "Mint", yellow: "Amber", red: "Red", brown: "Brown" }
    var items = []
    for (var i = 0; i < Categories.colorCycle.length; i++) {
      var key = Categories.colorCycle[i]
      items.push({ id: "color:" + key, label: names[key] || key, swatch: root.roleColor(key), checked: !!cat && cat.color === key })
    }
    return items
  }

  function openCardMenu(t, anchorX, anchorBottom) {
    if (!t) return
    closeTimer.stop()
    root.menuKind = "card"
    root.menuTarget = t
    root.menuItems = root.cardMenuItems(t)
    root.menuCursor = 0
    root.subOpen = false
    root.menuAnchorX = anchorX
    root.menuAnchorBottom = anchorBottom
    root.modal = "menu"
  }

  // Menu / Shift+F10: anchored on the selected card.
  function openCardMenuFromKeyboard() {
    if (root.rows.length === 0 || root.selectedIndex < 0) return
    var t = root.targetOf(root.rows[root.selectedIndex])
    var x = root.selectedIndex * root.cardStep + root.sidePad - list.contentX - list.leftMargin + root.cardWidth / 2 - Style.space(20)
    root.openCardMenu(t, Math.max(root.sidePad, x), root.panelHeight - list.y - Style.space(40))
  }

  function moveCategory(id, delta) {
    if (!root.catsWritable) return
    var next = Categories.moveCategory(root.store, id, delta)
    if (next === root.store) return
    if (root.commitData(next)) root.focusCategory(id)
  }

  function openOpenOnMenu(anchorX, anchorBottom) {
    closeTimer.stop()
    var cur = root.settings.openOn
    var items = [
      { id: "oo:history", label: "History", checked: cur === "history" },
      { id: "oo:last", label: "Last tab used", checked: cur === "last" }
    ]
    if (root.store.categories.length > 0) items.push({ separator: true })
    for (var i = 0; i < root.store.categories.length; i++) {
      var c = root.store.categories[i]
      items.push({ id: "oo:" + c.id, label: c.name, swatch: root.catColor(c), checked: cur === c.id })
    }
    root.menuKind = "openon"
    root.menuTarget = ""
    root.menuItems = items
    root.menuCursor = 0
    for (var j = 0; j < items.length; j++) if (items[j].checked) { root.menuCursor = j; break }
    root.subOpen = false
    root.menuAnchorX = anchorX
    root.menuAnchorBottom = anchorBottom
    root.modal = "menu"
  }

  function openTabMenu(catId, anchorX, anchorBottom, withMove) {
    if (!root.catsWritable) return
    closeTimer.stop()
    root.menuKind = "tab"
    root.menuTarget = catId
    var tabItems = [
      { id: "rename", label: "Rename", hint: "F2" },
      { id: "colour", label: "Change color", sub: true }
    ]
    if (withMove) {
      var cats = root.store.categories
      var at = -1
      for (var ci = 0; ci < cats.length; ci++) if (cats[ci].id === catId) at = ci
      if (at > 0) tabItems.push({ id: "catup", label: "Move up", hint: "Shift+↑" })
      if (at >= 0 && at < cats.length - 1) tabItems.push({ id: "catdown", label: "Move down", hint: "Shift+↓" })
    }
    tabItems.push({ separator: true })
    tabItems.push({ id: "deletecat", label: "Delete", danger: true })
    root.menuItems = tabItems
    root.menuCursor = 0
    root.subOpen = false
    root.menuAnchorX = anchorX
    root.menuAnchorBottom = anchorBottom
    root.modal = "menu"
  }

  function openSub() {
    var item = root.menuItems[root.menuCursor]
    if (!item || !item.sub) return false
    if (item.id === "save") root.subItems = root.saveSubItems()
    else if (item.id === "colour") root.subItems = root.colourSubItems(root.menuTarget)
    else return false
    root.subCursor = 0
    root.subFor = root.menuCursor
    root.subOpen = true
    return true
  }

  function moveMenuCursor(delta, sub) {
    var items = sub ? root.subItems : root.menuItems
    var at = sub ? root.subCursor : root.menuCursor
    for (var n = 0; n < items.length; n++) {
      at = (at + delta + items.length) % items.length
      if (!items[at].separator) break
    }
    if (sub) root.subCursor = at
    else root.menuCursor = at
  }

  function runMenuItem(item) {
    if (!item || item.separator) return
    var t = root.menuKind === "card" ? root.menuTarget : null
    var catId = root.menuKind === "tab" ? root.menuTarget : ""
    var id = String(item.id)
    root.modal = ""
    root.subOpen = false
    if (root.menuKind === "openon") {
      if (id.indexOf("oo:") === 0) settingsStore.set("openOn", id.substring(3))
      return
    }
    if (id === "paste") root.pasteTarget(t)
    else if (id === "copy") root.copyAndClose(t)
    else if (id === "plain") root.pastePlainTarget(t)
    else if (id === "open") root.openLinkTarget(t)
    else if (id === "left") root.moveClipTarget(t, -1)
    else if (id === "right") root.moveClipTarget(t, 1)
    else if (id === "remove" || id === "delete") root.removeTarget(t)
    else if (id === "renameclip") { if (t && t.clipId) root.askClipName(t.catId, t.clipId) }
    else if (id === "newcat") root.askName("new", t)
    else if (id.indexOf("cat:") === 0) root.saveTarget(t, id.substring(4))
    else if (id === "rename") {
      var cat = Categories.find(root.store, catId)
      if (cat) root.askName("rename", catId, cat.name)
    } else if (id === "catup") root.moveCategory(catId, -1)
    else if (id === "catdown") root.moveCategory(catId, 1)
    else if (id === "deletecat") root.askDeleteCategory(catId)
    else if (id.indexOf("color:") === 0) {
      if (Categories.find(root.store, catId)) root.commitData(Categories.recolorCategory(root.store, catId, id.substring(6)))
    }
  }

  // Enter: the open submenu's row, else the parent row.
  function activateMenu() {
    if (root.subOpen) {
      root.runMenuItem(root.subItems[root.subCursor])
      return
    }
    root.chooseParent(root.menuCursor)
  }

  // A parent-menu row (click or Enter): open its submenu, or run it. Clicking an
  // already open parent leaves its submenu as it is and runs nothing.
  function chooseParent(index) {
    root.menuCursor = index
    var item = root.menuItems[index]
    if (!item || item.separator) return
    if (item.sub) {
      if (!(root.subOpen && root.subFor === index)) root.openSub()
    } else {
      root.runMenuItem(item)
    }
  }

  function endPress() {
    root.pressActive = false
    if (root.rebuildPending) root.rebuildIfOpen()
  }

  // ---------------------------------------------------------------- selection
  function setFilter(text) {
    root.filterText = text
    root.selectedIndex = 0
    root.rebuild(true, true)
    list.contentX = -list.leftMargin
  }

  function select(index) {
    if (root.rows.length === 0) return
    root.selectedIndex = Math.max(0, Math.min(index, root.rows.length - 1))
    root.scrollToSelected(true)
  }

  // ---------------------------------------------------------------- scrolling
  function clampX(x) {
    var maxX = Math.max(-list.leftMargin, list.contentWidth - list.width + list.rightMargin)
    return Math.max(-list.leftMargin, Math.min(x, maxX))
  }

  function scrollToSelected(animate) {
    if (root.selectedIndex < 0) return
    var left = root.selectedIndex * root.cardStep
    var right = left + root.cardWidth
    var target = list.contentX
    if (left < list.contentX + list.leftMargin) target = left - list.leftMargin
    else if (right > list.contentX + list.width - list.rightMargin) target = right - list.width + list.rightMargin
    target = root.clampX(target)
    scrollAnim.stop()
    if (animate && Style.duration(1) > 0) {
      scrollAnim.to = target
      scrollAnim.start()
    } else {
      list.contentX = target
    }
  }

  // First card whose left edge is in view; Ctrl+1 pastes this one.
  readonly property int firstVisible: Math.max(0, Math.ceil((list.contentX - 4) / root.cardStep))
  function visibleCount() {
    var count = 0
    for (var i = firstVisible; i < root.rows.length; i++) {
      var right = i * root.cardStep + root.cardWidth
      if (right > list.contentX + list.width) break
      count++
    }
    return Math.min(9, count)
  }

  // ---------------------------------------------------------------- plumbing
  // Writes to the category file stay off from now until a load has parsed it (or
  // found it missing). Every reload switches them off first.

  // A file is read at all only if it is no larger than this (bytes). The size is
  // asked of the file system first, so an oversized file is never loaded.
  readonly property int maxFileBytes: ClipboardHistory.maxFileBytes

  // A command whose output is wanted: settled exactly once, with (ok, text), on
  // normal exit, failed start, or a deadline. ok means it exited 0.
  Component {
    id: captureComponent
    Process {
      id: cap
      property var finished: null
      property var deadlineTimer: null
      property bool gotExit: false
      property bool gotStream: false
      property int exitCode: -1
      property string out: ""

      property var gate: Grab.makeProcessGate(function(ok, text) {
        if (cap.deadlineTimer) cap.deadlineTimer.destroy()
        var f = cap.finished
        cap.finished = null
        if (f) f(ok, text)
      })
      function act(actions) {
        for (var i = 0; i < actions.length; i++) {
          var a = actions[i]
          if (a === "sigterm") cap.running = false
          else if (a === "startGrace") graceTimer.start()
          else if (a === "sigkill") { if (typeof cap.signal === "function" && cap.running) cap.signal(9) }
          else if (a === "startFinal") finalTimer.start()
          else if (a === "destroy") cap.destroy()
        }
      }
      function expire() { act(gate.deadline()) }
      property Timer graceTimer: Timer {
        interval: 1500
        onTriggered: cap.act(cap.gate.graceElapsed())
      }
      property Timer finalTimer: Timer {
        interval: 1000
        onTriggered: cap.act(cap.gate.finalElapsed())
      }
      function maybeSettle() {
        if (gotExit && gotStream && gate.state() === "running") act(gate.exited(exitCode === 0, out))
      }

      stdout: StdioCollector {
        waitForEnd: true
        onStreamFinished: {
          cap.out = text
          cap.gotStream = true
          cap.maybeSettle()
        }
      }
      onExited: function(code, status) {
        // After the deadline the exit itself is the answer; no need to wait for the stream.
        if (cap.gate.state() !== "running") { cap.act(cap.gate.exited(false, "")); return }
        cap.exitCode = status === 0 ? code : -1
        cap.gotExit = true
        cap.maybeSettle()
      }
      // A process that fails to start emits no exit, only this.
      onRunningChanged: {
        if (!running && !gotExit && gate.state() === "running") Qt.callLater(function() { if (!cap.gotExit) cap.act(cap.gate.failedToStart()) })
      }
    }
  }

  function runCapture(command, deadlineMs, cb) {
    var p = captureComponent.createObject(root, { command: command, finished: cb })
    p.deadlineTimer = deadlineComponent.createObject(root, { interval: deadlineMs || 5000, proc: p })
    p.running = true
  }

  // One bounded read of a known file, through one helper process (readstate.sh): the file is opened once,
  // checked on that descriptor (a regular file, within the limit) and read for at most limit+1 bytes, so a
  // replaced, special or growing file can neither exceed the limit nor block the shell. Calls back with
  // { state: ok|unchanged|missing|toolarge|unreadable, text, sig }. `sig` (the signature of a previous
  // "ok") lets an unchanged file be skipped without reading it.
  function readState(kind, cap, sig, cb) {
    root.runCapture([root.readScript, kind, String(cap), sig || ""], 6000, function(ok, text) {
      cb(ok ? Grab.parseRead(text) : { state: "unreadable", text: "", sig: "" })
    })
  }

  readonly property string tooBigMessage: "The saved clips file is too large to read (over 16 MiB), so saved clips are read-only until it is fixed."
  readonly property string unreadableMessage: "The saved clips file could not be read, so saved clips are read-only until it is fixed."

  // The two files OmaPegui writes are given their path (so they can be written) only after a good
  // read; reading itself never goes through a FileView.
  property bool catsArmed: false
  property bool timesArmed: false
  property int catsReadSeq: 0

  // cb(state) is told "ok" (a good read, or no file yet), or "unreadable" (any failure, or a newer read took over).
  // Writes stay off from the moment this starts until a good read has answered.
  function reloadCats(cb) {
    root.catsWritable = false
    if (!root.stateOK) { if (cb) cb("unreadable"); return }
    var seq = ++root.catsReadSeq
    root.readState("categories", root.maxFileBytes, "", function(r) {
      if (seq !== root.catsReadSeq) { if (cb) cb("unreadable"); return }
      if (r.state === "missing") {
        root.store = Categories.emptyData()
        root.storeText = ""
        root.catsWritable = true
        root.catsError = ""
        root.catsArmed = true
      } else if (r.state === "toolarge") {
        root.catsError = root.tooBigMessage
      } else if (r.state !== "ok") {
        root.catsError = root.unreadableMessage
      } else {
        var d = Categories.parse(r.text)
        if (d === null) {
          root.catsWritable = false
          root.catsError = root.unreadableMessage
        } else {
          root.store = d
          root.storeText = r.text
          root.catsWritable = true
          root.catsError = ""
          root.catsArmed = true
        }
      }
      root.rebuildIfOpen()
      if (cb) cb(root.catsWritable ? "ok" : "unreadable")
    })
  }

  // The stock history is Omarchy's file: read-only for OmaPegui, one bounded read at a time. A missing
  // file means an empty history (the stock plugin may not be enabled); too large or unreadable keeps the
  // previous snapshot. A timer asks again (2 s open, 5 s closed), so new items are seen and
  // stamped as they arrive (items that land within one interval share a stamp), and an unchanged file (same size, mtime and inode) costs no read at all.
  property string historySig: ""
  property bool historyLoaded: false
  property bool historyBusy: false
  property bool historyAgain: false

  function reloadHistory() {
    if (!root.stateReady) return
    if (root.historyBusy) { root.historyAgain = true; return }
    root.historyBusy = true
    root.readState("history", root.maxFileBytes, root.historySig, function(r) {
      root.historyBusy = false
      if (r.state === "missing") {
        root.historyMissing = true
        root.historySig = ""
        root.historyLoaded = true
        root.loadHistory("[]")
      } else if (r.state === "unchanged") {
        root.historyMissing = false
        root.historyLoaded = true
      } else if (r.state === "ok") {
        root.historyMissing = false
        root.historyLoaded = true
        root.historySig = r.sig
        root.loadHistory(r.text)
      }
      if (root.historyAgain) { root.historyAgain = false; root.reloadHistory() }
    })
  }

  Timer {
    interval: root.opened ? 2000 : 5000
    repeat: true
    running: root.stateReady
    onTriggered: root.reloadHistory()
  }

  function reloadTimes() {
    if (!root.stateOK) return
    root.readState("times", root.maxFileBytes, "", function(r) {
      if (r.state === "missing") {
        // Armed too, so there is a path to write to; the timestamps start empty.
        root.times = {}
        root.timesLoaded = true
        root.timesArmed = true
        return
      }
      if (r.state !== "ok") return
      var parsed = null
      try { parsed = JSON.parse(r.text || "{}") } catch (e) { parsed = null }
      root.times = parsed && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : {}
      root.timesLoaded = true
      root.timesArmed = true
      root.pruneTimes()
    })
  }

  // Omarchy's colours, read the same bounded way.
  function reloadTheme() {
    root.readState("theme", 65536, "", function(r) {
      if (r.state !== "ok") return
      var next = {}
      var lines = r.text.split("\n")
      for (var i = 0; i < lines.length; i++) {
        var m = lines[i].match(/^\s*([A-Za-z0-9_-]+)\s*=\s*["']?(#[0-9A-Fa-f]{6})/)
        if (m) next[m[1]] = m[2]
      }
      root.palette = next
    })
  }

  // Modes of what the plugin wrote are tightened a moment after each write.
  function tightenSoon() {
    if (root.stateOK) permTimer.restart()
  }

  Timer {
    id: permTimer
    interval: 400
    onTriggered: root.runCmd([root.setupScript], null, null, 8000)
  }

  function randomSalt() {
    var s = ""
    for (var i = 0; i < 24; i++) s += ("0" + Math.floor(Math.random() * 256).toString(16)).slice(-2)
    return s
  }

  // Make the private folder (0700, ours, not a symlink) and get the random salt.
  // Only then is anything read from or written to it. The exit code decides; the
  // output is the salt. Run at load and again on every open until it succeeds.
  function runSetup() {
    if (root.setupRunning) return
    root.setupRunning = true
    root.runCapture([root.setupScript], 10000, function(ok, text) {
      root.setupRunning = false
      root.finishSetup(ok ? String(text).trim() : "", ok)
    })
  }

  function finishSetup(salt, exitedOk) {
    var good = exitedOk && /^[0-9a-f]{48}$/.test(salt)
    root.stateOK = good
    if (good) root.salt = salt
    else if (root.salt === "") root.salt = root.randomSalt()
    root.stateReady = true
    if (!good) {
      root.catsWritable = false
      root.catsError = "The plugin's data folder is missing or not safe to use, so saved clips are turned off."
    }
    // (Re)start the loads; the salt may have changed, so the history is read again.
    root.historySig = ""
    root.reloadHistory()
    if (good) {
      root.reloadCats()
      root.reloadTimes()
    }
  }

  Component.onCompleted: {
    root.runSetup()
    root.reloadTheme()
  }

  // Saved clips and their timestamps: these two FileViews only WRITE (atomically, in OmaPegui's own folder).
  // Nothing is read through a FileView: preload is off and nothing calls text().
  FileView {
    id: categoriesFile
    path: root.catsArmed ? root.categoriesPath : ""
    preload: false
    atomicWrites: true
    // Synchronous, so the image cleanup that follows a save reads what was saved.
    blockWrites: true
    printErrors: false
    onSaved: root.saveOutcome = true
    onSaveFailed: root.saveOutcome = false
  }

  FileView {
    id: timesFile
    path: root.timesArmed ? root.timesPath : ""
    preload: false
    atomicWrites: true
    blockWrites: true
    printErrors: false
  }

  Timer {
    interval: 30000
    repeat: true
    running: root.opened
    onTriggered: root.now = Date.now()
  }

  Timer {
    interval: 530
    repeat: true
    running: root.opened
    onTriggered: root.caretOn = !root.caretOn
  }

  Timer {
    id: flashTimer
    onTriggered: root.flashT = null
  }

  // Closes the strip shortly after a successful copy, but only the session that
  // asked for it, and only if nothing else has been opened in the meantime.
  Timer {
    id: closeTimer
    property int gen: 0
    interval: 520
    onTriggered: {
      if (gen === root.openGen && root.opened && root.modal === "") root.close()
    }
  }

  NumberAnimation {
    id: scrollAnim
    target: list
    property: "contentX"
    duration: Style.duration(160)
    easing.type: Easing.BezierSpline
    easing.bezierCurve: Style.easeOut
  }

  // 0 = fully below the screen edge, 1 = fully up.
  property real reveal: 0
  readonly property bool windowReady: win.visible && !!root.targetScreen && !!root.targetMonitor
    && win.width === root.targetScreen.width
    && Math.round(win.devicePixelRatio * 120) === Math.round(root.targetMonitor.scale * 120)
  readonly property real revealTarget: (root.opened && root.windowReady) ? 1 : 0
  onRevealTargetChanged: {
    revealAnim.stop()
    revealAnim.to = root.revealTarget
    if (root.reveal !== root.revealTarget) revealAnim.start()
  }
  onRevealChanged: {
    if (root.reveal <= 0 && !root.opened) root.targetScreen = null
  }

  NumberAnimation {
    id: revealAnim
    target: root
    property: "reveal"
    duration: Style.duration(180)
    easing.type: Easing.BezierSpline
    easing.bezierCurve: Style.easeOut
  }

  PointerMoveGate {
    id: pointerGate
    referenceItem: slide
  }

  // ---------------------------------------------------------------- window
  PanelWindow {
    id: win

    visible: (root.opened || root.reveal > 0) && !!root.targetScreen && !!root.targetMonitor
    screen: root.targetScreen
    // Full screen, like the shell's own overlays: the part above the strip is a
    // transparent click-catcher, so a click outside the strip closes it and is not
    // passed on to the window behind. Menus then have the whole height to use.
    anchors { left: true; right: true; top: true; bottom: true }
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    // Same namespace as the built-in panel so Hyprland's layer rules for it
    // (no compositor animation, glassy toggle) apply here too.
    WlrLayershell.namespace: "omarchy-clipboard"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: root.opened ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

    onVisibleChanged: if (visible) Hyprland.refreshMonitors()

    // A press anywhere outside the strip closes it (and any menu or dialog); the
    // press is consumed here, so it never reaches the window behind. Wheel
    // events are not handled, so scrolling out there changes nothing.
    MouseArea {
      anchors.fill: parent
      z: -1
      acceptedButtons: Qt.AllButtons
      onPressed: root.close()
    }

    // With a menu open, a press elsewhere on the strip closes only the menu.
    MouseArea {
      x: slide.x
      y: slide.y
      width: slide.width
      height: slide.height
      z: 5
      enabled: root.modal === "menu"
      acceptedButtons: Qt.AllButtons
      onPressed: root.modal = ""
    }

    Item {
      id: slide
      width: parent.width
      height: root.panelHeight
      y: parent.height - root.panelHeight + (1 - root.reveal) * root.panelHeight
      visible: root.reveal > 0

      BorderSurface {
        id: surface
        // Extra height pushes the bottom corners and edge off screen.
        x: 0
        y: 0
        width: parent.width
        height: parent.height + root.panelRadius * 2
        radius: root.panelRadius
        color: root.panelColor
        borderSpec: root.borderSpec

        MouseArea {
          anchors.fill: parent
          acceptedButtons: Qt.AllButtons
          onClicked: {}
        }
      }

      Item {
        id: keyCatcher
        anchors.fill: parent
        focus: true

        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function(event) {
          event.accepted = true
          var text = event.text
          var printable = text && text.length === 1 && text.charCodeAt(0) >= 32 && text.charCodeAt(0) !== 127
          var ctrl = (event.modifiers & Qt.ControlModifier) && !(event.modifiers & (Qt.AltModifier | Qt.MetaModifier))
          var shift = event.modifiers & Qt.ShiftModifier

          if (root.modal === "name") {
            if (event.key === Qt.Key_Escape) root.modal = ""
            else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) root.finishName()
            else if (event.key === Qt.Key_Backspace) root.nameInput = ctrl ? root.nameInput.replace(/\s+$/, "").replace(/\S+$/, "") : root.nameInput.slice(0, -1)
            else if (!ctrl && printable && root.nameInput.length < (root.nameMode === "clip" ? Categories.maxClipNameLength : 40)) root.nameInput += text
            return
          }

          if (root.modal === "confirm") {
            confirmDialog.handleKey(event)
            return
          }

          if (root.modal === "menu") {
            if (event.key === Qt.Key_Escape) {
              // Esc closes only the menu; a submenu first.
              if (root.subOpen) root.subOpen = false
              else root.modal = ""
            } else if (event.key === Qt.Key_Up) root.moveMenuCursor(-1, root.subOpen)
            else if (event.key === Qt.Key_Down) root.moveMenuCursor(1, root.subOpen)
            else if (event.key === Qt.Key_Right) { if (!root.subOpen) root.openSub() }
            else if (event.key === Qt.Key_Left) root.subOpen = false
            else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) root.activateMenu()
            return
          }

          if (root.view === "settings") {
            settingsView.handleKey(event)
            return
          }

          if (event.key === Qt.Key_Escape) {
            if (root.filterText) root.setFilter("")
            else root.close()
          } else if (event.key === Qt.Key_Menu || (event.key === Qt.Key_F10 && shift)) {
            root.openCardMenuFromKeyboard()
          } else if (event.key === Qt.Key_F2) {
            var sel = (root.selectedIndex >= 0 && root.selectedIndex < root.rows.length) ? root.rows[root.selectedIndex] : null
            if (root.inCategory && sel && sel.clipId) root.askClipName(root.tab, sel.clipId)
            else if (root.inCategory) root.askName("rename", root.tab, root.activeCat.name)
          } else if (event.key === Qt.Key_Tab) {
            root.cycleTab(1)
          } else if (event.key === Qt.Key_Backtab) {
            root.cycleTab(-1)
          } else if (ctrl && (event.key === Qt.Key_Left || event.key === Qt.Key_Right)) {
            root.cycleTab(event.key === Qt.Key_Right ? 1 : -1)
          } else if (ctrl && event.key === Qt.Key_Comma) {
            root.toggleSettings()
          } else if (ctrl && event.key >= Qt.Key_1 && event.key <= Qt.Key_9) {
            var nth = event.key - Qt.Key_1
            // Only on cards that have been painted: with a rebuild waiting, apply it
            // and ignore this press; right after a replacement, ignore it too.
            if (root.rebuildPending) root.rebuildIfOpen()
            else if (Date.now() - root.rowsStamp > 150 && nth < root.visibleCount()) root.activateIndex(root.firstVisible + nth)
          } else if (Util.editsFilter(event, root.filterText)) {
            root.setFilter(Util.editedFilter(event, root.filterText))
          } else if (event.key === Qt.Key_Delete) {
            root.removeIndex(root.selectedIndex)
          } else if (shift && root.inCategory && (event.key === Qt.Key_Left || event.key === Qt.Key_Right)) {
            if (root.selectedIndex >= 0 && root.selectedIndex < root.rows.length)
              root.moveClipTarget(root.targetOf(root.rows[root.selectedIndex]), event.key === Qt.Key_Right ? 1 : -1)
          } else if (event.key === Qt.Key_Left) {
            pointerGate.reset()
            root.select(root.selectedIndex + (Commons.I18n.rightToLeft ? 1 : -1))
          } else if (event.key === Qt.Key_Right) {
            pointerGate.reset()
            root.select(root.selectedIndex + (Commons.I18n.rightToLeft ? -1 : 1))
          } else if (event.key === Qt.Key_Home) {
            root.select(0)
          } else if (event.key === Qt.Key_End) {
            root.select(root.rows.length - 1)
          } else if (event.key === Qt.Key_PageUp) {
            root.select(root.selectedIndex - Math.max(1, Math.floor(list.width / root.cardStep) - 1))
          } else if (event.key === Qt.Key_PageDown) {
            root.select(root.selectedIndex + Math.max(1, Math.floor(list.width / root.cardStep) - 1))
          } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            root.activateIndex(root.selectedIndex)
          } else if (event.key === Qt.Key_Up || event.key === Qt.Key_Down) {
            // Nothing to move through vertically.
          } else if (!ctrl && printable) {
            root.setFilter(root.filterText + text)
          } else {
            event.accepted = false
          }
        }
      }

      // ------------------------------------------------------------ top row
      Item {
        id: topRow
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: root.sidePad
        anchors.rightMargin: root.sidePad
        anchors.topMargin: Style.space(16)
        height: root.topRowHeight

        // Tabs: History, the categories, then "+".
        Flickable {
          id: tabs
          visible: root.view !== "settings"
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          height: parent.height
          width: Math.min(tabRow.width, Math.max(Style.space(120), (parent.width - field.width) / 2 - Style.space(20)))
          contentWidth: tabRow.width
          contentHeight: height
          clip: true
          interactive: contentWidth > width
          boundsBehavior: Flickable.StopAtBounds

          Row {
            id: tabRow
            height: parent.height
            spacing: Style.space(6)

            Repeater {
              model: [{ id: "history", name: "History" }].concat(root.store.categories)

              delegate: Rectangle {
                id: tabItem
                required property var modelData
                readonly property bool active: !!modelData && root.tab === modelData.id
                readonly property bool isHistory: !!modelData && modelData.id === "history"
                anchors.verticalCenter: parent.verticalCenter
                height: Style.space(28)
                width: tabLabel.x + tabLabel.implicitWidth + Style.space(12)
                radius: height / 2
                color: active ? Util.alpha(root.textColor, 0.15) : (tabHover.containsMouse ? Util.alpha(root.textColor, 0.08) : "transparent")
                border.width: active ? 1 : 0
                border.color: Util.alpha(root.textColor, 0.14)

                Rectangle {
                  id: tabDot
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(11)
                  anchors.verticalCenter: parent.verticalCenter
                  width: Style.space(9)
                  height: width
                  radius: width / 2
                  color: tabItem.isHistory ? "transparent" : root.catColor(tabItem.modelData)
                  border.width: tabItem.isHistory ? 1 : 0
                  border.color: Util.alpha(root.textColor, 0.55)
                }

                Text {
                  id: tabLabel
                  anchors.verticalCenter: parent.verticalCenter
                  x: tabDot.x + tabDot.width + Style.space(7)
                  text: tabItem.modelData ? tabItem.modelData.name : ""
                  color: root.textColor
                  opacity: tabItem.active ? 1 : 0.62
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  font.bold: tabItem.active
                  textFormat: Text.PlainText
                }

                MouseArea {
                  id: tabHover
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  acceptedButtons: Qt.LeftButton | Qt.RightButton
                  onClicked: function(mouse) {
                    if (mouse.button === Qt.RightButton) {
                      if (tabItem.isHistory) return
                      root.setTab(tabItem.modelData.id)
                      var p = tabItem.mapToItem(slide, 0, 0)
                      root.openTabMenu(tabItem.modelData.id, p.x, root.panelHeight - p.y + Style.space(8))
                    } else {
                      root.setTab(tabItem.modelData.id)
                    }
                  }
                }
              }
            }

            Rectangle {
              id: plus
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(28)
              height: width
              radius: width / 2
              opacity: root.catsWritable ? 1 : 0.4
              color: plusHover.containsMouse ? Util.alpha(root.textColor, 0.12) : "transparent"
              border.width: 1
              border.color: Util.alpha(root.textColor, 0.2)

              Text {
                anchors.centerIn: parent
                anchors.verticalCenterOffset: -1
                text: "+"
                color: root.textColor
                opacity: 0.75
                font.family: root.fontFamily
                font.pixelSize: Style.font.heading
                textFormat: Text.PlainText
              }

              MouseArea {
                id: plusHover
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.askName("new", null)
              }
            }
          }
        }

        Rectangle {
          id: field
          visible: root.view !== "settings"
          anchors.centerIn: parent
          width: Math.min(Style.space(380), parent.width - Style.space(520))
          height: parent.height
          radius: height / 2
          color: Util.alpha(root.textColor, 0.07)
          border.width: 1
          border.color: root.filterText ? Util.alpha(root.accent, 0.85) : Util.alpha(root.textColor, 0.14)

          Text {
            id: glass
            anchors.left: parent.left
            anchors.leftMargin: Style.space(14)
            anchors.verticalCenter: parent.verticalCenter
            text: "\u{f0349}"
            color: root.textColor
            opacity: 0.55
            font.family: root.fontFamily
            font.pixelSize: Style.font.icon
            textFormat: Text.PlainText
          }

          Item {
            id: typed
            anchors.left: glass.right
            anchors.leftMargin: Style.space(10)
            anchors.right: parent.right
            anchors.rightMargin: Style.space(16)
            anchors.verticalCenter: parent.verticalCenter
            height: parent.height
            clip: true

            Text {
              id: typedText
              anchors.verticalCenter: parent.verticalCenter
              // Keep the end of long queries in view.
              x: Math.min(0, typed.width - width - caret.width - 2)
              visible: root.filterText.length > 0
              text: root.filterText
              color: root.textColor
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              textFormat: Text.PlainText
            }

            Rectangle {
              id: caret
              width: Math.max(1, Style.space(2))
              height: Style.font.title + 2
              anchors.verticalCenter: parent.verticalCenter
              x: root.filterText.length > 0 ? typedText.x + typedText.width + 1 : 0
              color: root.accent
              visible: root.opened && root.caretOn && root.modal === ""
            }

            Text {
              visible: root.filterText.length === 0
              anchors.verticalCenter: parent.verticalCenter
              anchors.left: parent.left
              anchors.leftMargin: caret.width + Style.space(6)
              text: root.inCategory ? "Search " + root.activeCat.name : "Type to search"
              color: root.textColor
              opacity: 0.45
              elide: Text.ElideRight
              width: parent.width - caret.width - Style.space(6)
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              textFormat: Text.PlainText
            }
          }
        }

        // Settings: the section pills (where the tabs are), and the way back.
        Row {
          visible: root.view === "settings"
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(6)

          Repeater {
            model: [{ id: "categories", name: "Categories" }, { id: "panel", name: "Panel" }, { id: "about", name: "About" }]

            delegate: Rectangle {
              id: secPill
              required property var modelData
              readonly property bool active: settingsView.section === modelData.id
              height: Style.space(28)
              width: secLabel.implicitWidth + Style.space(24)
              radius: height / 2
              color: active ? Util.alpha(root.textColor, 0.15) : (secHover.containsMouse ? Util.alpha(root.textColor, 0.08) : "transparent")
              border.width: active ? 1 : 0
              border.color: Util.alpha(root.textColor, 0.14)

              Text {
                id: secLabel
                anchors.centerIn: parent
                text: secPill.modelData.name
                color: root.textColor
                opacity: secPill.active ? 1 : 0.62
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                font.bold: secPill.active
                textFormat: Text.PlainText
              }

              MouseArea {
                id: secHover
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: settingsView.section = secPill.modelData.id
              }
            }
          }
        }

        Text {
          visible: root.view === "settings"
          anchors.right: gear.left
          anchors.rightMargin: Style.space(10)
          anchors.verticalCenter: parent.verticalCenter
          text: "Esc to go back"
          color: root.textColor
          opacity: 0.6
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          textFormat: Text.PlainText
        }

        Rectangle {
          id: gear
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(28)
          height: width
          radius: width / 2
          color: root.view === "settings" ? Util.alpha(root.textColor, 0.15) : (gearHover.containsMouse ? Util.alpha(root.textColor, 0.12) : "transparent")
          border.width: 1
          border.color: root.view === "settings" ? Util.alpha(root.textColor, 0.14) : Util.alpha(root.textColor, 0.2)

          Text {
            anchors.centerIn: parent
            text: "\u{f08bb}"
            color: root.textColor
            opacity: 0.75
            font.family: root.fontFamily
            font.pixelSize: Style.font.icon
            textFormat: Text.PlainText
          }

          MouseArea {
            id: gearHover
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.toggleSettings()
          }
        }

        Text {
          visible: root.view !== "settings"
          anchors.right: gear.left
          anchors.rightMargin: Style.space(10)
          anchors.verticalCenter: parent.verticalCenter
          color: root.textColor
          opacity: 0.55
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          textFormat: Text.PlainText
          text: {
            var total = root.inCategory ? root.activeCat.clips.length : root.history.length
            var shown = root.rows.length
            if (root.filterText) return shown + " of " + total
            return total + (total === 1 ? " item" : " items")
          }
        }
      }

      // One plain line when the saved clips file could not be read.
      Text {
        id: catsBanner
        visible: root.catsError.length > 0 || root.notice.length > 0
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: topRow.bottom
        anchors.leftMargin: root.sidePad
        anchors.rightMargin: root.sidePad
        anchors.topMargin: Style.space(8)
        elide: Text.ElideRight
        text: root.catsError.length > 0 ? root.catsError : root.notice
        color: root.catsError.length > 0 ? Commons.Color.urgent : root.textColor
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        textFormat: Text.PlainText
      }

      // ------------------------------------------------------------ strip
      ListView {
        id: list
        visible: root.view !== "settings"
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: topRow.bottom
        anchors.bottom: parent.bottom
        anchors.topMargin: (root.catsError.length > 0 || root.notice.length > 0) ? Style.space(30) : Style.space(10)
        anchors.bottomMargin: Style.space(14)
        orientation: ListView.Horizontal
        leftMargin: root.sidePad
        rightMargin: root.sidePad
        spacing: root.cardGap
        model: root.rows
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        cacheBuffer: root.cardStep * 3
        flickDeceleration: 4000
        maximumFlickVelocity: 6000
        reuseItems: false

        // Wheel: vertical or horizontal notches both slide the strip.
        WheelHandler {
          acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
          onWheel: function(event) {
            var d = event.angleDelta.y !== 0 ? event.angleDelta.y : event.angleDelta.x
            scrollAnim.stop()
            pointerGate.reset()
            list.contentX = root.clampX(list.contentX - d * 1.1)
          }
        }

        delegate: Item {
          id: slot
          required property int index
          required property var modelData

          readonly property bool isSelected: index === root.selectedIndex
          readonly property int rank: index - root.firstVisible
          // Taken on press: what a click acts on, and the state it was taken in.
          property var pressT: null
          property int pressGen: -1
          property string pressTab: ""
          width: root.cardWidth
          height: ListView.view.height

          Card {
            id: card
            width: parent.width
            height: parent.height - Style.space(8)
            y: slot.isSelected ? 0 : Style.space(8)
            opacity: slot.isSelected ? 1 : 0.8
            Behavior on y { NumberAnimation { duration: Style.duration(120); easing.type: Easing.BezierSpline; easing.bezierCurve: Style.easeOut } }
            Behavior on opacity { NumberAnimation { duration: Style.duration(120) } }

            row: slot.modelData
            selected: slot.isSelected
            cardColor: root.cardColor
            textColor: root.textColor
            accent: root.accent
            headerColor: root.kindColors[slot.modelData.kind] || root.accent
            headerText: root.headerTextFor(headerColor)
            fontFamily: root.fontFamily
            monoFamily: root.monoFamily
            radius: root.cardRadius
            imageUrl: root.previewUrlFor(slot.modelData)
            imageNote: root.previewNoteFor(slot.modelData)
            timeText: root.timeFor(slot.modelData)
            footerText: root.footerFor(slot.modelData)
            shortcutText: slot.rank >= 0 && slot.rank < root.visibleCount() ? "Ctrl+" + (slot.rank + 1) : ""
            toast: root.flashMatches(slot.modelData) ? root.flashText : ""
            imageCrop: root.imageCropFor(slot.modelData)
          }

          // Hover is the same as keyboard selection, so the card a click
          // will take is always the ringed one.
          MouseArea {
            id: hover
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            onPositionChanged: function(mouse) {
              if (root.modal === "") {
                if (pointerGate.moved(hover, mouse)) root.selectedIndex = slot.index
              }
            }
            onPressed: function(mouse) {
              root.pressActive = true
              slot.pressT = root.targetOf(slot.modelData)
              slot.pressGen = root.rowsGen
              slot.pressTab = root.tab
            }
            // After the click handler (released comes first), so a rebuild held back
            // during the press cannot cancel it.
            onReleased: Qt.callLater(function() { root.endPress() })
            onCanceled: root.endPress()
            onClicked: function(mouse) {
              // The cards or the tab changed since the press: cancel, do not guess.
              if (slot.pressT === null || slot.pressGen !== root.rowsGen || slot.pressTab !== root.tab) return
              root.selectedIndex = slot.index
              var t = slot.pressT
              if (mouse.button === Qt.RightButton) {
                var p = hover.mapToItem(slide, mouse.x, mouse.y)
                root.openCardMenu(t, p.x, root.panelHeight - p.y)
              } else {
                root.copyAndClose(t)
              }
            }
          }
        }
      }

      // ------------------------------------------------------------ settings
      SettingsView {
        id: settingsView
        host: root
        visible: root.view === "settings"
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: topRow.bottom
        anchors.bottom: parent.bottom
        anchors.leftMargin: root.sidePad
        anchors.rightMargin: root.sidePad
        anchors.topMargin: (root.catsError.length > 0 || root.notice.length > 0) ? Style.space(30) : Style.space(10)
        anchors.bottomMargin: Style.space(14)
      }

      // ------------------------------------------------------------ empty
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.verticalCenter: list.verticalCenter
        width: parent.width - root.sidePad * 2
        visible: root.rows.length === 0 && root.view !== "settings"
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideRight
        color: root.textColor
        opacity: 0.6
        font.family: root.fontFamily
        font.pixelSize: Style.font.heading
        textFormat: Text.PlainText
        text: {
          if (root.filterText) return "No matches for “" + root.filterText + "”"
          if (root.inCategory) return "Nothing saved here yet"
          if (root.historyMissing) return "No clipboard history found. Omarchy's built-in clipboard plugin records it and must be enabled."
          return "Nothing copied yet"
        }
      }

      // ------------------------------------------------------------ dialogs
      // The shell's own confirmation dialog.
      ConfirmDialog {
        id: confirmDialog
        z: 30
        anchors.fill: parent
        opened: root.modal === "confirm"
        message: root.confirmText
        cancelText: "Cancel"
        confirmText: "Delete"
        background: root.cardColor
        foreground: root.textColor
        scrim: Util.alpha(root.panelColor, 0.72)
        selectedBackground: Commons.Color.menu.selectedBackground
        selectedText: Commons.Color.menu.selectedText
        fontFamily: root.fontFamily
        cornerRadius: root.cardRadius
        onCanceled: root.modal = ""
        onConfirmed: root.finishConfirm()
      }

      Rectangle {
        anchors.fill: parent
        visible: root.modal === "name"
        radius: root.panelRadius
        color: Util.alpha(root.panelColor, 0.72)
        z: 20
        MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons; onPressed: root.modal = "" }
      }

      BorderSurface {
        id: dialog
        z: 21
        visible: root.modal === "name"
        width: Style.space(400)
        height: Style.space(136)
        anchors.horizontalCenter: parent.horizontalCenter
        y: Style.space(96)
        radius: root.cardRadius + Style.space(3)
        color: root.cardColor
        borderSpec: Border.surfaceSpec("menu", "border", Commons.Color.menu.border, Math.max(1, Style.space(1)))
        MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons; onClicked: {} }

        Text {
          id: dialogTitle
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: parent.top
          anchors.margins: Style.space(18)
          text: root.nameMode === "clip" ? "Rename clip" : (root.nameMode === "rename" ? "Rename category" : "New category")
          color: root.textColor
          elide: Text.ElideRight
          font.family: root.fontFamily
          font.pixelSize: Style.font.title
          font.bold: true
          textFormat: Text.PlainText
        }

        Rectangle {
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: dialogTitle.bottom
          anchors.margins: Style.space(18)
          anchors.topMargin: Style.space(12)
          height: Style.space(34)
          radius: height / 2
          color: Util.alpha(root.textColor, 0.07)
          border.width: 1
          border.color: Util.alpha(root.accent, 0.85)

          Item {
            anchors.fill: parent
            anchors.leftMargin: Style.space(16)
            anchors.rightMargin: Style.space(16)
            clip: true

            Text {
              id: nameText
              anchors.verticalCenter: parent.verticalCenter
              x: Math.min(0, parent.width - width - nameCaret.width - 2)
              text: root.nameInput
              color: root.textColor
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              textFormat: Text.PlainText
            }
            Rectangle {
              id: nameCaret
              anchors.verticalCenter: parent.verticalCenter
              x: nameText.x + nameText.width + 1
              width: Math.max(1, Style.space(2))
              height: Style.font.title + 2
              color: root.accent
              visible: root.caretOn
            }
            Text {
              visible: root.nameInput.length === 0
              anchors.verticalCenter: parent.verticalCenter
              anchors.left: parent.left
              anchors.leftMargin: Style.space(8)
              text: root.nameMode === "clip" ? "Name (optional)" : "Name"
              color: root.textColor
              opacity: 0.45
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              textFormat: Text.PlainText
            }
          }
        }

        Text {
          anchors.left: parent.left
          anchors.bottom: parent.bottom
          anchors.margins: Style.space(18)
          text: root.nameMode === "clip" ? "Enter to save, empty clears the name · Esc to cancel" : "Enter to save · Esc to cancel"
          color: root.textColor
          opacity: 0.5
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          textFormat: Text.PlainText
        }
      }
    }

    // ------------------------------------------------------------ menus
    // Placed from the bottom edge so they stay put while the window grows.
    MenuList {
      id: menuBox
      z: 10
      shown: root.modal === "menu"
      items: root.menuItems
      cursor: root.menuCursor
      maxHeight: win.height - Style.space(16)
      textColor: root.textColor
      selectedBackground: Commons.Color.menu.selectedBackground
      selectedText: Commons.Color.menu.selectedText
      dangerColor: Commons.Color.urgent
      fontFamily: root.fontFamily
      color: root.cardColor
      x: Math.max(Style.space(8), Math.min(root.menuAnchorX, win.width - width - subBox.menuWidth - Style.space(12)))
      y: Math.max(Style.space(8), Math.min(win.height - root.menuAnchorBottom - height, win.height - height - Style.space(8)))
      onHovered: function(index) { if (root.menuCursor !== index) { root.menuCursor = index; root.subOpen = false } }
      onChosen: function(index) { root.chooseParent(index) }
    }

    MenuList {
      id: subBox
      z: 11
      shown: root.modal === "menu" && root.subOpen
      items: root.subItems
      cursor: root.subCursor
      maxHeight: win.height - Style.space(16)
      textColor: root.textColor
      selectedBackground: Commons.Color.menu.selectedBackground
      selectedText: Commons.Color.menu.selectedText
      dangerColor: Commons.Color.urgent
      fontFamily: root.fontFamily
      color: root.cardColor
      menuWidth: Style.space(220)
      x: menuBox.x + menuBox.width + Style.space(4)
      y: Math.max(Style.space(8), Math.min(menuBox.y + menuBox.rowTop(root.subFor) - Style.space(6), win.height - height - Style.space(8)))
      onHovered: function(index) { root.subCursor = index }
      onChosen: function(index) {
        root.subCursor = index
        root.runMenuItem(root.subItems[index])
      }
    }
  }

  // ---------------------------------------------------------------- picker
  // The small panel "copy to category" asks its question in. Its own layer, so
  // it never touches the strip.
  PanelWindow {
    id: pickWin
    visible: root.pickOpen && !!root.pickScreen
    screen: root.pickScreen
    anchors { left: true; right: true; top: true; bottom: true }
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "omapegui-picker"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: root.pickOpen ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

    // A press outside the picker cancels it and is not passed on.
    MouseArea {
      anchors.fill: parent
      acceptedButtons: Qt.AllButtons
      onPressed: root.closePicker()
    }

    Item {
      id: pickKeys
      anchors.fill: parent
      focus: true
      Keys.priority: Keys.BeforeItem
      Keys.onPressed: function(event) { root.pickKey(event) }
    }

    Item {
      id: pickBox
      width: Style.space(320)
      height: pickHead.height + (pickList.visible ? pickList.height + Style.space(6) : 0)
      x: Math.round((parent.width - width) / 2)
      y: Math.round(parent.height * 0.26)

      BorderSurface {
        id: pickHead
        width: parent.width
        height: root.pickPhase === "msg" ? Style.space(60) : Style.space(172)
        radius: root.cardRadius + Style.space(3)
        color: root.cardColor
        borderSpec: root.borderSpec
        MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons; onClicked: {} }

        Text {
          id: pickTitle
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: root.pickPhase === "msg" ? undefined : parent.top
          anchors.verticalCenter: root.pickPhase === "msg" ? parent.verticalCenter : undefined
          anchors.margins: Style.space(16)
          text: root.pickPhase === "msg" ? root.pickMessage : (root.pickPhase === "name" ? "New category" : "Save to category")
          color: root.textColor
          elide: Text.ElideRight
          font.family: root.fontFamily
          font.pixelSize: Style.font.title
          font.bold: true
          textFormat: Text.PlainText
        }

        // Where it came from: the highlighted text, or what the app just copied.
        Text {
          visible: root.pickPhase !== "msg"
          anchors.right: parent.right
          anchors.rightMargin: Style.space(16)
          anchors.verticalCenter: pickTitle.verticalCenter
          text: Grab.sourceLabel(root.pickItem)
          color: root.accent
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
          textFormat: Text.PlainText
        }

        // What will be saved: the first lines of the text, or the image.
        Rectangle {
          id: pickPreview
          visible: root.pickPhase !== "msg" && !!root.pickItem
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: pickTitle.bottom
          anchors.leftMargin: Style.space(16)
          anchors.rightMargin: Style.space(16)
          anchors.topMargin: Style.space(8)
          height: Style.space(66)
          radius: Style.space(8)
          color: Util.alpha(root.textColor, 0.06)
          clip: true

          Text {
            visible: !!root.pickItem && root.pickItem.kind !== "image"
            anchors.fill: parent
            anchors.margins: Style.space(8)
            text: Grab.previewLines(root.pickItem, 3, 60)
            color: root.textColor
            opacity: 0.85
            elide: Text.ElideRight
            wrapMode: Text.NoWrap
            font.family: root.monoFamily
            font.pixelSize: Style.font.caption
            textFormat: Text.PlainText
          }

          // The file is handed to the decoder only after the helper answered, and only when its
          // declared size passed the pixel budget; scaling happens at decode (bounded sourceSize).
          Image {
            visible: !!root.pickItem && root.pickItem.kind === "image" && Grab.imagePreviewable(root.pickItem)
            anchors.fill: parent
            anchors.margins: Style.space(4)
            source: (root.pickItem && root.pickItem.kind === "image" && Grab.imagePreviewable(root.pickItem)) ? Util.fileUrl(root.imagesDir + "/" + root.pickItem.name) : ""
            fillMode: Image.PreserveAspectFit
            sourceSize.width: 640
            sourceSize.height: 640
            asynchronous: true
            cache: false
          }

          Text {
            visible: !!root.pickItem && root.pickItem.kind === "image" && !Grab.imagePreviewable(root.pickItem)
            anchors.centerIn: parent
            text: Grab.previewPlaceholder(root.pickItem)
            color: root.textColor
            opacity: 0.7
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            textFormat: Text.PlainText
          }

          Text {
            visible: !!root.pickItem && root.pickItem.kind === "image" && Grab.imageInfo(root.pickItem) !== ""
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: Style.space(6)
            text: Grab.imageInfo(root.pickItem)
            color: root.accent
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            textFormat: Text.PlainText
          }
        }

        Rectangle {
          visible: root.pickPhase !== "msg"
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: parent.bottom
          anchors.margins: Style.space(16)
          height: Style.space(34)
          radius: height / 2
          color: Util.alpha(root.textColor, 0.07)
          border.width: 1
          border.color: Util.alpha(root.accent, 0.85)

          Item {
            anchors.fill: parent
            anchors.leftMargin: Style.space(16)
            anchors.rightMargin: Style.space(16)
            clip: true

            Text {
              id: pickInput
              anchors.verticalCenter: parent.verticalCenter
              x: Math.min(0, parent.width - width - pickCaret.width - 2)
              text: root.pickPhase === "name" ? root.pickName : root.pickFilter
              color: root.textColor
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              textFormat: Text.PlainText
            }
            Rectangle {
              id: pickCaret
              anchors.verticalCenter: parent.verticalCenter
              x: pickInput.x + pickInput.width + 1
              width: Math.max(1, Style.space(2))
              height: Style.font.title + 2
              color: root.accent
              visible: root.caretOn
            }
            Text {
              visible: pickInput.text.length === 0
              anchors.verticalCenter: parent.verticalCenter
              anchors.left: parent.left
              anchors.leftMargin: Style.space(8)
              text: root.pickPhase === "name" ? "Name" : "Type to filter"
              color: root.textColor
              opacity: 0.45
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              textFormat: Text.PlainText
            }
          }
        }
      }

      MenuList {
        id: pickList
        y: pickHead.height + Style.space(6)
        shown: root.pickPhase === "list"
        items: root.pickListItems
        cursor: root.pickCursor
        maxHeight: Style.space(300)
        menuWidth: parent.width
        textColor: root.textColor
        selectedBackground: Commons.Color.menu.selectedBackground
        selectedText: Commons.Color.menu.selectedText
        dangerColor: Commons.Color.urgent
        fontFamily: root.fontFamily
        color: root.cardColor
        onHovered: function(index) { root.pickCursor = index }
        onChosen: function(index) { root.pickCursor = index; root.pickChoose(index) }
      }
    }
  }
}
