import SwiftUI

/// Lightmill's design language, in short:
///
/// - **Darkroom surfaces.** Always dark, warm-neutral graphite in three steps (canvas,
///   surface, raised), so photos are the brightest thing on screen and colours read true.
/// - **One accent, ember.** A warm amber for the primary action, focus and the brand
///   mark, and nothing else. Keep and reject keep their own green and red.
/// - **Editorial type.** Serif display titles (New York) for screens and empty states;
///   SF for everything you read or tap; small expanded capitals for section labels; and
///   monospaced digits for anything that counts or measures.
/// - **Quiet controls.** Buttons and fields are drawn by Lightmill, not left to the system's
///   defaults, with hairline borders rather than shadows.
enum Theme {
    // MARK: Colour

    /// The screen behind everything.
    static let canvas = Color(hex: 0x0C0C0D)
    /// Around the photo in the editor, on every side: one flat gray with no tint, so the
    /// photo's edges and brightness are judged against the same thing all round.
    static let surround = Color(hex: surroundHex)
    /// Its sRGB code, for the preview's Metal layer.
    static let surroundHex: UInt32 = {
        #if os(macOS)
        0x262626
        #else
        0x0C0C0D   // the canvas: on iPhone the photo runs edge to edge
        #endif
    }()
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
    /// Something needs a look (an import that left raws out): a yellow, apart from the ember
    /// accent, so a warning doesn't read as the primary action.
    static let warning = Color(hex: 0xE9C445)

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

/// Lightmill's buttons. `primary` is the one main action on a screen (ember); `secondary` is
/// any other full-width action; `light` is for Sign in with Apple, which Apple asks to be
/// white on dark screens; `quiet` is a text action; `destructive` a quiet red one.
struct LightmillButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, light, quiet, destructive }
    var kind: Kind

    init(_ kind: Kind = .primary) { self.kind = kind }

    func makeBody(configuration: Configuration) -> some View {
        LightmillButton(configuration: configuration, kind: kind)
    }

    private struct LightmillButton: View {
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

/// A text field drawn in Lightmill's style: a raised, rounded well with an optional icon,
/// an ember border while focused, and a show/hide control for passwords.
struct LightmillField: View {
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
    let kind: LightmillField.Kind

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
    func lightmillPanel(padding: CGFloat = 18) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
            }
    }

    /// A list on Lightmill's canvas instead of the system's grouped grey.
    func lightmillList() -> some View {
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

/// A small capsule badge ("Free", "Lightmill Plus").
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

/// Lightmill's mark: a light mill's rotor, four vanes on a needle seen from a little above.
/// Lit faces are filled and dark faces outlined, and each vane cuts a small gap out of
/// what's behind it. It's the same drawing as the app icon (`App/Icon/AppIcon.icon`), with
/// the same pose and proportions (`LightMillRotor`). Colour it with `foregroundStyle`.
struct BrandMark: View {
    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            context.translateBy(x: (size.width - side) / 2, y: (size.height - side) / 2)
            let rotor = LightMillRotor(side: side)
            let line = side * 0.045, gap = line * 1.3

            // The needle and the arms, behind every vane.
            var spokes = Path()
            spokes.move(to: rotor.hub)
            spokes.addLine(to: rotor.foot)
            for vane in rotor.vanes {
                spokes.move(to: rotor.hub)
                spokes.addLine(to: vane.arm)
            }
            context.stroke(spokes, with: .foreground, style: StrokeStyle(lineWidth: line, lineCap: .round))

            for vane in rotor.vanes { // back to front
                let plate = Path { $0.addLines(vane.corners); $0.closeSubpath() }
                var cut = context
                cut.blendMode = .clear
                cut.fill(plate, with: .color(.black))
                cut.stroke(plate, with: .color(.black), style: StrokeStyle(lineWidth: gap * 2, lineJoin: .round))
                if vane.dark {
                    context.stroke(plate, with: .foreground, style: StrokeStyle(lineWidth: line, lineJoin: .round))
                } else {
                    context.fill(plate, with: .foreground)
                    context.stroke(plate, with: .foreground, style: StrokeStyle(lineWidth: line * 0.6, lineJoin: .round))
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// The light mill's rotor in a side × side box: turned 52° from face-on, its circle of
/// travel 0.62 as tall as it is wide, with vanes from 0.306 to 1 of the radius and 0.56
/// of it tall.
struct LightMillRotor {
    struct Vane {
        var depth: Double
        var corners: [CGPoint]
        /// Whether it shows its black face.
        var dark: Bool
        /// Where its arm meets it.
        var arm: CGPoint
    }

    let hub: CGPoint
    let foot: CGPoint
    /// Back to front.
    let vanes: [Vane]

    init(side: CGFloat) {
        let pad = 0.06, radius = Double(side) * (1 - 2 * pad) / 2
        let angle = 52 * Double.pi / 180, tilt = 0.62, inner = 0.306, height = 0.56
        let hub = CGPoint(x: side / 2, y: side * 0.40)
        func place(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: hub.x + x * radius, y: hub.y + y * radius)
        }
        self.hub = hub
        foot = CGPoint(x: hub.x, y: side * (1 - pad))
        vanes = (0..<4).map { i in
            let p = angle + Double(i) * .pi / 2, c = cos(p), s = sin(p)
            func corner(_ r: Double, _ dy: Double) -> CGPoint { place(r * c, r * s * tilt + dy) }
            return Vane(depth: s,
                        corners: [corner(inner, -height / 2), corner(1, -height / 2),
                                  corner(1, height / 2), corner(inner, height / 2)],
                        dark: c > 0,
                        arm: place(inner * c, inner * s * tilt))
        }
        .sorted { $0.depth < $1.depth }
    }
}

// MARK: - Empty states

/// What a screen shows when it has nothing in it: a mark, a serif title, one or two
/// sentences, and the actions that fill it.
struct EmptyState<Actions: View>: View {
    /// An SF Symbol; nil shows Lightmill's mark.
    var symbol: String? = nil
    let title: LocalizedStringResource
    let message: LocalizedStringResource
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
    init(symbol: String? = nil, title: LocalizedStringResource, message: LocalizedStringResource) {
        self.init(symbol: symbol, title: title, message: message, actions: { EmptyView() })
    }
}
