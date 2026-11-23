import QtQuick
import QtQuick.Shapes
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Classify.js" as Classify

// About: the mark, the name, who made it, and three links, laid out as one group
// in the middle of the strip. Static: nothing moves. The parent owns the cursor;
// this view only reports which link the pointer is over.
Item {
  id: about

  property var host: null
  property int cursor: 0
  property var gate: null
  signal hoveredIndex(int index)
  signal activated(string url)

  readonly property var manifest: host && host.manifest ? host.manifest : ({})
  readonly property string versionText: manifest.version ? String(manifest.version) : "0.2.0"
  readonly property string licenseText: manifest.license ? String(manifest.license) : "MIT"
  readonly property string nameText: manifest.name ? String(manifest.name) : "OmaPegui"
  readonly property var links: [
    { glyph: "\u{f02a4}", label: "GitHub", sub: "rickeyfaneite/omapegui", url: manifest.homepage ? String(manifest.homepage) : "https://github.com/rickeyfaneite/omapegui" },
    { glyph: "\u{f0a66}", label: "Marketplace", sub: "plugins.omarchy.org", url: "https://plugins.omarchy.org/plugin.html?id=io.github.rickeyfaneite.omapegui" },
    { glyph: "\u{f0337}", label: "RHQ", sub: "ricardohq.com", url: "https://ricardohq.com" }
  ]

  readonly property int logoSide: Math.min(Style.space(120), height - Style.space(40))
  readonly property bool light: host ? Classify.luminance(host.panelColor.r, host.panelColor.g, host.panelColor.b) > 0.5 : false
  readonly property bool showDescription: width >= Style.space(900)
  readonly property bool showSecondary: width >= Style.space(700)
  readonly property color ink: host ? host.textColor : "white"
  readonly property string family: host ? host.fontFamily : "sans"

  function activate(index) {
    if (index >= 0 && index < links.length) about.activated(links[index].url)
  }

  // The group is centred in the strip, at most about 1100 wide.
  Row {
    id: group
    anchors.centerIn: parent
    spacing: 0

    // The mark, with the soft glow behind it in the brand cobalt (the only light effect).
    Item {
      id: logoBox
      width: about.logoSide
      height: about.logoSide
      anchors.verticalCenter: parent.verticalCenter

      Shape {
        id: glow
        readonly property real r: about.logoSide * 1.6
        x: logoBox.width / 2 - r
        y: logoBox.height / 2 - r
        width: r * 2
        height: r * 2
        ShapePath {
          strokeColor: "transparent"
          strokeWidth: 0
          startX: 0
          startY: 0
          fillGradient: RadialGradient {
            centerX: glow.r
            centerY: glow.r
            centerRadius: glow.r
            focalX: glow.r
            focalY: glow.r
            GradientStop { position: 0.0; color: Qt.rgba(25 / 255, 91 / 255, 176 / 255, about.light ? 0.07 : 0.14) }
            GradientStop { position: 1.0; color: Qt.rgba(25 / 255, 91 / 255, 176 / 255, 0) }
          }
          PathLine { x: glow.width; y: 0 }
          PathLine { x: glow.width; y: glow.height }
          PathLine { x: 0; y: glow.height }
          PathLine { x: 0; y: 0 }
        }
      }

      Image {
        anchors.fill: parent
        // Paper keycap on dark themes, ink keycap on light ones; never recoloured or masked.
        source: Qt.resolvedUrl(about.light ? "assets/rhq-keycap-ink.png" : "assets/rhq-keycap-paper.png")
        fillMode: Image.PreserveAspectFit
        sourceSize: Qt.size(about.logoSide * Screen.devicePixelRatio, about.logoSide * Screen.devicePixelRatio)
        smooth: true
        mipmap: true
        asynchronous: false
      }
    }

    Item { width: Style.space(28); height: 1 }

    Column {
      id: texts
      anchors.verticalCenter: parent.verticalCenter

      Text {
        text: about.nameText
        color: about.ink
        font.family: about.family
        font.pixelSize: Style.font.displayLarge
        font.bold: true
        textFormat: Text.PlainText
      }
      Text {
        topPadding: Style.space(4)
        text: "Version " + about.versionText + " · " + about.licenseText + " License"
        color: about.ink
        opacity: 0.6
        font.family: about.host ? about.host.monoFamily : "monospace"
        font.pixelSize: Style.font.body
        textFormat: Text.PlainText
      }
      Text {
        visible: about.showDescription
        topPadding: Style.space(12)
        text: "Clipboard history for the Omarchy shell."
        color: about.ink
        opacity: 0.85
        font.family: about.family
        font.pixelSize: Style.font.title
        textFormat: Text.PlainText
      }
      Text {
        topPadding: Style.space(4)
        text: "Made by Ricardo Faneite at RHQ, Miami."
        color: about.ink
        opacity: 0.6
        font.family: about.family
        font.pixelSize: Style.font.body
        textFormat: Text.PlainText
      }
    }

    Item { width: Style.space(40); height: 1 }

    Rectangle {
      width: 1
      height: linksColumn.height
      anchors.verticalCenter: parent.verticalCenter
      color: Util.alpha(about.ink, 0.10)
    }

    Item { width: Style.space(24); height: 1 }

    Column {
      id: linksColumn
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(2)

      Repeater {
        model: about.links

        delegate: Rectangle {
          id: linkRow
          required property int index
          required property var modelData
          readonly property bool focused: about.cursor === index
          width: Style.space(380)
          height: Style.space(40)
          radius: about.host ? about.host.cardRadius : 8
          color: focused ? Util.alpha(about.ink, 0.07) : "transparent"
          border.width: focused ? 1 : 0
          border.color: about.host ? Util.alpha(about.host.accent, 0.85) : "transparent"

          Text {
            id: glyph
            anchors.left: parent.left
            anchors.leftMargin: Style.space(12)
            anchors.verticalCenter: parent.verticalCenter
            text: linkRow.modelData.glyph
            color: about.ink
            opacity: 0.75
            font.family: about.family
            font.pixelSize: Style.font.icon
            textFormat: Text.PlainText
          }
          Text {
            id: label
            x: Style.space(40)
            width: Style.space(110)
            anchors.verticalCenter: parent.verticalCenter
            text: linkRow.modelData.label
            elide: Text.ElideRight
            color: about.ink
            font.family: about.family
            font.pixelSize: Style.font.title
            font.bold: true
            textFormat: Text.PlainText
          }
          Text {
            visible: about.showSecondary
            x: label.x + label.width + Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            text: linkRow.modelData.sub
            color: about.ink
            opacity: 0.55
            font.family: about.family
            font.pixelSize: Style.font.body
            textFormat: Text.PlainText
          }
          Text {
            anchors.right: parent.right
            anchors.rightMargin: Style.space(12)
            anchors.verticalCenter: parent.verticalCenter
            text: "\u{f03cc}"
            color: about.ink
            opacity: 0.45
            font.family: about.family
            font.pixelSize: Style.font.icon
            textFormat: Text.PlainText
          }

          MouseArea {
            id: linkMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onPositionChanged: function(mouse) { if (about.gate.moved(linkMouse, mouse)) about.hoveredIndex(linkRow.index) }
            onClicked: { about.hoveredIndex(linkRow.index); about.activate(linkRow.index) }
          }
        }
      }
    }
  }
}
