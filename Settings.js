// Pure helpers for OmaPegui's settings: what the settings are, how a stored entry
// is read (anything odd falls back to the default), and how one is written back.
// No QML here so it can be run under node.
//
// The settings live in OmaPegui's own entry in ~/.config/omarchy/shell.json:
//   { "id": "io.github.rickeyfaneite.omapegui", "size": "large", ... }

var defaults = { size: "standard", cardLimit: 100, openOn: "history" }

var sizeNames = ["compact", "standard", "large"]
var cardLimits = [50, 100, 200, 500]

// Panel height and card width, in the units Style.space() takes. Standard is the
// layout the plugin has always had; the others keep the same card shape.
var sizes = {
  compact: { panelHeight: 288, cardWidth: 190 },
  standard: { panelHeight: 332, cardWidth: 230 },
  large: { panelHeight: 388, cardWidth: 282 }
}

var maxShellJsonBytes = 1048576

function isObject(v) {
  return v !== null && typeof v === "object" && !Array.isArray(v)
}

function validOpenOn(v) {
  if (typeof v !== "string" || v.length === 0 || v.length > 64) return false
  return !/[\u0000-\u001f\u007f]/.test(v)
}

// The owner's extra window classes for Ctrl+C: plain strings only, each 1 to 80
// characters without control characters, at most 50. Anything else is ignored.
function normalizeCtrlCClasses(v) {
  var out = []
  if (!Array.isArray(v)) return out
  for (var i = 0; i < v.length && out.length < 50; i++) {
    var c = v[i]
    if (typeof c !== "string") continue
    if (c.length === 0 || c.length > 80 || /[\u0000-\u001f\u007f]/.test(c) || c.trim() === "") continue
    out.push(c)
  }
  return out
}

function normalize(entry) {
  var e = isObject(entry) ? entry : {}
  return {
    size: (own(e, "size") && sizeNames.indexOf(e.size) >= 0) ? e.size : defaults.size,
    cardLimit: (own(e, "cardLimit") && typeof e.cardLimit === "number" && cardLimits.indexOf(e.cardLimit) >= 0) ? e.cardLimit : defaults.cardLimit,
    openOn: (own(e, "openOn") && validOpenOn(e.openOn)) ? e.openOn : defaults.openOn,
    ctrlCClasses: own(e, "ctrlCClasses") ? normalizeCtrlCClasses(e.ctrlCClasses) : []
  }
}

function sizeSpec(name) {
  var s = sizes[name] || sizes[defaults.size]
  return { panelHeight: s.panelHeight, cardWidth: s.cardWidth }
}

// The tab to open on: "history", "last" (the tab used last, if it still exists),
// or a category id (if it still exists). Anything else is History.
function resolveOpenOn(openOn, lastTab, ids) {
  if (openOn === "last") return (lastTab && ids.indexOf(lastTab) >= 0) ? lastTab : "history"
  if (openOn !== "history" && ids.indexOf(openOn) >= 0) return openOn
  return "history"
}

function own(o, k) {
  return Object.prototype.hasOwnProperty.call(o, k)
}

// A plain dictionary with no prototype, so a stored key such as "__proto__" is an
// ordinary key and can neither act as a setting nor be lost.
function dict() {
  return Object.create(null)
}

// Own enumerable properties only, into a prototype-less copy.
function copyOf(o) {
  var out = dict()
  if (o === null || typeof o !== "object") return out
  var keys = Object.keys(o)
  for (var i = 0; i < keys.length; i++) out[keys[i]] = o[keys[i]]
  return out
}

// Reads shell.json text. { readable, entry }: readable is false for text that is
// not a usable shell config; entry is a copy of the plugin's own entry, or null.
function entryFromShellJson(text, id) {
  var none = { readable: false, entry: null }
  if (typeof text !== "string" || text.length > maxShellJsonBytes) return none
  var data
  try { data = JSON.parse(text) } catch (e) { return none }
  if (!isObject(data) || data.version !== 1 || !Array.isArray(data.plugins)) return none
  for (var i = 0; i < data.plugins.length; i++) {
    var p = data.plugins[i]
    if (isObject(p) && own(p, "id") && p.id === id) return { readable: true, entry: copyOf(p) }
  }
  return { readable: true, entry: null }
}

// Only the settings this plugin knows, as found in an entry (own properties, raw values).
function knownKeys(entry) {
  var out = dict()
  if (!isObject(entry)) return out
  for (var k in defaults) if (own(entry, k)) out[k] = entry[k]
  if (own(entry, "ctrlCClasses")) out.ctrlCClasses = entry.ctrlCClasses
  return out
}

// What to hand updateEntryInline: the entry as just read with the pending changes
// on top, without id, with every key that equals its default removed. Unknown keys
// stay, whatever they are called.
function mergeForWrite(diskEntry, pending) {
  var out = copyOf(isObject(diskEntry) ? diskEntry : null)
  delete out.id
  var p = isObject(pending) ? pending : null
  if (p) {
    var pk = Object.keys(p)
    for (var i = 0; i < pk.length; i++) out[pk[i]] = p[pk[i]]
  }
  for (var d in defaults) if (own(out, d) && out[d] === defaults[d]) delete out[d]
  return out
}

// A JSON text for a value that does not depend on object key order at any depth
// (array order is kept).
function canonical(v) {
  if (Array.isArray(v)) {
    var items = []
    for (var i = 0; i < v.length; i++) items.push(canonical(v[i]))
    return "[" + items.join(",") + "]"
  }
  if (v !== null && typeof v === "object") {
    var keys = Object.keys(v).sort()
    var parts = []
    for (var j = 0; j < keys.length; j++) parts.push(JSON.stringify(keys[j]) + ":" + canonical(v[keys[j]]))
    return "{" + parts.join(",") + "}"
  }
  var t = JSON.stringify(v)
  return t === undefined ? "null" : t
}

// The entry without its id, in canonical form.
function entryText(entry) {
  var x = copyOf(isObject(entry) ? entry : null)
  delete x.id
  return canonical(x)
}

function sameEntry(a, b) {
  return entryText(a) === entryText(b)
}

if (typeof module !== "undefined") {
  module.exports = {
    defaults: defaults, sizes: sizes, cardLimits: cardLimits, sizeNames: sizeNames, normalize: normalize, sizeSpec: sizeSpec,
    resolveOpenOn: resolveOpenOn, entryFromShellJson: entryFromShellJson, mergeForWrite: mergeForWrite, sameEntry: sameEntry,
    knownKeys: knownKeys, normalizeCtrlCClasses: normalizeCtrlCClasses, canonical: canonical, entryText: entryText
  }
}
