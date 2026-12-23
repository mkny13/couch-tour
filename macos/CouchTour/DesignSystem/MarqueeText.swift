import SwiftUI

/// Single-line text that horizontally scrolls overflowing content with a brief pause at each end.
///
/// - When the text fits within the container, it renders statically on one line.
/// - When it overflows and Reduce Motion is off, it smoothly scrolls between the leading and
///   trailing edges, clipping to the container bounds.
/// - When it overflows and Reduce Motion is on, it wraps up to 2 lines with slight downscaling
///   instead of animating.
/// - Always attaches a `.help(text)` tooltip and exposes the full `text` to VoiceOver and UI tests.
struct MarqueeText: View {
    let text: String
    var font: Font = .body
    var foregroundColor: Color = .primary

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var containerWidth: CGFloat = 0
    @State private var textWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    private var overflow: CGFloat {
        max(0, textWidth - containerWidth)
    }

    private var isOverflowing: Bool {
        containerWidth > 0 && overflow > 1
    }

    private var animationKey: AnimationKey {
        AnimationKey(text: text, overflow: overflow, reduceMotion: reduceMotion)
    }

    var body: some View {
        Group {
            if isOverflowing && reduceMotion {
                Text(text)
                    .font(font)
                    .foregroundStyle(foregroundColor)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // Invisible single-line Text sizes the row height and constrains width to the parent,
                // while MarqueeCanvas draws and clips within container bounds so no fixed-size
                // SwiftUI child widens the parent's accessibility frame (#1177).
                Text(text)
                    .font(font)
                    .lineLimit(1)
                    .opacity(0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay {
                        MarqueeCanvas(
                            text: text,
                            font: font,
                            foregroundColor: foregroundColor,
                            offset: isOverflowing ? offset : 0,
                            onMeasureWidth: { measured in
                                if abs(textWidth - measured) > 0.5 {
                                    textWidth = measured
                                }
                            }
                        )
                        .accessibilityHidden(true)
                    }
                    .clipped()
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { containerWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, newWidth in
                        containerWidth = newWidth
                    }
            }
            .accessibilityHidden(true)
        }
        .task(id: animationKey) {
            offset = 0
            guard isOverflowing, !reduceMotion else { return }

            let travel = overflow
            let duration = max(1.5, Double(travel) / 35.0)
            let pauseSeconds = 1.5

            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(pauseSeconds))
                if Task.isCancelled { break }

                withAnimation(.linear(duration: duration)) {
                    offset = -travel
                }
                try? await Task.sleep(for: .seconds(duration + pauseSeconds))
                if Task.isCancelled { break }

                withAnimation(.linear(duration: duration)) {
                    offset = 0
                }
                try? await Task.sleep(for: .seconds(duration))
            }
        }
        .help(text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityAddTraits(.isStaticText)
    }

    private struct AnimationKey: Equatable {
        let text: String
        let overflow: CGFloat
        let reduceMotion: Bool
    }
}

private struct MarqueeCanvas: View, Animatable {
    let text: String
    let font: Font
    let foregroundColor: Color
    var offset: CGFloat
    let onMeasureWidth: (CGFloat) -> Void

    var animatableData: CGFloat {
        get { offset }
        set { offset = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let resolved = context.resolve(
                Text(text)
                    .font(font)
                    .foregroundStyle(foregroundColor)
            )
            let measured = resolved.measure(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: size.height)).width
            DispatchQueue.main.async {
                onMeasureWidth(measured)
            }
            context.draw(resolved, at: CGPoint(x: offset, y: size.height / 2), anchor: .leading)
        }
    }
}
