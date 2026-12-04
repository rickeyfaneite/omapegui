// The pure parts of "copy to category": which windows are terminals, how the
// helper's answer is read, and what the picker lists.

// Synthetic Ctrl+C is OFF by default: nothing is sent to any window unless the owner lists
// the window's class in ctrlCClasses in settings (opt-in). A class is compared exactly,
// ignoring case. Anything else, an unreadable window, or an empty class gets no keystroke
// at all. Terminals are never sent one, listed or not (Ctrl+C interrupts the program there).
var defaultCtrlCClasses = []

// Window classes where Ctrl+C would interrupt the program.
var terminalClasses = [
  "alacritty", "kitty", "foot", "footclient", "ghostty", "wezterm",
  "com.mitchellh.ghostty", "org.wezfurlong.wezterm"
]

function isTerminal(windowClass) {
  var c = String(windowClass === undefined || windowClass === null ? "" : windowClass).toLowerCase()
  return c !== "" && terminalClasses.indexOf(c) >= 0
}

// The active window as hyprctl -j activewindow reports it: { address, cls } or null
// when the answer is missing, malformed, or has no usable address.
function parseActiveWindow(text) {
  var d
  try { d = JSON.parse(String(text === undefined || text === null ? "" : text)) } catch (e) { return null }
  if (d === null || typeof d !== "object" || Array.isArray(d)) return null
  var address = typeof d.address === "string" ? d.address : ""
  if (!/^0x[0-9a-fA-F]{1,16}$/.test(address)) return null
  var cls = typeof d["class"] === "string" ? d["class"] : ""
  // Hyprland sends a targeted shortcut to the current XWayland client for XWayland
  // windows, so only a window that explicitly says it is not XWayland counts as native.
  var xwayland = d.xwayland === false ? false : true
  return { address: address, cls: cls, xwayland: xwayland }
}

// Whether a synthetic Ctrl+C may be sent to a window of this class. Fails closed:
// no class, a class that is not a plain short string, or one not on the lists.
function ctrlCAllowed(cls, extra) {
  if (typeof cls !== "string") return false
  var c = cls.trim().toLowerCase()
  if (c === "" || c.length > 200) return false
  if (isTerminal(c)) return false
  if (defaultCtrlCClasses.indexOf(c) >= 0) return true
  if (Array.isArray(extra)) {
    for (var i = 0; i < extra.length; i++) if (typeof extra[i] === "string" && extra[i].trim().toLowerCase() === c) return true
  }
  return false
}

// What to do for a given inspection: the PRIMARY selection is always tried first
// (no keystroke); Ctrl+C, bound to the inspected window, only as a fallback and only
// when that window is allowed.
function decide(inspection, extra) {
  if (!inspection || typeof inspection.address !== "string") return { ctrlC: false, address: "" }
  if (inspection.xwayland !== false) return { ctrlC: false, address: inspection.address }
  return { ctrlC: ctrlCAllowed(inspection.cls, extra), address: inspection.address }
}

// Image files some save or picker still owns, by file name: the live picker's image,
// every queued save's, and the running one's. Two captures of the same image share a
// name, so cleanup must skip every owned name, not only the sweep.
function ownedImageNames(liveName, queue) {
  var owned = {}
  if (liveName) owned[liveName] = true
  var all = Array.isArray(queue) ? queue : []
  for (var i = 0; i < all.length; i++) if (all[i] && all[i].kind === "save" && all[i].name) owned[all[i].name] = true
  return owned
}

// One first-in first-out queue for everything that touches staged or saved images (a
// grab, a save, the cleanup after a failed save, GC, the sweep). One job runs at a
// time; `run(job, done)` starts a job and calls `done` once it has finished, and each
// job reads what it needs (ownership, references, the live picker) when it starts,
// not when it was queued. Nothing deletes anything outside of a job.
//
// A job that throws, or whose `done` never comes, must never stop the queue: a throw
// finishes the job, and a per-job watchdog (opts.watchdogMs, 30 s by default) finishes
// it too. opts.startTimer(fn, ms) must return a function that cancels the timer (the
// plugin supplies a QML Timer, the tests setTimeout); without it there is no watchdog.
// opts.log(message) receives errors.
function makeQueue(run, opts) {
  opts = opts || {}
  var watchdogMs = opts.watchdogMs === undefined ? 30000 : opts.watchdogMs
  var log = typeof opts.log === "function" ? opts.log : function() {}
  var pending = []
  var current = null
  var queue = {
    push: function(job) { pending.push(job); pump() },
    // A sweep is requested at most once while one is waiting; one that is already
    // running does not count, so a request made meanwhile runs after it.
    pushSweepOnce: function() {
      for (var i = 0; i < pending.length; i++) if (pending[i].kind === "sweep") return false
      queue.push({ kind: "sweep" })
      return true
    },
    pending: function() { return pending.slice() },
    hasKind: function(kind) {
      if (current && current.kind === kind) return true
      for (var i = 0; i < pending.length; i++) if (pending[i].kind === kind) return true
      return false
    }
  }
  function pump() {
    if (current || pending.length === 0) return
    var job = pending.shift()
    current = job
    var finished = false
    var cancel = null
    var finish = function() {
      if (finished) return
      finished = true
      if (cancel) cancel()
      current = null
      pump()
    }
    if (watchdogMs > 0 && typeof opts.startTimer === "function") {
      cancel = opts.startTimer(function() {
        log("a " + job.kind + " job did not finish in " + watchdogMs + " ms; going on")
        finish()
      }, watchdogMs)
    }
    try { run(job, finish) } catch (e) {
      log("a " + job.kind + " job failed: " + e)
      finish()
    }
  }
  return queue
}

// How a process ends, as a small state machine the plugin drives from its timer and
// exit events. `deliver(ok, extra)` is what the queue's job is waiting for, and it is
// called once, only after the process has really exited or the final hard-kill timer
// has run out: never at the moment SIGTERM is sent, so a job cannot move on (and a
// later job re-stage a file) while the old process may still be running.
// Each call returns the actions to carry out.
function makeProcessGate(deliver) {
  var state = "running"
  var delivered = false
  function fire(ok, extra) {
    if (delivered) return
    delivered = true
    deliver(ok, extra === undefined ? "" : extra)
  }
  return {
    // The process exited. A normal exit reports its result; one after the deadline is a failure.
    exited: function(ok, extra) {
      var wasRunning = state === "running"
      state = "done"
      if (wasRunning) fire(ok, extra); else fire(false, "")
      return ["destroy"]
    },
    // The process never started.
    failedToStart: function() {
      if (state !== "running") return []
      state = "done"
      fire(false, "")
      return ["destroy"]
    },
    deadline: function() {
      if (state !== "running") return []
      state = "terminating"
      return ["sigterm", "startGrace"]
    },
    graceElapsed: function() {
      if (state !== "terminating") return []
      state = "killing"
      return ["sigkill", "startFinal"]
    },
    finalElapsed: function() {
      if (state === "done") return []
      state = "done"
      fire(false, "")
      return ["destroy"]
    },
    state: function() { return state },
    delivered: function() { return delivered }
  }
}

// What the grab does with its result when it is ready: open the picker, or, when the
// main panel opened meanwhile, drop it (and clean up a staged image).
function grabOutcome(panelOpen, item) {
  if (!panelOpen) return { openPicker: true, cleanup: false }
  return { openPicker: false, cleanup: !!(item && item.kind === "image") }
}

// Whether a sweep that just deleted should queue another: only if more remain and the
// delete step worked (a failing delete must not loop).
function sweepAgain(plan, deleteOk) {
  return !!(plan && plan.more && deleteOk)
}

// The sweep's decision: from the complete folder listing, the well-formed names that no
// category refers to and nothing owns. Only the batch to delete now is capped; `more`
// says whether another run is needed.
function sweepPlan(listing, used, owned, cap) {
  var all = deletableImages(Array.isArray(listing) ? listing : [], used, owned)
  return { del: all.slice(0, cap), more: all.length > cap }
}

// Which of these image files may be deleted: well-formed names that no category refers
// to and nothing owns.
function deletableImages(names, used, owned) {
  var out = []
  for (var i = 0; i < names.length; i++) {
    var n = names[i]
    if (imageNamePattern.test(n) && !(used && used[n]) && !(owned && owned[n])) out.push(n)
  }
  return out
}

// What a finished save may touch. A callback acts on its own captured item; it
// touches the picker or the clipboard only while its picker is still the current one.
function resultActions(ok, item, gen, currentGen) {
  var current = gen === currentGen
  return {
    ui: current,
    copyToClipboard: !!(ok && current && item && item.kind === "text" && item.src === "primary"),
    cleanupImage: !!(!ok && item && item.kind === "image")
  }
}

// The helper (grab.sh) answers with one header line, then, for text, the text:
//   OMAPEGUI-GRAB kind=text src=primary|clipboard|copied
//   OMAPEGUI-GRAB kind=image src=clipboard|copied mime=image/png name=<64 hex>.png
//   OMAPEGUI-GRAB kind=none reason=empty|unchanged|toolarge|changed|sensitive|unsupported|failed|unreadable
// Returns { kind, src, mime, name, text } or null when it is not that shape.
var imageNamePattern = /^[0-9a-f]{32,64}\.(png|jpg|webp|gif)$/
var imageMimes = ["image/png", "image/jpeg", "image/webp", "image/gif"]

function parseGrab(output) {
  var s = String(output === undefined || output === null ? "" : output)
  var nl = s.indexOf("\n")
  var head = nl < 0 ? s : s.substring(0, nl)
  var body = nl < 0 ? "" : s.substring(nl + 1)
  if (head.indexOf("OMAPEGUI-GRAB ") !== 0) return null
  var fields = {}
  var parts = head.substring(14).split(" ")
  for (var i = 0; i < parts.length; i++) {
    var eq = parts[i].indexOf("=")
    if (eq > 0) fields[parts[i].substring(0, eq)] = parts[i].substring(eq + 1)
  }
  var src = fields.src === "primary" ? "primary" : fields.src === "copied" ? "copied" : "clipboard"
  var none = function(reason) { return { kind: "none", src: src, mime: "", name: "", text: "", reason: reason } }
  if (fields.kind === "none") {
    var r = fields.reason
    var nn = none(r === "unchanged" || r === "toolarge" || r === "changed" || r === "sensitive" || r === "unsupported" || r === "failed" || r === "unreadable" ? r : "empty")
    nn.limit = fields.limit === "pixels" ? "pixels" : ""
    return nn
  }
  if (fields.kind === "text") {
    if (body.trim() === "") return none("empty")
    return { kind: "text", src: src, mime: "text/plain", name: "", text: body, reason: "" }
  }
  if (fields.kind === "image") {
    if (!imageNamePattern.test(String(fields.name || "")) || imageMimes.indexOf(String(fields.mime || "")) < 0) return null
    var dim = function(v) { var n = parseInt(v, 10); return isFinite(n) && n > 0 && n < 1000000 ? n : 0 }
    return { kind: "image", src: src, mime: fields.mime, name: fields.name, text: "", reason: "", width: dim(fields.width), height: dim(fields.height), preview: fields.preview === "ok" ? "ok" : "none" }
  }
  return null
}

// What the picker shows: the categories whose name contains the typed text, then
// "New category". With nothing matching, only the last remains.
function pickerItems(categories, query, colorOf) {
  var needle = String(query || "").trim().toLowerCase()
  var items = []
  for (var i = 0; i < categories.length; i++) {
    var c = categories[i]
    if (needle && String(c.name).toLowerCase().indexOf(needle) < 0) continue
    items.push({ id: "cat:" + c.id, label: c.name, swatch: colorOf ? colorOf(c) : undefined })
  }
  if (items.length > 0) items.push({ separator: true })
  items.push({ id: "new", label: "New category…" })
  return items
}

// Where an item came from, for the picker: the highlighted text, what an opted-in Ctrl+C
// just copied, or whatever is on the clipboard right now (not a new copy).
function sourceLabel(item) {
  if (!item) return ""
  return item.src === "primary" ? "Selection" : item.src === "copied" ? "Copied" : "Current clipboard"
}

// What to do after the PRIMARY helper answered: "use" (it has something), "show" (stop and
// show the message), "ctrlc" (the focused window is opted in: try the Ctrl+C copy), or
// "clipboard" (read what is on the clipboard now). Sensitive, too large and unsupported
// answers stop everything: no fall through to the clipboard or to a keystroke.
function nextStep(g, ctrlCAllowed) {
  if (!g) return "show"
  if (g.kind !== "none") return "use"
  if (g.reason === "toolarge" || g.reason === "sensitive" || g.reason === "unsupported" || g.reason === "failed") return "show"
  return ctrlCAllowed ? "ctrlc" : "clipboard"
}

// The pixel budget the helper enforces before staging an image: at most 12000 px a side and
// 25 million pixels. The picker checks it again before it hands a file to the image decoder.
var maxImageSide = 12000
var maxImagePixels = 25000000
function imageWithinBudget(item) {
  if (!item || item.kind !== "image") return false
  var w = item.width, h = item.height
  return typeof w === "number" && typeof h === "number" && w >= 1 && h >= 1 && w <= maxImageSide && h <= maxImageSide && w * h <= maxImagePixels
}
// Only formats whose decode the header budget bounds get a preview: PNG, JPEG and static
// WebP. GIF and animated WebP never do (the decoder would run inside the shell and its frame
// work cannot be bounded); a missing or unknown "preview" answer means none (fail closed).
var previewMimes = ["image/png", "image/jpeg", "image/webp"]
function imagePreviewable(item) {
  return !!item && item.kind === "image" && item.preview === "ok" && previewMimes.indexOf(item.mime) >= 0 && imageWithinBudget(item)
}
var mimeLabels = { "image/png": "PNG", "image/jpeg": "JPEG", "image/webp": "WebP", "image/gif": "GIF" }
function previewPlaceholder(item) {
  if (!item || item.kind !== "image") return ""
  var parts = []
  if (mimeLabels[item.mime]) parts.push(mimeLabels[item.mime])
  var info = imageInfo(item)
  if (info) parts.push(info)
  return "No preview" + (parts.length ? " (" + parts.join(", ") + ")" : "")
}
// Cards (History and saved clips) are decided from what `file -b` says about the content, plus
// the bytes at offsets 12-30 of the file (decimal, space separated): for a WebP, bytes 12-15
// name the first chunk and byte 20 is the VP8X flags byte ONLY when that chunk is "VP8X" (bit 0x02 is
// animation). A VP8 or VP8L WebP is always static (their byte 20 is not a flag). Only PNG, JPEG and a
// static WebP are previewed; anything else, an empty description, or a WebP whose bytes could not be
// read or whose first chunk is unknown gets no preview (fail closed).
function cardKind(desc) {
  var d = String(desc === undefined || desc === null ? "" : desc).trim()
  if (/^PNG image data/.test(d)) return "png"
  if (/^JPEG image data/.test(d)) return "jpeg"
  if (/^GIF image data/.test(d)) return "gif"
  if (/Web\/?P image/i.test(d)) return "webp"
  return ""
}
function parseHeadBytes(text) {
  var s = String(text === undefined || text === null ? "" : text).trim()
  if (s === "") return []
  var parts = s.split(/\s+/), out = []
  for (var i = 0; i < parts.length; i++) {
    if (!/^\d{1,3}$/.test(parts[i])) return []
    var n = parseInt(parts[i], 10)
    if (n > 255) return []
    out.push(n)
  }
  return out
}
// "static", "animated" or "unknown" for a WebP, from the bytes at offsets 12-20.
function webpMotion(headBytes) {
  var b = parseHeadBytes(headBytes)
  if (b.length < 4) return "unknown"
  var tag = String.fromCharCode(b[0], b[1], b[2], b[3])
  if (tag === "VP8 " || tag === "VP8L") return "static"
  if (tag === "VP8X") {
    if (b.length < 9) return "unknown"
    return (b[8] & 2) === 0 ? "static" : "animated"
  }
  return "unknown"
}
// The canvas of a WebP from the head bytes (offsets 12-30), for when `file` prints no dimensions
// (it does not for lossless). VP8L: byte 20 is 0x2f, then a 32-bit little-endian value whose low 14
// bits are width-1 and the next 14 are height-1. VP8X: 24-bit little-endian width-1 at offsets 24-26 and
// height-1 at 27-29. Anything short or unparsable gives null (no dimensions, no preview).
function webpDims(headBytes) {
  var b = parseHeadBytes(headBytes)
  if (b.length < 4) return null
  var tag = String.fromCharCode(b[0], b[1], b[2], b[3])
  if (tag === "VP8L") {
    if (b.length < 13 || b[8] !== 0x2f) return null
    var v = b[9] + b[10] * 256 + b[11] * 65536 + b[12] * 16777216
    return { width: (v % 16384) + 1, height: (Math.floor(v / 16384) % 16384) + 1 }
  }
  if (tag === "VP8X") {
    if (b.length < 18) return null
    return { width: 1 + b[12] + b[13] * 256 + b[14] * 65536, height: 1 + b[15] + b[16] * 256 + b[17] * 65536 }
  }
  return null
}
function cardPreviewable(desc, headBytes) {
  var k = cardKind(desc)
  if (k === "png" || k === "jpeg") return true
  if (k !== "webp") return false
  return webpMotion(headBytes) === "static"
}
function cardNoPreviewNote(desc, headBytes) {
  var k = cardKind(desc)
  if (k === "gif") return "No preview (GIF)"
  if (k === "webp") return "No preview (WebP)"
  return "No preview"
}

// The probe the panel runs over the images it shows (one line each): path, size, mtime, the nineteen
// head bytes (offsets 12-30), then what `file` says. Kept here so the tests can run the very same script.
var probeScript = "t=$(printf '\\t'); for f in \"$@\"; do printf '%s\\t' \"$f\"; if [ -f \"$f\" ] && [ ! -L \"$f\" ]; then " +
  "stat -c \"%s$t%Y$t\" -- \"$f\" 2>/dev/null | tr -d '\\n'; " +
  "od -An -tu1 -j12 -N19 -- \"$f\" 2>/dev/null | tr -s ' \\n' ' ' | sed 's/^ //; s/ $//'; printf '%s' \"$t\"; " +
  "file -b -- \"$f\" 2>/dev/null | head -1; else echo; fi; done"

// The probe's output as { path: { bytes, mtime (ms), width, height, desc, head } }. A line that is
// short, or whose description has no dimensions, is left out (the caller marks it "failed").
function parseProbe(text) {
  var out = {}
  var lines = String(text === undefined || text === null ? "" : text).split("\n")
  for (var i = 0; i < lines.length; i++) {
    var f = lines[i].split("\t")
    if (f.length < 5) continue
    var dims = f[4].match(/(\d+)\s*x\s*(\d+)/), w = 0, h = 0
    if (dims) { w = Number(dims[1]); h = Number(dims[2]) }
    else if (cardKind(f[4]) === "webp") {
      // libmagic prints no size for lossless WebP: take it from the header bytes (fail closed if short)
      var wd = webpDims(f[3])
      if (wd) { w = wd.width; h = wd.height }
    }
    if (!w || !h) continue
    out[f[0]] = { bytes: Number(f[1]) || 0, mtime: (Number(f[2]) || 0) * 1000, width: w, height: h, desc: f[4], head: f[3] }
  }
  return out
}

function imageInfo(item) {
  if (!item || item.kind !== "image" || !(item.width > 0) || !(item.height > 0)) return ""
  return item.width + " x " + item.height
}

// The message for a helper answer that has nothing to save.
function noneMessage(g) {
  if (!g) return "Could not read the selection"
  if (g.reason === "unchanged") return "Nothing new copied"
  if (g.reason === "toolarge") return g.limit === "pixels" ? "Image too large (pixel limit)" : "Too large (1 MiB max)"
  if (g.reason === "sensitive") return "Sensitive content skipped"
  if (g.reason === "unsupported") return "Needs wl-clipboard 2.3 or newer"
  if (g.reason === "failed") return "Could not copy from that window"
  if (g.reason === "unreadable") return "Could not read the image size"
  return "Nothing selected"
}

// The first lines of a text item, for the picker's preview.
function previewLines(item, maxLines, maxChars) {
  if (!item || item.kind === "image") return ""
  var lines = String(item.text || "").split("\n")
  var out = []
  for (var i = 0; i < lines.length && out.length < maxLines; i++) if (lines[i].trim() !== "") out.push(lines[i].length > maxChars ? lines[i].slice(0, maxChars - 1) + "…" : lines[i])
  return out.join("\n")
}

// A short description of what is about to be saved, one line.
function describe(item) {
  if (!item) return ""
  if (item.kind === "image") return "Image"
  var t = String(item.text || "").replace(/\s+/g, " ").trim()
  return t.length > 48 ? t.slice(0, 47) + "…" : t
}

if (typeof module !== "undefined") {
  module.exports = {
    isTerminal: isTerminal, terminalClasses: terminalClasses, defaultCtrlCClasses: defaultCtrlCClasses, parseActiveWindow: parseActiveWindow,
    ctrlCAllowed: ctrlCAllowed, decide: decide, resultActions: resultActions, sourceLabel: sourceLabel, noneMessage: noneMessage, nextStep: nextStep, imageWithinBudget: imageWithinBudget, imagePreviewable: imagePreviewable, cardPreviewable: cardPreviewable, cardNoPreviewNote: cardNoPreviewNote, webpMotion: webpMotion, webpDims: webpDims, parseProbe: parseProbe, probeScript: probeScript, previewPlaceholder: previewPlaceholder, imageInfo: imageInfo,
    previewLines: previewLines, ownedImageNames: ownedImageNames, makeQueue: makeQueue, makeProcessGate: makeProcessGate, grabOutcome: grabOutcome, sweepAgain: sweepAgain, sweepPlan: sweepPlan, deletableImages: deletableImages, imageNamePattern: imageNamePattern, parseGrab: parseGrab, pickerItems: pickerItems, describe: describe
  }
}
