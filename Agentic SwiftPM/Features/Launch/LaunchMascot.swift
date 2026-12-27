import SwiftUI

/// A star from the app icon, with the icon's angle brackets for arms.
struct LaunchMascot: View {
  static let size = CGSize(width: 240, height: 210)
  let beat: LaunchBeat

  private struct Pose {
    var height = 0.0
    var squash = 0.0
    var spin = 0.0
  }

  /// Crouch, leap, land. `at` is seconds since the crouch began.
  private static func leap(_ at: Double, spin: Double, to height: Double) -> Pose {
    guard at > 0, at < 1.6 else { return Pose() }
    let crouch = 0.28
    let air = 0.62
    if at < crouch { return Pose(squash: 0.2 * sin(at / crouch * .pi / 2)) }
    let flight = (at - crouch) / air
    if flight < 1 {
      return Pose(
        height: height * 4 * flight * (1 - flight), squash: -0.12 * abs(1 - 2 * flight),
        spin: spin * LaunchBeat.ease(flight, 0.05, 0.95))
    }
    let rest = at - crouch - air
    return Pose(squash: 0.22 * exp(-7 * rest) * cos(16 * rest))
  }

  private var poked: Bool { beat.poke < 1.6 }
  private var pose: Pose {
    var pose =
      poked
      ? Self.leap(beat.poke, spin: -360, to: 60)
      : Self.leap(beat.time - LaunchBeat.launch + 0.28, spin: 360, to: 75)
    pose.squash += 0.022 * sin(beat.elapsed * 3.2)
    return pose
  }
  /// 0 while working, 1 while celebrating.
  private var joy: Double {
    poked ? 1 : beat.ease(LaunchBeat.launch, LaunchBeat.launch + 0.25) * (1 - beat.ease(6.8, 7.3))
  }
  private var typing: Double {
    poked ? 0 : beat.ease(0.3, 0.6) * (1 - beat.ease(2.7, 3.0))
  }
  private var look: CGSize {
    // Up at the code, then across to the app.
    let across = beat.ease(LaunchBeat.launch + 0.5, LaunchBeat.landing) * (1 - beat.ease(6.9, 7.4))
    return CGSize(width: -5 + 12 * across, height: -4 + 3 * across)
  }
  private var lids: Double {
    let cycle = beat.elapsed.truncatingRemainder(dividingBy: 3.1)
    return 1 - 0.92 * sin(LaunchBeat.ease(cycle, 2.7, 2.9) * .pi)
  }

  var body: some View {
    let pose = pose
    ZStack(alignment: .bottom) {
      Ellipse().fill(.black.opacity(0.22 - pose.height * 0.0015))
        .frame(width: 96 - pose.height * 0.45, height: 12)
        .blur(radius: 4)
      figure(pose)
        .scaleEffect(x: 1 + pose.squash * 0.7, y: 1 - pose.squash, anchor: .bottom)
        .offset(y: -pose.height)
    }
    .frame(width: Self.size.width, height: Self.size.height, alignment: .bottom)
  }

  private func figure(_ pose: Pose) -> some View {
    ZStack {
      leg(-1, pose)
      leg(1, pose)
      arm(-1)
      arm(1)
      Star()
        .fill(
          LinearGradient(
            colors: [
              Color(red: 1, green: 0.88, blue: 0.35), Color(red: 1, green: 0.66, blue: 0.22),
              Color(red: 1, green: 0.47, blue: 0.36),
            ], startPoint: .top, endPoint: .bottom)
        )
        .overlay {
          // A soft shine along the top left edge.
          Ellipse().fill(.white.opacity(0.45)).frame(width: 16, height: 34)
            .rotationEffect(.degrees(24)).blur(radius: 4).offset(x: -21, y: -42)
        }
        .overlay { face }
        .frame(width: 156, height: 160)
        .contentShape(Star())
        .offset(y: -12)
    }
    .frame(width: Self.size.width, height: 180)
    .rotationEffect(.degrees(pose.spin + sin(beat.elapsed * 1.6) * 2.5))
  }

  private var face: some View {
    ZStack {
      ForEach([-1.0, 1.0], id: \.self) { side in
        Ellipse().fill(Color(red: 1, green: 0.35, blue: 0.42).opacity(0.45))
          .frame(width: 17, height: 10).offset(x: side * 38, y: 16)
        Ellipse().fill(.white)
          .frame(width: 27, height: 32)
          .overlay {
            Circle().fill(Self.ink).frame(width: 17, height: 17)
              .overlay { Circle().fill(.white).frame(width: 6, height: 6).offset(x: 3, y: -4) }
              .offset(look)
          }
          .clipShape(Ellipse())
          .scaleEffect(y: lids)
          .offset(x: side * 18, y: -7)
      }
      Mouth(open: joy)
        .fill(Self.ink)
        .overlay {
          Ellipse().fill(Color(red: 1, green: 0.42, blue: 0.48))
            .frame(width: 18, height: 12).offset(y: 9)
            .opacity(joy).mask { Mouth(open: joy) }
        }
        .frame(width: 30, height: 20)
        .offset(y: 24)
    }
  }
  private static let ink = Color(red: 0.19, green: 0.11, blue: 0.32)

  private func arm(_ side: Double) -> some View {
    // Tap at invisible keys, then cheer, then wave the arm nearest the app.
    let tap = typing * sin(beat.elapsed * 17 + (side > 0 ? .pi : 0)) * 6
    let wave = joy * (side > 0 ? sin(beat.elapsed * 9) * 16 : sin(beat.elapsed * 4) * 4)
    return Bracket()
      .stroke(
        LinearGradient(
          colors: [Color(red: 0.60, green: 0.66, blue: 1), Color(red: 0.35, green: 0.33, blue: 0.93)],
          startPoint: .top, endPoint: .bottom),
        style: StrokeStyle(lineWidth: 13, lineCap: .round, lineJoin: .round)
      )
      .frame(width: 20, height: 40)
      .scaleEffect(x: side)
      .rotationEffect(.degrees(-side * joy * 12 + wave))
      .offset(x: side * 91, y: 4 + tap - joy * 26)
  }

  private func leg(_ side: Double, _ pose: Pose) -> some View {
    Capsule()
      .fill(Color(red: 0.93, green: 0.38, blue: 0.33))
      .frame(width: 17, height: 44)
      .rotationEffect(.degrees(-side * pose.height * 0.35), anchor: .top)
      .offset(x: side * 23, y: 68)
  }
}

/// A plump four-pointed star.
private struct Star: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    let steps = 120
    for step in 0..<steps {
      let angle = Double(step) / Double(steps) * 2 * .pi
      let radius = 0.81 + 0.19 * cos(4 * angle)
      let point = CGPoint(
        x: rect.midX + cos(angle) * radius * rect.width / 2,
        y: rect.midY + sin(angle) * radius * rect.height / 2)
      if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
    }
    path.closeSubpath()
    return path
  }
}

/// A right angle bracket. Flip it for the left one.
private struct Bracket: Shape {
  func path(in rect: CGRect) -> Path {
    Path {
      $0.move(to: CGPoint(x: rect.minX, y: rect.minY))
      $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
      $0.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
    }
  }
}

/// A small smile that opens into a grin.
private struct Mouth: Shape {
  let open: Double
  func path(in rect: CGRect) -> Path {
    let inset = rect.width * 0.2 * (1 - open)
    let left = CGPoint(x: rect.minX + inset, y: rect.minY)
    let right = CGPoint(x: rect.maxX - inset, y: rect.minY)
    return Path {
      $0.move(to: left)
      $0.addQuadCurve(to: right, control: CGPoint(x: rect.midX, y: rect.minY + 4 + open * 2))
      $0.addCurve(
        to: left,
        control1: CGPoint(x: right.x - 1, y: rect.minY + 13 + open * 14),
        control2: CGPoint(x: left.x + 1, y: rect.minY + 13 + open * 14))
    }
  }
}
