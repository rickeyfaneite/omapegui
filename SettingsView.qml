import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Categories.js" as Categories
import "Settings.js" as Settings

// Settings: three sections laid out for the strip's wide, short panel.
// Categories edits the saved-clips categories through the host's gated paths;
// Panel edits OmaPegui's entry in shell.json through the host's settings store;
// About is read-only. Keys arrive from the host's key handler (handleKey).
Item {
  id: view

  property var host: null
  property string section: "categories"
  readonly property var sectionIds: ["categories", "panel", "about"]
  property int catCursor: 0
  property int panelCursor: 0        // 0 Size, 1 Open on, 2 Cards shown
  property int linkCursor: 0

  readonly property bool catsOk: !!host && host.catsWritable
  readonly property bool setOk: !!host && host.settingsApi.writable
  readonly property var cats: host ? host.store.categories : []
  readonly property bool canAdd: catsOk && cats.length < Categories.maxCategories
  readonly property var rowsModel: cats.concat(canAdd ? [{ isNew: true, id: "" }] : [])

  readonly property string textColor: host ? host.textColor : "white"

  PointerMoveGate {
    id: gate
    referenceItem: view
  }

  onPanelCursorChanged: Qt.callLater(ensurePanelVisible)
  onSectionChanged: Qt.callLater(ensurePanelVisible)

  // The focused Panel row stays fully inside the visible area (Compact is short).
  function ensurePanelVisible() {
    if (section !== "panel") return
    var rows = [sizeRow, openOnRow, cardsRow]
    var it = rows[panelCursor]
    if (!it) return
    var top = it.mapToItem(panelColumn, 0, 0).y + panelColumn.y
    var bottom = top + it.height
    var cy = panelSection.contentY
    var maxY = Math.max(0, panelSection.contentHeight - panelSection.height)
    if (top < cy) panelSection.contentY = Math.max(0, top - Style.space(4))
    else if (bottom > cy + panelSection.height) panelSection.contentY = Math.min(maxY, bottom - panelSection.height + Style.space(4))
  }

  onCatsChanged: catCursor = Math.max(0, Math.min(catCursor, rowsModel.length - 1))

  Connections {
    target: view.host
    function onFocusCategory(id) {
      for (var i = 0; i < view.cats.length; i++) if (view.cats[i].id === id) { view.catCursor = i; catList.positionViewAtIndex(i, ListView.Contain); return }
    }
  }

  // Settings always opens on Categories, at the top of each section. The host calls
  // this every time it opens Settings, however it got there.
  function enter() {
    section = "categories"
    catCursor = 0
    panelCursor = 0
    linkCursor = 0
    panelSection.contentY = 0
    gate.reset()
    catList.positionViewAtBeginning()
  }

  function nextSection(delta) {
    var at = sectionIds.indexOf(section)
    section = sectionIds[(at + delta + sectionIds.length) % sectionIds.length]
    gate.reset()
  }

  function rowAnchor(item, dx) {
    var p = item.mapToItem(host.slideItem, dx || 0, 0)
    return p
  }

  function openRowMenu(index, item, dx) {
    if (!catsOk || index < 0 || index >= cats.length) return
    var p = item.mapToItem(host.slideItem, dx || 0, 0)
    host.openTabMenu(cats[index].id, p.x, host.panelHeight - p.y - item.height / 2, true)
  }

  function openOpenOn() {
    if (!setOk) return
    var p = openOnPill.mapToItem(host.slideItem, 0, 0)
    host.openOpenOnMenu(p.x, host.panelHeight - p.y + Style.space(6))
  }

  function stepChoice(row, delta) {
    if (!setOk) return
    if (row === 0) {
      var names = Settings.sizeNames
      var i = names.indexOf(host.settings.size) + delta
      if (i >= 0 && i < names.length) host.settingsApi.set("size", names[i])
    } else if (row === 2) {
      var lim = Settings.cardLimits
      var j = lim.indexOf(host.settings.cardLimit) + delta
      if (j >= 0 && j < lim.length) host.settingsApi.set("cardLimit", lim[j])
    }
  }

  function handleKey(event) {
    var ctrl = (event.modifiers & Qt.ControlModifier) && !(event.modifiers & (Qt.AltModifier | Qt.MetaModifier))
    var shift = event.modifiers & Qt.ShiftModifier
    var k = event.key
    if (k === Qt.Key_Escape || (ctrl && k === Qt.Key_Comma)) { host.toggleSettings(); return }
    if (k === Qt.Key_Tab) { nextSection(1); return }
    if (k === Qt.Key_Backtab) { nextSection(-1); return }
    if (ctrl && (k === Qt.Key_Right || k === Qt.Key_Left)) { nextSection(k === Qt.Key_Right ? 1 : -1); return }

    if (section === "categories") {
      var n = rowsModel.length
      var row = (catCursor >= 0 && catCursor < n) ? rowsModel[catCursor] : null
      var real = row && !row.isNew
      if (k === Qt.Key_Up || k === Qt.Key_Down) {
        var d = k === Qt.Key_Up ? -1 : 1
        if (shift && real) host.moveCategory(row.id, d)
        else if (n > 0) catCursor = Math.max(0, Math.min(n - 1, catCursor + d))
        gate.reset()
        catList.positionViewAtIndex(catCursor, ListView.Contain)
      } else if (k === Qt.Key_Return || k === Qt.Key_Enter || k === Qt.Key_Menu || (k === Qt.Key_F10 && shift)) {
        if (row && row.isNew) host.askName("new", null)
        else if (real) { var it = catList.itemAtIndex(catCursor); if (it) openRowMenu(catCursor, it, Style.space(40)) }
      } else if (k === Qt.Key_F2) {
        if (real && catsOk) host.askName("rename", row.id, row.name)
      } else if (k === Qt.Key_Delete) {
        if (real) host.askDeleteCategory(row.id)
      }
    } else if (section === "panel") {
      if (k === Qt.Key_Up) panelCursor = Math.max(0, panelCursor - 1)
      else if (k === Qt.Key_Down) panelCursor = Math.min(2, panelCursor + 1)
      else if (k === Qt.Key_Left) stepChoice(panelCursor, -1)
      else if (k === Qt.Key_Right) stepChoice(panelCursor, 1)
      else if (k === Qt.Key_Return || k === Qt.Key_Enter || k === Qt.Key_Space) { if (panelCursor === 1) openOpenOn() }
    } else {
      if (k === Qt.Key_Up) linkCursor = Math.max(0, linkCursor - 1)
      else if (k === Qt.Key_Down) linkCursor = Math.min(2, linkCursor + 1)
      else if (k === Qt.Key_Return || k === Qt.Key_Enter || k === Qt.Key_Space) aboutView.activate(linkCursor)
    }
  }

  // ------------------------------------------------------------ Categories
  Item {
    id: catsSection
    anchors.fill: parent
    visible: view.section === "categories"

    ListView {
      id: catList
      anchors.left: parent.left
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      width: Math.min(parent.width - Style.space(300), Style.space(640))
      spacing: Style.space(4)
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      model: view.rowsModel
      // A new category's row is reached by index; keep the cursor row on screen.
      onCountChanged: positionViewAtIndex(Math.max(0, Math.min(view.catCursor, count - 1)), ListView.Contain)

      delegate: Rectangle {
        id: crow
        required property int index
        required property var modelData
        readonly property bool isNew: !!modelData.isNew
        readonly property bool focused: view.section === "categories" && view.catCursor === index
        readonly property bool showActions: !isNew && view.catsOk && (focused || rowHh.hovered)
        width: ListView.view.width
        height: Style.space(34)
        radius: view.host.cardRadius
        color: focused ? Util.alpha(view.textColor, 0.07) : (rowHover.containsMouse ? Util.alpha(view.textColor, 0.04) : "transparent")
        border.width: focused ? 1 : 0
        border.color: Util.alpha(view.host.accent, 0.85)
        opacity: isNew ? 0.7 : (view.catsOk ? 1 : 0.4)

        HoverHandler { id: rowHh }

        MouseArea {
          id: rowHover
          anchors.fill: parent
          hoverEnabled: true
          acceptedButtons: Qt.LeftButton | Qt.RightButton
          cursorShape: Qt.PointingHandCursor
          onPositionChanged: function(mouse) { if (gate.moved(rowHover, mouse)) view.catCursor = crow.index }
          onClicked: function(mouse) {
            view.catCursor = crow.index
            if (crow.isNew) view.host.askName("new", null)
            else if (mouse.button === Qt.RightButton) view.openRowMenu(crow.index, crow, mouse.x)
          }
          onDoubleClicked: { if (!crow.isNew && view.catsOk) view.host.askName("rename", crow.modelData.id, crow.modelData.name) }
        }

        // The colour dot; a click on it opens the colour list.
        Item {
          id: dotArea
          visible: !crow.isNew
          x: Style.space(6)
          width: Style.space(24)
          height: parent.height
          Rectangle {
            anchors.centerIn: parent
            width: Style.space(9)
            height: width
            radius: width / 2
            color: crow.isNew ? "transparent" : view.host.catColor(crow.modelData)
          }
          MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: {
              view.catCursor = crow.index
              if (!view.catsOk) return
              var p = crow.mapToItem(view.host.slideItem, Style.space(6), 0)
              view.host.openTabMenu(crow.modelData.id, p.x, view.host.panelHeight - p.y - crow.height / 2, true)
              view.host.menuCursor = 1
              view.host.openSub()
            }
          }
        }

        Text {
          visible: crow.isNew
          anchors.left: parent.left
          anchors.leftMargin: Style.space(12)
          anchors.verticalCenter: parent.verticalCenter
          text: "+  New category"
          color: view.textColor
          font.family: view.host.fontFamily
          font.pixelSize: Style.font.title
          textFormat: Text.PlainText
        }

        Text {
          id: cname
          visible: !crow.isNew
          anchors.left: parent.left
          anchors.leftMargin: Style.space(36)
          anchors.right: ccount.left
          anchors.rightMargin: Style.space(10)
          anchors.verticalCenter: parent.verticalCenter
          text: crow.isNew ? "" : crow.modelData.name
          elide: Text.ElideRight
          color: view.textColor
          font.family: view.host.fontFamily
          font.pixelSize: Style.font.title
          textFormat: Text.PlainText
        }

        Text {
          id: ccount
          visible: !crow.isNew
          anchors.right: cbtns.left
          anchors.rightMargin: Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
          readonly property int n: crow.isNew ? 0 : crow.modelData.clips.length
          text: n + (n === 1 ? " clip" : " clips")
          color: view.textColor
          opacity: 0.5
          font.family: view.host.fontFamily
          font.pixelSize: Style.font.caption
          textFormat: Text.PlainText
        }

        // Row actions, on the focused row only.
        Row {
          id: cbtns
          visible: !crow.isNew
          opacity: crow.showActions ? 1 : 0
          enabled: crow.showActions
          anchors.right: parent.right
          anchors.rightMargin: Style.space(6)
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(2)

          Repeater {
            model: [
              { glyph: "\u{f03eb}", act: "rename" },
              { glyph: "\u{f0143}", act: "up" },
              { glyph: "\u{f0140}", act: "down" },
              { glyph: "\u{f01b4}", act: "delete" }
            ]
            delegate: Rectangle {
              id: btn
              required property var modelData
              readonly property bool possible: modelData.act === "up" ? crow.index > 0
                : (modelData.act === "down" ? crow.index < view.cats.length - 1 : true)
              width: Style.space(26)
              height: Style.space(26)
              radius: width / 2
              color: btnMouse.containsMouse ? Util.alpha(view.textColor, 0.12) : "transparent"
              opacity: possible ? 0.7 : 0
              enabled: possible

              Text {
                anchors.centerIn: parent
                text: btn.modelData.glyph
                color: (btnMouse.containsMouse && btn.modelData.act === "delete") ? Commons.Color.urgent : view.textColor
                font.family: view.host.fontFamily
                font.pixelSize: Style.font.icon
                textFormat: Text.PlainText
              }
              MouseArea {
                id: btnMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  var id = crow.modelData.id
                  if (btn.modelData.act === "rename") view.host.askName("rename", id, crow.modelData.name)
                  else if (btn.modelData.act === "up") view.host.moveCategory(id, -1)
                  else if (btn.modelData.act === "down") view.host.moveCategory(id, 1)
                  else view.host.askDeleteCategory(id)
                }
              }
            }
          }
        }
      }

      WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onWheel: function(event) {
          gate.reset()
          catList.contentY = Math.max(0, Math.min(Math.max(0, catList.contentHeight - catList.height), catList.contentY - event.angleDelta.y * 0.6))
        }
      }
    }

    Column {
      anchors.left: catList.right
      anchors.leftMargin: Style.space(32)
      anchors.top: parent.top
      anchors.right: parent.right
      spacing: Style.space(4)

      Text {
        width: parent.width
        elide: Text.ElideRight
        text: view.cats.length + " of " + Categories.maxCategories + " categories"
        color: view.textColor
        opacity: 0.6
        font.family: view.host.fontFamily
        font.pixelSize: Style.font.body
        textFormat: Text.PlainText
      }
      Text {
        visible: view.cats.length === 0
        width: parent.width
        elide: Text.ElideRight
        text: "No categories yet."
        color: view.textColor
        opacity: 0.6
        font.family: view.host.fontFamily
        font.pixelSize: Style.font.caption
        textFormat: Text.PlainText
      }
      Item { width: 1; height: Style.space(6) }

      // Keys in one column, what they do in the next, so both line up.
      Row {
        spacing: Style.space(14)

        Column {
          spacing: Style.space(2)
          Repeater {
            model: ["↑ ↓", "Enter", "F2", "Shift+↑ ↓", "Delete"]
            delegate: Item {
              required property string modelData
              width: keyText.implicitWidth
              height: keyText.implicitHeight
              Text {
                id: keyText
                text: parent.modelData
                color: view.textColor
                opacity: 0.6
                font.family: view.host.fontFamily
                font.pixelSize: Style.font.caption
                textFormat: Text.PlainText
              }
            }
          }
        }

        Column {
          spacing: Style.space(2)
          Repeater {
            model: ["select", "options", "rename", "move", "delete"]
            delegate: Item {
              required property string modelData
              width: actText.implicitWidth
              height: actText.implicitHeight
              Text {
                id: actText
                text: parent.modelData
                color: view.textColor
                opacity: 0.45
                font.family: view.host.fontFamily
                font.pixelSize: Style.font.caption
                textFormat: Text.PlainText
              }
            }
          }
        }
      }
    }
  }

  // ------------------------------------------------------------ Panel
  component Pill: Rectangle {
    id: pill
    property string label: ""
    property bool active: false
    signal clicked()
    height: Style.space(28)
    width: plabel.implicitWidth + Style.space(24)
    radius: height / 2
    color: active ? Util.alpha(view.textColor, 0.15) : (pmouse.containsMouse ? Util.alpha(view.textColor, 0.08) : "transparent")
    border.width: active ? 1 : 0
    border.color: Util.alpha(view.textColor, 0.14)
    Text {
      id: plabel
      anchors.centerIn: parent
      text: pill.label
      color: view.textColor
      opacity: pill.active ? 1 : 0.62
      font.family: view.host.fontFamily
      font.pixelSize: Style.font.body
      font.bold: pill.active
      textFormat: Text.PlainText
    }
    MouseArea {
      id: pmouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: pill.clicked()
    }
  }

  // One settings row: label on the left, control and help on the right.
  component PanelRow: Item {
    id: prow
    property int rowIndex: 0
    property string label: ""
    property string help: ""
    default property alias control: slot.data
    readonly property bool focused: view.section === "panel" && view.panelCursor === rowIndex
    width: Math.min(view.width, Style.space(760))
    height: Math.max(Style.space(28), slot.childrenRect.height) + helpText.implicitHeight + Style.space(24)

    Rectangle {
      anchors.fill: parent
      radius: view.host.cardRadius
      color: prow.focused ? Util.alpha(view.textColor, 0.07) : "transparent"
      border.width: prow.focused ? 1 : 0
      border.color: Util.alpha(view.host.accent, 0.85)
    }
    MouseArea {
      id: prowMouse
      anchors.fill: parent
      hoverEnabled: true
      onPositionChanged: function(mouse) { if (gate.moved(prowMouse, mouse)) view.panelCursor = prow.rowIndex }
      onPressed: function(mouse) { view.panelCursor = prow.rowIndex; mouse.accepted = false }
    }
    Text {
      x: Style.space(14)
      y: slot.y + (Style.space(28) - implicitHeight) / 2
      width: Style.space(136)
      text: prow.label
      elide: Text.ElideRight
      color: view.textColor
      font.family: view.host.fontFamily
      font.pixelSize: Style.font.title
      textFormat: Text.PlainText
    }
    Item {
      id: slot
      x: Style.space(164)
      y: Style.space(10)
      width: parent.width - x - Style.space(14)
      height: Math.max(Style.space(28), childrenRect.height)
    }
    Text {
      id: helpText
      x: Style.space(164)
      y: slot.y + slot.height + Style.space(6)
      width: Math.min(parent.width - x - Style.space(14), Style.space(520))
      text: prow.help
      wrapMode: Text.WordWrap
      color: view.textColor
      opacity: 0.5
      font.family: view.host.fontFamily
      font.pixelSize: Style.font.caption
      textFormat: Text.PlainText
    }
  }

  Flickable {
    id: panelSection
    anchors.fill: parent
    visible: view.section === "panel"
    contentWidth: width
    contentHeight: panelColumn.height
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    interactive: contentHeight > height

    Column {
      id: panelColumn
      y: Math.max(0, (panelSection.height - height) / 2)
      spacing: Style.space(2)

      // Full strength even when the controls below are dimmed.
      Text {
        visible: !view.setOk
        text: "Settings can't be saved: ~/.config/omarchy/shell.json could not be read."
        color: Commons.Color.urgent
        font.family: view.host.fontFamily
        font.pixelSize: Style.font.bodySmall
        textFormat: Text.PlainText
      }

      Column {
        id: panelRows
        spacing: Style.space(2)
        opacity: view.setOk ? 1 : 0.4

      PanelRow {
        id: sizeRow
        rowIndex: 0
        label: "Size"
        help: "Height of the strip and width of the cards."
        Row {
          spacing: Style.space(6)
          Repeater {
            model: [{ id: "compact", name: "Compact" }, { id: "standard", name: "Standard" }, { id: "large", name: "Large" }]
            delegate: Pill {
              required property var modelData
              label: modelData.name
              active: view.host.settings.size === modelData.id
              onClicked: { view.panelCursor = 0; if (view.setOk) view.host.settingsApi.set("size", modelData.id) }
            }
          }
        }
      }

      PanelRow {
        id: openOnRow
        rowIndex: 1
        label: "Open on"
        help: "The tab the strip shows when it opens."
        Rectangle {
          id: openOnPill
          readonly property var cat: {
            var id = view.host.settings.openOn
            for (var i = 0; i < view.cats.length; i++) if (view.cats[i].id === id) return view.cats[i]
            return null
          }
          readonly property string text: view.host.settings.openOn === "last" ? "Last tab used" : (cat ? cat.name : "History")
          height: Style.space(28)
          width: Math.min(Style.space(300), oodot.width + ootext.implicitWidth + oochev.implicitWidth + Style.space(46))
          radius: height / 2
          color: oomouse.containsMouse ? Util.alpha(view.textColor, 0.15) : Util.alpha(view.textColor, 0.10)
          border.width: 1
          border.color: Util.alpha(view.textColor, 0.14)

          Rectangle {
            id: oodot
            visible: !!openOnPill.cat
            anchors.left: parent.left
            anchors.leftMargin: Style.space(12)
            anchors.verticalCenter: parent.verticalCenter
            width: visible ? Style.space(9) : 0
            height: Style.space(9)
            radius: height / 2
            color: openOnPill.cat ? view.host.catColor(openOnPill.cat) : "transparent"
          }
          Text {
            id: ootext
            anchors.left: oodot.right
            anchors.leftMargin: oodot.visible ? Style.space(7) : Style.space(12)
            anchors.right: oochev.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            text: openOnPill.text
            elide: Text.ElideRight
            color: view.textColor
            font.family: view.host.fontFamily
            font.pixelSize: Style.font.body
            font.bold: true
            textFormat: Text.PlainText
          }
          Text {
            id: oochev
            anchors.right: parent.right
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            text: "\u{f0140}"
            color: view.textColor
            opacity: 0.6
            font.family: view.host.fontFamily
            font.pixelSize: Style.font.icon
            textFormat: Text.PlainText
          }
          MouseArea {
            id: oomouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: { view.panelCursor = 1; view.openOpenOn() }
          }
        }
      }

      PanelRow {
        id: cardsRow
        rowIndex: 2
        label: "Cards shown"
        help: "How many cards a tab lists, newest first. Search covers everything. Omarchy keeps its last 500 copies; OmaPegui doesn't change that."
        Row {
          spacing: Style.space(6)
          Repeater {
            model: Settings.cardLimits
            delegate: Pill {
              required property int modelData
              label: String(modelData)
              active: view.host.settings.cardLimit === modelData
              onClicked: { view.panelCursor = 2; if (view.setOk) view.host.settingsApi.set("cardLimit", modelData) }
            }
          }
        }
      }
      }
    }
  }

  // ------------------------------------------------------------ About
  AboutView {
    id: aboutView
    anchors.fill: parent
    visible: view.section === "about"
    host: view.host
    cursor: view.linkCursor
    gate: gate
    onHoveredIndex: function(i) { view.linkCursor = i }
    onActivated: function(url) { view.host.openLinkTarget({ entryType: "text", kind: "link", text: url }) }
  }
}
