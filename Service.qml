import QtQuick
import Quickshell
import Quickshell.Io

Item {
  id: root

  property var state: ({})

  readonly property string pluginDir: {
    var path = String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "")
    return path.charAt(path.length - 1) === "/" ? path : path + "/"
  }
  readonly property string runtimeDir: {
    var value = ""
    if (typeof Quickshell.env === "function") {
      var environmentValue = Quickshell.env("XDG_RUNTIME_DIR")
      if (environmentValue !== null && environmentValue !== undefined)
        value = String(environmentValue)
    }
    value = value.replace(/\/+$/, "")
    if (value.charAt(0) !== "/" || /[\x00-\x1f]/.test(value)) return ""
    return value
  }
  readonly property string stateDir: root.runtimeDir === ""
    ? "" : root.runtimeDir + "/davidjm.thermals"
  readonly property string statePath: root.stateDir === ""
    ? "" : root.stateDir + "/state.json"
  readonly property var processEnvironment: ({
    "XDG_RUNTIME_DIR": root.runtimeDir,
    "PATH": "/usr/bin:/bin"
  })

  Process {
    id: monitorProc
    command: root.statePath === "" ? [] : [
      "/usr/bin/python3", root.pluginDir + "thermon.py",
      "--state-file", root.statePath
    ]
    clearEnvironment: true
    environment: root.processEnvironment
    running: root.statePath !== ""
    onExited: {
      if (root.statePath !== "") monitorRestart.restart()
    }
  }

  Timer {
    id: monitorRestart
    interval: 3000
    onTriggered: if (root.statePath !== "") monitorProc.running = true
  }

  FileView {
    id: stateFile
    path: root.statePath
    watchChanges: root.statePath !== ""
    printErrors: false
    onFileChanged: {
      reload()
      Qt.callLater(root.refresh)
    }
    onTextChanged: root.parseState(stateFile.text())
  }

  Timer {
    interval: 1000
    repeat: true
    running: root.statePath !== ""
    onTriggered: if (root.statePath !== "") stateFile.reload()
  }

  function numberOrNull(value, minimum, maximum) {
    if (value === null || value === undefined) return null
    var number = (typeof value === "number") ? value : null
    if (number === null || !isFinite(number)) return null
    if (number < minimum || number > maximum) return null
    return number
  }

  function stringOrEmpty(value, maxLength) {
    if (typeof value !== "string") return ""
    var cleaned = ""
    for (var i = 0; i < Math.min(value.length, maxLength); i++) {
      var ch = value.charAt(i)
      var code = value.charCodeAt(i)
      if (code < 32 || code === 127) return ""
      cleaned += ch
    }
    return cleaned.trim()
  }

  function sensorsOrEmpty(value) {
    if (value === undefined || value === null) return null
    if (!Array.isArray(value) || value.length > 16) return null
    var out = []
    for (var i = 0; i < value.length; i++) {
      var sensor = value[i]
      if (!sensor || typeof sensor !== "object" || Array.isArray(sensor)) return null
      var label = stringOrEmpty(sensor.label, 64)
      var number = numberOrNull(sensor.value, -40, 200)
      if (label === "" || number === null) return null
      out.push({ label: label, value: number })
    }
    return out
  }

  function parseState(text) {
    if (typeof text !== "string" || text.length > 65536) return
    var value
    try { value = JSON.parse(text) } catch (e) { return }
    if (!value || typeof value !== "object" || Array.isArray(value)) return
    if (!Object.prototype.hasOwnProperty.call(value, "schema") ||
        !Object.prototype.hasOwnProperty.call(value, "present") ||
        !Object.prototype.hasOwnProperty.call(value, "gpus") ||
        !Object.prototype.hasOwnProperty.call(value, "cpu") ||
        !Object.prototype.hasOwnProperty.call(value, "ram")) return
    if (value.schema !== 2 || typeof value.present !== "boolean") return

    if (!Array.isArray(value.gpus) || value.gpus.length > 4) return

    var cpu = value.cpu
    var ram = value.ram
    if (!cpu || typeof cpu !== "object" || Array.isArray(cpu)) return
    if (!ram || typeof ram !== "object" || Array.isArray(ram)) return

    var clean = {
      schema: 2,
      present: value.present,
      gpus: [],
      cpu: null,
      ram: null
    }

    // GPU entries: dedicated first (amd/nvidia), then integrated (intel).
    for (var i = 0; i < value.gpus.length; i++) {
      var gpu = value.gpus[i]
      if (!gpu || typeof gpu !== "object" || Array.isArray(gpu)) continue
      if (gpu.present !== true) continue
      var kind = (typeof gpu.kind === "string" && (gpu.kind === "amd" || gpu.kind === "nvidia" || gpu.kind === "intel"))
        ? gpu.kind : ""
      var name = stringOrEmpty(gpu.name, 128)
      var gpuSensors = sensorsOrEmpty(gpu.sensors)
      if (gpuSensors === null) return
      var vramTotal = numberOrNull(gpu.vramTotalG, 0, 1024)
      var vramUsed = numberOrNull(gpu.vramUsedG, 0, 1024)
      if (vramTotal !== null && vramUsed !== null && vramUsed > vramTotal) return
      clean.gpus.push({
        present: true,
        kind: kind,
        name: name,
        util: numberOrNull(gpu.util, 0, 100),
        vramUsedG: vramUsed,
        vramTotalG: vramTotal,
        temp: numberOrNull(gpu.temp, -40, 200),
        tempLabel: stringOrEmpty(gpu.tempLabel, 64),
        sensors: gpuSensors
      })
    }

    // CPU section: util (0-100), temp (-40..200).
    var cpuSensors = sensorsOrEmpty(cpu.sensors)
    if (cpu.present === true && cpuSensors === null) return
    if (cpu.present === true) {
      clean.cpu = {
        present: true,
        util: numberOrNull(cpu.util, 0, 100),
        temp: numberOrNull(cpu.temp, -40, 200),
        tempLabel: stringOrEmpty(cpu.tempLabel, 64),
        sensors: cpuSensors || []
      }
    } else {
      clean.cpu = { present: false, util: null, temp: null, tempLabel: "", sensors: [] }
    }

    // RAM section: GiB total/used, util 0-100.
    if (ram.present === true) {
      var total = numberOrNull(ram.totalG, 0, 65536)
      var used = numberOrNull(ram.usedG, 0, 65536)
      if (total === null || used === null) return
      if (used > total) return
      var util = numberOrNull(ram.util, 0, 100)
      clean.ram = { present: true, totalG: total, usedG: used, util: util }
    } else {
      clean.ram = { present: false, totalG: null, usedG: null, util: null }
    }

    if (!value.present) {
      if (clean.gpus.length !== 0 || clean.cpu.present || clean.ram.present) return
      if (clean.cpu.sensors.length !== 0) return
      clean.present = false
      root.state = clean
      return
    }
    if (clean.gpus.length === 0 && !clean.cpu.present && !clean.ram.present) return
    clean.present = true
    root.state = clean
  }

  function refresh() {
    if (root.statePath !== "") stateFile.reload()
  }

  // The state file's mtime is what triggers parseState via watchChanges,
  // but browser-like doubles (e.g. reload while parsing) are harmless.
}
