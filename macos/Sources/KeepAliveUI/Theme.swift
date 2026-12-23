import SwiftUI

/// All colors of the app, worked out from one color: a warm one while the Mac
/// is kept awake, a cool one while it may sleep. The lightness is adjusted
/// until text is readable.
///
/// Only the frame is tinted, with a light gradient. The page is plain white or
/// dark and close to the frame, so that the two belong together.
struct Theme: Equatable {
    /// Around the page: the window and the panel. A soft gradient.
    let frameTop: ThemeColor
    let frameBottom: ThemeColor
    let onFrame: ThemeColor
    let onFrameSecondary: ThemeColor
    /// What is selected on the frame.
    let selection: ThemeColor
    let page: ThemeColor
    let card: ThemeColor
    let sheet: ThemeColor
    /// Circles, rings and switches on the frame.
    let frameMark: ThemeColor
    /// Circles, rings and bars on the page, and what is not filled of them.
    let mark: ThemeColor
    let track: ThemeColor
    let onMark: ThemeColor
    /// Symbols and small text in the color.
    let tint: ThemeColor
    let button: ThemeColor
    let onButton: ThemeColor

    static let awake = "#DE6B35"
    static let asleep = "#6E86C8"
    static let problem = "#D14B4B"

    init(hex: String, dark: Bool = false, increasedContrast: Bool = false) {
        let base = ThemeColor(hex: hex) ?? ThemeColor(hex: Self.awake)!
        let strength = min(base.chroma / 0.12, 1)
        func color(_ lightness: Double, _ chroma: Double, turn: Double = 0) -> ThemeColor {
            ThemeColor(lightness: lightness, chroma: chroma * strength, hue: base.hue + turn)
        }
        func gray(_ lightness: Double) -> ThemeColor { ThemeColor(lightness: lightness, chroma: 0, hue: 0) }
        let text = increasedContrast ? 7.0 : 4.5
        // Orange stays orange instead of brown. There is always text next to it.
        let shape = increasedContrast ? 4.5 : 2.2

        frameTop = dark ? color(0.29, 0.034, turn: 12) : color(0.95, 0.032, turn: 12)
        frameBottom = dark ? color(0.255, 0.032, turn: -14) : color(0.915, 0.05, turn: -14)
        page = dark ? gray(0.235) : gray(0.995)
        card = dark ? gray(0.25) : gray(0.985)
        // Lies on top of the page, which is dimmed behind it.
        sheet = dark ? gray(0.28) : page
        track = dark ? color(0.38, 0.04) : color(0.9, 0.04)

        // In light, what is selected opens into the page.
        let frame = [frameTop, frameBottom]
        selection = dark ? color(0.37, 0.04) : page
        onFrame = (dark ? color(0.97, 0.012) : color(0.3, 0.05)).readable(on: frame + [selection], ratio: 7)
        onFrameSecondary = (dark ? color(0.84, 0.03) : color(0.46, 0.06))
            .readable(on: frame + [selection], ratio: text)

        // As close to the color as possible.
        frameMark = base.readable(on: frame + [selection], ratio: shape)
        mark = base.readable(on: [page, card, sheet], ratio: shape)
        onMark = mark.contrast(with: .white) >= max(shape, 3) ? .white : .black
        tint = base.readable(on: [page, card, sheet], ratio: text)
        guard onMark == .white || increasedContrast else {
            // Orange and yellow would turn brown with white text.
            button = mark
            onButton = .black
            return
        }
        // White text on it, as readable as on Apple's own blue, and it must stand
        // out from what is behind it. With Increase Contrast nothing does both,
        // and the button has a border.
        let ratio = increasedContrast ? 7.0 : 4.0
        let behind = sheet
        let both = base.readable { $0.contrast(with: .white) >= ratio && $0.contrast(with: behind) >= 3 }
        button = both ?? base.readable(on: [.white], ratio: ratio)
        onButton = .white
    }
}

/// A color in OKLCH, where the same lightness looks equally light in every hue.
struct ThemeColor: Equatable {
    var lightness: Double
    var chroma: Double
    var hue: Double

    static let white = ThemeColor(lightness: 1, chroma: 0, hue: 0)
    static let black = ThemeColor(lightness: 0, chroma: 0, hue: 0)

    init(lightness: Double, chroma: Double, hue: Double) {
        self.lightness = lightness
        self.chroma = chroma
        self.hue = hue
    }

    init?(hex: String) {
        let digits = hex.hasPrefix("#") ? hex.dropFirst() : hex[...]
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        let (r, g, b) = (
            Self.linear(Double(value >> 16 & 0xFF) / 255), Self.linear(Double(value >> 8 & 0xFF) / 255),
            Self.linear(Double(value & 0xFF) / 255)
        )
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let c = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        lightness = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        chroma = hypot(a, c)
        hue = atan2(c, a) * 180 / .pi
    }

    var color: Color {
        let (r, g, b) = rgb
        return Color(red: r, green: g, blue: b)
    }

    /// sRGB from 0 to 1. What a screen can't show gets less color, not another.
    var rgb: (red: Double, green: Double, blue: Double) {
        var chroma = chroma
        var value = linearRGB(chroma)
        while chroma > 0, [value.0, value.1, value.2].contains(where: { $0 < -0.0005 || $0 > 1.0005 }) {
            chroma = max(0, chroma - 0.004)
            value = linearRGB(chroma)
        }
        return (Self.encoded(value.0), Self.encoded(value.1), Self.encoded(value.2))
    }

    /// As in WCAG: from 1 to 21.
    func contrast(with other: ThemeColor) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// The closest lightness that stands out enough from all of `backgrounds`.
    func readable(on backgrounds: [ThemeColor], ratio: Double) -> ThemeColor {
        let closest = readable { color in backgrounds.allSatisfy { color.contrast(with: $0) >= ratio } }
        if let closest { return closest }
        // Nothing does; take the better of the two ends.
        func worst(_ color: ThemeColor) -> Double { backgrounds.map { color.contrast(with: $0) }.min() ?? 0 }
        return worst(.white) > worst(.black) ? .white : .black
    }

    func readable(where works: (ThemeColor) -> Bool) -> ThemeColor? {
        for step in 0...100 {
            let distance = Double(step) / 100
            for lightness in [lightness - distance, lightness + distance] where (0...1).contains(lightness) {
                let candidate = ThemeColor(lightness: lightness, chroma: chroma, hue: hue)
                if works(candidate) { return candidate }
            }
        }
        return nil
    }

    private var luminance: Double {
        let (r, g, b) = rgb
        return 0.2126 * Self.linear(r) + 0.7152 * Self.linear(g) + 0.0722 * Self.linear(b)
    }

    private func linearRGB(_ chroma: Double) -> (Double, Double, Double) {
        let a = chroma * cos(hue * .pi / 180)
        let b = chroma * sin(hue * .pi / 180)
        let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
        return (
            4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        )
    }

    private static func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func encoded(_ value: Double) -> Double {
        let value = min(max(value, 0), 1)
        return value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }
}

extension EnvironmentValues {
    @Entry var theme = Theme(hex: Theme.asleep)
}

extension View {
    /// Everything inside uses this color, in light and dark.
    func themed(_ hex: String) -> some View { modifier(Themed(hex: hex)) }
}

private struct Themed: ViewModifier {
    let hex: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let theme = Theme(
            hex: hex, dark: colorScheme == .dark, increasedContrast: contrast == .increased)
        content.environment(\.theme, theme).tint(theme.mark.color)
    }
}
