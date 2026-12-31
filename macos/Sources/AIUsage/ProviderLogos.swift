import SwiftUI

#if !MONOLITHIC
  import UsageCore
#endif

// MARK: - Spec-Compliant SVG Path Parser (viewBox 0 0 24 24)

private enum SVGPathParser {
  static func parse(_ d: String, in rect: CGRect, viewBox: CGFloat = 24.0) -> Path {
    let chars = Array(d.unicodeScalars)
    let count = chars.count
    var idx = 0

    func skipSeparators() {
      while idx < count {
        let u = chars[idx].value
        if u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0D || u == 0x2C {
          idx += 1
        } else {
          break
        }
      }
    }

    func isCommand(_ scalar: UnicodeScalar) -> Bool {
      let v = scalar.value
      return (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
    }

    func hasMoreNumbers() -> Bool {
      skipSeparators()
      guard idx < count else { return false }
      let v = chars[idx].value
      return (v >= 48 && v <= 57) || v == 43 || v == 45 || v == 46
    }

    func readNumber() -> Double {
      skipSeparators()
      let start = idx
      if idx < count && (chars[idx] == "+" || chars[idx] == "-") {
        idx += 1
      }
      while idx < count && chars[idx].value >= 48 && chars[idx].value <= 57 {
        idx += 1
      }
      if idx < count && chars[idx] == "." {
        idx += 1
        while idx < count && chars[idx].value >= 48 && chars[idx].value <= 57 {
          idx += 1
        }
      }
      if idx < count && (chars[idx] == "e" || chars[idx] == "E") {
        idx += 1
        if idx < count && (chars[idx] == "+" || chars[idx] == "-") {
          idx += 1
        }
        while idx < count && chars[idx].value >= 48 && chars[idx].value <= 57 {
          idx += 1
        }
      }
      guard idx > start else { return 0 }
      let str = String(String.UnicodeScalarView(chars[start..<idx]))
      return Double(str) ?? 0
    }

    func readFlag() -> Bool {
      skipSeparators()
      guard idx < count else { return false }
      let flag = chars[idx] == "1"
      idx += 1
      return flag
    }

    let side = min(rect.width, rect.height)
    let scale = side / viewBox
    let ox = rect.minX + (rect.width - side) * 0.5
    let oy = rect.minY + (rect.height - side) * 0.5

    @inline(__always)
    func pt(_ x: Double, _ y: Double) -> CGPoint {
      CGPoint(x: ox + CGFloat(x) * scale, y: oy + CGFloat(y) * scale)
    }

    // W3C SVG elliptical arc to cubic Bezier segments
    func addSVGArc(
      to path: inout Path,
      x1: Double, y1: Double,
      rx inRx: Double, ry inRy: Double,
      angleDeg: Double,
      largeArc: Bool, sweep: Bool,
      x2: Double, y2: Double
    ) {
      if abs(x1 - x2) < 1e-9 && abs(y1 - y2) < 1e-9 { return }
      var rx = abs(inRx)
      var ry = abs(inRy)
      if rx < 1e-9 || ry < 1e-9 {
        path.addLine(to: pt(x2, y2))
        return
      }

      let phi = angleDeg * .pi / 180.0
      let cosPhi = cos(phi)
      let sinPhi = sin(phi)

      let dx2 = (x1 - x2) * 0.5
      let dy2 = (y1 - y2) * 0.5
      let x1p = cosPhi * dx2 + sinPhi * dy2
      let y1p = -sinPhi * dx2 + cosPhi * dy2

      var rxSq = rx * rx
      var rySq = ry * ry
      let x1pSq = x1p * x1p
      let y1pSq = y1p * y1p

      let lambda = x1pSq / rxSq + y1pSq / rySq
      if lambda > 1.0 {
        let s = sqrt(lambda)
        rx *= s
        ry *= s
        rxSq = rx * rx
        rySq = ry * ry
      }

      let num = max(0.0, rxSq * rySq - rxSq * y1pSq - rySq * x1pSq)
      let den = rxSq * y1pSq + rySq * x1pSq
      let coef = (largeArc == sweep ? -1.0 : 1.0) * (den > 1e-12 ? sqrt(num / den) : 0.0)
      let cxp = coef * (rx * y1p / ry)
      let cyp = coef * (-ry * x1p / rx)

      let cx = cosPhi * cxp - sinPhi * cyp + (x1 + x2) * 0.5
      let cy = sinPhi * cxp + cosPhi * cyp + (y1 + y2) * 0.5

      func vecAngle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
        let dot = ux * vx + uy * vy
        let len = sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy))
        guard len > 1e-12 else { return 0 }
        let clamped = min(1.0, max(-1.0, dot / len))
        let ang = acos(clamped)
        return (ux * vy - uy * vx) < 0 ? -ang : ang
      }

      let vx1 = (x1p - cxp) / rx
      let vy1 = (y1p - cyp) / ry
      let vx2 = (-x1p - cxp) / rx
      let vy2 = (-y1p - cyp) / ry

      let theta1 = vecAngle(1.0, 0.0, vx1, vy1)
      var dTheta = vecAngle(vx1, vy1, vx2, vy2)
      if !sweep && dTheta > 0 {
        dTheta -= 2.0 * .pi
      } else if sweep && dTheta < 0 {
        dTheta += 2.0 * .pi
      }

      let segments = max(1, Int(ceil(abs(dTheta) / (.pi * 0.5))))
      let delta = dTheta / Double(segments)
      let alpha = (4.0 / 3.0) * tan(delta * 0.25)

      for i in 0..<segments {
        let t1 = theta1 + Double(i) * delta
        let t2 = t1 + delta
        let cosT1 = cos(t1)
        let sinT1 = sin(t1)
        let cosT2 = cos(t2)
        let sinT2 = sin(t2)

        let e1x = cosT1 - alpha * sinT1
        let e1y = sinT1 + alpha * cosT1
        let e2x = cosT2 + alpha * sinT2
        let e2y = sinT2 - alpha * cosT2

        let c1x = cx + cosPhi * (rx * e1x) - sinPhi * (ry * e1y)
        let c1y = cy + sinPhi * (rx * e1x) + cosPhi * (ry * e1y)
        let c2x = cx + cosPhi * (rx * e2x) - sinPhi * (ry * e2y)
        let c2y = cy + sinPhi * (rx * e2x) + cosPhi * (ry * e2y)
        let ex = cx + cosPhi * (rx * cosT2) - sinPhi * (ry * sinT2)
        let ey = cy + sinPhi * (rx * cosT2) + cosPhi * (ry * sinT2)

        path.addCurve(to: pt(ex, ey), control1: pt(c1x, c1y), control2: pt(c2x, c2y))
      }
    }

    var path = Path()
    var curX = 0.0
    var curY = 0.0
    var startX = 0.0
    var startY = 0.0
    var lastControlX = 0.0
    var lastControlY = 0.0
    var lastCmd: UnicodeScalar = " "
    var cmd: UnicodeScalar = " "

    while idx < count {
      skipSeparators()
      guard idx < count else { break }
      let iterStart = idx

      if isCommand(chars[idx]) {
        cmd = chars[idx]
        idx += 1
      } else if cmd == " " {
        break
      }

      switch cmd {
      case "M", "m":
        let rel = (cmd == "m")
        var first = true
        while hasMoreNumbers() {
          let x = readNumber() + (rel ? curX : 0)
          let y = readNumber() + (rel ? curY : 0)
          if first {
            path.move(to: pt(x, y))
            startX = x
            startY = y
            first = false
            cmd = rel ? "l" : "L"
          } else {
            path.addLine(to: pt(x, y))
          }
          curX = x
          curY = y
        }
        lastCmd = rel ? "m" : "M"

      case "L", "l":
        let rel = (cmd == "l")
        while hasMoreNumbers() {
          let x = readNumber() + (rel ? curX : 0)
          let y = readNumber() + (rel ? curY : 0)
          path.addLine(to: pt(x, y))
          curX = x
          curY = y
        }
        lastCmd = cmd

      case "H", "h":
        let rel = (cmd == "h")
        while hasMoreNumbers() {
          let x = readNumber() + (rel ? curX : 0)
          path.addLine(to: pt(x, curY))
          curX = x
        }
        lastCmd = cmd

      case "V", "v":
        let rel = (cmd == "v")
        while hasMoreNumbers() {
          let y = readNumber() + (rel ? curY : 0)
          path.addLine(to: pt(curX, y))
          curY = y
        }
        lastCmd = cmd

      case "C", "c":
        let rel = (cmd == "c")
        while hasMoreNumbers() {
          let x1 = readNumber() + (rel ? curX : 0)
          let y1 = readNumber() + (rel ? curY : 0)
          let x2 = readNumber() + (rel ? curX : 0)
          let y2 = readNumber() + (rel ? curY : 0)
          let x = readNumber() + (rel ? curX : 0)
          let y = readNumber() + (rel ? curY : 0)
          path.addCurve(to: pt(x, y), control1: pt(x1, y1), control2: pt(x2, y2))
          lastControlX = x2
          lastControlY = y2
          curX = x
          curY = y
          lastCmd = cmd
        }

      case "S", "s":
        let rel = (cmd == "s")
        while hasMoreNumbers() {
          let x1: Double
          let y1: Double
          if lastCmd == "C" || lastCmd == "c" || lastCmd == "S" || lastCmd == "s" {
            x1 = 2 * curX - lastControlX
            y1 = 2 * curY - lastControlY
          } else {
            x1 = curX
            y1 = curY
          }
          let x2 = readNumber() + (rel ? curX : 0)
          let y2 = readNumber() + (rel ? curY : 0)
          let x = readNumber() + (rel ? curX : 0)
          let y = readNumber() + (rel ? curY : 0)
          path.addCurve(to: pt(x, y), control1: pt(x1, y1), control2: pt(x2, y2))
          lastControlX = x2
          lastControlY = y2
          curX = x
          curY = y
          lastCmd = cmd
        }

      case "A", "a":
        let rel = (cmd == "a")
        while hasMoreNumbers() {
          let rx = readNumber()
          let ry = readNumber()
          let rot = readNumber()
          let largeArc = readFlag()
          let sweep = readFlag()
          let x = readNumber() + (rel ? curX : 0)
          let y = readNumber() + (rel ? curY : 0)
          addSVGArc(
            to: &path, x1: curX, y1: curY, rx: rx, ry: ry,
            angleDeg: rot, largeArc: largeArc, sweep: sweep, x2: x, y2: y)
          curX = x
          curY = y
          lastCmd = cmd
        }

      case "Z", "z":
        path.closeSubpath()
        curX = startX
        curY = startY
        lastCmd = cmd
        cmd = " "

      default:
        idx += 1
      }
      if idx == iterStart { break }
    }
    return path
  }
}

// MARK: - App Brand Glyph

struct AppBrandGlyph: View {
  var size: CGFloat = 24

  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
        .fill(
          LinearGradient(
            colors: [Color(red: 0.05, green: 0.65, blue: 0.91), Color(red: 0.39, green: 0.40, blue: 0.95)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .shadow(color: AppTheme.indigo.opacity(0.32), radius: 3, y: 1)
      AppSparklineShape()
        .stroke(Color.white, style: StrokeStyle(lineWidth: max(1.4, size * 0.095), lineCap: .round, lineJoin: .round))
        .padding(size * 0.22)
    }
    .frame(width: size, height: size)
  }
}

private struct AppSparklineShape: Shape {
  func path(in rect: CGRect) -> Path {
    let w = rect.width
    let h = rect.height
    var p = Path()
    p.move(to: CGPoint(x: rect.minX + w * 0.05, y: rect.minY + h * 0.80))
    p.addLine(to: CGPoint(x: rect.minX + w * 0.36, y: rect.minY + h * 0.44))
    p.addLine(to: CGPoint(x: rect.minX + w * 0.62, y: rect.minY + h * 0.64))
    p.addLine(to: CGPoint(x: rect.minX + w * 0.94, y: rect.minY + h * 0.16))
    return p
  }
}

// MARK: - 1. Codex / OpenAI Official Vector Logo (Lobe Icons openai.svg)

struct CodexLogoShape: Shape {
  private static let svgData =
    "M9.205 8.658v-2.26c0-.19.072-.333.238-.428l4.543-2.616c.619-.357 1.356-.523 2.117-.523 2.854 0 4.662 2.212 4.662 4.566 0 .167 0 .357-.024.547l-4.71-2.759a.797.797 0 00-.856 0l-5.97 3.473zm10.609 8.8V12.06c0-.333-.143-.57-.429-.737l-5.97-3.473 1.95-1.118a.433.433 0 01.476 0l4.543 2.617c1.309.76 2.189 2.378 2.189 3.948 0 1.808-1.07 3.473-2.76 4.163zM7.802 12.703l-1.95-1.142c-.167-.095-.239-.238-.239-.428V5.899c0-2.545 1.95-4.472 4.591-4.472 1 0 1.927.333 2.712.928L8.23 5.067c-.285.166-.428.404-.428.737v6.898zM12 15.128l-2.795-1.57v-3.33L12 8.658l2.795 1.57v3.33L12 15.128zm1.796 7.23c-1 0-1.927-.332-2.712-.927l4.686-2.712c.285-.166.428-.404.428-.737v-6.898l1.974 1.142c.167.095.238.238.238.428v5.233c0 2.545-1.974 4.472-4.614 4.472zm-5.637-5.303l-4.544-2.617c-1.308-.761-2.188-2.378-2.188-3.948A4.482 4.482 0 014.21 6.327v5.423c0 .333.143.571.428.738l5.947 3.449-1.95 1.118a.432.432 0 01-.476 0zm-.262 3.9c-2.688 0-4.662-2.021-4.662-4.519 0-.19.024-.38.047-.57l4.686 2.71c.286.167.571.167.856 0l5.97-3.448v2.26c0 .19-.07.333-.237.428l-4.543 2.616c-.619.357-1.356.523-2.117.523zm5.899 2.83a5.947 5.947 0 005.827-4.756C22.287 18.339 24 15.84 24 13.296c0-1.665-.713-3.282-1.998-4.448.119-.5.19-.999.19-1.498 0-3.401-2.759-5.947-5.946-5.947-.642 0-1.26.095-1.88.31A5.962 5.962 0 0010.205 0a5.947 5.947 0 00-5.827 4.757C1.713 5.447 0 7.945 0 10.49c0 1.666.713 3.283 1.998 4.448-.119.5-.19 1-.19 1.499 0 3.401 2.759 5.946 5.946 5.946.642 0 1.26-.095 1.88-.309a5.96 5.96 0 004.162 1.713z"

  func path(in rect: CGRect) -> Path {
    SVGPathParser.parse(Self.svgData, in: rect, viewBox: 24.0)
  }
}

struct CodexLogo: View {
  @Environment(\.colorScheme) private var colorScheme
  var size: CGFloat = 16
  var monochrome: Bool = false

  private var fillColor: Color {
    if monochrome { return .primary }
    return colorScheme == .dark
      ? Color.white
      : Color(red: 0.11, green: 0.13, blue: 0.17)
  }

  var body: some View {
    CodexLogoShape()
      .fill(fillColor, style: FillStyle(eoFill: true))
      .frame(width: size, height: size)
  }
}

// MARK: - 2. Antigravity Official Vector Logo (Lobe Icons antigravity-color.svg)

struct AntigravityArchShape: Shape {
  private static let svgData =
    "M21.751 22.607c1.34 1.005 3.35.335 1.508-1.508C17.73 15.74 18.904 1 12.037 1 5.17 1 6.342 15.74.815 21.1c-2.01 2.009.167 2.511 1.507 1.506 5.192-3.517 4.857-9.714 9.715-9.714 4.857 0 4.522 6.197 9.714 9.715z"

  func path(in rect: CGRect) -> Path {
    SVGPathParser.parse(Self.svgData, in: rect, viewBox: 24.0)
  }
}

struct AntigravityLogo: View {
  var size: CGFloat = 16
  var monochrome: Bool = false

  private static let agyYellow = Color(red: 1.00, green: 0.894, blue: 0.196) // #FFE432
  private static let agyGold = Color(red: 0.984, green: 0.737, blue: 0.016)   // #FBBC04
  private static let agyRed = Color(red: 0.988, green: 0.255, blue: 0.239)    // #FC413D
  private static let agyGreen = Color(red: 0.00, green: 0.725, blue: 0.361)   // #00B95C
  private static let agyBlue = Color(red: 0.192, green: 0.525, blue: 1.00)    // #3186FF
  private static let agySky = Color(red: 0.455, green: 0.608, blue: 1.00)     // #749BFF

  var body: some View {
    if monochrome {
      AntigravityArchShape()
        .fill(Color.primary)
        .frame(width: size, height: size)
    } else {
      ZStack {
        // Base deep Google Blue covering the lower arch & legs
        Self.agyBlue

        // Left wing emerald green glow (#00B95C)
        RadialGradient(
          stops: [
            .init(color: Self.agyGreen, location: 0.0),
            .init(color: Self.agyGreen.opacity(0.85), location: 0.35),
            .init(color: Self.agyGreen.opacity(0.0), location: 1.0),
          ],
          center: UnitPoint(x: 0.14, y: 0.48),
          startRadius: 0,
          endRadius: size * 0.58
        )

        // Upper-right red/coral glow (#FC413D)
        RadialGradient(
          stops: [
            .init(color: Self.agyRed, location: 0.0),
            .init(color: Self.agyRed.opacity(0.82), location: 0.40),
            .init(color: Self.agyRed.opacity(0.0), location: 1.0),
          ],
          center: UnitPoint(x: 0.80, y: 0.24),
          startRadius: 0,
          endRadius: size * 0.54
        )

        // Apex & upper-left warm yellow glow (#FFE432 / #FBBC04)
        RadialGradient(
          stops: [
            .init(color: Self.agyYellow, location: 0.0),
            .init(color: Self.agyGold.opacity(0.86), location: 0.38),
            .init(color: Self.agyGold.opacity(0.0), location: 1.0),
          ],
          center: UnitPoint(x: 0.34, y: 0.12),
          startRadius: 0,
          endRadius: size * 0.46
        )

        // Mid-right soft sky-blue transition (#749BFF)
        RadialGradient(
          stops: [
            .init(color: Self.agySky.opacity(0.75), location: 0.0),
            .init(color: Self.agySky.opacity(0.0), location: 1.0),
          ],
          center: UnitPoint(x: 0.82, y: 0.56),
          startRadius: 0,
          endRadius: size * 0.34
        )

        // Lower arch blue anchor (#3186FF) to keep bottom feet vividly blue
        RadialGradient(
          stops: [
            .init(color: Self.agyBlue.opacity(0.95), location: 0.0),
            .init(color: Self.agyBlue.opacity(0.60), location: 0.45),
            .init(color: Self.agyBlue.opacity(0.0), location: 1.0),
          ],
          center: UnitPoint(x: 0.54, y: 0.88),
          startRadius: 0,
          endRadius: size * 0.52
        )
      }
      .frame(width: size, height: size)
      .mask(AntigravityArchShape())
    }
  }
}

// MARK: - 3. Gemini Official Vector Logo (Lobe Icons gemini-color.svg)

struct GeminiStarShape: Shape {
  private static let svgData =
    "M20.616 10.835a14.147 14.147 0 01-4.45-3.001 14.111 14.111 0 01-3.678-6.452.503.503 0 00-.975 0 14.134 14.134 0 01-3.679 6.452 14.155 14.155 0 01-4.45 3.001c-.65.28-1.318.505-2.002.678a.502.502 0 000 .975c.684.172 1.35.397 2.002.677a14.147 14.147 0 014.45 3.001 14.112 14.112 0 013.679 6.453.502.502 0 00.975 0c.172-.685.397-1.351.677-2.003a14.145 14.145 0 013.001-4.45 14.113 14.113 0 016.453-3.678.503.503 0 000-.975 13.245 13.245 0 01-2.003-.678z"

  func path(in rect: CGRect) -> Path {
    SVGPathParser.parse(Self.svgData, in: rect, viewBox: 24.0)
  }
}

struct GeminiLogo: View {
  var size: CGFloat = 16
  var monochrome: Bool = false

  private static let geminiBlue = Color(red: 0.192, green: 0.525, blue: 1.00)   // #3186FF
  private static let geminiGreen = Color(red: 0.031, green: 0.725, blue: 0.384) // #08B962
  private static let geminiRed = Color(red: 0.976, green: 0.271, blue: 0.263)   // #F94543
  private static let geminiYellow = Color(red: 0.980, green: 0.737, blue: 0.071) // #FABC12

  var body: some View {
    if monochrome {
      GeminiStarShape()
        .fill(Color.primary)
        .frame(width: size, height: size)
    } else {
      ZStack {
        // Exact 4-pass Lobe Icons gemini-color.svg gradients
        Self.geminiBlue

        LinearGradient(
          stops: [
            .init(color: Self.geminiGreen, location: 0.0),
            .init(color: Self.geminiGreen.opacity(0.0), location: 1.0),
          ],
          startPoint: UnitPoint(x: 7.0 / 24.0, y: 15.5 / 24.0),
          endPoint: UnitPoint(x: 11.0 / 24.0, y: 12.0 / 24.0)
        )

        LinearGradient(
          stops: [
            .init(color: Self.geminiRed, location: 0.0),
            .init(color: Self.geminiRed.opacity(0.0), location: 1.0),
          ],
          startPoint: UnitPoint(x: 8.0 / 24.0, y: 5.5 / 24.0),
          endPoint: UnitPoint(x: 11.5 / 24.0, y: 11.0 / 24.0)
        )

        LinearGradient(
          stops: [
            .init(color: Self.geminiYellow, location: 0.0),
            .init(color: Self.geminiYellow.opacity(0.0), location: 0.46),
          ],
          startPoint: UnitPoint(x: 3.5 / 24.0, y: 13.5 / 24.0),
          endPoint: UnitPoint(x: 17.5 / 24.0, y: 12.0 / 24.0)
        )
      }
      .frame(width: size, height: size)
      .mask(GeminiStarShape())
    }
  }
}

// MARK: - 4. DeepSeek Official Vector Logo (Lobe Icons deepseek-color.svg)

struct DeepSeekWhaleShape: Shape {
  private static let svgData =
    "M23.748 4.482c-.254-.124-.364.113-.512.234-.051.039-.094.09-.137.136-.372.397-.806.657-1.373.626-.829-.046-1.537.214-2.163.848-.133-.782-.575-1.248-1.247-1.548-.352-.156-.708-.311-.955-.65-.172-.241-.219-.51-.305-.774-.055-.16-.11-.323-.293-.35-.2-.031-.278.136-.356.276-.313.572-.434 1.202-.422 1.84.027 1.436.633 2.58 1.838 3.393.137.093.172.187.129.323-.082.28-.18.552-.266.833-.055.179-.137.217-.329.14a5.526 5.526 0 01-1.736-1.18c-.857-.828-1.631-1.742-2.597-2.458a11.365 11.365 0 00-.689-.471c-.985-.957.13-1.743.388-1.836.27-.098.093-.432-.779-.428-.872.004-1.67.295-2.687.684a3.055 3.055 0 01-.465.137 9.597 9.597 0 00-2.883-.102c-1.885.21-3.39 1.102-4.497 2.623C.082 8.606-.231 10.684.152 12.85c.403 2.284 1.569 4.175 3.36 5.653 1.858 1.533 3.997 2.284 6.438 2.14 1.482-.085 3.133-.284 4.994-1.86.47.234.962.327 1.78.397.63.059 1.236-.03 1.705-.128.735-.156.684-.837.419-.961-2.155-1.004-1.682-.595-2.113-.926 1.096-1.296 2.746-2.642 3.392-7.003.05-.347.007-.565 0-.845-.004-.17.035-.237.23-.256a4.173 4.173 0 001.545-.475c1.396-.763 1.96-2.015 2.093-3.517.02-.23-.004-.467-.247-.588zM11.581 18c-2.089-1.642-3.102-2.183-3.52-2.16-.392.024-.321.471-.235.763.09.288.207.486.371.739.114.167.192.416-.113.603-.673.416-1.842-.14-1.897-.167-1.361-.802-2.5-1.86-3.301-3.307-.774-1.393-1.224-2.887-1.298-4.482-.02-.386.093-.522.477-.592a4.696 4.696 0 011.529-.039c2.132.312 3.946 1.265 5.468 2.774.868.86 1.525 1.887 2.202 2.891.72 1.066 1.494 2.082 2.48 2.914.348.292.625.514.891.677-.802.09-2.14.11-3.054-.614zm1-6.44a.306.306 0 01.415-.287.302.302 0 01.2.288.306.306 0 01-.31.307.303.303 0 01-.304-.308zm3.11 1.596c-.2.081-.399.151-.59.16a1.245 1.245 0 01-.798-.254c-.274-.23-.47-.358-.552-.758a1.73 1.73 0 01.016-.588c.07-.327-.008-.537-.239-.727-.187-.156-.426-.199-.688-.199a.559.559 0 01-.254-.078c-.11-.054-.2-.19-.114-.358.028-.054.16-.186.192-.21.356-.202.767-.136 1.146.016.352.144.618.408 1.001.782.391.451.462.576.685.914.176.265.336.537.445.848.067.195-.019.354-.25.452z"

  func path(in rect: CGRect) -> Path {
    SVGPathParser.parse(Self.svgData, in: rect, viewBox: 24.0)
  }
}

struct DeepSeekLogo: View {
  var size: CGFloat = 16
  var monochrome: Bool = false

  private static let deepSeekBlue = Color(red: 0.302, green: 0.420, blue: 0.996) // #4D6BFE

  var body: some View {
    DeepSeekWhaleShape()
      .fill(monochrome ? Color.primary : Self.deepSeekBlue)
      .frame(width: size, height: size)
  }
}

// MARK: - 5. Claude / Anthropic Official Vector Logo (Lobe Icons claude-color.svg)

struct ClaudeLogoShape: Shape {
  private static let svgData =
    "M4.709 15.955l4.72-2.647.08-.23-.08-.128H9.2l-.79-.048-2.698-.073-2.339-.097-2.266-.122-.571-.121L0 11.784l.055-.352.48-.321.686.06 1.52.103 2.278.158 1.652.097 2.449.255h.389l.055-.157-.134-.098-.103-.097-2.358-1.596-2.552-1.688-1.336-.972-.724-.491-.364-.462-.158-1.008.656-.722.881.06.225.061.893.686 1.908 1.476 2.491 1.833.365.304.145-.103.019-.073-.164-.274-1.355-2.446-1.446-2.49-.644-1.032-.17-.619a2.97 2.97 0 01-.104-.729L6.283.134 6.696 0l.996.134.42.364.62 1.414 1.002 2.229 1.555 3.03.456.898.243.832.091.255h.158V9.01l.128-1.706.237-2.095.23-2.695.08-.76.376-.91.747-.492.584.28.48.685-.067.444-.286 1.851-.559 2.903-.364 1.942h.212l.243-.242.985-1.306 1.652-2.064.73-.82.85-.904.547-.431h1.033l.76 1.129-.34 1.166-1.064 1.347-.881 1.142-1.264 1.7-.79 1.36.073.11.188-.02 2.856-.606 1.543-.28 1.841-.315.833.388.091.395-.328.807-1.969.486-2.309.462-3.439.813-.042.03.049.061 1.549.146.662.036h1.622l3.02.225.79.522.474.638-.079.485-1.215.62-1.64-.389-3.829-.91-1.312-.329h-.182v.11l1.093 1.068 2.006 1.81 2.509 2.33.127.578-.322.455-.34-.049-2.205-1.657-.851-.747-1.926-1.62h-.128v.17l.444.649 2.345 3.521.122 1.08-.17.353-.608.213-.668-.122-1.374-1.925-1.415-2.167-1.143-1.943-.14.08-.674 7.254-.316.37-.729.28-.607-.461-.322-.747.322-1.476.389-1.924.315-1.53.286-1.9.17-.632-.012-.042-.14.018-1.434 1.967-2.18 2.945-1.726 1.845-.414.164-.717-.37.067-.662.401-.589 2.388-3.036 1.44-1.882.93-1.086-.006-.158h-.055L4.132 18.56l-1.13.146-.487-.456.061-.746.231-.243 1.908-1.312-.006.006z"

  func path(in rect: CGRect) -> Path {
    SVGPathParser.parse(Self.svgData, in: rect, viewBox: 24.0)
  }
}

struct ClaudeLogo: View {
  var size: CGFloat = 16
  var monochrome: Bool = false

  private static let claudeCoral = Color(red: 0.851, green: 0.467, blue: 0.341) // #D97757

  var body: some View {
    ClaudeLogoShape()
      .fill(monochrome ? Color.primary : Self.claudeCoral)
      .frame(width: size, height: size)
  }
}

// MARK: - Unified Provider Logo View

struct ProviderLogo: View {
  let brand: ProviderBrand
  var size: CGFloat = 16
  var boxed: Bool = false
  var monochrome: Bool = false

  @ViewBuilder
  private var glyph: some View {
    switch brand {
    case .codex:
      CodexLogo(size: size, monochrome: monochrome)
    case .claude:
      ClaudeLogo(size: size, monochrome: monochrome)
    case .agy:
      AntigravityLogo(size: size, monochrome: monochrome)
    case .gemini:
      GeminiLogo(size: size, monochrome: monochrome)
    case .deepseek:
      DeepSeekLogo(size: size, monochrome: monochrome)
    case .other:
      Image(systemName: "sparkles")
        .font(.system(size: size * 0.82, weight: .semibold))
        .foregroundStyle(monochrome ? Color.primary : AppTheme.textSecondary)
        .frame(width: size, height: size)
    }
  }

  var body: some View {
    if boxed {
      let boxSize = size + 10
      let radius = max(7.5, boxSize * 0.28)
      glyph
        .frame(width: boxSize, height: boxSize)
        .background(brand.softColor, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(brand.accentColor.opacity(0.28), lineWidth: 0.8)
        )
    } else {
      glyph
    }
  }
}
