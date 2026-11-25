import Foundation

/// Finds the start of a cue in orb's growing transcript (drawing-engine.md section 8.2).
public enum CueMatch {
    public static let longWord = 5
    public static let maxGap = 2

    private static let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                               "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
                               "eighteen", "nineteen"]
    private static let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

    /// Lowercase words with punctuation and accents gone and digits spoken ("3" is "three").
    public static func tokens(_ text: String) -> [String] {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "")
        var out: [String] = []
        var word = ""
        func flush() {
            guard !word.isEmpty else { return }
            if word.allSatisfy(\.isNumber) { out += spoken(word) } else { out.append(word) }
            word = ""
        }
        for c in folded {
            if c.isLetter || c.isNumber {
                if let last = word.last, last.isNumber != c.isNumber { flush() }
                word.append(contentsOf: c.lowercased())
            } else {
                flush()
            }
        }
        flush()
        return out
    }

    private static func spoken(_ digits: String) -> [String] {
        guard digits.count <= 3, let n = Int(digits) else { return digits.map { ones[Int(String($0)) ?? 0] } }
        if n < 20 { return [ones[n]] }
        if n < 100 { return n % 10 == 0 ? [tens[n / 10]] : [tens[n / 10], ones[n % 10]] }
        return [ones[n / 100], "hundred"] + (n % 100 == 0 ? [] : spoken(String(n % 100)))
    }

    /// Whether `heard` is the cue token: the same word, or one slip away when the cue word is long enough to risk it.
    static func same(_ cue: String, _ heard: String) -> Bool {
        cue == heard || (cue.count >= longWord && withinOneEdit(Array(cue), Array(heard)))
    }

    private static func withinOneEdit(_ a: [Character], _ b: [Character]) -> Bool {
        guard abs(a.count - b.count) <= 1 else { return false }
        var i = 0
        while i < a.count, i < b.count, a[i] == b[i] { i += 1 }
        if i == a.count || i == b.count { return true }
        if a.count == b.count { return a[(i + 1)...] == b[(i + 1)...] }
        return a.count > b.count ? a[(i + 1)...] == b[i...] : a[i...] == b[(i + 1)...]
    }

    /// The index just past the cue's first two words (the whole cue when it has fewer) in `words`, looking only at
    /// `cursor` and after. Either of the two may be separated by up to `maxGap` filler words.
    public static func find(_ cue: [String], in words: [String], after cursor: Int = 0) -> Int? {
        let head = Array(cue.prefix(2))
        guard let first = head.first, cursor < words.count else { return nil }
        for start in max(cursor, 0)..<words.count where same(first, words[start]) {
            guard head.count == 2 else { return start + 1 }
            let reach = min(start + 1 + maxGap, words.count - 1)
            if start + 1 <= reach, let j = (start + 1...reach).first(where: { same(head[1], words[$0]) }) { return j + 1 }
        }
        return nil
    }
}
