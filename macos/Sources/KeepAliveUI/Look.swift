import SwiftUI

// What every screen is made of: the colored frame, the page on it, circles,
// cards, buttons and switches.

extension Font {
    /// For names and headings.
    static func friendly(_ style: TextStyle, _ weight: Weight = .semibold) -> Font {
        .system(style, design: .rounded, weight: weight)
    }
}

/// A session or a profile as a circle: filled while it keeps the Mac awake,
/// open when it does not. The ring around it is the time left.
struct Orb: View {
    enum Content: Equatable {
        case symbol(String)
        /// The first letter of a name.
        case letter(String)
    }

    let content: Content
    var isFilled = false
    var size: CGFloat = 32
    /// From 0 to 1; nil has no ring.
    var ring: Double?
    /// On the colored frame instead of the page.
    var onFrame = false
    @Environment(\.theme) private var theme

    private var lineWidth: CGFloat { max(1.6, size / 14) }

    var body: some View {
        let color = (onFrame ? theme.frameMark : theme.mark).color
        ZStack {
            if let ring {
                Circle().inset(by: lineWidth / 2).stroke(onFrame ? color.opacity(0.25) : theme.track.color, lineWidth: lineWidth)
                Circle().inset(by: lineWidth / 2)
                    .trim(from: 0, to: min(max(ring, 0), 1))
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            Circle()
                .fill(isFilled ? color : .clear)
                .strokeBorder(color, lineWidth: isFilled ? 0 : lineWidth)
                .overlay { if size >= 24 { mark.foregroundStyle(isFilled ? theme.onMark.color : color) } }
                .padding(ring == nil ? 0 : lineWidth * 2)
        }
        .frame(width: size, height: size)
        .animation(.snappy, value: isFilled)
        .accessibilityHidden(true)
    }

    private var mark: some View {
        let scale = ring == nil ? 0.44 : 0.36
        return Group {
            switch content {
            case .symbol(let name): Image(systemName: name)
            case .letter(let name): Text(name.prefix(1).uppercased())
            }
        }
        .font(.system(size: size * scale, weight: .semibold, design: .rounded))
    }
}

// MARK: The frame

/// The frame's color. A new one flows out from the circle, so you see where it
/// comes from.
struct FrameBackground: View {
    let hex: String
    /// The circle, in the window.
    let origin: CGPoint
    /// What the new color still covers.
    @State private var previous: String?
    /// From 0 to 1 while it does.
    @State private var progress = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { space in
            let own = space.frame(in: .global).origin
            ZStack {
                if let previous { FrameFill().themed(previous) }
                FrameFill().themed(hex)
                    .opacity(reduceMotion ? progress : 1)
                    .clipShape(Flow(origin: CGPoint(x: origin.x - own.x, y: origin.y - own.y), progress: reduceMotion ? 1 : progress))
            }
        }
        .onChange(of: hex) { old, _ in
            previous = old
            progress = 0
            // In its own turn, or SwiftUI never sees the 0.
            Task {
                withAnimation(.easeInOut(duration: reduceMotion ? 0.25 : 0.7)) {
                    progress = 1
                } completion: {
                    if progress == 1 { previous = nil }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// A circle that grows from a point until it covers everything.
private struct Flow: Shape {
    var origin: CGPoint
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard progress < 1 else { return Path(rect) }
        let far = CGPoint(x: max(origin.x - rect.minX, rect.maxX - origin.x), y: max(origin.y - rect.minY, rect.maxY - origin.y))
        let radius = hypot(far.x, far.y) * max(progress, 0)
        return Path(ellipseIn: CGRect(x: origin.x - radius, y: origin.y - radius, width: radius * 2, height: radius * 2))
    }
}

private struct FrameFill: View {
    @Environment(\.theme) private var theme

    var body: some View {
        LinearGradient(colors: [theme.frameTop.color, theme.frameBottom.color], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Where the circle is that the frame's color flows out from.
private struct OrbPosition: PreferenceKey {
    static let defaultValue: CGPoint? = nil
    static func reduce(value: inout CGPoint?, nextValue: () -> CGPoint?) { value = nextValue() ?? value }
}

extension View {
    /// The frame's color flows out from here.
    func isFrameOrigin(_ isOrigin: Bool = true) -> some View {
        background {
            if isOrigin {
                GeometryReader { space in
                    let frame = space.frame(in: .global)
                    Color.clear.preference(key: OrbPosition.self, value: CGPoint(x: frame.midX, y: frame.midY))
                }
            }
        }
    }

    /// Puts this on the frame, and gives everything in it the frame's colors.
    func framed(_ hex: String) -> some View { modifier(Framed(hex: hex)) }
}

private struct Framed: ViewModifier {
    let hex: String
    @State private var origin = CGPoint(x: 40, y: 40)

    func body(content: Content) -> some View {
        content
            .background { FrameBackground(hex: hex, origin: origin).ignoresSafeArea() }
            .onPreferenceChange(OrbPosition.self) { position in
                MainActor.assumeIsolated { if let position { origin = position } }
            }
            .themed(hex)
    }
}

/// A row on the frame.
struct FrameButtonStyle: ButtonStyle {
    var isSelected = false
    var height: CGFloat = 34
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.friendly(.body, isSelected ? .semibold : .medium))
            .foregroundStyle(theme.onFrame.color)
            .opacity(isEnabled ? 1 : 0.45)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
            .background(theme.selection.color.opacity(isSelected ? 1 : isHovered && isEnabled ? 0.45 : 0),
                        in: .rect(cornerRadius: 9, style: .continuous))
            .contentShape(.rect(cornerRadius: 9))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.snappy(duration: 0.18), value: isHovered)
            .onHover { isHovered = $0 }
    }
}

struct FrameButton: View {
    let title: String
    let symbol: String
    var isSelected = false
    let action: () -> Void

    init(_ title: String, symbol: String, isSelected: Bool = false, action: @escaping () -> Void) {
        (self.title, self.symbol, self.isSelected, self.action) = (title, symbol, isSelected, action)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 18).accessibilityHidden(true)
                Text(title).lineLimit(1)
            }
        }
        .buttonStyle(FrameButtonStyle(isSelected: isSelected))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A button on the frame that looks like one, side by side with others.
struct TileStyle: ButtonStyle {
    var isSelected = false
    var height: CGFloat = 32
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        configuration.label
            .font(.friendly(.callout, .medium))
            .lineLimit(1)
            .foregroundStyle(theme.onFrame.color)
            .opacity(isEnabled ? 1 : 0.4)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(theme.selection.color.opacity(isSelected || isHovered && isEnabled ? 1 : 0.6), in: shape)
            .overlay { shape.strokeBorder(theme.onFrame.color.opacity(contrast == .increased ? 0.6 : 0), lineWidth: 1) }
            .contentShape(shape)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.18), value: isHovered)
            .onHover { isHovered = $0 }
    }
}

/// A thin line between groups on the frame.
struct FrameDivider: View {
    var body: some View {
        Rectangle().fill(.primary.opacity(0.1)).frame(height: 1).padding(.vertical, 6).padding(.horizontal, 10)
            .accessibilityHidden(true)
    }
}

// MARK: The page

/// The white (or almost black) sheet of paper on the frame.
struct Paper: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.page.color)
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.06), radius: 4, y: 1)
            .accessibilityElement(children: .contain)
    }
}

/// A group on the page, or on the frame with the page's color.
struct Card<Content: View>: View {
    var spacing: CGFloat = 10
    var padding: CGFloat = 14
    var onFrame = false
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: onFrame ? 10 : 14, style: .continuous)
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((onFrame ? theme.page : theme.card).color, in: shape)
            .overlay { shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.1), lineWidth: 0.5) }
            .accessibilityElement(children: .contain)
    }
}

/// The name of a page, with what it is about and its main button.
struct PageHeader<Accessory: View>: View {
    let title: String
    var note = ""
    var orb: Orb?
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            orb
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.friendly(.largeTitle, .bold)).lineLimit(1).minimumScaleFactor(0.6)
                    .accessibilityAddTraits(.isHeader)
                if !note.isEmpty { Text(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            accessory
        }
        .padding([.horizontal, .top], 24)
        .padding(.bottom, 4)
    }
}

extension PageHeader where Accessory == EmptyView {
    init(title: String, note: String = "", orb: Orb? = nil) {
        self.init(title: title, note: note, orb: orb) { EmptyView() }
    }
}

/// Switches between the parts of a page.
struct SectionButtonStyle: ButtonStyle {
    let isSelected: Bool
    @Environment(\.theme) private var theme
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(isSelected ? .semibold : .regular)
            .padding(.horizontal, 12)
            .frame(minHeight: 26)
            .background(theme.track.color.opacity(isSelected ? 1 : isHovered ? 0.45 : 0), in: .capsule)
            .contentShape(.capsule)
            .onHover { isHovered = $0 }
    }
}

// MARK: Controls

/// The most important button, flat and in the theme's color. macOS makes its
/// own darker and adds a gradient.
struct MainButtonStyle: ButtonStyle {
    /// As wide as its place, on the frame.
    var fills = false
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.controlActiveState) private var window
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: fills ? 9 : controlSize == .large ? 7 : 5, style: .continuous)
        // Gray in a window in the background, like the buttons next to it.
        let isColored = isEnabled && window != .inactive
        configuration.label
            .font(fills ? .friendly(.body) : nil)
            .foregroundStyle(isColored ? theme.onButton.color : .primary)
            .opacity(isEnabled ? 1 : 0.4)
            .padding(.horizontal, controlSize == .large ? 12 : 9)
            .frame(maxWidth: fills ? .infinity : nil, minHeight: fills ? 38 : controlSize == .large ? 28 : 20)
            .background(isColored ? theme.button.color : .primary.opacity(0.1), in: shape)
            .overlay { shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0), lineWidth: 1) }
            .overlay { shape.fill(.black.opacity(configuration.isPressed ? 0.15 : 0)) }
            .contentShape(shape)
    }
}

/// A flat switch in the theme's color, for the same reason.
struct FlatSwitch: View {
    @Binding var isOn: Bool
    var onFrame = false
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlActiveState) private var window
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let isColored = isOn && window != .inactive
        Button {
            isOn.toggle()
        } label: {
            Capsule()
                .fill(isColored ? (onFrame ? theme.frameMark : theme.mark).color : .primary.opacity(isOn ? 0.4 : 0.16))
                .overlay { Capsule().strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0), lineWidth: 1) }
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5).padding(1.5)
                }
                .frame(width: 28, height: 16)
                .contentShape(.capsule)
                .animation(.snappy(duration: 0.18), value: isOn)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.5)
    }
}

struct FlatSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        LabeledContent {
            FlatSwitch(isOn: configuration.$isOn)
        } label: {
            configuration.label
        }
        // A real switch for VoiceOver.
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

// MARK: Notes

/// A problem, with something to do about it.
struct Notice<Buttons: View>: View {
    var title: String
    var detail = ""
    /// A card of its own on the frame; in a form, the row is enough.
    var onFrame = false
    @ViewBuilder var buttons: Buttons

    var body: some View {
        if onFrame {
            Card(padding: 12, onFrame: true) { content }
        } else {
            content
        }
    }

    private var content: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled) }
                HStack { buttons }.padding(.top, Buttons.self == EmptyView.self ? 0 : 5)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
    }
}

extension Notice where Buttons == EmptyView {
    init(title: String, detail: String = "", onFrame: Bool = false) {
        self.init(title: title, detail: detail, onFrame: onFrame) { EmptyView() }
    }
}

/// Explains a group of settings, below it.
struct Footnote: View {
    var text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
