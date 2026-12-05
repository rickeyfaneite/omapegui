// Tests for the pure JavaScript pieces. No Quickshell needed.   Usage: node tests/logic.js
const assert = require("assert")
const path = require("path")
const root = path.join(__dirname, "..")
const C = require(path.join(root, "Classify.js"))
const K = require(path.join(root, "Categories.js"))
const H = require(path.join(root, "ClipboardHistory.js"))
const G = require(path.join(root, "Grab.js"))
const S = require(path.join(root, "Settings.js"))
const fs = require("fs")
const crypto = require("crypto")

let passed = 0
const pending = []
function test(name, fn) {
  try {
    const r = fn()
    if (r && typeof r.then === "function") {
      pending.push(r.then(() => { passed++; console.log("PASS " + name) }, e => { console.log("FAIL " + name + ": " + e.message); process.exitCode = 1 }))
      return
    }
    passed++; console.log("PASS " + name)
  } catch (e) { console.log("FAIL " + name + ": " + e.message); process.exitCode = 1 }
}

test("a bounded fingerprint collides on long texts with one prefix, identity does not", () => {
  const base = "x".repeat(2048)
  const approved = { type: "text", text: base + "APPROVED" }
  const rejected = { type: "text", text: base + "REJECTED" }
  assert.strictEqual(C.entryFingerprint(approved, "salt"), C.entryFingerprint(rejected, "salt"))
  assert.strictEqual(H.sameEntry(approved, rejected), false)
  assert.strictEqual(H.sameEntry(approved, { type: "text", text: base + "APPROVED" }), true)
})

test("images are the same entry by path, and never equal a text", () => {
  assert.strictEqual(H.sameEntry({ type: "image", path: "/a.png" }, { type: "image", path: "/a.png" }), true)
  assert.strictEqual(H.sameEntry({ type: "image", path: "/a.png" }, { type: "image", path: "/b.png" }), false)
  assert.strictEqual(H.sameEntry({ type: "image", path: "x" }, { type: "text", text: "x" }), false)
})

test("display rows keep the history's own entry object as their identity", () => {
  const entries = [{ type: "text", text: "one" }, { type: "text", text: "two" }]
  const rows = H.displayRows(entries, "", 10)
  assert.strictEqual(rows[1].source, entries[1])
})

test("duplicate clip ids in a category make the file unreadable", () => {
  const dup = { categories: [{ id: "c", name: "n", clips: [{ id: "k", type: "text", text: "FIRST" }, { id: "k", type: "text", text: "SECOND" }] }] }
  assert.strictEqual(K.parse(JSON.stringify(dup)), null)
  const ok = { categories: [{ id: "c", name: "n", clips: [{ id: "k1", type: "text", text: "A" }, { id: "k2", type: "text", text: "B" }] }] }
  assert.strictEqual(K.parse(JSON.stringify(ok)).categories[0].clips.length, 2)
})

test("duplicate category ids make the file unreadable", () => {
  const dup = { categories: [{ id: "c", name: "a", clips: [] }, { id: "c", name: "b", clips: [] }] }
  assert.strictEqual(K.parse(JSON.stringify(dup)), null)
})

test("a text is a Files card only if every non-empty line is a file URI", () => {
  const mixed = H.displayRows([{ type: "text", text: "file:///tmp/report.pdf\nTHIS ALSO GETS PASTED" }], "", 5)[0]
  assert.strictEqual(mixed.entryType, "text")
  assert.ok(mixed.fullText.indexOf("THIS ALSO GETS PASTED") >= 0)
  const files = H.displayRows([{ type: "text", text: "file:///tmp/a.pdf\n\nfile:///tmp/b.txt\n" }], "", 5)[0]
  assert.strictEqual(files.entryType, "file")
  assert.strictEqual(files.previewImage, "")
  const one = H.displayRows([{ type: "text", text: "file:///tmp/x.png" }], "", 5)[0]
  assert.strictEqual(one.entryType, "file")
  assert.strictEqual(one.previewImage, "", "a file path in text never gets an image preview")
})

test("a store that would be saved over the size limit is detected before it is applied", () => {
  let store = K.addCategory(K.emptyData(), "Big").data
  const id = store.categories[0].id
  // Control characters double in size when serialized as \u00XX escapes.
  const nasty = "\u0001".repeat(1000000)
  let refused = false
  for (let i = 0; i < 12; i++) {
    const r = K.addClip(store, id, { id: "k" + i, type: "text", text: nasty + i, savedAt: 1 })
    assert.ok(r.added)
    const text = K.serialize(r.data)
    if (K.utf8Length(text, K.maxStoreBytes) > K.maxStoreBytes) { refused = true; break }
    store = r.data
  }
  assert.ok(refused, "the limit was never reached")
  assert.ok(K.utf8Length(K.serialize(store)) <= K.maxStoreBytes)
  assert.ok(K.maxStoreBytes < 16 * 1024 * 1024, "headroom under the read limit")
})

test("saving the same store is recognised as a no-op", () => {
  const store = K.addCategory(K.emptyData(), "Work").data
  const onDisk = K.serialize(store)
  assert.strictEqual(K.serialize(K.renameCategory(store, store.categories[0].id, "Work")), onDisk)
  assert.strictEqual(K.serialize(K.recolorCategory(store, store.categories[0].id, store.categories[0].color)), onDisk)
  assert.notStrictEqual(K.serialize(K.renameCategory(store, store.categories[0].id, "Play")), onDisk)
})

test("at most 50 categories", () => {
  let d = K.emptyData()
  for (let i = 0; i < K.maxCategories; i++) d = K.addCategory(d, "c" + i).data
  const r = K.addCategory(d, "one more")
  assert.strictEqual(r.id, "")
  assert.strictEqual(r.reason, "toomany")
  assert.strictEqual(r.data.categories.length, K.maxCategories)
})

test("a text clip over 1 MiB is refused, exactly 1 MiB is accepted", () => {
  const store = K.addCategory(K.emptyData(), "X").data
  const id = store.categories[0].id
  assert.ok(K.addClip(store, id, { id: "a", type: "text", text: "a".repeat(1048576), savedAt: 1 }).added)
  assert.strictEqual(K.addClip(store, id, { id: "b", type: "text", text: "a".repeat(1048577), savedAt: 1 }).reason, "toolarge")
})

test("only http and https links, with no whitespace or control characters", () => {
  assert.ok(C.isUrl("https://example.com/a?b=1"))
  assert.ok(C.isUrl("http://example.com"))
  for (const bad of ["ftp://example.com/x", "www.example.com", "javascript:alert(1)", "https://a.b/ x", "https://a.b/\u0001", "https:///x"])
    assert.strictEqual(C.isUrl(bad), false, bad)
})

test("a saved row keeps the complete clip, display text stays capped, later store changes do not reach it", () => {
  const store = K.addCategory(K.emptyData(), "X").data
  const id = store.categories[0].id
  const big = "q".repeat(20000)
  const r = K.addClip(store, id, { id: "c1", type: "text", text: big, savedAt: 1 })
  assert.ok(r.added)
  const clip = K.findClip(r.data, id, "c1")
  const row = K.clipRow(clip, "/imgs")
  assert.strictEqual(row.clip.text.length, 20000)
  assert.ok(row.fullText.length < 20000)
  const later = K.removeClip ? K.removeClip(r.data, id, "c1") : r.data
  const again = K.addClip(later.data || later, id, { id: "c1", type: "text", text: "replaced", savedAt: 2 })
  assert.ok(K.findClip(again.data, id, "c1").text === "replaced")
  assert.strictEqual(row.clip.text, big)
})

test("a Files card is decided from the whole text, not the display prefix", () => {
  const uri = "file:///home/u/a.txt"
  const manyUris = Array.from({ length: 600 }, (_, i) => "file:///home/u/f" + i + ".txt").join("\n")
  const pre = manyUris + "\nnot a file line"
  assert.ok(pre.length > 8192)
  const rows = H.displayRows([{ type: "text", text: pre }, { type: "text", text: manyUris }, { type: "text", text: uri }], "", 50)
  assert.strictEqual(rows[0].entryType, "text")
  assert.strictEqual(rows[1].entryType, "file")
  assert.strictEqual(rows[2].entryType, "file")
  assert.strictEqual(H.isFileList(pre), false)
  assert.strictEqual(H.isFileList(""), false)
})

test("clip names: set, clear, cap, plain text, unchanged is the same store", () => {
  let store = K.addCategory(K.emptyData(), "X").data
  const id = store.categories[0].id
  store = K.addClip(store, id, { id: "n1", type: "text", text: "hello", savedAt: 1 }).data
  assert.strictEqual(K.findClip(store, id, "n1").name, undefined)
  const named = K.setClipName(store, id, "n1", "  Greeting  ")
  assert.strictEqual(K.findClip(named, id, "n1").name, "Greeting")
  assert.strictEqual(K.findClip(named, id, "n1").text, "hello")
  assert.strictEqual(K.setClipName(named, id, "n1", "Greeting"), named)
  const long = K.setClipName(named, id, "n1", "w".repeat(200))
  assert.strictEqual(K.findClip(long, id, "n1").name.length, 80)
  const oneLine = K.setClipName(named, id, "n1", "a\nb\u0000c")
  assert.strictEqual(K.findClip(oneLine, id, "n1").name, "a b c")
  const cleared = K.setClipName(named, id, "n1", "   ")
  assert.ok(!("name" in K.findClip(cleared, id, "n1")))
  assert.strictEqual(K.serialize(cleared), K.serialize(store))
  assert.strictEqual(K.setClipName(store, id, "missing", "x"), store)
  assert.strictEqual(K.setClipName(store, "nocat", "n1", "x"), store)
})

test("clip names survive a save and read-back, and an old file without names still reads", () => {
  let store = K.addCategory(K.emptyData(), "X").data
  const id = store.categories[0].id
  store = K.addClip(store, id, { id: "n1", type: "text", text: "hello", savedAt: 1 }).data
  store = K.setClipName(store, id, "n1", "<b>Name</b>")
  const back = K.parse(K.serialize(store))
  assert.strictEqual(K.findClip(back, id, "n1").name, "<b>Name</b>")
  const old = JSON.stringify({ version: 1, categories: [{ id: "c1", name: "Old", color: "blue", clips: [{ id: "a", type: "text", text: "t", savedAt: 5 }] }] })
  const parsed = K.parse(old)
  assert.ok(parsed)
  assert.strictEqual(K.clipRow(parsed.categories[0].clips[0], "/i").name, "")
  const hostile = K.parse(JSON.stringify({ version: 1, categories: [{ id: "c1", name: "N", color: "blue", clips: [{ id: "a", type: "text", text: "t", savedAt: 5, name: { x: 1 } }, { id: "b", type: "text", text: "u", savedAt: 5, name: "z".repeat(500) }] }] }))
  assert.strictEqual(hostile.categories[0].clips[1].name.length, 80)
})

test("a search inside a category matches the name as well as the text", () => {
  let store = K.addCategory(K.emptyData(), "X").data
  const id = store.categories[0].id
  store = K.addClip(store, id, { id: "n1", type: "text", text: "hello", savedAt: 1 }).data
  store = K.setClipName(store, id, "n1", "Zebra note")
  const clip = K.findClip(store, id, "n1")
  assert.ok(K.clipHaystack(clip).indexOf("zebra") >= 0)
  assert.ok(K.clipHaystack(clip).indexOf("hello") >= 0)
  assert.ok(K.clipHaystack({ type: "text", text: "hello" }).indexOf("zebra") < 0)
})

test("terminal windows are recognised by class, not Ctrl+C-able apps", () => {
  for (const c of ["alacritty", "Alacritty", "kitty", "foot", "ghostty", "com.mitchellh.ghostty", "wezterm", "org.wezfurlong.wezterm", "FOOT"])
    assert.strictEqual(G.isTerminal(c), true, c)
  for (const c of ["firefox", "chromium", "org.gnome.Nautilus", "", undefined, null, "footprint", "terminal"])
    assert.strictEqual(G.isTerminal(c), false, String(c))
})

test("the grab helper's answer is read strictly", () => {
  assert.deepStrictEqual(G.parseGrab("OMAPEGUI-GRAB kind=text src=primary\nhello\nworld"), { kind: "text", src: "primary", mime: "text/plain", name: "", text: "hello\nworld", reason: "" })
  assert.strictEqual(G.parseGrab("OMAPEGUI-GRAB kind=text src=clipboard\n   \n").kind, "none")
  assert.strictEqual(G.parseGrab("OMAPEGUI-GRAB kind=none").kind, "none")
  const good = "OMAPEGUI-GRAB kind=image src=clipboard mime=image/png name=" + "a".repeat(64) + ".png"
  assert.strictEqual(G.parseGrab(good).kind, "image")
  assert.strictEqual(G.parseGrab(good).name, "a".repeat(64) + ".png")
  for (const bad of ["", "hello", "OMAPEGUI-GRAB kind=image src=clipboard mime=image/png name=../x.png",
      "OMAPEGUI-GRAB kind=image src=clipboard mime=image/svg+xml name=" + "a".repeat(64) + ".png",
      "OMAPEGUI-GRAB kind=image src=clipboard mime=image/png name=" + "A".repeat(64) + ".png",
      "OMAPEGUI-GRAB kind=weird"])
    assert.strictEqual(G.parseGrab(bad), null, bad)
})

test("the picker lists matching categories, then New category", () => {
  const cats = [{ id: "a", name: "Work", color: "blue" }, { id: "b", name: "Recipes", color: "red" }, { id: "c", name: "Workout", color: "red" }]
  const all = G.pickerItems(cats, "", null)
  assert.deepStrictEqual(all.map(i => i.id || "sep"), ["cat:a", "cat:b", "cat:c", "sep", "new"])
  assert.deepStrictEqual(G.pickerItems(cats, " WORK ", null).map(i => i.id || "sep"), ["cat:a", "cat:c", "sep", "new"])
  assert.deepStrictEqual(G.pickerItems(cats, "zzz", null).map(i => i.id), ["new"])
  assert.deepStrictEqual(G.pickerItems([], "", null).map(i => i.id), ["new"])
  assert.strictEqual(G.pickerItems(cats, "", c => "col-" + c.color)[0].swatch, "col-blue")
})

test("the picker describes what it is about to save on one short line", () => {
  assert.strictEqual(G.describe({ kind: "image" }), "Image")
  assert.strictEqual(G.describe({ kind: "text", text: "a\n  b\tc" }), "a b c")
  assert.ok(G.describe({ kind: "text", text: "x".repeat(200) }).length <= 48)
})

const DEF = { size: "standard", cardLimit: 100, openOn: "history", ctrlCClasses: [] }

test("settings: anything that is not an object gives the defaults", () => {
  for (const v of [null, undefined, [], "x", 5, true, {}]) assert.deepStrictEqual(S.normalize(v), DEF)
})

test("settings: size keeps the three names, anything else is standard", () => {
  for (const n of ["compact", "standard", "large"]) assert.strictEqual(S.normalize({ size: n }).size, n)
  for (const v of ["huge", 3, null, "", "Large", {}]) assert.strictEqual(S.normalize({ size: v }).size, "standard")
})

test("settings: cardLimit keeps 50, 100, 200, 500 as numbers only", () => {
  for (const n of [50, 100, 200, 500]) assert.strictEqual(S.normalize({ cardLimit: n }).cardLimit, n)
  for (const v of [75, "100", "200", 0, -1, 1e9, NaN, 1.5, null, [200]]) assert.strictEqual(S.normalize({ cardLimit: v }).cardLimit, 100, String(v))
})

test("settings: openOn is history, last or a short id without control characters", () => {
  for (const v of ["history", "last", "kmwst3eyvip9"]) assert.strictEqual(S.normalize({ openOn: v }).openOn, v)
  for (const v of [42, "", "x".repeat(65), "a\nb", "a\u0000b", null, {}]) assert.strictEqual(S.normalize({ openOn: v }).openOn, "history")
  assert.strictEqual(S.normalize({ openOn: "x".repeat(64) }).openOn, "x".repeat(64))
})

test("settings: the standard size is today's layout and the others keep the card shape", () => {
  assert.deepStrictEqual(S.sizeSpec("standard"), { panelHeight: 332, cardWidth: 230 })
  assert.deepStrictEqual(S.sizeSpec("nonsense"), { panelHeight: 332, cardWidth: 230 })
  const shape = n => (S.sizeSpec(n).panelHeight - 82) / S.sizeSpec(n).cardWidth
  for (const n of ["compact", "large"]) assert.ok(Math.abs(shape(n) / shape("standard") - 1) < 0.02, n)
  assert.deepStrictEqual(S.sizeSpec("compact"), { panelHeight: 288, cardWidth: 190 })
  assert.deepStrictEqual(S.sizeSpec("large"), { panelHeight: 388, cardWidth: 282 })
})

test("settings: the tab to open on", () => {
  const ids = ["a", "b"]
  assert.strictEqual(S.resolveOpenOn("history", "b", ids), "history")
  assert.strictEqual(S.resolveOpenOn("last", "b", ids), "b")
  assert.strictEqual(S.resolveOpenOn("last", "gone", ids), "history")
  assert.strictEqual(S.resolveOpenOn("last", "history", ids), "history")
  assert.strictEqual(S.resolveOpenOn("a", "b", ids), "a")
  assert.strictEqual(S.resolveOpenOn("deleted", "b", ids), "history")
})

test("settings: reading shell.json", () => {
  const id = "io.github.rickeyfaneite.omapegui"
  const good = JSON.stringify({ version: 1, plugins: [{ id: "x" }, { id, size: "large", extra: { n: 1 } }] })
  assert.strictEqual(S.entryFromShellJson("{", id).readable, false)
  assert.strictEqual(S.entryFromShellJson("", id).readable, false)
  assert.strictEqual(S.entryFromShellJson(JSON.stringify({ version: 2, plugins: [] }), id).readable, false)
  assert.strictEqual(S.entryFromShellJson(JSON.stringify({ version: 1 }), id).readable, false)
  assert.strictEqual(S.entryFromShellJson("[]", id).readable, false)
  assert.strictEqual(S.entryFromShellJson("x".repeat(1048577), id).readable, false)
  assert.deepStrictEqual(S.entryFromShellJson(JSON.stringify({ version: 1, plugins: [{ id: "x" }] }), id), { readable: true, entry: null })
  const a = S.entryFromShellJson(good, id)
  assert.strictEqual(a.readable, true)
  assert.strictEqual(a.entry.size, "large")
  a.entry.size = "compact"
  assert.strictEqual(S.entryFromShellJson(good, id).entry.size, "large")
})

const J = v => JSON.stringify(JSON.parse(JSON.stringify(v)))

test("settings: what is written drops id and defaults, keeps unknown keys, mutates nothing", () => {
  const disk = { id: "p", size: "large", mystery: [1, 2] }
  const pending = { cardLimit: 200 }
  const d0 = JSON.stringify(disk), p0 = JSON.stringify(pending)
  assert.deepStrictEqual(JSON.parse(JSON.stringify(S.mergeForWrite(disk, pending))), { size: "large", mystery: [1, 2], cardLimit: 200 })
  assert.strictEqual(JSON.stringify(disk), d0)
  assert.strictEqual(JSON.stringify(pending), p0)
  assert.deepStrictEqual(JSON.parse(JSON.stringify(S.mergeForWrite({ id: "p", size: "large" }, { size: "standard" }))), {})
  assert.deepStrictEqual(JSON.parse(JSON.stringify(S.mergeForWrite(null, { openOn: "history", cardLimit: 100, size: "compact" }))), { size: "compact" })
  assert.deepStrictEqual(JSON.parse(JSON.stringify(S.mergeForWrite({ id: "p" }, {}))), {})
  assert.ok(S.sameEntry({ id: "p", a: 1, b: 2 }, { b: 2, a: 1 }))
  assert.ok(!S.sameEntry({ a: 1 }, { a: 2 }))
  assert.ok(S.sameEntry(null, { id: "p" }))
})

test("settings: sameEntry ignores key order at every depth and keeps array order", () => {
  assert.ok(S.sameEntry({ id: "p", n: { a: 1, b: { c: [1, { x: 1, y: 2 }], d: 2 } } }, { n: { b: { d: 2, c: [1, { y: 2, x: 1 }] }, a: 1 } }))
  assert.ok(!S.sameEntry({ n: [1, 2] }, { n: [2, 1] }))
  assert.ok(!S.sameEntry({ n: { a: 1 } }, { n: { a: 1, b: 1 } }))
  assert.ok(!S.sameEntry({ n: 1 }, { n: "1" }))
})

test("settings: a literal __proto__ key is just an unknown key", () => {
  const id = "p"
  const text = '{"version":1,"plugins":[{"id":"p","__proto__":{"size":"large","extra":42},"cardLimit":200}]}'
  const r = S.entryFromShellJson(text, id)
  assert.strictEqual(r.readable, true)
  assert.deepStrictEqual(Object.keys(r.entry).sort(), ["__proto__", "cardLimit", "id"])
  // it does not act as settings
  assert.deepStrictEqual(S.normalize(r.entry), { size: "standard", cardLimit: 200, openOn: "history", ctrlCClasses: [] })
  assert.deepStrictEqual(S.normalize(JSON.parse('{"__proto__":{"size":"large"}}')), DEF)
  // saving another setting keeps it exactly as it was, and does not flatten it into top-level keys
  const w = S.mergeForWrite(r.entry, { size: "compact" })
  assert.deepStrictEqual(Object.keys(w).sort(), ["__proto__", "cardLimit", "size"])
  assert.strictEqual(w.size, "compact")
  assert.strictEqual(w.extra, undefined)
  assert.strictEqual(Object.getPrototypeOf(w), null)
  const back = JSON.parse(JSON.stringify(w))
  assert.deepStrictEqual(Object.keys(back).sort(), ["__proto__", "cardLimit", "size"])
  assert.deepStrictEqual(Object.getOwnPropertyDescriptor(back, "__proto__").value, { size: "large", extra: 42 })
  assert.ok(S.sameEntry(r.entry, JSON.parse(text).plugins[0]))
  assert.deepStrictEqual(Object.keys(S.knownKeys(r.entry)), ["cardLimit"])
  // pending with __proto__ as a key is an ordinary key too
  const p = JSON.parse('{"__proto__":{"size":"large"}}')
  assert.strictEqual(S.mergeForWrite({}, p).size, undefined)
})

test("settings: the known keys of an entry", () => {
  assert.deepStrictEqual(Object.keys(S.knownKeys({ id: "p", size: "large", mystery: 1 })), ["size"])
  assert.deepStrictEqual(Object.keys(S.knownKeys(null)), [])
})

test("categories: moving one up or down", () => {
  let store = K.addCategory(K.emptyData(), "A").data
  store = K.addCategory(store, "B").data
  store = K.addCategory(store, "C").data
  const [a, b, c] = store.categories.map(x => x.id)
  assert.strictEqual(K.moveCategory(store, a, -1), store)
  assert.strictEqual(K.moveCategory(store, c, 1), store)
  assert.strictEqual(K.moveCategory(store, "nope", 1), store)
  const before = K.serialize(store)
  const up = K.moveCategory(store, b, -1)
  assert.deepStrictEqual(up.categories.map(x => x.name), ["B", "A", "C"])
  assert.notStrictEqual(K.serialize(up), before)
  assert.strictEqual(K.serialize(store), before)
  const down = K.moveCategory(up, b, 1)
  assert.strictEqual(K.serialize(down), before)
  assert.strictEqual(up.categories[0].clips, store.categories[1].clips)
})

test("every Text element in the plugin is plain text", () => {
  for (const f of fs.readdirSync(root).filter(n => n.endsWith(".qml"))) {
    const src = fs.readFileSync(path.join(root, f), "utf8")
    const texts = (src.match(/^\s*Text \{/gm) || []).length
    const plain = (src.match(/textFormat: Text\.PlainText/g) || []).length
    assert.strictEqual(plain, texts, f + ": " + texts + " Text, " + plain + " PlainText")
  }
})

test("the two keycap logos are byte-for-byte the canonical files", () => {
  const want = { "rhq-keycap-paper.png": "ad321dbb6367828953951c6add867c4184dc0ae7228ffc9f089455f83b1a9120", "rhq-keycap-ink.png": "4e0a0ff517804271d16ae48af395ff01073dcd328c72bf0fc7bb1a30d2dd2f35" }
  for (const f in want) assert.strictEqual(crypto.createHash("sha256").update(fs.readFileSync(path.join(root, "assets", f))).digest("hex"), want[f], f)
  assert.ok(!fs.existsSync(path.join(root, "assets", "rhq-logo.png")))
})

test("About: the parent owns the link cursor, and the Marketplace link is the plugin's own page", () => {
  const about = fs.readFileSync(path.join(root, "AboutView.qml"), "utf8")
  const view = fs.readFileSync(path.join(root, "SettingsView.qml"), "utf8")
  assert.ok(!/onCursorChanged/.test(about) && !/about\.cursor\s*=[^=]/.test(about))
  assert.ok(/onHoveredIndex/.test(view) && !/onCursorChanged/.test(view))
  assert.ok(about.includes("https://plugins.omarchy.org/plugin.html?id=io.github.rickeyfaneite.omapegui"))
  assert.ok(about.includes('sub: "plugins.omarchy.org"') && about.includes("\\u{f0a66}"))
})

test("Ctrl+C is off by default: no class is allowed unless the owner lists it, terminals never", () => {
  assert.deepStrictEqual(G.defaultCtrlCClasses, [])
  for (const c of ["chromium", "Chromium", "firefox", "Claude", "org.gnome.Nautilus", "code", "okular"]) {
    assert.strictEqual(G.ctrlCAllowed(c, []), false, c)
    assert.strictEqual(G.ctrlCAllowed(c, undefined), false, c)
    assert.strictEqual(G.ctrlCAllowed(c, [c.toLowerCase()]), true, c)
  }
  for (const t of G.terminalClasses) assert.strictEqual(G.ctrlCAllowed(t, [t]), false, "terminal " + t)
  for (const c of ["foot", "Alacritty", "kitty", "ghostty", "wezterm", "workterm", "clipstrip.qa", "", "   ", "x".repeat(300), undefined, null, 5, {}, []])
    assert.strictEqual(G.ctrlCAllowed(c, []), false, String(c))
  for (const t of G.terminalClasses) assert.strictEqual(G.defaultCtrlCClasses.indexOf(t), -1, t)
})

test("Ctrl+C: a class the owner adds is allowed, bad extras are ignored", () => {
  assert.strictEqual(G.ctrlCAllowed("workterm", ["workterm"]), true)
  assert.strictEqual(G.ctrlCAllowed("WorkTerm", ["workterm"]), true)
  assert.strictEqual(G.ctrlCAllowed("other", ["workterm"]), false)
  assert.strictEqual(G.ctrlCAllowed("x", [5, null, {}, ["x"]]), false)
  assert.strictEqual(G.ctrlCAllowed("x", "x"), false)
  assert.strictEqual(G.ctrlCAllowed("", [""]), false)
})

test("the active window answer is read strictly, and a bad one means no Ctrl+C", () => {
  const ok = G.parseActiveWindow('{"address":"0x55f5","class":"firefox","xwayland":false,"title":"t"}')
  assert.deepStrictEqual(ok, { address: "0x55f5", cls: "firefox", xwayland: false })
  for (const bad of ["", "{}", "[]", "null", "not json", '{"address":"55f5","class":"firefox"}', '{"address":"0xZZ","class":"x"}', '{"address":5}', undefined])
    assert.strictEqual(G.parseActiveWindow(bad), null, String(bad))
  assert.deepStrictEqual(G.parseActiveWindow('{"address":"0xab","xwayland":false}'), { address: "0xab", cls: "", xwayland: false })
  const win = (cls, x) => G.parseActiveWindow(JSON.stringify({ address: "0xab", "class": cls, xwayland: x }))
  assert.strictEqual(G.decide(null, ["x"]).ctrlC, false)
  assert.strictEqual(G.decide(G.parseActiveWindow("garbage"), ["x"]).ctrlC, false)
  assert.strictEqual(G.decide(G.parseActiveWindow('{"address":"0xab","xwayland":false}'), ["x"]).ctrlC, false)
  assert.strictEqual(G.decide(win("foot", false), []).ctrlC, false)
  assert.deepStrictEqual(G.decide(win("chromium", false), []), { ctrlC: false, address: "0xab" })
  assert.deepStrictEqual(G.decide(win("chromium", false), ["chromium"]), { ctrlC: true, address: "0xab" })
  assert.deepStrictEqual(G.decide(win("workterm", false), ["workterm"]), { ctrlC: true, address: "0xab" })
})

test("XWayland windows never get the synthetic Ctrl+C: a missing or non-boolean flag counts as XWayland", () => {
  const win = (x) => G.parseActiveWindow('{"address":"0xab","class":"chromium"' + (x === undefined ? "" : ',"xwayland":' + x) + "}")
  for (const x of ["true", '"false"', "0", "1", "null", '"no"', "[]", "{}", undefined]) {
    assert.strictEqual(win(x).xwayland, true, String(x))
    assert.strictEqual(G.decide(win(x), ["chromium"]).ctrlC, false, String(x))
  }
  assert.strictEqual(win("false").xwayland, false)
  assert.strictEqual(G.decide(win("false"), ["chromium"]).ctrlC, true)
  // an allowlisted class added by the owner does not override it
  assert.strictEqual(G.decide(G.parseActiveWindow('{"address":"0xab","class":"workterm","xwayland":true}'), ["workterm"]).ctrlC, false)
})

test("image files owned by a live picker or any queued or running save are never deleted", () => {
  const A = "a".repeat(64) + ".png", B = "b".repeat(64) + ".png", C = "c".repeat(64) + ".png"
  const owned = G.ownedImageNames(A, [{ kind: "gc", names: [C] }, { kind: "save", name: B }, { kind: "sweep" }, { kind: "save", name: C }])
  assert.deepStrictEqual(Object.keys(owned).sort(), [A, B, C].sort())
  assert.deepStrictEqual(G.ownedImageNames("", []), {})
  assert.deepStrictEqual(G.ownedImageNames(null, null), {})
  // two captures of the same image share a name: a failed old save leaves the live picker's file alone
  assert.deepStrictEqual(G.deletableImages([A], {}, G.ownedImageNames(A, [])), [])
  assert.deepStrictEqual(G.deletableImages([A], {}, G.ownedImageNames("", [{ kind: "save", name: A }])), [])
  assert.deepStrictEqual(G.deletableImages([A], {}, G.ownedImageNames("", [])), [A])
  // referenced, owned, malformed names are kept; the rest may go
  assert.deepStrictEqual(G.deletableImages([A, B, C, "../x.png", "note.txt"], { [A]: true }, { [B]: true }), [C])
  assert.deepStrictEqual(G.deletableImages([], {}, {}), [])
  assert.deepStrictEqual(G.deletableImages([A], null, null), [A])
})

test("settings: ctrlCClasses keeps plain short strings, at most 50, and ignores the rest", () => {
  assert.deepStrictEqual(S.normalize({ ctrlCClasses: ["a", "b"] }).ctrlCClasses, ["a", "b"])
  assert.deepStrictEqual(S.normalize({ ctrlCClasses: ["a", 5, null, {}, [], "", "   ", "x".repeat(81), "bad\nname", "ok"] }).ctrlCClasses, ["a", "ok"])
  assert.strictEqual(S.normalize({ ctrlCClasses: ["x".repeat(80)] }).ctrlCClasses.length, 1)
  assert.strictEqual(S.normalize({ ctrlCClasses: Array.from({ length: 80 }, (_, i) => "c" + i) }).ctrlCClasses.length, 50)
  for (const v of ["a", 5, null, {}, undefined]) assert.deepStrictEqual(S.normalize({ ctrlCClasses: v }).ctrlCClasses, [])
  assert.deepStrictEqual(S.normalize({}).ctrlCClasses, [])
  // it is kept untouched when other settings are saved, and never written by default
  const w = S.mergeForWrite({ id: "p", ctrlCClasses: ["workterm"] }, { size: "compact" })
  assert.deepStrictEqual(JSON.parse(JSON.stringify(w)), { ctrlCClasses: ["workterm"], size: "compact" })
  assert.deepStrictEqual(S.knownKeys({ ctrlCClasses: ["a"] }).ctrlCClasses, ["a"])
})

test("a finished save acts on its own item, and touches the picker or clipboard only if still current", () => {
  const text = { kind: "text", src: "primary" }
  const image = { kind: "image", src: "clipboard", name: "a".repeat(64) + ".png" }
  assert.deepStrictEqual(G.resultActions(true, text, 3, 3), { ui: true, copyToClipboard: true, cleanupImage: false })
  assert.deepStrictEqual(G.resultActions(true, text, 3, 4), { ui: false, copyToClipboard: false, cleanupImage: false })
  assert.deepStrictEqual(G.resultActions(true, { kind: "text", src: "clipboard" }, 3, 3), { ui: true, copyToClipboard: false, cleanupImage: false })
  assert.deepStrictEqual(G.resultActions(true, image, 3, 3), { ui: true, copyToClipboard: false, cleanupImage: false })
  // an old failed image save cleans up its own file, and nothing else
  assert.deepStrictEqual(G.resultActions(false, image, 3, 9), { ui: false, copyToClipboard: false, cleanupImage: true })
  assert.deepStrictEqual(G.resultActions(false, text, 3, 3), { ui: true, copyToClipboard: false, cleanupImage: false })
  assert.deepStrictEqual(G.resultActions(false, null, 3, 3), { ui: true, copyToClipboard: false, cleanupImage: false })
})

test("OmaPegui never writes Omarchy's clipboard history; History rows have no delete action", () => {
  // the rule itself
  assert.strictEqual(K.canDelete({ clipId: "c1", catId: "a" }), true)
  for (const t of [null, undefined, {}, { clipId: "" }, { clipId: 5 }, { entryType: "text", text: "secret" }, { entryType: "image", path: "/x/y.png" }, "clip"]) assert.strictEqual(K.canDelete(t), false, JSON.stringify(t))
  // source level: no write path to the stock history file or the stock images folder
  const qml = fs.readFileSync(path.join(root, "OmaPegui.qml"), "utf8")
  assert.ok(!/deleteHistoryEntry/.test(qml), "deleteHistoryEntry is gone")
  assert.ok(!/historyFile\s*\.\s*(setText|writeText|write)\b/.test(qml), "no write through historyFile")
  assert.ok(!/setText\([^)]*historyPath/.test(qml), "no setText on historyPath")
  assert.ok(!/(writeFile|writeText|runCmd|runCapture)[^\n]*historyPath/.test(qml), "historyPath is never an argument of a writer")
  const writers = (qml.match(/\b\w+\.setText\(/g) || []).map(w => w.replace(".setText(", ""))
  for (const w of writers) assert.ok(["categoriesFile", "timesFile"].includes(w), "unexpected file writer in OmaPegui.qml: " + w)
  // no helper script touches the stock history or deletes inside the stock images folder
  for (const f of fs.readdirSync(root).filter(n => n.endsWith(".sh"))) {
    const src = fs.readFileSync(path.join(root, f), "utf8")
    if (f === "readstate.sh") assert.ok(!/O_WRONLY|O_RDWR|O_CREAT|O_TRUNC|O_APPEND|os\.(write|unlink|rename|remove|chmod|fchmod)|open\([^)]*["']w/.test(src), "readstate.sh never opens for writing or changes anything")
    else assert.ok(!/clipboard-history/.test(src), f + " does not mention the stock history file")
    if (f !== "img-save.sh" && f !== "img-put.sh") assert.ok(!/clipboard-images/.test(src), f + " does not touch the stock images folder")
    for (const line of src.split("\n")) if (/clipboard-images/.test(line) && !/^\s*#/.test(line)) assert.ok(!/\b(rm|mv|truncate|dd)\b|>\s*\S*clipboard-images/.test(line), f + ": " + line)
  }
  // the menu: Delete only for saved clips
  const menu = qml.slice(qml.indexOf("function cardMenuItems"), qml.indexOf("function saveSubItems"))
  assert.ok(/if \(Categories\.canDelete\(t\)\) items\.push\(\{ id: "delete"/.test(menu), "the Delete entry is guarded by canDelete")
  assert.ok(/function removeTarget\(t\) \{\s*if \(!Categories\.canDelete\(t\)\) return/.test(qml), "removeTarget refuses history rows")
})

test("no FileView, readFresh or size-then-open read of a foreign path remains; reads go through readstate.sh", () => {
  const qmls = fs.readdirSync(root).filter(n => n.endsWith(".qml"))
  const main = fs.readFileSync(path.join(root, "OmaPegui.qml"), "utf8")
  for (const w of ["readFresh", "freshReader", "fileSize(", "historyFile", "themeFile", "historyArmed"]) assert.ok(main.indexOf(w) < 0, w + " is gone")
  for (const n of qmls) {
    const src = fs.readFileSync(path.join(root, n), "utf8")
    assert.ok(!/\.text\(\)/.test(src), n + ": nothing reads a file through text()")
    assert.ok(!/blockLoading|blockAllReads/.test(src), n + ": no blocking read")
    // every FileView is write-only: it never preloads, never loads, never watches
    const blocks = src.split(/\bFileView\s*\{/).slice(1)
    for (const blk of blocks) {
      const body = blk.slice(0, blk.indexOf("\n  }\n"))
      assert.ok(/preload:\s*false/.test(body), n + ": a FileView without preload: false")
      assert.ok(!/onLoaded|onLoadFailed|watchChanges|onFileChanged/.test(body), n + ": a FileView that loads or watches")
    }
  }
  // the one reader: readstate.sh, for exactly the four known files, with a hard cap
  assert.ok(/readState\("history", root\.maxFileBytes/.test(main) && /readState\("categories"/.test(main) && /readState\("times"/.test(main) && /readState\("theme", 65536/.test(main) && /readState\("shell", 1048576/.test(main))
  const rs = fs.readFileSync(path.join(root, "readstate.sh"), "utf8")
  for (const w of ["O_NONBLOCK", "O_NOFOLLOW", "S_ISREG", "fstat", "signal.alarm"]) assert.ok(rs.indexOf(w) >= 0, "readstate.sh uses " + w)
  const io = fs.readFileSync(path.join(root, "imgio.py"), "utf8")
  for (const w of ["O_NONBLOCK", "O_NOFOLLOW", "S_ISREG", "fstat", "O_EXCL", "src_dir_fd"]) assert.ok(io.indexOf(w) >= 0, "imgio.py uses " + w)
  assert.ok(!/realpath|\bcp\b|\[\[ -f/.test(fs.readFileSync(path.join(root, "img-save.sh"), "utf8").replace(/^#.*$/gm, "")), "img-save.sh no longer re-resolves a path")
  assert.ok(!/realpath|<\s*"\$|\[\[ -f/.test(fs.readFileSync(path.join(root, "img-put.sh"), "utf8").replace(/^#.*$/gm, "")), "img-put.sh no longer reopens a path")
  // the answer parser
  assert.deepStrictEqual(G.parseRead("OMAPEGUI-READ ok 5:1:2\n[1]"), { state: "ok", text: "[1]", sig: "5:1:2" })
  assert.deepStrictEqual(G.parseRead("OMAPEGUI-READ ok 5:1:2\n"), { state: "ok", text: "", sig: "5:1:2" })
  assert.strictEqual(G.parseRead("OMAPEGUI-READ unchanged 5:1:2").state, "unchanged")
  for (const st of ["missing", "toolarge", "unreadable"]) assert.deepStrictEqual(G.parseRead("OMAPEGUI-READ " + st), { state: st, text: "", sig: "" })
  for (const bad of ["", "OMAPEGUI-READ", "OMAPEGUI-READ bogus", "OMAPEGUI-READ ok\nx", "OMAPEGUI-READ ok abc\nx", "[1,2]", undefined, null, "OMAPEGUI-READ  ok 1:2:3"]) assert.strictEqual(G.parseRead(bad).state, "unreadable", String(bad))
})

test("the picker names the source, the nothing-to-save cases, and previews the first lines", () => {
  assert.strictEqual(G.sourceLabel({ src: "primary" }), "Selection")
  assert.strictEqual(G.sourceLabel({ src: "copied" }), "Copied")
  assert.strictEqual(G.sourceLabel({ src: "clipboard" }), "Current clipboard")
  assert.strictEqual(G.parseGrab("OMAPEGUI-GRAB kind=text src=copied\nx").src, "copied")
  assert.strictEqual(G.parseGrab("OMAPEGUI-GRAB kind=text src=clipboard\nx").src, "clipboard")
  assert.strictEqual(G.noneMessage(G.parseGrab("OMAPEGUI-GRAB kind=none reason=failed")), "Could not copy from that window")
  assert.strictEqual(G.noneMessage(G.parseGrab("OMAPEGUI-GRAB kind=none reason=toolarge limit=pixels")), "Image too large (pixel limit)")
  assert.strictEqual(G.parseGrab("OMAPEGUI-GRAB kind=none reason=unreadable").reason, "unreadable")
  assert.strictEqual(G.noneMessage(G.parseGrab("OMAPEGUI-GRAB kind=none reason=unreadable")), "Could not read the image size")
  assert.strictEqual(G.noneMessage(G.parseGrab("OMAPEGUI-GRAB kind=none reason=toolarge")), "Too large (1 MiB max)")
  const img = (extra) => G.parseGrab("OMAPEGUI-GRAB kind=image src=clipboard mime=image/png name=" + "a".repeat(64) + ".png" + extra)
  assert.deepStrictEqual([img(" width=1920 height=1080").width, img(" width=1920 height=1080").height], [1920, 1080])
  assert.deepStrictEqual([img("").width, img("").height], [0, 0])
  assert.deepStrictEqual([img(" width=abc height=-5").width, img(" width=abc height=-5").height], [0, 0])
  assert.strictEqual(G.imageInfo(img(" width=1920 height=1080")), "1920 x 1080")
  assert.strictEqual(G.imageInfo(img("")), "")
  assert.strictEqual(G.imageWithinBudget(img(" width=5000 height=5000")), true)
  assert.strictEqual(G.imageWithinBudget(img(" width=5001 height=5000")), false)
  assert.strictEqual(G.imageWithinBudget(img(" width=12000 height=100")), true)
  assert.strictEqual(G.imageWithinBudget(img(" width=12001 height=100")), false)
  assert.strictEqual(G.imageWithinBudget(img("")), false)
  // cards use the very same budget as the picker: 25 MP and 12000 px a side
  for (const [w, h, ok] of [[5000, 5000, true], [5001, 5000, false], [12000, 100, true], [12001, 100, false], [6000, 4000, true], [7680, 2160, true], [40000, 30000, false], [0, 5, false], [5, 0, false], [-1, 5, false], [NaN, 5, false], ["5", 5, false], [undefined, 5, false]])
    assert.strictEqual(G.sizeWithinBudget(w, h), ok, w + "x" + h)
  // previews: only PNG, JPEG and static WebP, and only when the helper said preview=ok and the budget passed
  const imgm = (mime, extra) => G.parseGrab("OMAPEGUI-GRAB kind=image src=clipboard mime=" + mime + " name=" + "a".repeat(64) + ".png" + extra)
  for (const m of ["image/png", "image/jpeg", "image/webp"]) assert.strictEqual(G.imagePreviewable(imgm(m, " width=100 height=100 preview=ok")), true, m)
  assert.strictEqual(G.imagePreviewable(imgm("image/gif", " width=100 height=100 preview=ok")), false)   // never, even if the header says ok
  assert.strictEqual(G.imagePreviewable(imgm("image/gif", " width=100 height=100 preview=none")), false)
  assert.strictEqual(G.imagePreviewable(imgm("image/webp", " width=100 height=100 preview=none")), false)   // animated
  assert.strictEqual(G.imagePreviewable(imgm("image/png", " width=100 height=100")), false)                 // missing value
  for (const v of ["yes", "OK", "1", "", "ok2", "none"]) assert.strictEqual(G.imagePreviewable(imgm("image/png", " width=100 height=100 preview=" + v)), false, v)
  assert.strictEqual(G.imagePreviewable(imgm("image/png", " width=5001 height=5000 preview=ok")), false)    // over the pixel budget
  assert.strictEqual(G.imagePreviewable(imgm("image/png", " preview=ok")), false)                           // no dimensions
  assert.strictEqual(G.imagePreviewable({ kind: "text", preview: "ok", mime: "image/png", width: 1, height: 1 }), false)
  assert.strictEqual(G.imagePreviewable(null), false)
  // cards: decided from the file content (file -b) and the bytes at offsets 12-20, never the name or offered type
  const PNG = "PNG image data, 800 x 600, 8-bit/color RGBA, non-interlaced", JPG = "JPEG image data, JFIF standard 1.01, 800 x 600"
  const WEBP = "RIFF (little-endian) data, Web/P image, 100 x 100", GIF = "GIF image data, version 89a, 800 x 600"
  const VP8X_STATIC = "86 80 56 88 10 0 0 0 16", VP8X_ANIM = "86 80 56 88 10 0 0 0 18", VP8X_ANIM_ONLY = "86 80 56 88 10 0 0 0 2"
  const VP8L = "86 80 56 76 16 0 0 0 47"        // byte 20 is the 0x2f signature (bit 0x02 set): not a flag here
  const VP8 = "86 80 56 32 20 0 0 0 144"        // byte 20 is the frame tag
  assert.strictEqual(G.cardPreviewable(PNG, ""), true)
  assert.strictEqual(G.cardPreviewable(JPG, ""), true)
  assert.strictEqual(G.cardPreviewable(WEBP, VP8L), true)            // lossless previews
  assert.strictEqual(G.cardPreviewable(WEBP, VP8), true)             // lossy previews
  assert.strictEqual(G.cardPreviewable(WEBP, VP8X_STATIC), true)
  // libmagic 5.4x on Omarchy words it "WebP image", not "Web/P image" (seen on a real laptop)
  const WEBP_REAL = "RIFF (little-endian) data, WebP image, VP8 encoding, 1x1, Scaling: [none]x[none], YUV color, decoders should clamp"
  assert.strictEqual(G.cardPreviewable(WEBP_REAL, VP8), true)
  assert.strictEqual(G.cardPreviewable(WEBP_REAL, VP8X_ANIM), false)
  assert.strictEqual(G.cardPreviewable(WEBP, VP8X_ANIM), false)
  assert.strictEqual(G.cardPreviewable(WEBP, VP8X_ANIM_ONLY), false)
  assert.strictEqual(G.cardPreviewable(WEBP, "86 80 56 88 10"), false)           // VP8X cut off before the flags byte
  assert.strictEqual(G.cardPreviewable(WEBP, "86 80 56"), false)                 // 3 bytes
  assert.strictEqual(G.cardPreviewable(WEBP, ""), false)                         // od missing or unreadable
  assert.strictEqual(G.cardPreviewable(WEBP, "74 74 74 74 0 0 0 0 0"), false)    // unknown first chunk
  assert.strictEqual(G.cardPreviewable(WEBP, "86 80 56 88 10 0 0 0 x"), false)
  assert.strictEqual(G.cardPreviewable(WEBP, "86 80 56 88 10 0 0 0 300"), false)
  assert.strictEqual(G.cardPreviewable(WEBP, undefined), false)
  assert.strictEqual(G.cardPreviewable(GIF, ""), false)
  assert.strictEqual(G.cardPreviewable(GIF, VP8L), false)               // a GIF saved with a .png name is still GIF
  for (const d of ["", "   ", "data", "SVG Scalable Vector Graphics image", "ASCII text", undefined, null]) assert.strictEqual(G.cardPreviewable(d, VP8L), false, String(d))
  assert.strictEqual(G.cardNoPreviewNote(GIF, ""), "No preview (GIF)")
  assert.strictEqual(G.cardNoPreviewNote(WEBP, VP8X_ANIM), "No preview (WebP)")
  assert.strictEqual(G.cardNoPreviewNote("", ""), "No preview")
  // the probe's lines
  const line = (p, d, head, sof) => [p, "1234", "1700000000", head, sof || "", d].join("\t")
  const be32 = n => [Math.floor(n / 16777216) % 256, Math.floor(n / 65536) % 256, Math.floor(n / 256) % 256, n % 256].join(" ")
  const pngHead = (w, h) => "73 72 68 82 " + be32(w) + " " + be32(h) + " 8 2 0 0 0 1 2 3 4"      // IHDR + width + height + the rest (19 bytes)
  const pngDesc = (w, h) => "PNG image data, " + w + " x " + h + ", 8-bit/color RGB, non-interlaced"
  const vp8lPre = (w, h) => { const v = (w - 1) + (h - 1) * 16384; return ["86 80 56 76 16 0 0 0 47", v % 256, Math.floor(v / 256) % 256, Math.floor(v / 65536) % 256, Math.floor(v / 16777216) % 256, "0 0 0 0 0 0"].join(" ") }
  const pp = G.parseProbe([line("/a.png", pngDesc(800, 600), pngHead(800, 600)), line("/b.webp", WEBP, vp8lPre(100, 100)), "/c\t", "short\t1\t2", line("/d.bin", "data", "0 0 0 0 0 0 0 0 0"), ""].join("\n"))
  assert.deepStrictEqual(Object.keys(pp).sort(), ["/a.png", "/b.webp"])
  assert.deepStrictEqual(pp["/b.webp"], { bytes: 1234, mtime: 1700000000000, width: 100, height: 100, desc: WEBP, head: vp8lPre(100, 100) })
  assert.strictEqual(G.parseProbe(undefined) && Object.keys(G.parseProbe(undefined)).length, 0)
  // real libmagic wording: lossless prints NO dimensions, so they come from the VP8L header bytes
  const REAL_LOSSLESS = "RIFF (little-endian) data, WebP image, lossless"
  const REAL_LOSSY = "RIFF (little-endian) data, WebP image, VP8 encoding, 1x1, Scaling: [none]x[none], YUV color, decoders should clamp"
  const REAL_ANIM = "RIFF (little-endian) data, WebP image, animated, 64x64"
  const vp8l = (w, h) => { const v = (w - 1) + (h - 1) * 16384; return ["86 80 56 76 16 0 0 0 47", v % 256, Math.floor(v / 256) % 256, Math.floor(v / 65536) % 256, Math.floor(v / 16777216) % 256, "0 0 0 0 0 0"].join(" ") }
  const one = (desc, head) => G.parseProbe(line("/x.webp", desc, head))["/x.webp"]
  for (const [w, h] of [[1, 1], [16384, 1], [1, 16384], [16384, 16384], [640, 480], [1000, 3]]) {
    const e = one(REAL_LOSSLESS, vp8l(w, h))
    assert.deepStrictEqual([e.width, e.height], [w, h], w + "x" + h)
    assert.strictEqual(G.cardPreviewable(e.desc, e.head), true)
  }
  assert.deepStrictEqual(G.webpDims("86 80 56 76 16 0 0 0 47 255 255 255 15"), { width: 16384, height: 16384 })
  assert.strictEqual(one(REAL_LOSSLESS, "86 80 56 76 16 0 0 0 47 255 63"), undefined)              // truncated: no dimensions, no preview
  assert.strictEqual(one(REAL_LOSSLESS, "86 80 56 76 16 0 0 0"), undefined)
  assert.strictEqual(one(REAL_LOSSLESS, "86 80 56 76 16 0 0 0 46 0 0 0 0"), undefined)             // signature byte is not 0x2f
  assert.strictEqual(one(REAL_LOSSLESS, ""), undefined)                                            // od missing
  assert.strictEqual(one(REAL_LOSSLESS, "junk"), undefined)
  assert.strictEqual(one(REAL_LOSSLESS, "86 80 56 76 16 0 0 0 47 0 0 0 999"), undefined)
  // VP8X with no dimensions from file: the canvas comes from bytes 24-29 (needs 18 head bytes)
  const vp8x = (w, h, flags) => ["86 80 56 88 10 0 0 0", flags, 0, 0, 0, (w - 1) % 256, Math.floor((w - 1) / 256) % 256, Math.floor((w - 1) / 65536), (h - 1) % 256, Math.floor((h - 1) / 256) % 256, Math.floor((h - 1) / 65536)].join(" ")
  let e = one("RIFF (little-endian) data, WebP image, with alpha", vp8x(300, 200, 16))
  assert.deepStrictEqual([e.width, e.height, G.cardPreviewable(e.desc, e.head)], [300, 200, true])
  assert.strictEqual(one("RIFF (little-endian) data, WebP image, with alpha", vp8x(300, 200, 16).split(" ").slice(0, 17).join(" ")), undefined)   // 17 bytes: too short
  e = one(REAL_ANIM, vp8x(64, 64, 18)); assert.deepStrictEqual([e.width, e.height, G.cardPreviewable(e.desc, e.head)], [64, 64, false])   // dims from file, animated stays no preview
  e = one(REAL_LOSSY, "86 80 56 32 20 0 0 0 144 1 0 157 1 42 1 0 1 0 0"); assert.deepStrictEqual([e.width, e.height, G.cardPreviewable(e.desc, e.head)], [1, 1, true])
  assert.strictEqual(G.cardKind ? G.cardKind(REAL_LOSSLESS) : "webp", "webp")
  // ---- validated frame sizes, with REAL libmagic strings
  const JFIF = (dens, frame) => "JPEG image data, JFIF standard 1.01, resolution (DPI), density " + dens + ", segment length 16, baseline, precision 8, " + frame + ", components 3"
  const jp = (desc, sof) => G.parseProbe(line("/j.jpg", desc, "0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0", sof))["/j.jpg"]
  let j = jp(JFIF("72x72", "800x600"), "800x600"); assert.deepStrictEqual([j.width, j.height, G.cardPreviewable(j.desc, j.head)], [800, 600, true])
  // density 1x1 must never be taken as the frame
  j = jp(JFIF("1x1", "40000x30000"), "40000x30000"); assert.deepStrictEqual([j.width, j.height], [40000, 30000])           // the frame; the pixel limit then refuses it
  assert.ok(j.width * j.height > 40000000, "over the preview pixel limit")
  assert.strictEqual(jp(JFIF("1x1", "40000x30000"), "1x1"), undefined)                                                   // header says 1x1: disagree
  assert.strictEqual(jp(JFIF("1x1", "1x1"), "40000x30000"), undefined)                                                    // libmagic says 1x1, the markers say 40000x30000
  assert.strictEqual(jp(JFIF("72x72", "800x600"), ""), undefined)                                                         // no SOF read: no size
  assert.strictEqual(jp(JFIF("72x72", "800x600"), "800x601"), undefined)
  assert.strictEqual(jp(JFIF("72x72", "800x600"), "junk"), undefined)
  // Exif thumbnail inside brackets, and its size elsewhere
  const EXIF = "JPEG image data, Exif standard: [TIFF image data, little-endian, direntries=12, manufacturer=Canon, orientation=upper-left, xresolution=170, yresolution=178, resolutionunit=2, thumbnail 160x120, width=6000], baseline, precision 8, 6000x4000, components 3"
  j = jp(EXIF.replace("thumbnail 160x120, ", ""), "6000x4000"); assert.deepStrictEqual([j.width, j.height, G.cardPreviewable(j.desc, j.head)], [6000, 4000, true])
  assert.strictEqual(jp("JPEG image data, Exif standard: [TIFF image data, thumbnail 160x120], baseline, precision 8, 160x120, components 3, thumbnail", "160x120"), undefined)   // the word thumbnail outside brackets
  assert.strictEqual(jp("JPEG image data, Exif standard: [TIFF image data, baseline, precision 8, 160x120, components 3], baseline, precision 8, 6000x4000, components 3", "6000x4000").width, 6000)   // bracketed one ignored
  assert.strictEqual(jp("JPEG image data, Exif standard: [TIFF image data, baseline, precision 8, 160x120, components 3], baseline, precision 8, 6000x4000, components 3", "160x120"), undefined)
  // progressive, and the libmagic wording variants
  j = jp("JPEG image data, JFIF standard 1.01, aspect ratio, density 1x1, segment length 16, progressive, precision 8, 1920x1080, components 3", "1920x1080"); assert.deepStrictEqual([j.width, j.height], [1920, 1080])
  j = jp("JPEG image data, baseline, precision 8, 640 x 480, components 1", "640x480"); assert.deepStrictEqual([j.width, j.height], [640, 480])
  // crafted descriptions: several NxM tokens in different orders, quoted comments, stray sizes
  assert.strictEqual(jp("JPEG image data, JFIF standard 1.01, baseline, precision 8, 1x1, components 3, 40000x30000", "1x1"), undefined)            // a size after the frame
  assert.strictEqual(jp("JPEG image data, baseline, precision 8, 100x100, components 3, baseline, precision 8, 200x200, components 3", "200x200"), undefined)   // two candidates
  assert.strictEqual(jp("JPEG image data, density 1x1, components 3", "1x1"), undefined)                                  // density is not a frame field
  assert.strictEqual(jp("JPEG image data, JFIF standard 1.01, baseline, precision 8, -25536x30000, components 3", "40000x30000"), undefined)   // libmagic's signed 16-bit misreading of a 40000-wide frame (seen on macOS)
  assert.strictEqual(jp("JPEG image data, comment: \"x, 1x1, components 3, y\", baseline, precision 8, 800x600, components 3", "800x600").width, 800)   // quoted text ignored
  assert.strictEqual(jp("JPEG image data, comment: \"x\", 1x1, components 3, baseline, precision 8, 800x600, components 3", "800x600"), undefined)    // injected candidate outside quotes
  assert.strictEqual(jp("JPEG image data, 4000x3000, components 3, 1x1, components 3", "4000x3000"), undefined)
  assert.strictEqual(jp("JPEG image data, baseline, precision 8, 4000x3000", "4000x3000"), undefined)                      // no components field
  assert.strictEqual(jp("JPEG image data, baseline, precision 8, 4000x3000, components", "4000x3000"), undefined)
  // PNG: the description and the IHDR bytes must agree; only the stated shape counts
  let n = G.parseProbe(line("/n.png", pngDesc(5000, 4000), pngHead(5000, 4000)))["/n.png"]; assert.deepStrictEqual([n.width, n.height], [5000, 4000])
  assert.strictEqual(G.parseProbe(line("/n.png", pngDesc(1, 1), pngHead(40000, 30000)))["/n.png"], undefined)      // description lies, header says big
  assert.strictEqual(G.parseProbe(line("/n.png", pngDesc(40000, 30000), pngHead(1, 1)))["/n.png"], undefined)
  assert.strictEqual(G.parseProbe(line("/n.png", "PNG image data, 100 x 100", pngHead(100, 100)))["/n.png"], undefined)   // no trailing comma
  assert.strictEqual(G.parseProbe(line("/n.png", "PNG image data, 8-bit/color RGB, 100 x 100,", pngHead(100, 100)))["/n.png"], undefined)
  assert.strictEqual(G.parseProbe(line("/n.png", pngDesc(100, 100), "73 72 68 83 0 0 0 100 0 0 0 100"))["/n.png"], undefined)   // not IHDR
  assert.strictEqual(G.parseProbe(line("/n.png", pngDesc(100, 100), ""))["/n.png"], undefined)
  assert.strictEqual(G.parseProbe(line("/n.png", pngDesc(0, 0), pngHead(0, 0)))["/n.png"], undefined)
  // lossy WebP: description and frame header must agree; "Scaling" never counts
  const lossyHead = (w, h) => "86 80 56 32 20 0 0 0 144 1 0 157 1 42 " + [w % 256, Math.floor(w / 256), h % 256, Math.floor(h / 256)].join(" ") + " 0"
  const lossyDesc = (w, h) => "RIFF (little-endian) data, WebP image, VP8 encoding, " + w + "x" + h + ", Scaling: [none]x[none], YUV color, decoders should clamp"
  let lw = G.parseProbe(line("/l.webp", lossyDesc(640, 480), lossyHead(640, 480)))["/l.webp"]; assert.deepStrictEqual([lw.width, lw.height, G.cardPreviewable(lw.desc, lw.head)], [640, 480, true])
  assert.strictEqual(G.parseProbe(line("/l.webp", lossyDesc(1, 1), lossyHead(16000, 16000)))["/l.webp"], undefined)
  assert.strictEqual(G.parseProbe(line("/l.webp", "RIFF (little-endian) data, WebP image, VP8 encoding, Scaling: [none]x[none]", lossyHead(640, 480)))["/l.webp"], undefined)
  assert.strictEqual(G.parseProbe(line("/l.webp", lossyDesc(640, 480), lossyHead(640, 480).replace("157 1 42", "157 1 43")))["/l.webp"], undefined)   // wrong start code
  assert.strictEqual(G.parseProbe(line("/l.webp", lossyDesc(640, 480), "86 80 56 32 20 0 0 0 144 1 0 157 1 42"))["/l.webp"], undefined)        // short
  // GIF: the logical screen from libmagic only; a plain NxM elsewhere is not enough
  let gf = G.parseProbe(line("/g.gif", "GIF image data, version 89a, 800 x 600", ""))["/g.gif"]; assert.deepStrictEqual([gf.width, gf.height, G.cardPreviewable(gf.desc, gf.head)], [800, 600, false])
  assert.strictEqual(G.parseProbe(line("/g.gif", "GIF image data, 800 x 600", ""))["/g.gif"], undefined)
  // anything else: no size at all
  for (const d of ["data", "SVG Scalable Vector Graphics image", "ASCII text, with 1x1 pixel", "TIFF image data, 100 x 100", ""]) assert.strictEqual(G.parseProbe(line("/o", d, ""))["/o"], undefined, d)
  // too few fields (an older probe layout) is refused
  assert.strictEqual(Object.keys(G.parseProbe(["/p.png", "1", "2", pngHead(10, 10), pngDesc(10, 10)].join("\t"))).length, 0)
  assert.strictEqual(G.previewPlaceholder(imgm("image/gif", " width=800 height=600 preview=none")), "No preview (GIF, 800 x 600)")
  assert.strictEqual(G.previewPlaceholder(imgm("image/webp", " preview=none")), "No preview (WebP)")
  assert.strictEqual(G.previewPlaceholder({ kind: "text" }), "")
  assert.strictEqual(G.imageWithinBudget({ kind: "text" }), false)
  assert.strictEqual(G.imageWithinBudget(null), false)
  assert.strictEqual(G.noneMessage(G.parseGrab("OMAPEGUI-GRAB kind=none reason=unchanged")), "Nothing new copied")
  assert.strictEqual(G.noneMessage(G.parseGrab("OMAPEGUI-GRAB kind=none reason=toolarge")), "Too large (1 MiB max)")
  assert.strictEqual(G.noneMessage(G.parseGrab("OMAPEGUI-GRAB kind=none reason=sensitive")), "Sensitive content skipped")
  assert.strictEqual(G.parseGrab("OMAPEGUI-GRAB kind=none reason=sensitive").reason, "sensitive")
  const none = (r) => ({ kind: "none", reason: r })
  // PRIMARY has something: use it. Sensitive, too large, unsupported, failed: stop, no fall through.
  assert.strictEqual(G.nextStep({ kind: "text" }, true), "use")
  for (const r of ["sensitive", "toolarge", "unsupported", "failed"]) for (const c of [true, false]) assert.strictEqual(G.nextStep(none(r), c), "show", r)
  // PRIMARY empty: the opted-in window gets Ctrl+C, everything else reads the current clipboard.
  for (const r of ["empty", "changed", "unchanged"]) {
    assert.strictEqual(G.nextStep(none(r), true), "ctrlc", r)
    assert.strictEqual(G.nextStep(none(r), false), "clipboard", r)
  }
  assert.strictEqual(G.nextStep(null, true), "show")
  // the default flow: no opt-in anywhere means the clipboard step, never a keystroke
  const win = G.parseActiveWindow('{"address":"0xab","class":"chromium","xwayland":false}')
  assert.strictEqual(G.nextStep(none("empty"), G.decide(win, []).ctrlC), "clipboard")
  assert.strictEqual(G.nextStep(none("empty"), G.decide(win, ["chromium"]).ctrlC), "ctrlc")
  assert.strictEqual(G.noneMessage(G.parseGrab("OMAPEGUI-GRAB kind=none reason=unsupported")), "Needs wl-clipboard 2.3 or newer")
  assert.strictEqual(G.noneMessage(G.parseGrab("OMAPEGUI-GRAB kind=none reason=empty")), "Nothing selected")
  assert.strictEqual(G.noneMessage(G.parseGrab("OMAPEGUI-GRAB kind=none reason=changed")), "Nothing selected")
  assert.strictEqual(G.noneMessage(G.parseGrab("OMAPEGUI-GRAB kind=none")), "Nothing selected")
  assert.strictEqual(G.noneMessage(null), "Could not read the selection")
  assert.strictEqual(G.previewLines({ kind: "text", text: "one\n\n two\nthree\nfour" }, 3, 40), "one\n two\nthree")
  assert.strictEqual(G.previewLines({ kind: "text", text: "x".repeat(100) }, 3, 10), "x".repeat(9) + "…")
  assert.strictEqual(G.previewLines({ kind: "image" }, 3, 10), "")
})

const nm = c => c.repeat(64) + ".png"

// A small world to run the real queue against: staged files, the files categories refer
// to, and the picker. Every job re-reads this when it starts, as the plugin does.
function world() {
  const w = { files: new Set(), refs: new Set(), live: "", log: [] }
  w.q = G.makeQueue((job, done) => {
    w.log.push("start " + job.kind + (job.names ? ":" + job.names.join(",") : ""))
    const later = fn => setImmediate(fn)
    if (job.kind === "grab") {
      later(() => { const out = G.grabOutcome(false, { kind: "image", name: job.name }); if (out.openPicker) { w.files.add(job.name); w.live = job.name; w.log.push("staged " + job.name) } done() })
    } else if (job.kind === "save") {
      later(() => {
        if (job.fail) { w.log.push("save failed " + job.name); w.q.push({ kind: "gc", names: [job.name] }) }
        else { w.refs.add(job.name); w.log.push("saved " + job.name) }
        done()
      })
    } else if (job.kind === "gc") {
      later(() => { // the lookup finished: read ownership now
        const used = {}; w.refs.forEach(n => used[n] = true)
        const del = G.deletableImages(job.names, used, G.ownedImageNames(w.live, w.q.pending()))
        later(() => { del.forEach(n => w.files.delete(n)); w.log.push("gc deleted " + del.join(",")); done() })
      })
    } else if (job.kind === "sweep") {
      later(() => {
        const used = {}; w.refs.forEach(n => used[n] = true)
        const plan = G.sweepPlan(Array.from(w.files).sort(), used, G.ownedImageNames(w.live, w.q.pending()), 100)
        later(() => { plan.del.forEach(n => w.files.delete(n)); w.log.push("sweep deleted " + plan.del.length); if (G.sweepAgain(plan, true)) w.q.pushSweepOnce(); done() })
      })
    }
  })
  return w
}
const settle = () => new Promise(r => setTimeout(r, 60))

test("the queue runs one job at a time, in order, and a sweep is requested at most once while waiting", async () => {
  const order = [], pend = []
  const q = G.makeQueue((job, done) => { order.push("start " + job.kind); pend.push(() => { order.push("end " + job.kind); done() }) })
  q.push({ kind: "gc" }); q.push({ kind: "grab" })
  assert.strictEqual(q.pushSweepOnce(), true)
  assert.strictEqual(q.pushSweepOnce(), false)
  assert.deepStrictEqual(order, ["start gc"])
  assert.strictEqual(q.hasKind("grab"), true)
  pend.shift()(); assert.deepStrictEqual(order, ["start gc", "end gc", "start grab"])
  pend.shift()(); pend.shift()()
  assert.deepStrictEqual(order, ["start gc", "end gc", "start grab", "end grab", "start sweep", "end sweep"])
  // a sweep that is already running does not count as waiting
  const q2 = G.makeQueue(() => {})
  q2.push({ kind: "sweep" })
  assert.strictEqual(q2.pushSweepOnce(), true)
})

test("a grab queued after a GC job but before it runs is never harmed by it", async () => {
  const w = world(); const A = nm("a")
  w.files.add(A) // an abandoned copy of the picture
  w.q.push({ kind: "gc", names: [A] })
  w.q.push({ kind: "grab", name: A }) // the same picture captured again, queued right behind
  await settle()
  assert.deepStrictEqual(w.log.slice(0, 4), ["start gc:" + A, "gc deleted " + A, "start grab", "staged " + A])
  assert.ok(w.files.has(A), "the new capture survives")
  // and a GC that starts while that capture's picker is live leaves it alone
  w.q.push({ kind: "gc", names: [A] }); await settle()
  assert.ok(w.files.has(A))
})

test("a sweep requested while a save is queued runs after it and finds the saved image referenced", async () => {
  const w = world(); const B = nm("b"), C = nm("c")
  w.files.add(B); w.files.add(C) // B awaits its save, C is an orphan
  w.q.push({ kind: "save", name: B })
  w.q.push({ kind: "save", name: nm("d") })
  w.q.pushSweepOnce()
  await settle()
  const i = w.log.indexOf("start sweep")
  assert.ok(i > w.log.indexOf("saved " + B))
  assert.ok(w.files.has(B), "the saved image stays")
  assert.ok(!w.files.has(C), "the orphan goes")
})

test("a failed old save cleans only its own file, and not one a live picker owns", async () => {
  const w = world(); const A = nm("a"), B = nm("b")
  w.files.add(A); w.files.add(B)
  w.q.push({ kind: "save", name: A, fail: true })
  await settle()
  assert.ok(!w.files.has(A), "its own file is cleaned up when nobody owns it")
  assert.ok(w.files.has(B), "nothing else is touched")
  // same file name owned by the live picker: kept
  const w2 = world(); w2.files.add(A); w2.live = A
  w2.q.push({ kind: "save", name: A, fail: true })
  await settle()
  assert.ok(w2.files.has(A))
  // and one a queued save still owns
  const w3 = world(); w3.files.add(A)
  w3.q.push({ kind: "save", name: A, fail: true }); w3.q.push({ kind: "save", name: A })
  await settle()
  assert.ok(w3.refs.has(A) && w3.files.has(A))
})

test("the sweep reaches an orphan that sorts after 400 referenced files, and its deletion batch is capped", async () => {
  const names = Array.from({ length: 400 }, (_, i) => String(1000 + i).padStart(64, "0") + ".png").sort()
  const orphan = nm("f")
  const used = {}; names.forEach(n => used[n] = true)
  const plan = G.sweepPlan(names.concat([orphan]), used, {}, 100)
  assert.deepStrictEqual(plan.del, [orphan]); assert.strictEqual(plan.more, false)
  // 250 orphans: three runs of at most 100, then done
  const w = world()
  for (let i = 0; i < 250; i++) w.files.add(String(i).padStart(64, "a") + ".png")
  names.forEach(n => { w.files.add(n); w.refs.add(n) })
  w.q.pushSweepOnce()
  await settle(); await settle()
  assert.strictEqual(w.files.size, 400)
  assert.deepStrictEqual(w.log.filter(l => l.startsWith("sweep deleted")), ["sweep deleted 100", "sweep deleted 100", "sweep deleted 50"])
})

test("a job that throws does not stop the queue, and the error is logged", async () => {
  const log = [], ran = []
  const q = G.makeQueue((job, done) => { ran.push(job.kind); if (job.kind === "boom") throw new Error("kaput"); done() }, { log: m => log.push(m) })
  q.push({ kind: "boom" }); q.push({ kind: "after" })
  assert.deepStrictEqual(ran, ["boom", "after"])
  assert.ok(log.some(m => /boom job failed.*kaput/.test(m)))
  // a throw after done was already called is harmless
  const q2 = G.makeQueue((job, done) => { done(); throw new Error("late") }, { log: () => {} })
  q2.push({ kind: "a" }); q2.push({ kind: "b" })
})

test("a job whose done never comes is finished by the per-job watchdog, and a late done is ignored", async () => {
  const ran = [], log = []
  let lateDone = null
  const q = G.makeQueue((job, done) => { ran.push(job.kind); if (job.kind === "stuck") lateDone = done; else done() }, {
    watchdogMs: 20, startTimer: (fn, ms) => { const h = setTimeout(fn, ms); return () => clearTimeout(h) }, log: m => log.push(m)
  })
  q.push({ kind: "stuck" }); q.push({ kind: "next" })
  assert.deepStrictEqual(ran, ["stuck"])
  await new Promise(r => setTimeout(r, 80))
  assert.deepStrictEqual(ran, ["stuck", "next"])
  assert.ok(log.some(m => /stuck job did not finish/.test(m)))
  lateDone(); lateDone() // neither starts anything twice
  q.push({ kind: "third" })
  assert.deepStrictEqual(ran, ["stuck", "next", "third"])
  // a job that finishes in time cancels its watchdog
  let fired = 0
  const q3 = G.makeQueue((job, done) => done(), { watchdogMs: 20, startTimer: (fn, ms) => { const h = setTimeout(() => { fired++; fn() }, ms); return () => clearTimeout(h) } })
  q3.push({ kind: "quick" })
  await new Promise(r => setTimeout(r, 60))
  assert.strictEqual(fired, 0)
})

test("a process's result is delivered only after it has exited or the final kill timer ran, never at SIGTERM", () => {
  const got = []
  const g = G.makeProcessGate((ok, extra) => got.push([ok, extra]))
  assert.deepStrictEqual(g.deadline(), ["sigterm", "startGrace"])
  assert.deepStrictEqual(got, [], "not at the moment SIGTERM is sent")
  assert.deepStrictEqual(g.deadline(), [])
  assert.deepStrictEqual(g.exited(true, "late output"), ["destroy"])
  assert.deepStrictEqual(got, [[false, ""]], "an exit after the deadline is a failure")
  g.finalElapsed(); g.exited(true, "x")
  assert.strictEqual(got.length, 1, "delivered once")
  // never exits: grace, SIGKILL, then the final timer delivers
  const got2 = []
  const g2 = G.makeProcessGate((ok, extra) => got2.push([ok, extra]))
  g2.deadline()
  assert.deepStrictEqual(g2.graceElapsed(), ["sigkill", "startFinal"])
  assert.deepStrictEqual(got2, [])
  assert.deepStrictEqual(g2.finalElapsed(), ["destroy"])
  assert.deepStrictEqual(got2, [[false, ""]])
  // a normal exit, and a process that never started
  const got3 = []
  const g3 = G.makeProcessGate((ok, extra) => got3.push([ok, extra]))
  g3.exited(true, "out")
  assert.deepStrictEqual(got3, [[true, "out"]])
  const got4 = []
  const g4 = G.makeProcessGate((ok) => got4.push(ok))
  assert.deepStrictEqual(g4.failedToStart(), ["destroy"]); assert.deepStrictEqual(got4, [false])
  assert.deepStrictEqual(g4.deadline(), [])
})

test("a job waiting on a timed-out process cannot finish before that process is gone", async () => {
  // the queue's done is called from the gate's delivery: a later job (a re-stage) starts only after it
  const order = []
  let gate = null
  const q = G.makeQueue((job, done) => {
    if (job.kind === "rm") { gate = G.makeProcessGate(() => { order.push("rm gone"); done() }); gate.deadline(); order.push("rm sigterm") }
    else { order.push("start " + job.kind); done() }
  })
  q.push({ kind: "rm" }); q.push({ kind: "grab" })
  assert.deepStrictEqual(order, ["rm sigterm"])
  gate.exited(false)
  assert.deepStrictEqual(order, ["rm sigterm", "rm gone", "start grab"])
})

test("a sweep queues another only when more remain and its delete step worked", () => {
  assert.strictEqual(G.sweepAgain({ del: [1], more: true }, true), true)
  assert.strictEqual(G.sweepAgain({ del: [1], more: true }, false), false)
  assert.strictEqual(G.sweepAgain({ del: [1], more: false }, true), false)
  assert.strictEqual(G.sweepAgain(null, true), false)
})

test("a grab result is dropped, and its image cleaned up, if the main panel opened meanwhile", () => {
  assert.deepStrictEqual(G.grabOutcome(false, { kind: "image", name: "x" }), { openPicker: true, cleanup: false })
  assert.deepStrictEqual(G.grabOutcome(true, { kind: "image", name: "x" }), { openPicker: false, cleanup: true })
  assert.deepStrictEqual(G.grabOutcome(true, { kind: "text", text: "t" }), { openPicker: false, cleanup: false })
  assert.deepStrictEqual(G.grabOutcome(true, null), { openPicker: false, cleanup: false })
})

Promise.all(pending).then(() => console.log(passed + " passed" + (process.exitCode ? ", some FAILED" : "")))

test("the history poll also runs while the panel is closed, and cards decode private copies only", () => {
  const main = fs.readFileSync(path.join(root, "OmaPegui.qml"), "utf8")
  const timer = main.slice(main.indexOf("function reloadHistory"), main.indexOf("function reloadTimes"))
  assert.ok(/interval:\s*root\.opened \? 2000 : 5000[\s\S]*running:\s*root\.stateReady\s*\n/.test(timer), "the history timer runs whenever the state is ready (2 s open, 5 s closed)")
  assert.ok(!/running:[^\n]*opened/.test(timer), "the history timer does not depend on the panel being open")
  assert.ok(/root\.historySig/.test(timer), "an unchanged file is skipped by its signature")
  // a card never gets a stock path: only the re-probed private copy
  const fn = main.slice(main.indexOf("function previewUrlFor"), main.indexOf("function previewNoteFor"))
  assert.ok(/isStockImagePath\(row\.previewPath\)[\s\S]*?previewCopies[\s\S]*?state === "ok"\) \? copy\.url : ""/.test(fn), "stock images resolve to the copy or nothing")
  assert.ok(fn.indexOf("return row.previewImage") > fn.indexOf("isStockImagePath"), "the original URL is returned only after the stock branch")
  const sc = main.slice(main.indexOf("function startCopy"), main.indexOf("// ---------------------------------------------------------------- card text"))
  assert.ok(/imgPreviewScript/.test(sc) && /probeScript/.test(sc) && /metaPreviewable\(meta\)/.test(sc), "the copy is made by img-preview.sh and probed again before it is used")
  assert.ok(/state: "failed"/.test(sc), "any failure leaves no preview")
  const ap = main.slice(main.indexOf("function applyProbe"), main.indexOf("function metaPreviewable"))
  assert.ok(/isStockImagePath\(m\)[\s\S]*metaPreviewable/.test(ap), "only images that pass the probe are queued for a copy")
})

test("python caches are ignored and not tracked; the helpers write all bytes and clear the alarm", () => {
  const gi = fs.readFileSync(path.join(root, ".gitignore"), "utf8")
  assert.ok(/^__pycache__\/$/m.test(gi) && /^\*\.pyc$/m.test(gi), ".gitignore lists __pycache__/ and *.pyc")
  for (const f of ["img-save.sh", "img-put.sh", "img-preview.sh"]) assert.ok(/python3 -B /.test(fs.readFileSync(path.join(root, f), "utf8")), f + " runs python without writing bytecode")
  const io = fs.readFileSync(path.join(root, "imgio.py"), "utf8")
  assert.ok(/def write_all/.test(io) && !/lambda b: os\.write/.test(io) && !/\n\s+os\.write\(tfd, head\)/.test(io), "writes go through write_all")
  const rs = fs.readFileSync(path.join(root, "readstate.sh"), "utf8")
  assert.ok(/def finish\(state[^\n]*\n\s+signal\.alarm\(0\)/.test(rs), "finish cancels the alarm first")
})

test("new items at the top of the history: one at a time, several within one poll, and unrelated changes", () => {
  assert.deepStrictEqual(G.newTopKeys("a", ["b", "a", "z"]), ["b"])
  assert.deepStrictEqual(G.newTopKeys("a", ["c", "b", "a"]), ["c", "b"], "two items inside one poll are both new")
  assert.deepStrictEqual(G.newTopKeys("a", ["a", "b"]), [], "nothing changed")
  assert.deepStrictEqual(G.newTopKeys("a", ["x", "y", "z"]), [], "the old top is gone: a replaced list is not stamped as new")
  assert.deepStrictEqual(G.newTopKeys("", ["a", "b"]), ["a"], "from an empty history only the top counts")
  assert.deepStrictEqual(G.newTopKeys("a", []), [])
  const long = ["n1", "n2", "n3", "n4", "n5", "n6", "n7", "n8", "n9", "n10", "n11", "a"]
  assert.deepStrictEqual(G.newTopKeys("a", long, 10), [], "an old top further down than the window is not trusted")
  assert.deepStrictEqual(G.newTopKeys("a", ["b", "c", "a"], 1), [], "limited look-ahead")
  // a second item that moves an old one to the top (re-copy) is not new twice
  assert.deepStrictEqual(G.newTopKeys("b", ["a", "b"]), ["a"])
})

test("a missing copy is asked for again once, never in a loop", () => {
  assert.deepStrictEqual(G.copyRetry(undefined), { retry: true, tries: 1 })
  assert.deepStrictEqual(G.copyRetry(0), { retry: true, tries: 1 })
  assert.deepStrictEqual(G.copyRetry(1), { retry: false, tries: 2 })
  assert.deepStrictEqual(G.copyRetry(5), { retry: false, tries: 6 })
  assert.strictEqual(G.copyRetry("junk").retry, true)
  const main = fs.readFileSync(path.join(root, "OmaPegui.qml"), "utf8")
  assert.ok(/copyCheckScript/.test(main) && /function copyLost/.test(main) && /Grab\.copyRetry\(root\.copyTries/.test(main), "the panel checks its copies on open and applies copyRetry")
  assert.ok(/copyLost[\s\S]*state: "failed"/.test(main), "after the one retry the card shows No preview")
  assert.ok(/root\.verifyCopies\(\)/.test(main.slice(main.indexOf("function open"), main.indexOf("function close"))), "copies are verified when the panel opens")
})

test("copy to category re-reads the categories first and refuses on a failed read", () => {
  assert.deepStrictEqual(G.freshReadGate("ok"), { go: true, message: "" })
  assert.strictEqual(G.freshReadGate("missing").go, true)
  for (const st of ["unreadable", "toolarge", "stale", undefined, null, ""]) { const r = G.freshReadGate(st); assert.strictEqual(r.go, false, String(st)); assert.ok(r.message.length > 0) }
  const main = fs.readFileSync(path.join(root, "OmaPegui.qml"), "utf8")
  const rg = main.slice(main.indexOf("function runGrab(done)"), main.indexOf("function runGrabRead"))
  assert.ok(rg.indexOf("reloadCats(") > 0 && rg.indexOf("freshReadGate") > rg.indexOf("reloadCats(") && rg.indexOf("runGrabRead(done)") > rg.indexOf("freshReadGate"), "re-read, then the gate, then the grab")
  assert.ok(!/runCapture/.test(rg), "nothing is read from the selection before the categories answer")
  const rc = main.slice(main.indexOf("function reloadCats"), main.indexOf("The stock history is Omarchy"))
  assert.ok(rc.indexOf("root.catsWritable = false") < rc.indexOf("readState(\"categories\""), "writes are off before the read starts")
  assert.ok(/cb\(root\.catsWritable \? "ok" : "unreadable"\)/.test(rc), "the callback reports success only if the store is writable")
})

test("the probe runs every od and file under timeout", () => {
  const ps = G.probeScript
  assert.strictEqual((ps.match(/timeout 3 od /g) || []).length, 3)
  assert.ok(/timeout 3 file -b/.test(ps))
  assert.ok(!/(^|[^3] )od -An/.test(ps), "no bare od")
})

test("copy to category is decided by the fresh read each time, never by an earlier failed one", () => {
  const main = fs.readFileSync(path.join(root, "OmaPegui.qml"), "utf8")
  const sg = main.slice(main.indexOf("function startGrab"), main.indexOf("function runGrabRead"))
  assert.ok(!/catsWritable/.test(sg.replace(/\/\/.*$/gm, "").replace(/root\.reloadCats[\s\S]*?\n    \}\)/, "")), "neither startGrab nor runGrab consults an earlier catsWritable")
  assert.ok(/stateOK/.test(sg), "the state folder check stays")
  // a failed read, then a good one: the second goes through
  assert.strictEqual(G.freshReadGate("unreadable").go, false)
  assert.strictEqual(G.freshReadGate("ok").go, true)
})

test("copy check script: one process lists existing regular copies and touches them together", () => {
  const cp = require("child_process"), os = require("os")
  const d = fs.mkdtempSync(path.join(os.tmpdir(), "cc-"))
  const a = path.join(d, "a.png"), b = path.join(d, "b.png"), lnk = path.join(d, "l.png"), gone = path.join(d, "gone.png")
  fs.writeFileSync(a, "x"); fs.writeFileSync(b, "y"); fs.symlinkSync(a, lnk)
  const old = new Date(2020, 0, 1); fs.utimesSync(a, old, old); fs.utimesSync(b, old, old)
  const out = cp.execFileSync("sh", ["-c", G.copyCheckScript, "check", a, gone, lnk, b], { encoding: "utf8" })
  assert.deepStrictEqual(out.split("\n").filter(Boolean), [a, b])
  assert.ok(Date.now() - fs.statSync(a).mtimeMs < 60000 && Date.now() - fs.statSync(b).mtimeMs < 60000, "present copies are touched")
  assert.ok(!fs.existsSync(gone), "touch -c never creates a missing one")
  assert.strictEqual((G.copyCheckScript.match(/touch/g) || []).length, 1, "a single touch call")
  fs.rmSync(d, { recursive: true })
})
