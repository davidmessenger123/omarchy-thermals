import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Thermals — live GPU and CPU temperatures for the Omarchy bar.
//
// A thin surface: all live state comes from the shared davidjm.thermals
// service (bar.shell.serviceFor), which owns the one long-lived `thermon.py`
// process and the state file it writes. One widget lives on each monitor's
// bar. Left click opens a popup card with GPU/CPU utilization, VRAM and RAM;
// middle click re-reads now.
BarWidget {
  id: root

  moduleName: "davidjm.thermals"

  readonly property var svc: bar && bar.shell
    ? bar.shell.serviceFor("davidjm.thermals") : null
  readonly property var state: root.svc ? (root.svc.state || {}) : ({})

  property string hotTemp: String(root.effective("hotTemp", "90"))

  readonly property color foreground: bar ? bar.barForeground : Commons.Color.foreground
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property bool gpuPresent: root.gpus.length > 0
  readonly property bool cpuPresent: !!(root.state && root.state.cpu) && root.state.cpu.present === true
  readonly property bool ramPresent: !!(root.state && root.state.ram) && root.state.ram.present === true

  readonly property var gpus: Array.isArray(root.state.gpus) ? root.state.gpus : []
  readonly property var gpu: root.gpus.length > 0 ? root.gpus[0] : null
  readonly property var cpu: root.state && root.state.cpu ? root.state.cpu : null
  readonly property var ram: root.state && root.state.ram ? root.state.ram : null

  readonly property int gpuTemperature: root.gpu && root.gpu.temp !== null && root.gpu.temp !== undefined ? root.gpu.temp : -1
  readonly property int cpuTemperature: root.cpu && root.cpu.temp !== null && root.cpu.temp !== undefined ? root.cpu.temp : -1
  readonly property bool anyTemp: root.gpuTemperature >= 0 || root.cpuTemperature >= 0
  readonly property bool urgent: root.anyTemp && (
    (root.gpuTemperature >= 0 && root.gpuTemperature >= Number(root.hotTemp)) ||
    (root.cpuTemperature >= 0 && root.cpuTemperature >= Number(root.hotTemp)) ||
    (root.gpus[0] !== undefined && root.gpus[0].temp !== null && root.gpus[0].temp !== undefined && root.gpus[0].temp >= Number(root.hotTemp)) ||
    (root.gpus.length > 1 && root.gpus[1].temp !== null && root.gpus[1].temp !== undefined && root.gpus[1].temp >= Number(root.hotTemp)))

  property bool popupOpen: false
  // ---------------------------------------------------------------- helpers

  function selfEntry() {
    var lc = root.bar ? root.bar.layoutConfig : null
    if (!lc) return null
    for (var regionIndex = 0; regionIndex < 3; regionIndex++) {
      var region = ["left", "center", "right"][regionIndex]
      var list = lc[region]
      if (!list) continue
      for (var i = 0; i < list.length; i++) {
        if (list[i] && (list[i].id || "") === "davidjm.thermals") return list[i]
      }
    }
    return null
  }

  function effective(name, fallback) {
    var v = root.setting(name, undefined)
    if (v !== undefined && v !== null) return v
    var entry = root.selfEntry()
    var e = entry ? entry[name] : undefined
    return (e === undefined || e === null) ? fallback : e
  }

  function tempC(value) {
    if (value === null || value === undefined) return "—"
    var n = Number(value)
    if (!isFinite(n)) return "—"
    return Math.round(n) + "°C"
  }

  function gpuLabel(gpu) {
    if (!gpu) return "GPU"
    if (gpu.kind === "intel") return "iGPU"
    return "GPU"
  }

  function gpuTextList() {
    var temps = []
    for (var i = 0; i < root.gpus.length; i++) {
      var temp = root.gpus[i].temp
      temps.push(temp !== null && temp !== undefined ? root.tempC(temp) : "—")
    }
    return temps
  }

  function gpuSensors(gpu) {
    if (!gpu || !gpu.sensors) return []
    return gpu.sensors
  }

  function vramFraction(gpu) {
    if (!gpu || gpu.vramTotalG === null || gpu.vramTotalG === undefined) return 0
    if (gpu.vramUsedG === null || gpu.vramUsedG === undefined) return 0
    return Math.max(0, Math.min(1, gpu.vramUsedG / gpu.vramTotalG))
  }

  function pct(value) {
    if (value === null || value === undefined) return "—"
    var n = Number(value)
    if (!isFinite(n)) return "—"
    return Math.round(n) + "%"
  }

  function barText() {
    var gpuText = root.gpuPresent ? root.gpuTextList().join("/") : "—"
    var cpuText = root.cpuTemperature >= 0 ? root.tempC(root.cpuTemperature) : "—"
    return "\uEFC5 " + gpuText + "  ·  \uF2DB " + cpuText
  }

  function tooltipText() {
    var parts = []
    for (var i = 0; i < root.gpus.length; i++) {
      var gpu = root.gpus[i]
      var bits = root.gpuLabel(gpu)
      if (gpu.temp !== null && gpu.temp !== undefined) bits += " " + root.tempC(gpu.temp)
      if (gpu.util !== null && gpu.util !== undefined) bits += " · util " + root.pct(gpu.util)
      if (gpu.vramUsedG !== null && gpu.vramTotalG)
        bits += " · VRAM " + gpu.vramUsedG.toFixed(1) + "/" + gpu.vramTotalG.toFixed(1) + " GB"
      parts.push(bits)
    }
    if (root.cpuPresent) {
      var cpuBits = "CPU"
      if (root.cpuTemperature >= 0) cpuBits += " " + root.tempC(root.cpuTemperature)
      if (root.cpu && root.cpu.util !== null && root.cpu.util !== undefined)
        cpuBits += " · util " + root.pct(root.cpu.util)
      parts.push(cpuBits)
    }
    if (root.ramPresent)
      parts.push("RAM " + root.ram.usedG.toFixed(1) + "/" + root.ram.totalG.toFixed(1) + " GB")
    if (parts.length === 0) return "Thermals — not detected"
    return parts.join("  ·  ") + " — left card · middle refresh"
  }

  function cpuSensors() {
    if (!root.cpu || !root.cpu.sensors) return []
    return root.cpu.sensors
  }

  function ramFraction() {
    if (!root.ram || root.ram.totalG === null || root.ram.totalG === undefined) return 0
    if (root.ram.usedG === null || root.ram.usedG === undefined) return 0
    return Math.max(0, Math.min(1, root.ram.usedG / root.ram.totalG))
  }

  function refreshState() {
    if (root.svc) root.svc.refresh()
  }

  function togglePopup() {
    root.popupOpen = !root.popupOpen
  }

  function close() { root.popupOpen = false }

  // ---------------------------------------------------------------- bar

  implicitWidth: thermalButton.implicitWidth
  implicitHeight: thermalButton.implicitHeight

  WidgetButton {
    id: thermalButton
    bar: root.bar
    text: root.barText()
    tooltipText: root.tooltipText()
    active: root.urgent
    activeColor: Commons.Color.urgent
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.MiddleButton) root.refreshState()
      else root.togglePopup()
    }
  }

  // ---------------------------------------------------------------- popup card

  PopupCard {
    id: card
    anchorItem: thermalButton
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: card.fittedContentWidth(Style.space(340))
    contentHeight: card.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      anchors.fill: parent
      spacing: Style.space(10)

      // header
      Row {
        width: parent.width
        height: Style.space(20)
        spacing: Style.space(8)

        Text {
          textFormat: Text.PlainText
          text: "THERMALS"
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
          font.letterSpacing: 2
        }
        Item { Layout.fillWidth: true }
        Text {
          textFormat: Text.PlainText
          text: root.urgent ? "HOT" : "OK"
          color: root.urgent ? Commons.Color.urgent : Commons.Color.accent
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
        }
      }

      // GPU blocks — one card per detected GPU (dedicated first, then integrated)
      Repeater {
        id: gpuRows
        model: root.gpus

        Column {
          id: gpuBlock
          width: parent.width
          spacing: Style.space(6)
          required property var modelData
          required property int index

          Row {
            width: parent.width
            spacing: Style.space(8)

            Text {
              textFormat: Text.PlainText
              text: "\uEFC5"
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
            }
            Text {
              textFormat: Text.PlainText
              text: root.gpuLabel(gpuBlock.modelData)
              color: Qt.darker(root.foreground, 1.15)
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
            }
            Item { width: Style.space(14) }
            Text {
              textFormat: Text.PlainText
              text: gpuBlock.modelData.temp !== null && gpuBlock.modelData.temp !== undefined ? root.tempC(gpuBlock.modelData.temp) : "—"
              color: gpuBlock.modelData.temp !== null && gpuBlock.modelData.temp !== undefined ? Commons.Color.accent : Qt.darker(root.foreground, 1.4)
              font.family: root.fontFamily
              font.pixelSize: Style.font.heading
              font.bold: true
            }
            Text {
              textFormat: Text.PlainText
              text: gpuBlock.modelData.tempLabel ? gpuBlock.modelData.tempLabel : ""
              color: Qt.darker(root.foreground, 1.4)
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              visible: text !== ""
            }
          }

          Text {
            visible: gpuBlock.modelData.name && gpuBlock.modelData.name !== ""
            width: parent.width
            elide: Text.ElideRight
            text: gpuBlock.modelData.name
            color: Qt.darker(root.foreground, 1.25)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          Row {
            visible: gpuBlock.modelData.util !== null && gpuBlock.modelData.util !== undefined
            width: parent.width
            spacing: Style.space(8)

            Text {
              textFormat: Text.PlainText
              text: "UTIL"
              color: Qt.darker(root.foreground, 1.15)
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              width: Style.space(46)
            }
            Rectangle {
              width: parent.width - Style.space(46) - Style.space(56) - Style.space(12)
              height: Style.space(8)
              radius: 4
              color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12)

              Rectangle {
                readonly property real frac: gpuBlock.modelData.util !== null && gpuBlock.modelData.util !== undefined ? Math.max(0, Math.min(1, gpuBlock.modelData.util / 100)) : 0
                width: Math.round(parent.width * frac)
                height: parent.height
                radius: 4
                color: frac > 0.9 ? Commons.Color.urgent : Commons.Color.accent
              }
            }
            Text {
              textFormat: Text.PlainText
              text: root.pct(gpuBlock.modelData.util)
              color: Commons.Color.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              width: Style.space(50)
            }
          }

          Row {
            visible: gpuBlock.modelData.vramTotalG !== null && gpuBlock.modelData.vramTotalG !== undefined
            width: parent.width
            spacing: Style.space(8)

            Text {
              textFormat: Text.PlainText
              text: "VRAM"
              color: Qt.darker(root.foreground, 1.15)
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              width: Style.space(46)
            }
            Rectangle {
              width: parent.width - Style.space(46) - Style.space(80) - Style.space(12)
              height: Style.space(8)
              radius: 4
              color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12)

              Rectangle {
                readonly property real frac: root.vramFraction(gpuBlock.modelData)
                width: Math.round(parent.width * frac)
                height: parent.height
                radius: 4
                color: frac > 0.85 ? Commons.Color.urgent : Commons.Color.accent
              }
            }
            Text {
              textFormat: Text.PlainText
              text: gpuBlock.modelData.vramUsedG !== null && gpuBlock.modelData.vramTotalG ? gpuBlock.modelData.vramUsedG.toFixed(1) + " / " + gpuBlock.modelData.vramTotalG.toFixed(1) + " G" : "—"
              color: Qt.darker(root.foreground, 1.4)
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              width: Style.space(80)
            }
          }

          Repeater {
            model: root.gpuSensors(gpuBlock.modelData)

            Rectangle {
              required property var modelData
              implicitWidth: chipText.implicitWidth + Style.space(12)
              implicitHeight: Style.space(22)
              radius: Style.cornerRadius
              color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.07)
              border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.22)
              border.width: 1

              Text {
                id: chipText
                textFormat: Text.PlainText
                anchors.centerIn: parent
                text: modelData.label + " " + Math.round(modelData.value) + "°C"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }
          }

          Rectangle {
            visible: gpuBlock.index < root.gpus.length - 1
            height: 1
            color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.18)
          }

          Item {
            visible: gpuBlock.index < root.gpus.length - 1
            height: Style.space(10)
          }
        }
      }

      Rectangle {
        height: 1
        visible: root.gpus.length > 0
        color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.18)
      }

      // CPU block
      Column {
        width: parent.width
        spacing: Style.space(6)

        Row {
          width: parent.width
          spacing: Style.space(8)

          Text {
            textFormat: Text.PlainText
            text: "\uF2DB"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }
          Text {
            textFormat: Text.PlainText
            text: "CPU"
            color: Qt.darker(root.foreground, 1.15)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }
          Item { width: Style.space(14) }
          Text {
            textFormat: Text.PlainText
            text: root.cpuTemperature >= 0 ? root.tempC(root.cpuTemperature) : "—"
            color: root.cpuTemperature >= 0 ? Commons.Color.accent : Qt.darker(root.foreground, 1.4)
            font.family: root.fontFamily
            font.pixelSize: Style.font.heading
            font.bold: true
          }
          Text {
            textFormat: Text.PlainText
            text: root.cpu && root.cpu.tempLabel ? root.cpu.tempLabel : ""
            color: Qt.darker(root.foreground, 1.4)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            visible: text !== ""
          }
        }

        Row {
          width: parent.width
          spacing: Style.space(8)

          Text {
            textFormat: Text.PlainText
            text: "UTIL"
            color: Qt.darker(root.foreground, 1.15)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
            width: Style.space(46)
          }
          Rectangle {
            width: parent.width - Style.space(46) - Style.space(56) - Style.space(12)
            height: Style.space(8)
            radius: 4
            color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12)

            Rectangle {
              readonly property real frac: root.cpu && root.cpu.util !== null && root.cpu.util !== undefined ? Math.max(0, Math.min(1, root.cpu.util / 100)) : 0
              width: Math.round(parent.width * frac)
              height: parent.height
              radius: 4
              color: frac > 0.9 ? Commons.Color.urgent : Commons.Color.accent
            }
          }
          Text {
            textFormat: Text.PlainText
            text: root.pct(root.cpu ? root.cpu.util : null)
            color: Commons.Color.accent
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
            width: Style.space(50)
          }
        }

        Repeater {
          model: root.cpuSensors()

          Rectangle {
            required property var modelData
            implicitWidth: chipText.implicitWidth + Style.space(12)
            implicitHeight: Style.space(22)
            radius: Style.cornerRadius
            color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.07)
            border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.22)
            border.width: 1

            Text {
              id: chipText
              textFormat: Text.PlainText
              anchors.centerIn: parent
              text: modelData.label + " " + Math.round(modelData.value) + "°C"
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }
        }
      }

      // RAM block
      Row {
        width: parent.width
        height: Style.space(38)
        spacing: Style.space(8)

        Text {
          textFormat: Text.PlainText
          text: "RAM"
          color: Qt.darker(root.foreground, 1.15)
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
          width: Style.space(46)
        }
        Column {
          width: parent.width - Style.space(46) - Style.space(90) - Style.space(12)
          spacing: Style.space(2)

          Rectangle {
            width: parent.width
            height: Style.space(8)
            radius: 4
            color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12)

            Rectangle {
              readonly property real frac: root.ramFraction()
              width: Math.round(parent.width * frac)
              height: parent.height
              radius: 4
              color: frac > 0.85 ? Commons.Color.urgent : Commons.Color.accent
            }
          }
          Text {
            textFormat: Text.PlainText
            text: root.ramPresent ? (root.ram.util !== null && root.ram.util !== undefined ? "Util " + root.pct(root.ram.util) : "") : "not detected"
            color: Qt.darker(root.foreground, 1.4)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }
        Text {
          textFormat: Text.PlainText
          text: root.ramPresent ? root.ram.usedG.toFixed(1) + " / " + root.ram.totalG.toFixed(1) + " G" : "—"
          color: Qt.darker(root.foreground, 1.4)
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          width: Style.space(88)
        }
      }
    }
  }
}
