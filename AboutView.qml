import QtQuick
import QtQuick.Shapes
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Classify.js" as Classify

// About: the mark, the name, who made it, and three links. Static: nothing moves.
Item {
  id: about

  property var host: null
  property int cursor: 0
  property var gate: null
  signal activated(string url)

  readonly property var manifest: host && host.manifest ? host.manifest : ({})
  readonly property string versionText: manifest.version ? String(manifest.version) : "0.2.0"
  readonly property string licenseText: manifest.license ? String(manifest.license) : "MIT"
  readonly property string nameText: manifest.name ? String(manifest.name) : "OmaPegui"
  readonly property var links: [
    { glyph: "\u{f02a4}", label: "GitHub", sub: "rickeyfaneite/omapegui", url: manifest.homepage ? String(manifest.homepage) : "https://github.com/rickeyfaneite/omapegui" },
    { glyph: "\u{f03cc}", label: "Marketplace", sub: "omarchyplugins.com", url: "https://omarchyplugins.com/plugin.html?id=io.github.rickeyfaneite.omapegui" },
    { glyph: "\u{f0337}", label: "RHQ", sub: "ricardohq.com", url: "https://ricardohq.com" }
  ]

  readonly property int logoSide: Math.min(Style.space(120), height - Style.space(40))
  readonly property bool light: host ? Classify.luminance(host.panelColor.r, host.panelColor.g, host.panelColor.b) > 0.5 : false
  readonly property bool showDescription: width >= Style.space(900)
  readonly property bool showSecondary: width >= Style.space(700)
  readonly property int linkWidth: Math.max(Style.space(300), linksColumn.implicitWidth)

  function activate(index) {
    if (index >= 0 && index < links.length) about.activated(links[index].url)
  }

  // The site's warm glow behind the mark; the only light effect.
  Shape {
    id: glow
    readonly property real r: about.logoSide * 1.6
    x: logo.x + logo.width / 2 - r
    y: logo.y + logo.height / 2 - r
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
        GradientStop { position: 0.0; color: Qt.rgba(210 / 255, 86 / 255, 47 / 255, about.light ? 0.06 : 0.10) }
        GradientStop { position: 1.0; color: Qt.rgba(210 / 255, 86 / 255, 47 / 255, 0) }
      }
      PathLine { x: glow.width; y: 0 }
      PathLine { x: glow.width; y: glow.height }
      PathLine { x: 0; y: glow.height }
      PathLine { x: 0; y: 0 }
    }
  }

  Image {
    id: logo
    x: Style.space(24)
    anchors.verticalCenter: parent.verticalCenter
    width: about.logoSide
    height: about.logoSide
    source: Qt.resolvedUrl("assets/rhq-logo.png")
    fillMode: Image.PreserveAspectFit
    sourceSize: Qt.size(about.logoSide * Screen.devicePixelRatio, about.logoSide * Screen.devicePixelRatio)
    smooth: true
    mipmap: true
    asynchronous: false
  }

  Column {
    id: texts
    anchors.left: logo.right
    anchors.leftMargin: Style.space(28)
    anchors.verticalCenter: parent.verticalCenter
    width: Math.max(0, linksColumn.x - Style.space(28) * 2 - x - 1)

    Text {
      width: parent.width
      text: about.nameText
      elide: Text.ElideRight
      color: about.host ? about.host.textColor : "white"
      font.family: about.host ? about.host.fontFamily : "sans"
      font.pixelSize: Style.font.displayLarge
      font.bold: true
      textFormat: Text.PlainText
    }
    Text {
      topPadding: Style.space(4)
      width: parent.width
      text: "Version " + about.versionText + " · " + about.licenseText + " License"
      elide: Text.ElideRight
      color: about.host ? about.host.textColor : "white"
      opacity: 0.6
      font.family: about.host ? about.host.monoFamily : "monospace"
      font.pixelSize: Style.font.body
      textFormat: Text.PlainText
    }
    Text {
      visible: about.showDescription
      topPadding: Style.space(12)
      width: parent.width
      text: "Clipboard history for the Omarchy shell."
      elide: Text.ElideRight
      color: about.host ? about.host.textColor : "white"
      opacity: 0.85
      font.family: about.host ? about.host.fontFamily : "sans"
      font.pixelSize: Style.font.title
      textFormat: Text.PlainText
    }
    Text {
      topPadding: Style.space(4)
      width: parent.width
      text: "Made by Ricardo Faneite at RHQ, Miami."
      elide: Text.ElideRight
      color: about.host ? about.host.textColor : "white"
      opacity: 0.6
      font.family: about.host ? about.host.fontFamily : "sans"
      font.pixelSize: Style.font.body
      textFormat: Text.PlainText
    }
  }

  Rectangle {
    id: hairline
    anchors.right: linksColumn.left
    anchors.rightMargin: Style.space(28)
    anchors.verticalCenter: parent.verticalCenter
    width: 1
    height: linksColumn.height
    color: about.host ? Util.alpha(about.host.textColor, 0.10) : "transparent"
  }

  Column {
    id: linksColumn
    anchors.right: parent.right
    anchors.rightMargin: Style.space(24)
    anchors.verticalCenter: parent.verticalCenter
    spacing: Style.space(2)
    width: about.linkWidth

    Repeater {
      model: about.links

      delegate: Rectangle {
        id: linkRow
        required property int index
        required property var modelData
        readonly property bool focused: about.cursor === index
        width: linksColumn.width
        height: Style.space(40)
        radius: about.host ? about.host.cardRadius : 8
        color: focused ? Util.alpha(about.host.textColor, 0.07) : "transparent"
        border.width: focused ? 1 : 0
        border.color: about.host ? Util.alpha(about.host.accent, 0.85) : "transparent"

        Text {
          id: glyph
          anchors.left: parent.left
          anchors.leftMargin: Style.space(12)
          anchors.verticalCenter: parent.verticalCenter
          text: linkRow.modelData.glyph
          color: about.host.textColor
          opacity: 0.75
          font.family: about.host.fontFamily
          font.pixelSize: Style.font.icon
          textFormat: Text.PlainText
        }
        Text {
          id: label
          anchors.left: glyph.right
          anchors.leftMargin: Style.space(12)
          anchors.verticalCenter: parent.verticalCenter
          text: linkRow.modelData.label
          color: about.host.textColor
          font.family: about.host.fontFamily
          font.pixelSize: Style.font.title
          font.bold: true
          textFormat: Text.PlainText
        }
        Text {
          visible: about.showSecondary
          anchors.left: label.right
          anchors.leftMargin: Style.space(10)
          anchors.verticalCenter: parent.verticalCenter
          text: linkRow.modelData.sub
          color: about.host.textColor
          opacity: 0.55
          font.family: about.host.fontFamily
          font.pixelSize: Style.font.body
          textFormat: Text.PlainText
        }
        Text {
          anchors.right: parent.right
          anchors.rightMargin: Style.space(12)
          anchors.verticalCenter: parent.verticalCenter
          text: "\u{f03cc}"
          color: about.host.textColor
          opacity: 0.45
          font.family: about.host.fontFamily
          font.pixelSize: Style.font.icon
          textFormat: Text.PlainText
        }

        MouseArea {
          id: linkMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onPositionChanged: function(mouse) { if (about.gate.moved(linkMouse, mouse)) about.cursor = linkRow.index }
          onClicked: { about.cursor = linkRow.index; about.activate(linkRow.index) }
        }
      }
    }
  }
}
