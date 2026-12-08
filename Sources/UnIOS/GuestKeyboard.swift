import Foundation
import GameController

enum GuestKeyboardLayout: String, CaseIterable {
    case us, de

    static var systemDefault: Self {
        Locale.current.language.languageCode?.identifier == "de" ? .de : .us
    }

    var title: String {
        switch self {
        case .us: "English (US) · QWERTY"
        case .de: "Deutsch · QWERTZ"
        }
    }
}

enum GuestKeys {
    struct Stroke {
        let code: Int
        var modifier: Int? = nil
    }

    private static let letters = [30, 48, 46, 32, 18, 33, 34, 35, 23, 36, 37, 38, 50, 49, 24, 25, 16, 19, 31, 20, 22, 47, 17, 45, 21, 44]
    private static let common: [Character: Stroke] = ["\n": Stroke(code: 28), "\r": Stroke(code: 28),
                                                      "\t": Stroke(code: 15), " ": Stroke(code: 57)]
    private static let us = symbols([
        (2, "1!"), (3, "2@"), (4, "3#"), (5, "4$"), (6, "5%"), (7, "6^"), (8, "7&"), (9, "8*"), (10, "9("), (11, "0)"),
        (12, "-_"), (13, "=+"), (26, "[{"), (27, "]}"), (43, "\\|"), (39, ";:"), (40, "'\""), (41, "`~"),
        (51, ",<"), (52, ".>"), (53, "/?"),
    ])
    private static let de = symbols([
        (2, "1!"), (3, "2\"²"), (4, "3§³"), (5, "4$"), (6, "5%"), (7, "6&"), (8, "7/{"), (9, "8(["), (10, "9)]"), (11, "0=}"),
        (12, "ß?\\"), (26, "üÜ"), (27, "+*~"), (43, "#'"), (39, "öÖ"), (40, "äÄ"),
        (51, ",;"), (52, ".:"), (53, "-_"), (86, "<>|"), (16, "qQ@"), (18, "eE€"), (50, "mMµ"),
    ])

    private static func symbols(_ layers: [(Int, String)]) -> [Character: Stroke] {
        let modifiers: [Int?] = [nil, 42, 100]
        var map: [Character: Stroke] = [:]
        for (code, characters) in layers {
            for (modifier, character) in zip(modifiers, characters) {
                map[character] = Stroke(code: code, modifier: modifier)
            }
        }
        return map
    }

    static func text(_ character: Character, layout: GuestKeyboardLayout) -> [Stroke] {
        if let stroke = common[character] { return [stroke] }
        let symbols = layout == .de ? de : us
        if let stroke = symbols[character] { return [stroke] }
        if layout == .de {
            // German XKB uses dead keys for these standalone characters and accents.
            let dead: [Character: Stroke] = ["^": Stroke(code: 41), "´": Stroke(code: 13), "`": Stroke(code: 13, modifier: 42)]
            if let stroke = dead[character] { return [stroke, Stroke(code: 57)] }
            let decomposition = Array(String(character).decomposedStringWithCanonicalMapping.unicodeScalars)
            if decomposition.count == 2,
               let accent = ["\u{301}": "´", "\u{300}": "`", "\u{302}": "^"][String(decomposition[1])],
               let stroke = dead[Character(accent)] {
                let base = text(Character(String(decomposition[0])), layout: layout)
                if !base.isEmpty { return [stroke] + base }
            }
        }
        guard let value = character.asciiValue else { return [] }
        let uppercase = (65...90).contains(value)
        let lower = uppercase ? value + 32 : value
        guard (97...122).contains(lower) else { return [] }
        let index = Int(lower - 97)
        let key = layout == .de && (index == 24 || index == 25) ? letters[index == 24 ? 25 : 24] : letters[index]
        return [Stroke(code: key, modifier: uppercase ? 42 : nil)]
    }

    /// USB keyboard usages describe physical positions, independent of the selected keymap.
    static func hardware(_ usage: Int) -> Int? {
        if (4...29).contains(usage) { return letters[usage - 4] }
        if (30...39).contains(usage) { return usage - 28 }
        if (58...67).contains(usage) { return usage + 1 }
        if (104...115).contains(usage) { return usage + 79 }
        return [
            40: 28, 41: 1, 42: 14, 43: 15, 44: 57, 45: 12, 46: 13, 47: 26, 48: 27,
            49: 43, 50: 43, 51: 39, 52: 40, 53: 41, 54: 51, 55: 52, 56: 53, 57: 58,
            68: 87, 69: 88, 70: 99, 71: 70, 72: 119, 73: 110, 74: 102, 75: 104, 76: 111,
            77: 107, 78: 109, 79: 106, 80: 105, 81: 108, 82: 103, 83: 69, 84: 98, 85: 55,
            86: 74, 87: 78, 88: 96, 89: 79, 90: 80, 91: 81, 92: 75, 93: 76, 94: 77,
            95: 71, 96: 72, 97: 73, 98: 82, 99: 83, 100: 86, 101: 127, 102: 116, 103: 117,
            116: 134, 117: 138, 118: 130, 119: 132, 120: 128, 121: 129, 122: 131, 123: 137,
            124: 133, 125: 135, 126: 136, 127: 113, 128: 115, 129: 114, 133: 121,
            135: 89, 136: 93, 137: 124, 138: 92, 139: 94, 140: 95,
            144: 122, 145: 123, 146: 90, 147: 91, 148: 85,
            224: 29, 225: 42, 226: 56, 227: 125, 228: 97, 229: 54, 230: 100, 231: 126,
        ][usage]
    }
}

@MainActor
final class HardwareKeyboard {
    private let send: (Int, Bool) -> Void
    private var input: GCKeyboardInput?
    private var held: [Int: Int] = [:]
    private var observers: [any NSObjectProtocol] = []

    var active = true {
        didSet { if oldValue && !active { release() } }
    }
    var connected: Bool { input != nil }
    var pressed: Set<Int> { Set(held.values) }

    init(send: @escaping (Int, Bool) -> Void) {
        self.send = send
        for name in [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.attach() }
            })
        }
        attach()
    }

    private func attach() {
        let keyboard = GCKeyboard.coalesced
        let next = keyboard?.keyboardInput
        guard input !== next else { return }
        release()
        input?.keyChangedHandler = nil
        input = next
        keyboard?.handlerQueue = .main
        next?.keyChangedHandler = { [weak self] input, _, code, pressed in
            MainActor.assumeIsolated {
                guard let self, self.active, self.input === input else { return }
                self.event(usage: Int(code.rawValue), down: pressed)
            }
        }
    }

    func event(usage: Int, down: Bool) {
        guard active, let code = GuestKeys.hardware(usage) else { return }
        if down {
            guard held[usage] == nil else { return }
            if !held.values.contains(code) { send(code, true) }
            held[usage] = code
        } else if held.removeValue(forKey: usage) != nil, !held.values.contains(code) {
            send(code, false)
        }
    }

    func release() {
        for code in pressed.sorted(by: >) { send(code, false) }
        held.removeAll()
    }

    func stop() {
        release()
        input?.keyChangedHandler = nil
        input = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }
}
