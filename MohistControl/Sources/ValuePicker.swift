import SwiftUI

struct ValueOption<Value> {
    let value: Value
    let title: String
    let detail: String?

    init(_ value: Value, _ title: String, _ detail: String? = nil) {
        self.value = value
        self.title = title
        self.detail = detail
    }
}

// Present at the window or sheet root so a ScrollView never clips the list.
private struct OptionMenu {
    let bounds: Anchor<CGRect>
    let label: String
    let rows: [ValueOption<Int>]
    let selected: Int?
    let lock: String?
    let choose: (Int?) -> Void
}

private enum OptionMenuKey: PreferenceKey {
    static var defaultValue: OptionMenu? { nil }
    static func reduce(value: inout OptionMenu?, nextValue: () -> OptionMenu?) {
        value = nextValue() ?? value
    }
}

struct ValuePicker<Value: Equatable>: View {
    let label: String
    @Binding var selection: Value
    let options: [ValueOption<Value>]
    var lock: String?
    var fallback: String
    let borderless: Bool
    @ViewState private var expanded = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ label: String, selection: Binding<Value>, options: [ValueOption<Value>],
         lock: String? = nil, fallback: String = "暂无选项", borderless: Bool = false) {
        self.label = label
        _selection = selection
        self.options = options
        self.lock = lock
        self.fallback = fallback
        self.borderless = borderless
    }

    var body: some View {
        let light = scheme == .light
        let selected = options.firstIndex { $0.value == selection }
        let title = selected.map { options[$0].title } ?? fallback
        let ink = light ? AppTheme.ink : AppTheme.text
        Button { expanded.toggle() } label: {
            HStack(spacing: borderless ? 3 : 6) {
                Text(title).font(AppTheme.mono(12)).lineLimit(1).truncationMode(.middle)
                if !borderless { Spacer(minLength: 0) }
                Image(systemName: "chevron.down")
                    .font(.system(size: borderless ? 8 : 10, weight: borderless ? .bold : .semibold))
                    .rotationEffect(.degrees(expanded ? 180 : 0))
                    .animation(reduceMotion ? nil : AppTheme.press, value: expanded)
            }
            .padding(.horizontal, borderless ? 6 : 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: borderless ? 26 : (light ? 28 : 32))
            .foregroundStyle(ink)
            .background {
                if !borderless {
                    let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
                    shape.fill(light ? Color(white: 0.92) : AppTheme.panelLight)
                        .overlay(shape.strokeBorder(ink.opacity(expanded ? 0.66 : 0.14), lineWidth: 1))
                }
            }
        }
        .buttonStyle(QuietButtonStyle(light: light))
        .disabled(options.isEmpty)
        .accessibilityLabel(label).accessibilityValue(title)
        .accessibilityHint(lock ?? "展开选项")
        .onChange(of: enabled) { _, flag in if !flag { expanded = false } }
        .onDisappear { expanded = false }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if expanded { expanded = false }
        }
        .anchorPreference(key: OptionMenuKey.self, value: .bounds) { bounds in
            guard expanded, enabled, !options.isEmpty else { return nil }
            let rows = options.enumerated().map { ValueOption($0.offset, $0.element.title, $0.element.detail) }
            return OptionMenu(bounds: bounds, label: label, rows: rows, selected: selected, lock: lock) { index in
                expanded = false
                guard lock == nil, let index, options.indices.contains(index), index != selected else { return }
                selection = options[index].value
            }
        }
    }
}

extension View {
    func optionMenus() -> some View {
        overlayPreferenceValue(OptionMenuKey.self) { menu in
            if let menu {
                GeometryReader { area in
                    let field = area[menu.bounds]
                    let inset: CGFloat = 8
                    let below = area.size.height - field.maxY - inset
                    let above = field.minY - inset
                    let detailed = menu.rows.contains { $0.detail != nil }
                    let rowHeight: CGFloat = detailed ? 48 : 32
                    let desired = CGFloat(min(menu.rows.count, 8)) * rowHeight + 10 + (menu.lock == nil ? 0 : 32)
                    let down = below >= desired || below >= above
                    let height = min(desired, max(below, above) - 5)
                    let width = min(area.size.width - 2 * inset, max(field.width, detailed ? 264 : 212))
                    let x = min(max(inset, field.minX), area.size.width - width - inset)
                    let y = down ? field.maxY + 5 : field.minY - height - 5
                    Color.clear.contentShape(Rectangle()).onTapGesture { menu.choose(nil) }
                    OptionList(menu: menu, rowHeight: rowHeight)
                        .frame(width: width, height: max(1, height))
                        .position(x: x + width / 2, y: y + height / 2)
                }
                .transaction { $0.animation = nil }
            }
        }
    }
}

private struct OptionRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.78 : 1)
    }
}

private struct OptionList: View {
    let menu: OptionMenu
    let rowHeight: CGFloat
    @ViewState private var cursor: Int?
    @FocusState private var focused: Bool

    private func row(_ option: ValueOption<Int>) -> some View {
        let selected = option.value == menu.selected
        let highlighted = cursor == option.value && menu.lock == nil
        return Button { menu.choose(option.value) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(option.title).font(AppTheme.mono(12))
                    if let detail = option.detail {
                        Text(detail).font(.system(size: 11)).foregroundStyle(highlighted ? AppTheme.graphite : AppTheme.dim)
                    }
                }
                .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if selected { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)) }
            }
            .padding(.horizontal, 11).frame(height: rowHeight)
            .foregroundStyle(highlighted ? AppTheme.ink : AppTheme.bright)
            .background(highlighted ? AppTheme.paper : (selected ? AppTheme.action : AppTheme.panel),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(OptionRowStyle()).focusable(false)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(menu.lock != nil)
        .onContinuousHover { position in
            if case .active = position, menu.lock == nil, cursor != option.value { cursor = option.value }
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(menu.rows, id: \.value) { option in row(option) }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .onAppear {
                    cursor = menu.selected ?? 0
                    scroll.scrollTo(cursor ?? 0, anchor: .center)
                    focused = true
                }
                .onChange(of: cursor) { _, index in
                    if let index { scroll.scrollTo(index) }
                }
            }
            if let lock = menu.lock {
                Label(lock, systemImage: "lock").font(.system(size: 11)).foregroundStyle(AppTheme.silver)
                    .frame(height: 32).frame(maxWidth: .infinity)
            }
        }
        .padding(5).background(AppTheme.panel).clipShape(shape)
        .overlay(shape.strokeBorder(Color(white: 0.32), lineWidth: 1))
        .shadow(color: .black.opacity(0.30), radius: 12, y: 6)
        .focusable().focusEffectDisabled().focused($focused)
        .onKeyPress(keys: [.upArrow, .downArrow]) { event in
            let next = (cursor ?? 0) + (event.key == .upArrow ? -1 : 1)
            cursor = min(max(0, next), menu.rows.count - 1)
            return .handled
        }
        .onKeyPress(.escape) { menu.choose(nil); return .handled }
        .onKeyPress(.return) { menu.choose(cursor); return .handled }
        .onKeyPress(.space) { menu.choose(cursor); return .handled }
        .onExitCommand { menu.choose(nil) }
        .accessibilityElement(children: .contain).accessibilityLabel(menu.label)
    }
}
