import SwiftUI

// The launch screen's little story, on a loop: code types itself, the mascot leaps and throws a
// spark over the title, and the spark turns into a running app.
//
// Every pose is a function of time, so the pieces stay in step without sharing animation state.

/// The clock shared by the decorations in front of and behind the title.
@Observable final class LaunchShow {
  /// Set when the decorations can first be seen, so nobody misses the entrance.
  var start: Date?
  var poked = Date.distantPast
}

/// One moment of the story.
struct LaunchBeat {
  static let length = 7.5
  static let launch = 3.4
  static let landing = 4.3
  /// The app is on screen and the mascot is waving.
  static let still = LaunchBeat(elapsed: 6.1, poke: .infinity)

  /// Seconds since the scene first appeared.
  let elapsed: Double
  /// Seconds since the mascot was last tapped.
  let poke: Double

  var time: Double { elapsed.truncatingRemainder(dividingBy: Self.length) }
  var app: Int { Int(elapsed / Self.length) % 3 }

  /// 0 before `from`, 1 after `to`, eased between.
  func ease(_ from: Double, _ to: Double) -> Double { Self.ease(time, from, to) }
  /// Overshoots 1 and settles, starting at `from`.
  func pop(_ from: Double) -> Double { Self.pop(time - from) }
  /// Everything made in this round leaves before the next one.
  var leaving: Double { 1 - ease(7.0, 7.4) }

  static func ease(_ value: Double, _ from: Double, _ to: Double) -> Double {
    let x = min(max((value - from) / (to - from), 0), 1)
    return x * x * (3 - 2 * x)
  }
  static func pop(_ seconds: Double) -> Double {
    seconds <= 0 ? 0 : 1 - exp(-6 * seconds) * cos(10 * seconds)
  }
}

/// Runs the clock, or holds one still picture for Reduce Motion.
private struct Playing<Content: View>: View {
  let show: LaunchShow
  let active: Bool
  @ViewBuilder let content: (LaunchBeat) -> Content
  @Environment(\.accessibilityReduceMotion) private var still

  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 60, paused: still || !active)) { context in
      content(
        still
          ? .still
          : LaunchBeat(
            elapsed: max(0, context.date.timeIntervalSince(show.start ?? context.date)),
            poke: context.date.timeIntervalSince(show.poked)))
    }
  }
}

/// Where things go around the title and buttons, which sit in the middle of `title`.
private struct Stage {
  let title: CGRect
  let code: CGPoint
  let codeScale: Double
  let phone: CGPoint
  let phoneScale: Double
  /// The mascot's feet, on the edge of the file browser.
  let floor: CGPoint
  let mascotScale: Double
  /// Where the thrown spark bends, so it goes around the title.
  let bend: CGPoint
  /// False when the window is too short to fit anything but the title.
  let fits: Bool

  init(_ proxy: DocumentLaunchGeometryProxy) {
    let title = proxy.titleViewFrame
    self.title = title
    let margin = title.minX
    if margin > 150 {
      // Landscape iPad: the mascot and its code on one side, the app on the other.
      fits = title.height > 200
      mascotScale = min(margin / 215, title.height / 380, 1.3)
      floor = CGPoint(x: margin * 0.54, y: title.maxY)
      codeScale = min((title.height - 160 * mascotScale) / 226, margin * 0.95 / 270)
      code = CGPoint(x: margin * 0.52, y: title.minY + 128 * codeScale)
      phoneScale = min(title.height * 0.68 / 250, margin * 0.62 / 142)
      phone = CGPoint(x: title.maxX + margin * 0.45, y: title.midY)
      bend = CGPoint(x: title.midX, y: title.minY - title.height * 0.35)
    } else {
      // Portrait and iPhone: the cards above the title, the mascot below the buttons.
      let clear = title.height / 2 - 108
      fits = clear > 45
      mascotScale = min(max(clear / 190, 0.42), 1.2)
      floor = CGPoint(x: title.midX, y: title.maxY)
      codeScale = min(max(clear / 285, 0.36), 1)
      code = CGPoint(x: title.minX + title.width * 0.2, y: title.minY + clear * 0.54)
      phoneScale = codeScale
      phone = CGPoint(x: title.minX + title.width * 0.83, y: title.minY + clear * 0.54)
      bend = CGPoint(x: title.maxX, y: title.midY + clear * 0.6)
    }
  }
}

// MARK: - Layers

struct LaunchBackground: View {
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    LinearGradient(
      colors: scheme == .dark
        ? [
          Color(red: 0.24, green: 0.27, blue: 0.72), Color(red: 0.20, green: 0.14, blue: 0.48),
          Color(red: 0.08, green: 0.06, blue: 0.22),
        ]
        : [
          Color(red: 0.58, green: 0.69, blue: 1), Color(red: 0.66, green: 0.64, blue: 1),
          Color(red: 0.87, green: 0.82, blue: 1),
        ],
      startPoint: .topLeading, endPoint: .bottomTrailing)
    .ignoresSafeArea()
  }
}

/// The app's name and what to do first.
struct LaunchTitle: View {
  let proxy: DocumentLaunchGeometryProxy
  let create: () -> Void
  let settings: () -> Void

  var body: some View {
    let area = proxy.titleViewFrame
    // Short windows put the buttons side by side.
    ViewThatFits(in: .vertical) {
      content(AnyLayout(VStackLayout(spacing: 12)))
      content(AnyLayout(HStackLayout(spacing: 12)))
    }
    .frame(width: max(area.width - 40, 0), height: max(area.height, 0))
    .position(x: area.midX, y: area.midY)
    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    .ignoresSafeArea()
  }

  private func content(_ stack: AnyLayout) -> some View {
    VStack(spacing: 20) {
      Text("Agentic SwiftPM")
        .font(.system(size: 72, weight: .bold))
        .lineLimit(1).minimumScaleFactor(0.4)
        .accessibilityAddTraits(.isHeader)
      Touchable {
        stack {
          Button(action: create) { Text("New Project").frame(maxWidth: .infinity) }
            .buttonStyle(.glassProminent)
          Button(action: settings) { Text("Settings").frame(maxWidth: .infinity) }
            .buttonStyle(.glass)
        }
        .font(.headline)
        .controlSize(.large)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
      }
      .frame(maxWidth: 300)
    }
  }
}

struct LaunchBackdrop: View {
  let show: LaunchShow
  let active: Bool
  let proxy: DocumentLaunchGeometryProxy

  var body: some View {
    let stage = Stage(proxy)
    Playing(show: show, active: active) { beat in
      ZStack {
        ForEach(Drifter.all) { item in
          Image(systemName: item.symbol)
            .font(.system(size: item.size * stage.phoneScale, weight: .bold))
            .foregroundStyle(.white.opacity(0.35))
            .rotationEffect(.degrees(sin(beat.elapsed * 0.5 + item.phase) * 14))
            .position(
              x: proxy.frame.width * item.x,
              y: stage.title.minY + stage.title.height * item.y
                + sin(beat.elapsed * 0.8 + item.phase) * 9)
        }
        LaunchCodeCard(beat: beat)
          .scaleEffect(stage.codeScale * LaunchBeat.pop(beat.elapsed - 0.1))
          .rotationEffect(.degrees(-8 + sin(beat.elapsed * 0.9) * 1.2))
          .position(x: stage.code.x, y: stage.code.y + sin(beat.elapsed * 1.1) * 4)
      }
    }
    .opacity(stage.fits ? 1 : 0)
    .ignoresSafeArea()
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

struct LaunchForeground: View {
  let show: LaunchShow
  let active: Bool
  let proxy: DocumentLaunchGeometryProxy

  var body: some View {
    let stage = Stage(proxy)
    Playing(show: show, active: active) { beat in
      ZStack {
        LaunchPhoneCard(beat: beat)
          .scaleEffect(
            stage.phoneScale * LaunchBeat.pop(beat.elapsed - 0.25)
              * (1 + 0.07 * sin(beat.ease(LaunchBeat.landing, LaunchBeat.landing + 0.35) * .pi)))
          .rotationEffect(.degrees(8 + sin(beat.elapsed * 0.9 + 1) * 1.5))
          .position(x: stage.phone.x, y: stage.phone.y + sin(beat.elapsed * 1.1 + 2) * 4)
          .allowsHitTesting(false)
        Confetti(age: beat.time - LaunchBeat.landing)
          .scaleEffect(stage.phoneScale)
          .position(stage.phone)
          .allowsHitTesting(false)
        Spark(beat: beat, stage: stage)
          .allowsHitTesting(false)
        LaunchMascot(beat: beat)
          .scaleEffect(stage.mascotScale, anchor: .bottom)
          // Climbs up from behind the file browser.
          .offset(y: (1 - LaunchBeat.pop(beat.elapsed - 0.5)) * 230 * stage.mascotScale)
          .position(x: stage.floor.x, y: stage.floor.y - LaunchMascot.size.height / 2)
      }
    }
    .overlay {
      if stage.fits {
        Touchable {
          Color.clear.contentShape(.rect).onTapGesture { show.poked = .now }
        }
        .frame(width: 130 * stage.mascotScale, height: 160 * stage.mascotScale)
        .position(x: stage.floor.x, y: stage.floor.y - 95 * stage.mascotScale)
      }
    }
    .opacity(stage.fits ? 1 : 0)
    .background { Curtain { if show.start == nil { show.start = .now } } }
    .ignoresSafeArea()
    .accessibilityHidden(true)
  }
}

/// The launch screen's overlay drops touches on plain SwiftUI views and keeps those on UIKit
/// subviews, so anything to tap needs a hosting view of its own.
private struct Touchable<Content: View>: UIViewControllerRepresentable {
  @ViewBuilder let content: Content

  func makeUIViewController(context: Context) -> UIHostingController<Content> {
    let controller = UIHostingController(rootView: content)
    controller.view.backgroundColor = .clear
    controller.safeAreaRegions = []
    return controller
  }
  func updateUIViewController(_ controller: UIHostingController<Content>, context: Context) {
    controller.rootView = content
  }
  func sizeThatFits(
    _ proposal: ProposedViewSize, uiViewController: UIHostingController<Content>, context: Context
  ) -> CGSize? {
    uiViewController.sizeThatFits(in: proposal.replacingUnspecifiedDimensions(by: UIView.layoutFittingExpandedSize))
  }
}

/// Calls `raised` once the system fades the launch screen in. It keeps the screen hidden for a few
/// seconds while Files loads, and `onAppear` runs before that.
private struct Curtain: UIViewRepresentable {
  let raised: () -> Void

  final class Probe: UIView {
    var raised: (() -> Void)?
    private var waiting: Task<Void, Never>?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      waiting?.cancel()
      guard window != nil else { return }
      waiting = Task { [weak self] in
        while !Task.isCancelled, let self {
          if self.seen {
            self.raised?()
            return
          }
          try? await Task.sleep(for: .milliseconds(50))
        }
      }
    }
    private var seen: Bool {
      sequence(first: self as UIView, next: \.superview).allSatisfy { !$0.isHidden && $0.alpha > 0 }
    }
  }

  func makeUIView(context: Context) -> Probe {
    let probe = Probe()
    probe.isUserInteractionEnabled = false
    probe.raised = raised
    return probe
  }
  func updateUIView(_ probe: Probe, context: Context) {}
}

private struct Drifter: Identifiable {
  let symbol: String
  let x: Double
  let y: Double
  let size: Double
  let phase: Double
  var id: String { symbol }

  static let all = [
    Drifter(symbol: "curlybraces", x: 0.05, y: 0.78, size: 34, phase: 0),
    Drifter(symbol: "sparkle", x: 0.30, y: -0.12, size: 24, phase: 1.4),
    Drifter(symbol: "chevron.left.forwardslash.chevron.right", x: 0.72, y: -0.13, size: 26, phase: 2.6),
    Drifter(symbol: "paintbrush.pointed.fill", x: 0.95, y: 0.82, size: 34, phase: 3.9),
    Drifter(symbol: "plus", x: 0.96, y: 0.06, size: 24, phase: 5.1),
  ]
}

// MARK: - Spark

/// The mascot's throw, from its leap to the phone, with a tail of smaller sparks.
private struct Spark: View {
  let beat: LaunchBeat
  let stage: Stage

  var body: some View {
    let flight = (beat.time - LaunchBeat.launch - 0.1) / (LaunchBeat.landing - LaunchBeat.launch - 0.1)
    ZStack {
      ForEach(0..<9, id: \.self) { index in
        let along = flight - Double(index) * 0.055
        if along > 0, along < 1 {
          Image(systemName: "sparkle")
            .font(.system(size: (38 - Double(index) * 3.4) * stage.mascotScale, weight: .bold))
            .foregroundStyle(index == 0 ? Color.white : Color(red: 1, green: 0.82, blue: 0.36))
            .opacity(1 - Double(index) * 0.1)
            .shadow(color: .orange.opacity(0.7), radius: 6)
            .rotationEffect(.degrees(along * 420))
            .position(point(along))
        }
      }
    }
  }

  private func point(_ along: Double) -> CGPoint {
    let from = CGPoint(x: stage.floor.x, y: stage.floor.y - 190 * stage.mascotScale)
    let to = stage.phone
    let peak = stage.bend
    let back = 1 - along
    return CGPoint(
      x: back * back * from.x + 2 * back * along * peak.x + along * along * to.x,
      y: back * back * from.y + 2 * back * along * peak.y + along * along * to.y)
  }
}

private struct Confetti: View {
  let age: Double
  private static let colors: [Color] = [.yellow, .pink, .mint, .cyan, .orange, .white]

  var body: some View {
    if age > 0, age < 1.3 {
      ZStack {
        ForEach(0..<20, id: \.self) { index in
          let seed = Double(index)
          let angle = seed / 20 * 2 * .pi + sin(seed * 7) * 0.2
          let reach = (120 + 50 * abs(sin(seed * 12.9))) * (1 - exp(-4 * age))
          RoundedRectangle(cornerRadius: index % 2 == 0 ? 5 : 2)
            .fill(Self.colors[index % Self.colors.count])
            .frame(width: 10, height: index % 2 == 0 ? 10 : 6)
            .rotationEffect(.degrees(age * 300 + seed * 40))
            .offset(x: cos(angle) * reach, y: sin(angle) * reach + 70 * age * age)
            .opacity(1 - LaunchBeat.ease(age, 0.7, 1.3))
        }
      }
    }
  }
}
