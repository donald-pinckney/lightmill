import SwiftUI

/// Scenic's design language. The reasoning is in `docs/design-language.md`; in short:
///
/// - **Darkroom surfaces.** Always dark, warm-neutral graphite in three steps (canvas,
///   surface, raised), so photos are the brightest thing on screen and colours read true.
/// - **One accent, ember.** A warm amber for the primary action, focus and the brand
///   mark, and nothing else. Keep and reject keep their own green and red.
/// - **Editorial type.** Serif display titles (New York) for screens and empty states;
///   SF for everything you read or tap; small expanded capitals for section labels; and
///   monospaced digits for anything that counts or measures.
/// - **Quiet controls.** Buttons and fields are drawn by Scenic, not left to the system's
///   defaults, with hairline borders rather than shadows.
enum Theme {
    // MARK: Colour

    /// The screen behind everything.
    static let canvas = Color(hex: 0x0C0C0D)
    /// Panels and grouped content.
    static let surface = Color(hex: 0x161618)
    /// Fields and controls on a surface.
    static let raised = Color(hex: 0x202023)
    static let hairline = Color.white.opacity(0.08)
    static let hairlineStrong = Color.white.opacity(0.16)

    /// Text: warm white, then two greys.
    static let ink = Color(hex: 0xF2EEE7)
    static let inkSecondary = Color(hex: 0xA19C93)
    static let inkTertiary = Color(hex: 0x6A665F)

    /// Ember: the one accent.
    static let accent = Color(hex: 0xF0A13A)
    /// Text and icons on the accent.
    static let onAccent = Color(hex: 0x1C1307)

    static let keep = Color(hex: 0x7DC383)
    static let reject = Color(hex: 0xE7675D)

    // MARK: Shape

    enum Radius {
        static let control: CGFloat = 12
        static let panel: CGFloat = 18
    }

    // MARK: Type

    /// Screen and empty-state titles.
    static func display(_ style: Font.TextStyle = .largeTitle) -> Font {
        .system(style, design: .serif, weight: .semibold)
    }

    /// Section labels ("SYNC", "PLAN"): small, wide capitals. Use with `SectionLabel`.
    static let eyebrow = Font.system(.caption2, weight: .semibold).width(.expanded)
}

extension Color {
    /// An sRGB colour from 0xRRGGBB.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

// MARK: - Buttons

/// Scenic's buttons. `primary` is the one main action on a screen (ember); `secondary` is
/// any other full-width action; `light` is for Sign in with Apple, which Apple asks to be
/// white on dark screens; `quiet` is a text action; `destructive` a quiet red one.
struct ScenicButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, light, quiet, destructive }
    var kind: Kind

    init(_ kind: Kind = .primary) { self.kind = kind }

    func makeBody(configuration: Configuration) -> some View {
        ScenicButton(configuration: configuration, kind: kind)
    }

    private struct ScenicButton: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.body.weight(.semibold))
                .labelStyle(ButtonLabelStyle())
                .foregroundStyle(foreground)
                .frame(maxWidth: isFullWidth ? .infinity : nil, minHeight: isFullWidth ? 50 : 36)
                .padding(.horizontal, isFullWidth ? 18 : 4)
                .background {
                    if isFullWidth {
                        RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).fill(background)
                    }
                }
                .overlay {
                    if kind == .secondary {
                        RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                            .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
                    }
                }
                .contentShape(Rectangle())
                .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.5)
                .scaleEffect(configuration.isPressed && isFullWidth ? 0.985 : 1)
                .animation(.snappy(duration: 0.15), value: configuration.isPressed)
        }

        var isFullWidth: Bool { kind == .primary || kind == .secondary || kind == .light }

        var foreground: Color {
            switch kind {
            case .primary: Theme.onAccent
            case .secondary: Theme.ink
            case .light: .black
            case .quiet: Theme.accent
            case .destructive: Theme.reject
            }
        }

        var background: Color {
            switch kind {
            case .primary: Theme.accent
            case .secondary: Theme.raised
            case .light: .white
            case .quiet, .destructive: .clear
            }
        }
    }

    /// Icon and title side by side, a little apart.
    private struct ButtonLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 9) {
                configuration.icon
                configuration.title
            }
        }
    }
}

// MARK: - Fields

/// A text field drawn in Scenic's style: a raised, rounded well with an optional icon,
/// an ember border while focused, and a show/hide control for passwords.
struct ScenicField: View {
    enum Kind { case plain, email, password, newPassword }

    let placeholder: String
    @Binding var text: String
    var kind: Kind = .plain
    var symbol: String? = nil
    var submit: (() -> Void)? = nil
    /// Told when the field gains or loses focus, so a form can scroll it clear of the
    /// keyboard.
    var focusChanged: ((Bool) -> Void)? = nil

    @FocusState private var focused: Bool
    @State private var revealed = false

    var body: some View {
        HStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.body)
                    .foregroundStyle(focused ? Theme.accent : Theme.inkTertiary)
                    .frame(width: 22)
            }
            input
                .focused($focused)
                .foregroundStyle(Theme.ink)
                .tint(Theme.accent)
                .onSubmit { submit?() }
            if isSecure && !text.isEmpty {
                Button { revealed.toggle() } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.inkTertiary)
                .accessibilityLabel(revealed ? "Hide password" : "Show password")
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 50)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .strokeBorder(focused ? Theme.accent : Theme.hairline, lineWidth: focused ? 1.5 : 1)
        }
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .animation(.easeOut(duration: 0.15), value: focused)
        .onChange(of: focused) { _, isFocused in focusChanged?(isFocused) }
    }

    var isSecure: Bool { kind == .password || kind == .newPassword }

    var prompt: Text { Text(placeholder).foregroundStyle(Theme.inkTertiary) }

    @ViewBuilder
    var input: some View {
        if isSecure && !revealed {
            SecureField("", text: $text, prompt: prompt).modifier(FieldTraits(kind: kind))
        } else {
            TextField("", text: $text, prompt: prompt).modifier(FieldTraits(kind: kind))
        }
    }
}

/// Keyboard, AutoFill and capitalisation for each kind of field.
private struct FieldTraits: ViewModifier {
    let kind: ScenicField.Kind

    @ViewBuilder
    func body(content: Content) -> some View {
        switch kind {
        case .plain:
            content
        case .email:
            content
                .textContentType(.username)
                #if os(iOS)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
        case .password:
            content
                .textContentType(.password)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
        case .newPassword:
            content
                #if os(iOS)
                .textContentType(.newPassword)
                .textInputAutocapitalization(.never)
                #else
                .textContentType(.password)
                #endif
                .autocorrectionDisabled()
        }
    }
}

// MARK: - Labels, panels, dividers

/// A section label: small, wide, spaced capitals in the tertiary ink.
struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(Theme.eyebrow)
            .tracking(1.4)
            .foregroundStyle(Theme.inkTertiary)
    }
}

extension View {
    /// A panel: the surface colour, rounded, with a hairline edge.
    func scenicPanel(padding: CGFloat = 18) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
            }
    }

    /// A list on Scenic's canvas instead of the system's grouped grey.
    func scenicList() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(Theme.canvas)
    }
}

/// A hairline with a word in the middle ("or").
struct LabeledDivider: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(spacing: 12) {
            Rectangle().fill(Theme.hairlineStrong).frame(height: 1)
            Text(text).font(.footnote).foregroundStyle(Theme.inkTertiary)
            Rectangle().fill(Theme.hairlineStrong).frame(height: 1)
        }
    }
}

/// A small capsule badge ("Free", "Scenic Plus").
struct Pill: View {
    let text: String
    var prominent = false

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 9).padding(.vertical, 3)
            .foregroundStyle(prominent ? Theme.onAccent : Theme.inkSecondary)
            .background(prominent ? Theme.accent : Theme.raised, in: Capsule())
    }
}

/// A line of feedback under a form: an error in red, or a note in the secondary ink.
struct FormMessage: View {
    let text: String
    var isError = true

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "info.circle.fill")
        }
        .font(.footnote)
        .foregroundStyle(isError ? Theme.reject : Theme.inkSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
    }
}

// MARK: - Brand

/// Scenic's mark: an aperture of six blades in a ring, drawn as strokes so it stays crisp
/// at any size. Colour it with `foregroundStyle`.
struct BrandMark: View {
    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width, g.size.height)
            ApertureShape()
                .stroke(style: StrokeStyle(lineWidth: max(1, side / 15), lineCap: .round, lineJoin: .round))
                .frame(width: side, height: side)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// A ring, with each edge of an inner hexagon carried on until it meets the ring.
struct ApertureShape: Shape {
    var blades = 6

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        let inner = outer * 0.42
        var path = Path()
        path.addEllipse(in: CGRect(x: c.x - outer, y: c.y - outer, width: outer * 2, height: outer * 2))
        let corners: [CGPoint] = (0..<blades).map { i in
            let angle = CGFloat(i) / CGFloat(blades) * 2 * .pi - .pi / 2
            return CGPoint(x: c.x + inner * cos(angle), y: c.y + inner * sin(angle))
        }
        for i in 0..<blades {
            let a = corners[i], b = corners[(i + 1) % blades]
            let dx = b.x - a.x, dy = b.y - a.y
            let length = (dx * dx + dy * dy).squareRoot()
            let ux = dx / length, uy = dy / length
            // Where the line through a and b leaves the ring, past b.
            let fx = b.x - c.x, fy = b.y - c.y
            let half = fx * ux + fy * uy
            let t = -half + (half * half - (fx * fx + fy * fy - outer * outer)).squareRoot()
            path.move(to: a)
            path.addLine(to: CGPoint(x: b.x + t * ux, y: b.y + t * uy))
        }
        return path
    }
}

// MARK: - Empty states

/// What a screen shows when it has nothing in it: a mark, a serif title, one or two
/// sentences, and the actions that fill it.
struct EmptyState<Actions: View>: View {
    /// An SF Symbol; nil shows Scenic's mark.
    var symbol: String? = nil
    let title: String
    let message: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                content.frame(minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    var content: some View {
        VStack(spacing: 0) {
            Group {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 38, weight: .light))
                } else {
                    BrandMark().frame(width: 56, height: 56)
                }
            }
            .foregroundStyle(Theme.accent)
            .padding(.bottom, 26)

            Text(title)
                .font(Theme.display(.title))
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.callout)
                .foregroundStyle(Theme.inkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            VStack(spacing: 10) { actions() }
                .frame(maxWidth: 320)
                .padding(.top, 30)
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 48)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity)
    }
}

extension EmptyState where Actions == EmptyView {
    init(symbol: String? = nil, title: String, message: String) {
        self.init(symbol: symbol, title: title, message: message, actions: { EmptyView() })
    }
}
