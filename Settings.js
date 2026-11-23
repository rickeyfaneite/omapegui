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

function normalize(entry) {
  var e = isObject(entry) ? entry : {}
  return {
    size: sizeNames.indexOf(e.size) >= 0 ? e.size : defaults.size,
    cardLimit: (typeof e.cardLimit === "number" && cardLimits.indexOf(e.cardLimit) >= 0) ? e.cardLimit : defaults.cardLimit,
    openOn: validOpenOn(e.openOn) ? e.openOn : defaults.openOn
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

function copyOf(o) {
  var out = {}
  for (var k in o) out[k] = o[k]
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
    if (isObject(p) && p.id === id) return { readable: true, entry: copyOf(p) }
  }
  return { readable: true, entry: null }
}

// What to hand updateEntryInline: the disk entry with the pending changes on top,
// without id, with every key that equals its default removed. Unknown keys stay.
function mergeForWrite(diskEntry, pending) {
  var out = isObject(diskEntry) ? copyOf(diskEntry) : {}
  delete out.id
  var p = isObject(pending) ? pending : {}
  for (var k in p) out[k] = p[k]
  for (var d in defaults) if (out[d] === defaults[d]) delete out[d]
  return out
}

function sameEntry(a, b) {
  var x = isObject(a) ? copyOf(a) : {}
  var y = isObject(b) ? copyOf(b) : {}
  delete x.id
  delete y.id
  return JSON.stringify(sortedKeys(x)) === JSON.stringify(sortedKeys(y))
}

function sortedKeys(o) {
  var keys = Object.keys(o).sort()
  var out = []
  for (var i = 0; i < keys.length; i++) out.push([keys[i], o[keys[i]]])
  return out
}

if (typeof module !== "undefined") {
  module.exports = {
    defaults: defaults, sizes: sizes, cardLimits: cardLimits, sizeNames: sizeNames, normalize: normalize, sizeSpec: sizeSpec,
    resolveOpenOn: resolveOpenOn, entryFromShellJson: entryFromShellJson, mergeForWrite: mergeForWrite, sameEntry: sameEntry
  }
}
