import SwiftUI

// MARK: - Code

struct LaunchCodeCard: View {
  let beat: LaunchBeat

  private struct Line {
    let indent: Double
    let words: [(Double, Color)]
    var length: Double { words.map(\.0).reduce(0, +) }
  }
  private static let pink = Color(red: 1, green: 0.48, blue: 0.70)
  private static let mint = Color(red: 0.42, green: 0.90, blue: 0.78)
  private static let gold = Color(red: 1, green: 0.80, blue: 0.40)
  private static let plain = Color.white.opacity(0.55)
  private static let lines = [
    Line(indent: 0, words: [(40, pink), (66, mint), (28, plain)]),
    Line(indent: 1, words: [(30, pink), (52, plain), (34, gold)]),
    Line(indent: 1, words: [(62, mint), (20, plain)]),
    Line(indent: 2, words: [(44, mint), (58, gold)]),
    Line(indent: 2, words: [(56, mint), (26, plain), (30, gold)]),
    Line(indent: 1, words: [(16, plain)]),
    Line(indent: 0, words: [(16, plain)]),
  ]
  private static let total = lines.map(\.length).reduce(0, +)

  var body: some View {
    // How much of the code has been typed, in points of bar.
    var left = Self.total * min(max((beat.time - 0.4) / 2.5, 0), 1)
    let typed = Self.lines.map { line in
      let part = min(left, line.length)
      left -= part
      return part
    }
    let caret = typed.lastIndex { $0 > 0 } ?? 0
    VStack(alignment: .leading, spacing: 13) {
      HStack(spacing: 7) {
        ForEach([Self.pink, Self.gold, Self.mint], id: \.self) {
          Circle().fill($0).frame(width: 10, height: 10)
        }
      }.padding(.bottom, 3)
      ForEach(Self.lines.indices, id: \.self) { index in
        row(Self.lines[index], typed: typed[index], caret: index == caret)
      }
    }
    .padding(20)
    .frame(width: 270, height: 226, alignment: .topLeading)
    .background(
      LinearGradient(
        colors: [Color(red: 0.23, green: 0.19, blue: 0.47), Color(red: 0.14, green: 0.11, blue: 0.32)],
        startPoint: .top, endPoint: .bottom),
      in: .rect(cornerRadius: 28)
    )
    .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.white.opacity(0.18)) }
    .shadow(color: .black.opacity(0.25), radius: 18, y: 10)
  }

  private func row(_ line: Line, typed: Double, caret: Bool) -> some View {
    var left = typed
    let widths = line.words.map { word in
      let part = min(left, word.0)
      left -= part
      return part
    }
    let blinking = beat.time > 0.4 && beat.time < 2.9 || sin(beat.elapsed * 7) > 0
    return HStack(spacing: 6) {
      ForEach(line.words.indices, id: \.self) { index in
        if widths[index] > 0 {
          Capsule().fill(line.words[index].1).frame(width: widths[index], height: 10)
        }
      }
      if caret {
        Capsule().fill(.white).frame(width: 3, height: 16).opacity(blinking ? 1 : 0)
      }
    }
    .frame(height: 10)
    .padding(.leading, line.indent * 20)
    .opacity(beat.leaving)
  }
}

// MARK: - App

/// A phone that runs whichever starter app was just made.
struct LaunchPhoneCard: View {
  let beat: LaunchBeat

  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 32).fill(Color(red: 0.12, green: 0.10, blue: 0.24))
      ZStack {
        LinearGradient(
          colors: [Color(red: 0.26, green: 0.24, blue: 0.50), Color(red: 0.19, green: 0.16, blue: 0.38)],
          startPoint: .top, endPoint: .bottom)
        waiting
        app.opacity(beat.ease(LaunchBeat.landing, LaunchBeat.landing + 0.12) * beat.leaving)
      }
      .clipShape(.rect(cornerRadius: 25))
      .padding(7)
      Capsule().fill(Color(red: 0.12, green: 0.10, blue: 0.24)).frame(width: 40, height: 11)
        .offset(y: -107)
    }
    .frame(width: 142, height: 250)
    .overlay { RoundedRectangle(cornerRadius: 32).strokeBorder(.white.opacity(0.25)) }
    .shadow(color: .black.opacity(0.28), radius: 18, y: 10)
  }

  private var waiting: some View {
    HStack(spacing: 8) {
      ForEach(0..<3, id: \.self) { index in
        Circle().fill(.white.opacity(0.4)).frame(width: 10, height: 10)
          .offset(y: -5 * max(0, sin(beat.elapsed * 5 - Double(index) * 0.7)))
      }
    }
  }

  @ViewBuilder private var app: some View {
    switch beat.app {
    case 0: counter
    case 1: quiz
    default: drawing
    }
  }

  private var counter: some View {
    // Taps land half a second apart.
    let since = beat.time - LaunchBeat.landing - 0.7
    let count = since < 0 ? 0 : min(Int(since / 0.45) + 1, 4)
    let press = since > 0 && since < 1.8
      ? exp(-9 * since.truncatingRemainder(dividingBy: 0.45)) : 0
    return ZStack {
      LinearGradient(colors: [.cyan, .blue], startPoint: .top, endPoint: .bottom)
      VStack(spacing: 20) {
        Text(verbatim: "\(count)")
          .font(.system(size: 76, weight: .heavy, design: .rounded))
          .foregroundStyle(.white)
          .scaleEffect(beat.pop(LaunchBeat.landing + 0.05) * (1 + press * 0.25))
        Image(systemName: "plus")
          .font(.system(size: 24, weight: .heavy))
          .foregroundStyle(.blue)
          .frame(width: 54, height: 54)
          .background(.white, in: .circle)
          .scaleEffect(beat.pop(LaunchBeat.landing + 0.2) * (1 - press * 0.2))
      }
    }
  }

  private var quiz: some View {
    let picked = LaunchBeat.landing + 1.3
    return ZStack {
      LinearGradient(
        colors: [.pink, Color(red: 0.62, green: 0.26, blue: 0.86)], startPoint: .top,
        endPoint: .bottom)
      VStack(spacing: 11) {
        Image(systemName: "questionmark")
          .font(.system(size: 44, weight: .heavy, design: .rounded))
          .foregroundStyle(.white)
          .rotationEffect(.degrees(sin(beat.elapsed * 4) * 9))
          .scaleEffect(beat.pop(LaunchBeat.landing + 0.05))
          .padding(.bottom, 4)
        ForEach(0..<3, id: \.self) { index in
          let right = index == 1 && beat.time > picked
          Capsule()
            .fill(right ? Color.green : .white.opacity(0.92))
            .frame(width: 98, height: 28)
            .overlay {
              if right {
                Image(systemName: "checkmark").font(.system(size: 15, weight: .heavy))
                  .foregroundStyle(.white).scaleEffect(beat.pop(picked))
              } else {
                Capsule().fill(.purple.opacity(0.35)).frame(width: [52, 38, 60][index], height: 7)
              }
            }
            .scaleEffect(
              beat.pop(LaunchBeat.landing + 0.15 + Double(index) * 0.1)
                * (right ? 0.85 + 0.2 * beat.pop(picked) : 1))
        }
      }
    }
  }

  private var drawing: some View {
    let drawn = beat.ease(LaunchBeat.landing + 0.4, LaunchBeat.landing + 1.9)
    return ZStack {
      Color(red: 1, green: 0.98, blue: 0.93)
      VStack(spacing: 20) {
        Heart().trim(from: 0, to: drawn)
          .stroke(
            LinearGradient(colors: [.orange, .pink, .purple], startPoint: .leading, endPoint: .trailing),
            style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round)
          )
          .background { Heart().fill(.pink.opacity(0.25 * beat.pop(LaunchBeat.landing + 1.9))) }
          .frame(width: 82, height: 76)
        HStack(spacing: 8) {
          ForEach(0..<4, id: \.self) { index in
            Circle().fill([Color.orange, .pink, .purple, .cyan][index])
              .frame(width: 17, height: 17)
              .scaleEffect(beat.pop(LaunchBeat.landing + 0.1 + Double(index) * 0.08))
          }
        }
      }
    }
  }
}

private struct Heart: Shape {
  func path(in rect: CGRect) -> Path {
    func at(_ x: Double, _ y: Double) -> CGPoint {
      CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
    }
    return Path {
      $0.move(to: at(0.5, 0.25))
      $0.addCurve(to: at(0.5, 1), control1: at(0.3, -0.22), control2: at(-0.4, 0.4))
      $0.addCurve(to: at(0.5, 0.25), control1: at(1.4, 0.4), control2: at(0.7, -0.22))
    }
  }
}
