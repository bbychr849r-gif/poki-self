import Foundation

enum MessageScrollTarget {
    // Read the quantity in the navigation command’s target position. A quantity in arbitrary
    // text (including a message to send) never enters the scroll state machine.
    static func messageCount(in request: String) -> Int? {
        let text = request.folding(options: .widthInsensitive, locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".。!！?？")))
            .lowercased()
        let scanner = Scanner(string: text)
        if text.first?.isASCII == true, text.first?.isLetter == true {
            return englishTarget(scanner)
        }
        return chineseTarget(scanner)
    }

    private static let chineseNumerals = CharacterSet(charactersIn: "0123456789零〇一二两兩三四五六七八九十百千万萬亿億")

    private static func chineseTarget(_ scanner: Scanner) -> Int? {
        _ = scanner.take(["请", "請"])
        _ = scanner.take(["帮我", "幫我"])
        _ = scanner.take(["这次", "這次"])
        _ = scanner.scanString("只")
        if scanner.scanString("在") != nil {
            let ends = CharacterSet(charactersIn: "里裡內内中").union(.punctuationCharacters)
            guard scanner.scanUpToCharacters(from: ends) != nil,
                  scanner.take(["里", "裡", "內", "内", "中"]) else { return nil }
            _ = scanner.take([",", "，"])
        }
        // A per-gesture limit is independent of the message to stop at.
        if scanner.take(["每次"]) {
            _ = scanner.take(["最多"])
            guard scanner.take(["滑动", "滑動", "翻", "滑"]),
                  scanner.scanCharacters(from: chineseNumerals) != nil,
                  scanner.take(["屏", "页", "頁"]), scanner.take([",", "，"]) else { return nil }
        }
        if scanner.take(["上述", "当前", "當前"]) {
            guard scanner.take(["群聊", "聊天", "对话", "對話"]) else { return nil }
            _ = scanner.take(["里", "裡", "中"])
            _ = scanner.take([",", "，"])
        } else {
            _ = scanner.take(["往上", "向上", "往前", "向前", "往回"])
            guard scanner.take(["滚动", "滾動", "滑动", "滑動", "翻", "滑", "去", "回"]) else { return nil }
            _ = scanner.take([",", "，"])
        }
        _ = scanner.take(["直到", "到"])
        _ = scanner.take(["最近的", "最近", "前"])
        _ = scanner.take(["第"])
        guard let number = scanner.scanCharacters(from: chineseNumerals),
              scanner.take(["条", "條", "则", "則"]) else { return nil }
        _ = scanner.take(["群聊", "私聊", "聊天"])
        _ = scanner.take(["消息", "信息", "讯息", "訊息", "记录", "記錄", "紀錄"])
        _ = scanner.take(["之前", "以前", "前"])
        _ = scanner.scanString("就停")
        guard scanner.isAtEnd else { return nil }
        return integer(number[...])
    }

    private static let englishNumerals: Set<Substring> = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty",
        "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand", "million", "and",
    ]

    private static func englishTarget(_ scanner: Scanner) -> Int? {
        _ = scanner.scanString("please ")
        guard scanner.take(["scroll ", "go back ", "go to the message "]) else { return nil }
        _ = scanner.take(["up ", "back "])
        _ = scanner.take(["through ", "by ", "to "])
        _ = scanner.take(["the last ", "the previous ", "the "])
        let words = scanner.string[scanner.currentIndex...].split(whereSeparator: \.isWhitespace)
        let numberWords = words.prefix { word in
            word.split(separator: "-").allSatisfy { englishNumerals.contains($0) }
        }
        let number: String
        if numberWords.isEmpty {
            guard let digits = scanner.scanCharacters(from: CharacterSet(charactersIn: "0123456789,")),
                  digits.split(separator: ",", omittingEmptySubsequences: false).dropFirst().allSatisfy({ $0.count == 3 })
            else { return nil }
            number = digits
        } else {
            for word in numberWords { _ = scanner.scanString(String(word)) }
            number = numberWords.joined(separator: " ")
        }
        _ = scanner.take(["older ", "previous ", "earlier "])
        _ = scanner.take(["chat ", "text "])
        guard scanner.take(["messages", "message", "msgs", "msg"]) else { return nil }
        _ = scanner.take(["earlier", "up", "back"])
        if !scanner.isAtEnd {
            guard scanner.take(["in ", "on ", "from "]), !scanner.isAtEnd else { return nil }
        }
        return integer(number[...])
    }

    private static func integer(_ words: Substring) -> Int? {
        if let value = Int(words.replacingOccurrences(of: ",", with: "")) { return value > 0 ? value : nil }
        if let first = words.first, first.isASCII, first.isLetter {
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "en_US")
            formatter.numberStyle = .spellOut
            guard let parsed = formatter.number(from: String(words)), let count = Int(parsed.stringValue), count > 0 else { return nil }
            return count
        }
        let normalized = words.replacingOccurrences(of: "萬", with: "万").replacingOccurrences(of: "億", with: "亿")
        guard let count = chineseInteger(normalized[...], largePlaces: chineseLargePlaces[...]), count > 0 else { return nil }
        return count
    }

    private static let chineseDigits: [Character: Character] = [
        "零": "0", "〇": "0", "一": "1", "二": "2", "两": "2", "兩": "2",
        "三": "3", "四": "4", "五": "5", "六": "6", "七": "7", "八": "8", "九": "9",
    ]
    private static let chinesePlaces: [Character: Int] = ["十": 10, "百": 100, "千": 1000]
    private static let chineseLargePlaces: [(Character, Int)] = [("亿", 100_000_000), ("万", 10_000)]

    private static func chineseInteger(_ words: Substring, largePlaces: ArraySlice<(Character, Int)>) -> Int? {
        guard let (symbol, scale) = largePlaces.first else { return chineseSection(words) }
        let smallerPlaces = largePlaces.dropFirst()
        guard let divider = words.firstIndex(of: symbol) else { return chineseInteger(words, largePlaces: smallerPlaces) }
        let remainder = words[words.index(after: divider)...]
        guard let leading = chineseInteger(words[..<divider], largePlaces: smallerPlaces), leading > 0,
              let trailing = remainder.isEmpty ? 0 : chineseInteger(remainder, largePlaces: smallerPlaces),
              trailing < scale else { return nil }
        let (scaled, overflow) = leading.multipliedReportingOverflow(by: scale)
        let (sum, sumOverflow) = scaled.addingReportingOverflow(trailing)
        return overflow || sumOverflow ? nil : sum
    }

    // Consecutive digits are read in order. A place marker multiplies the digits just before it.
    private static func chineseSection(_ words: Substring) -> Int? {
        guard !words.isEmpty else { return nil }
        var digits = ""
        var total = 0
        var previousPlace = 10_000
        for character in words {
            if let digit = chineseDigits[character] {
                digits.append(digit)
            } else if character.isASCII, character.isNumber {
                digits.append(character)
            } else {
                guard let place = chinesePlaces[character], place < previousPlace else { return nil }
                let coefficient = digits.isEmpty && place == 10 ? 1 : Int(digits)
                guard let coefficient, coefficient > 0 else { return nil }
                let (scaled, overflow) = coefficient.multipliedReportingOverflow(by: place)
                let (sum, sumOverflow) = total.addingReportingOverflow(scaled)
                guard !overflow, !sumOverflow else { return nil }
                total = sum
                previousPlace = place
                digits = ""
            }
        }
        guard let units = digits.isEmpty ? 0 : Int(digits) else { return nil }
        let (value, overflow) = total.addingReportingOverflow(units)
        return overflow ? nil : value
    }
}

private extension Scanner {
    func take(_ tokens: [String]) -> Bool {
        tokens.contains { scanString($0) != nil }
    }
}
