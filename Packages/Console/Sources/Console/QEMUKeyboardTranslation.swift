import Foundation

struct QEMUKeyStroke {
    let key: String
    var shift = false
    var altGr = false
}

enum QEMUKeyboardTranslation {
    private static func makeMap(spanish: Bool) -> [Character: QEMUKeyStroke] {
        var map: [Character: QEMUKeyStroke] = [:]
        func row(_ keys: [String], _ plain: String, _ shifted: String) {
            for (key, character) in zip(keys, plain) {
                map[character] = QEMUKeyStroke(key: key)
            }
            for (key, character) in zip(keys, shifted) {
                map[character] = QEMUKeyStroke(key: key, shift: true)
            }
        }
        for letter in "abcdefghijklmnopqrstuvwxyz" {
            let key = String(letter)
            map[letter] = QEMUKeyStroke(key: key)
            map[Character(key.uppercased())] = QEMUKeyStroke(key: key, shift: true)
        }
        let digits = Array("1234567890").map(String.init) + ["minus", "equal"]
        if spanish {
            row(digits, "1234567890'¡", "!\u{22}·$%&/()=?¿")
            row(["semicolon", "backslash", "grave_accent"], "ñçº", "ÑÇª")
            row(["comma", "dot", "slash", "less", "bracket_right"], ",.-<+", ";:_>*")
            for (character, key) in [
                (Character("@"), "2"), ("#", "3"), ("€", "e"), ("[", "bracket_left"),
                ("]", "bracket_right"), ("{", "apostrophe"), ("}", "backslash"),
                ("\\", "grave_accent"), ("|", "1"), ("~", "4")
            ] {
                map[character] = QEMUKeyStroke(key: key, altGr: true)
            }
        } else {
            row(digits, "1234567890-=", "!@#$%^&*()_+")
            row(["bracket_left", "bracket_right", "backslash"], "[]\\", "{}|")
            row(["semicolon", "apostrophe", "grave_accent"], ";'\u{60}", ":\u{22}~")
            row(["comma", "dot", "slash"], ",./", "<>?")
        }
        map[" "] = QEMUKeyStroke(key: "spc")
        return map
    }

    private static let us = makeMap(spanish: false)
    private static let spanish = makeMap(spanish: true)

    static func stroke(for character: Character, layout: QEMUGuestKeyboardLayout) -> QEMUKeyStroke? {
        (layout == .spanish ? spanish : us)[character]
    }
}
