.pragma library

var MODES = ["ecoplus", "eco", "silent", "balanced", "turbo", "custom"]
var BASES = ["power-saver", "balanced", "performance"]

function modeIcon(mode) {
  switch (mode) {
    case "ecoplus": return "󰴻"
    case "eco": return "󰌪"
    case "silent": return "󰖔"
    case "balanced": return "󰊚"
    case "turbo": return "󰓅"
    case "custom": return "󰒓"
  }
  return "󰊚"
}

function parseStatus(text) {
  try {
    var s = JSON.parse(text)
    if (!s || typeof s !== "object" || typeof s.mode !== "string") return null
    if (MODES.indexOf(s.mode) < 0) return null
    return s
  } catch (e) {
    return null
  }
}

function attr(status, name) {
  return status && status.armoury && status.armoury[name] ? status.armoury[name] : null
}

function num(v) {
  return typeof v === "number" && isFinite(v) ? v : null
}

// Clamp and order a fan curve edit: temps strictly rising, speeds non-decreasing.
function constrainPoint(points, index, temp, pct) {
  var out = points.map(function(p) { return [p[0], p[1]] })
  var minT = index > 0 ? out[index - 1][0] + 1 : 20
  var maxT = index < out.length - 1 ? out[index + 1][0] - 1 : 100
  var minP = index > 0 ? out[index - 1][1] : 0
  var maxP = index < out.length - 1 ? out[index + 1][1] : 100
  out[index] = [
    Math.round(Math.max(minT, Math.min(maxT, temp))),
    Math.round(Math.max(minP, Math.min(maxP, pct)))
  ]
  return out
}

function curveSpec(points) {
  return points.map(function(p) { return Math.round(p[0]) + ":" + Math.round(p[1]) }).join(",")
}

function validCurve(points) {
  if (!Array.isArray(points) || points.length !== 8) return false
  for (var i = 0; i < 8; i++) {
    var p = points[i]
    if (!Array.isArray(p) || p.length !== 2) return false
    if (!(p[0] >= 20 && p[0] <= 100 && p[1] >= 0 && p[1] <= 100)) return false
    if (i > 0 && (p[0] <= points[i - 1][0] || p[1] < points[i - 1][1])) return false
  }
  return true
}

var DEFAULT_CURVE = [[40, 0], [50, 15], [60, 25], [68, 40], [75, 55], [82, 70], [88, 85], [95, 100]]
