import SwiftUI

// Command Line Tools supports SwiftUI.State but ships without the State macro plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

enum AppTheme {
    static let bg = Color(white: 0.054)
    static let panel = Color(white: 0.091)
    static let panelLight = Color(white: 0.14)
    static let line = Color.white.opacity(0.18)
    static let text = Color(white: 0.945)
    static let dim = Color(white: 0.68)
    static let silver = Color(white: 0.845)
    static let bright = Color.white
    static let emphasis = Color(white: 0.90)
    static let action = Color(white: 0.29)
    static let paper = Color(white: 0.94)
    static let ink = Color(white: 0.048)
    static let graphite = Color(white: 0.32)
    static let selection = Animation.smooth(duration: 0.42)
    static let layout = Animation.smooth(duration: 0.68)
    static let press = Animation.timingCurve(0.12, 0.73, 0.24, 1, duration: 0.18)

    static func display(_ size: CGFloat) -> Font { .custom("Futura-Bold", size: size) }
    static func figures(_ size: CGFloat) -> Font { .custom("DINAlternate-Bold", size: size) }
    static func mono(_ size: CGFloat = 11) -> Font { .custom("PTMono-Regular", size: size) }
    static func label(_ size: CGFloat, bold: Bool = false) -> Font {
        .custom(bold ? "HiraginoSansGB-W6" : "HiraginoSansGB-W3", size: size)
    }
}

struct Hairline: View {
    var color = AppTheme.line
    var body: some View { Rectangle().fill(color).frame(height: 0.75) }
}

// A shared stack keeps the departing content visible as the next page settles.
private struct PageTransition<Selection: Hashable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let selection: Selection

    func body(content: Content) -> some View {
        ZStack(alignment: .topLeading) {
            content.id(selection).transition(.opacity)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: selection)
    }
}

extension View {
    func pageTransition(on selection: some Hashable) -> some View {
        modifier(PageTransition(selection: selection))
    }
}

enum TreeMark {
    static let image: NSImage? = Bundle.main.url(forResource: "Silver-0", withExtension: "png").flatMap(NSImage.init(contentsOf:))
}

struct SectionHeading: View {
    let title: String
    let detail: String

    init(_ title: String, detail: String) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 20) {
            Text(title).font(AppTheme.display(40)).tracking(-1.6).foregroundStyle(AppTheme.text)
                .fixedSize().accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Text(detail).font(AppTheme.mono()).foregroundStyle(AppTheme.dim)
                .lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 26).padding(.top, 18).padding(.bottom, 16)
    }
}

struct SectionSwitch: View {
    let items: [String]
    @Binding var selection: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var space

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items.indices, id: \.self) { index in
                let active = selection == index
                Button { selection = index } label: {
                    Text(items[index]).font(AppTheme.label(12, bold: active))
                        .foregroundStyle(active ? AppTheme.ink : AppTheme.silver)
                        .padding(.horizontal, 14).frame(height: 31)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(AppTheme.paper)
                                    .matchedGeometryEffect(id: "selected", in: space)
                            }
                        }
                }
                .buttonStyle(QuietButtonStyle(light: active, radius: 6))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(3)
        .background(AppTheme.panelLight, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .animation(reduceMotion ? nil : AppTheme.selection, value: selection)
    }
}

extension View {
    func sectionSpacing() -> some View {
        padding(.top, 18).padding(.bottom, 5).overlay(alignment: .top) { Hairline() }
    }

    func valueField() -> some View {
        padding(.horizontal, 10).frame(minHeight: 32)
            .foregroundStyle(AppTheme.text)
            .background(AppTheme.panelLight, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

struct CheckControl: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        let mark = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
        Button { configuration.isOn.toggle() } label: {
            mark.fill(configuration.isOn ? AppTheme.paper : AppTheme.panelLight)
                .overlay(mark.strokeBorder(configuration.isOn ? AppTheme.paper : Color(white: 0.52), lineWidth: 1))
                .overlay {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(AppTheme.ink).opacity(configuration.isOn ? 1 : 0)
                }
                .frame(width: 18, height: 18)
                .animation(reduceMotion ? nil : AppTheme.press, value: configuration.isOn)
                .frame(width: 32, height: 28)
        }
        .buttonStyle(QuietButtonStyle())
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox) }
    }
}

struct ChoiceStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(AppTheme.label(11.5, bold: selected))
            .foregroundStyle(selected ? AppTheme.ink : AppTheme.silver)
            .frame(maxWidth: .infinity, minHeight: 31)
            .background(selected ? AppTheme.paper : AppTheme.panelLight,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .modifier(ButtonFeedback(pressed: configuration.isPressed, wash: selected ? .black : .white))
            .animation(reduceMotion ? nil : AppTheme.press, value: selected)
    }
}

private struct ButtonFeedback: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @ViewState private var hovered = false
    let pressed: Bool
    var wash: Color = .white
    var radius: CGFloat = 7

    func body(content: Content) -> some View {
        let outline = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.contentShape(outline)
            .overlay(outline.fill(wash.opacity(hovered && enabled ? 0.105 : 0)).allowsHitTesting(false))
            .scaleEffect(pressed && !reduceMotion ? 0.975 : 1)
            .opacity(!enabled ? 0.5 : (pressed ? 0.76 : 1))
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : AppTheme.press, value: hovered)
            .animation(reduceMotion ? nil : AppTheme.press, value: pressed)
    }
}

struct QuietButtonStyle: ButtonStyle {
    var light = false
    var radius: CGFloat = 7
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(ButtonFeedback(pressed: configuration.isPressed, wash: light ? .black : .white, radius: radius))
    }
}

struct SoftButtonStyle: ButtonStyle {
    var tint: Color = AppTheme.silver
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(tint)
            .padding(.horizontal, 12).frame(minWidth: 32, minHeight: 30)
            .background(AppTheme.panelLight, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .modifier(ButtonFeedback(pressed: configuration.isPressed))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(AppTheme.ink)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(AppTheme.paper, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .modifier(ButtonFeedback(pressed: configuration.isPressed, wash: .black))
    }
}

struct PlayerMark: View {
    let name: String
    let online: Bool

    var body: some View {
        Canvas { context, size in
            // An unframed pixel face with a stable hairline and eyes for each name.
            let bits = name.lowercased().utf8.reduce(UInt32(5381)) { ($0 &* 33) ^ UInt32($1) }
            let unit = size.width / 8
            for y in 0..<8 {
                for x in 0..<8 {
                    if (x == 0 || x == 7) && (y == 0 || y == 7) { continue }
                    let fringe = Int(bits >> x & 1) + 2
                    let eye = (x == 2 || x == 5) && y == 4
                    let mouth = (x == 3 || x == 4) && y == 6
                    let shade = y < fringe ? 0.45 : (eye || mouth ? 0.12 : 0.87)
                    let square = CGRect(x: CGFloat(x) * unit, y: CGFloat(y) * unit, width: unit, height: unit)
                    context.fill(Path(square), with: .color(Color(white: shade)), style: FillStyle(antialiased: false))
                }
            }
        }
        .opacity(online ? 1 : 0.68)
        .accessibilityHidden(true)
    }
}
