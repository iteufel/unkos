import SwiftUI

struct TabletopDeck: View {
    @ObservedObject var model: DesktopModel
    @State private var modifiers: Set<Int> = []
    @State private var keyPresses: [Int: KeyPress] = [:]

    private let rim = Color(red: 0.19, green: 0.30, blue: 0.42)
    private let inset = Color(red: 0.04, green: 0.07, blue: 0.12)
    private let accent = Color("AccentColor")

    var body: some View {
        GeometryReader { proxy in
            let margin = min(18, max(8, proxy.size.width * 0.025))
            let gap = min(6, max(3, proxy.size.height * 0.02))
            let padHeight = min(116, max(38, proxy.size.height * 0.28))
            let keyWidth = proxy.size.width - 2 * margin - 10
            let functionRowScale: CGFloat = 0.65
            let rowHeight = (proxy.size.height - padHeight - gap * 6 - 20) / (5 + functionRowScale)
            VStack(spacing: gap + 3) {
                VStack(spacing: gap) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        let units = row.reduce(CGFloat.zero) { $0 + $1.width }
                        let unit = (keyWidth - gap * CGFloat(row.count - 1)) / units
                        let height = index == 0 ? rowHeight * functionRowScale : rowHeight
                        HStack(spacing: gap) {
                            ForEach(row) { key in
                                keycap(key, width: unit * key.width, height: height)
                            }
                        }
                    }
                }
                .padding(5)
                .background(inset, in: .rect(cornerRadius: 9))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Linux keyboard")

                DesktopSurface(model: model, trackpad: true, keyboard: false, keyboardDismissed: {})
                    .frame(width: keyWidth * 0.43, height: padHeight)
                    .background {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(LinearGradient(colors: [rim.opacity(0.65), inset.opacity(0.8)],
                                                 startPoint: .top, endPoint: .bottom))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(.white.opacity(0.2))
                            .allowsHitTesting(false)
                    }
                    .clipShape(.rect(cornerRadius: 10))
            }
            .padding(.horizontal, margin)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background {
                RoundedRectangle(cornerRadius: 14)
                    .fill(LinearGradient(colors: [Color(red: 0.14, green: 0.21, blue: 0.31), inset],
                                         startPoint: .top, endPoint: .bottom))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(.white.opacity(0.16))
                    .allowsHitTesting(false)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .onChange(of: model.activeKeyboardLayout) { _, _ in
            modifiers.removeAll()
            keyPresses.removeAll()
        }
    }

    private func keycap(_ key: Key, width: CGFloat, height: CGFloat) -> some View {
        let highlighted = modifiers.contains(key.code)
        return Button {
            if key.isModifier {
                if !modifiers.insert(key.code).inserted { modifiers.remove(key.code) }
            } else {
                send(key.code)
            }
        } label: {
            HStack(spacing: 3) {
                Text(key.title)
                    .font(.system(size: min(14, height * 0.61), weight: .semibold))
                if let shifted = key.shifted, width > 27 {
                    Text(shifted)
                        .font(.system(size: min(9, height * 0.45), weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .padding(.horizontal, 2)
            .frame(width: width, height: height)
        }
        .buttonStyle(KeycapStyle(highlighted: highlighted, accent: accent, rim: rim) { pressed in
            if key.repeats { keyPresses[key.code] = pressed ? .pressed : nil }
        })
        .buttonRepeatBehavior(key.repeats ? .enabled : .disabled)
        .accessibilityLabel(key.spoken ?? key.title)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }

    private func send(_ code: Int) {
        let chord: [Int]
        if case .repeating(let captured) = keyPresses[code] {
            chord = captured
        } else {
            chord = modifiers.sorted()
            modifiers.removeAll()
            // Repeat actions reuse the chord from the first activation of this press.
            if keyPresses[code] != nil { keyPresses[code] = .repeating(chord) }
        }
        model.type([GuestKeys.Stroke(code: code)], extraModifiers: chord)
    }

    private enum KeyPress {
        case pressed
        case repeating([Int])
    }

    private var rows: [[Key]] {
        let german = model.activeKeyboardLayout == .de
        let numberCodes = [41] + Array(2...13)
        let numbers = german
            ? symbols(numberCodes, "^1234567890ß´", "°!\"§$%&/()=?`")
            : symbols(numberCodes, "`1234567890-=", "~!@#$%^&*()_+")
        let top = letters(16...25, german ? "QWERTZUIOP" : "QWERTYUIOP") +
            (german ? [Key(26, "Ü"), Key(27, "+", "*")] : [Key(26, "[", "{"), Key(27, "]", "}"), Key(43, "\\", "|")])
        let home = letters(30...38, "ASDFGHJKL") +
            (german ? [Key(39, "Ö"), Key(40, "Ä"), Key(43, "#", "'")] : [Key(39, ";", ":"), Key(40, "'", "\"")])
        let bottom = letters(44...50, german ? "YXCVBNM" : "ZXCVBNM") +
            (german ? [Key(51, ",", ";"), Key(52, ".", ":"), Key(53, "-", "_")]
                    : [Key(51, ",", "<"), Key(52, ".", ">"), Key(53, "/", "?")])

        return [
            [Key(1, "Esc", width: 1.3, spoken: "Escape")] +
                ([Int](59...68) + [87, 88]).enumerated().map { Key($0.element, "F\($0.offset + 1)") } +
                [Key(111, "Del", width: 1.3, spoken: "Delete")],
            numbers + [Key(14, "⌫", width: 1.7, spoken: "Backspace")],
            [Key(15, "Tab", width: 1.35)] + top,
            [Key(58, "Caps", width: 1.45, spoken: "Caps Lock")] + home +
                [Key(28, "↵", width: 1.8, spoken: "Return")],
            [Key(42, "⇧", width: 1.65, spoken: "Left Shift")] +
                (german ? [Key(86, "<", ">")] : []) + bottom +
                [Key(54, "⇧", width: 1.65, spoken: "Right Shift")],
            [Key(29, "Ctrl", width: 1.2, spoken: "Control"), Key(125, "Super", width: 1.3),
             Key(56, "Alt", width: 1.15), Key(57, " ", width: 5.2, spoken: "Space"),
             Key(100, german ? "AltGr" : "Alt", width: 1.2, spoken: german ? "Alt Graph" : "Right Alt"),
             Key(105, "←", spoken: "Left Arrow"), Key(103, "↑", spoken: "Up Arrow"),
             Key(108, "↓", spoken: "Down Arrow"), Key(106, "→", spoken: "Right Arrow")],
        ]
    }

    private func letters(_ codes: ClosedRange<Int>, _ titles: String) -> [Key] {
        zip(codes, titles).map { Key($0, String($1)) }
    }

    private func symbols(_ codes: [Int], _ titles: String, _ shifted: String) -> [Key] {
        zip(codes, zip(titles, shifted)).map { Key($0, String($1.0), String($1.1)) }
    }

    private struct Key: Identifiable {
        let code: Int
        let title: String
        let shifted: String?
        let width: CGFloat
        let spoken: String?

        var id: Int { code }
        var isModifier: Bool { [29, 42, 54, 56, 100, 125].contains(code) }
        var repeats: Bool { [14, 57, 103, 105, 106, 108, 111].contains(code) }

        init(_ code: Int, _ title: String, _ shifted: String? = nil, width: CGFloat = 1, spoken: String? = nil) {
            self.code = code
            self.title = title
            self.shifted = shifted
            self.width = width
            self.spoken = spoken
        }
    }
}

private struct KeycapStyle: ButtonStyle {
    let highlighted: Bool
    let accent: Color
    let rim: Color
    let pressChanged: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed || highlighted
        configuration.label
            .foregroundStyle(highlighted ? accent : .white)
            .background {
                RoundedRectangle(cornerRadius: 5)
                    .fill(LinearGradient(colors: pressed ? [rim, rim.opacity(0.65)] :
                                            [Color(red: 0.21, green: 0.28, blue: 0.38),
                                             Color(red: 0.10, green: 0.16, blue: 0.24)],
                                         startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(0.6), radius: 1, y: pressed ? 0 : 1)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(highlighted ? accent.opacity(0.8) : .white.opacity(0.12))
            }
            .contentShape(.rect)
            .onChange(of: configuration.isPressed) { _, pressed in pressChanged(pressed) }
    }
}
