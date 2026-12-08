import Foundation

extension JSON {
    public init?(text: String) {
        var reader = Reader(scalars: Array(text.unicodeScalars))
        guard let value = reader.value(), reader.atEnd else { return nil }
        self = value
    }

    private struct Reader {
        static let maxDepth = 128
        let scalars: [Unicode.Scalar]
        var index = 0

        var atEnd: Bool {
            mutating get {
                skipSpace()
                return index == scalars.count
            }
        }

        mutating func skipSpace() {
            while index < scalars.count, [" ", "\n", "\r", "\t"].contains(scalars[index]) { index += 1 }
        }

        mutating func value(depth: Int = 0) -> JSON? {
            guard depth < Self.maxDepth else { return nil }
            skipSpace()
            guard index < scalars.count else { return nil }
            switch scalars[index] {
            case "{": return object(depth: depth + 1)
            case "[": return array(depth: depth + 1)
            case "\"": return string().map(JSON.string)
            case "t": return word("true") ? .bool(true) : nil
            case "f": return word("false") ? .bool(false) : nil
            default: return number()
            }
        }

        mutating func word(_ word: String) -> Bool {
            let letters = Array(word.unicodeScalars)
            guard index + letters.count <= scalars.count, Array(scalars[index..<index + letters.count]) == letters else { return false }
            index += letters.count
            return true
        }

        mutating func null() -> Bool {
            skipSpace()
            return word("null")
        }

        mutating func object(depth: Int) -> JSON? {
            index += 1
            var object = JSONObject()
            skipSpace()
            if index < scalars.count, scalars[index] == "}" {
                index += 1
                return .object(object)
            }
            while true {
                skipSpace()
                guard let key = string() else { return nil }
                skipSpace()
                guard index < scalars.count, scalars[index] == ":" else { return nil }
                index += 1
                if !null() {
                    guard let value = value(depth: depth) else { return nil }
                    object[key] = value
                }
                skipSpace()
                guard index < scalars.count else { return nil }
                if scalars[index] == "," { index += 1; continue }
                if scalars[index] == "}" { index += 1; return .object(object) }
                return nil
            }
        }

        mutating func array(depth: Int) -> JSON? {
            index += 1
            var values: [JSON] = []
            skipSpace()
            if index < scalars.count, scalars[index] == "]" {
                index += 1
                return .array(values)
            }
            while true {
                if !null() {
                    guard let value = value(depth: depth) else { return nil }
                    values.append(value)
                }
                skipSpace()
                guard index < scalars.count else { return nil }
                if scalars[index] == "," { index += 1; continue }
                if scalars[index] == "]" { index += 1; return .array(values) }
                return nil
            }
        }

        mutating func string() -> String? {
            guard index < scalars.count, scalars[index] == "\"" else { return nil }
            index += 1
            var out = String.UnicodeScalarView()
            while index < scalars.count {
                let scalar = scalars[index]
                index += 1
                switch scalar {
                case "\"": return String(out)
                case "\\":
                    guard index < scalars.count else { return nil }
                    let escaped = scalars[index]
                    index += 1
                    switch escaped {
                    case "\"", "\\", "/": out.append(escaped)
                    case "n": out.append("\n")
                    case "r": out.append("\r")
                    case "t": out.append("\t")
                    case "b": out.append("\u{8}")
                    case "f": out.append("\u{C}")
                    case "u":
                        guard var code = hex() else { return nil }
                        // A pair of surrogates is one character.
                        if (0xD800...0xDBFF).contains(code), word("\\u"), let low = hex(), (0xDC00...0xDFFF).contains(low) {
                            code = 0x10000 + (code - 0xD800) << 10 + (low - 0xDC00)
                        }
                        guard let decoded = Unicode.Scalar(code) else { return nil }
                        out.append(decoded)
                    default: return nil
                    }
                default:
                    guard scalar.value >= 0x20 else { return nil }
                    out.append(scalar)
                }
            }
            return nil
        }

        mutating func hex() -> UInt32? {
            guard index + 4 <= scalars.count else { return nil }
            let slice = scalars[index..<index + 4]
            guard slice.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) || ("A"..."F").contains($0) }),
                  let code = UInt32(String(String.UnicodeScalarView(slice)), radix: 16) else { return nil }
            index += 4
            return code
        }

        mutating func number() -> JSON? {
            let start = index
            if index < scalars.count, scalars[index] == "-" { index += 1 }
            guard index < scalars.count else { return nil }
            if scalars[index] == "0" {
                index += 1
            } else if ("1"..."9").contains(scalars[index]) {
                index += 1
                while index < scalars.count, ("0"..."9").contains(scalars[index]) { index += 1 }
            } else {
                return nil
            }
            var isFloat = false
            if index < scalars.count, scalars[index] == "." {
                isFloat = true
                index += 1
                let digitsStart = index
                while index < scalars.count, ("0"..."9").contains(scalars[index]) { index += 1 }
                guard index > digitsStart else { return nil }
            }
            if index < scalars.count, scalars[index] == "e" || scalars[index] == "E" {
                isFloat = true
                index += 1
                if index < scalars.count, scalars[index] == "+" || scalars[index] == "-" { index += 1 }
                let digitsStart = index
                while index < scalars.count, ("0"..."9").contains(scalars[index]) { index += 1 }
                guard index > digitsStart else { return nil }
            }
            let text = String(String.UnicodeScalarView(scalars[start..<index]))
            if !isFloat, let int = Int(text) { return .int(int) }
            guard let double = Double(text), double.isFinite else { return nil }
            return .double(double)
        }
    }
}

extension CommandError {
    public init?(answer: JSON) {
        guard let error = answer["error"], case .string(let code)? = error["code"], let known = Code(rawValue: code) else { return nil }
        var message = ""
        if case .string(let text)? = error["message"] { message = text }
        var suggestions: [String] = []
        if case .array(let values)? = error["suggestions"] {
            suggestions = values.compactMap { if case .string(let text) = $0 { text } else { nil } }
        }
        var question: Question?
        if let asked = error["question"], case .string(let kind)? = asked["kind"], case .string(let title)? = asked["title"],
           case .string(let text)? = asked["message"] {
            question = Question(kind: kind, title: title, message: text)
        }
        self.init(known, message, suggestions: suggestions, question: question)
    }
}
