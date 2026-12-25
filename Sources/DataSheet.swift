import Foundation

/// Keep byte offsets instead of allocating a String or a view for every field.
/// Original bytes, quotation, field separators and line endings are reused verbatim.
enum DataSeparator: String, CaseIterable {
    case tab = "TSV"
    case comma = "CSV"
    case space = "空白"
    case pipe = "竖线"
    case semicolon = "分号"

    var menu: String {
        switch self {
        case .tab: return "TSV  ·  制表符"
        case .comma: return "CSV  ·  逗号"
        case .space: return "连续空格或制表符"
        case .pipe: return "竖线  |"
        case .semicolon: return "分号  ;"
        }
    }
    var byte: UInt8 {
        switch self {
        case .tab: return 9
        case .comma: return 44
        case .space: return 32
        case .pipe: return 124
        case .semicolon: return 59
        }
    }
    func matches(_ b: UInt8) -> Bool { b == byte || (self == .space && b == 9) }

    static func detect(_ bytes: [UInt8], extension ext: String) -> Self {
        var frequencies = [Self: [Int: Int]]()
        var counts = [Self: Int]()
        var quoted = false
        var inSpaces = false
        var lines = 0
        var empty = true
        func sample() {
            if empty { return }
            for (sep, count) in counts where count > 0 {
                frequencies[sep, default: [:]][count, default: 0] += 1
            }
            counts = [:]
            lines += 1
            empty = true
            inSpaces = false
        }
        for b in bytes.prefix(65536) {
            if b == 34 { quoted.toggle() }
            if quoted {
                empty = false
                continue
            }
            if b == 10 || b == 13 {
                sample()
                if lines == 40 { break }
            } else if b == 32 || b == 9 {
                if b == 9 { counts[.tab, default: 0] += 1 }
                inSpaces = !empty
            } else {
                if inSpaces { counts[.space, default: 0] += 1 }
                inSpaces = false
                empty = false
                if b == 44 { counts[.comma, default: 0] += 1 }
                if b == 59 { counts[.semicolon, default: 0] += 1 }
                if b == 124 { counts[.pipe, default: 0] += 1 }
            }
        }
        sample()
        let hint: Self =
            ["tsv", "tsv2", "tab", "tabular", "bed", "vcf", "gff", "gtf", "gff3"].contains(ext)
            ? .tab : ext == "csv" ? .comma : ext == "psv" ? .pipe : .space
        // A pipe inside an annotated identifier (id|key=value) is part of
        // the field. Prefer consistent outer delimiters when both are present.
        let annotated =
            hint != .pipe && frequencies[.pipe] != nil
            && String(decoding: bytes.prefix(8192), as: UTF8.self)
                .range(of: #"\|[A-Za-z_][A-Za-z0-9_.-]*="#, options: .regularExpression) != nil
        var winner = hint
        var best = 0
        for sep in Self.allCases {
            guard let histogram = frequencies[sep], let regular = histogram.values.max() else { continue }
            let populated = histogram.values.reduce(0, +)
            let strength =
                (regular + populated) * (sep == .space ? 6 : 10)
                + (sep == .tab ? 5 : 0) + (sep == hint ? 8 : 0)
                + min(4, histogram.keys.max() ?? 1)
            if sep == .pipe && annotated && best > 0 { continue }
            if strength > best {
                winner = sep
                best = strength
            }
        }
        return winner
    }
}

struct DataSheet {
    private struct Span {
        let lo, hi: Int32
        init(_ a: Int, _ b: Int) {
            lo = Int32(a)
            hi = Int32(b)
        }
        var range: Range<Int> { Int(lo)..<Int(hi) }
    }
    private struct Record {
        let body: Span, fields: Span
        let physical: Int
    }
    private let bytes: [UInt8]
    let separator: DataSeparator
    private var records = [Record]()
    private var fields = [Span]()
    private var eol: [UInt8] = [10]
    private(set) var columns = 1
    var rows: Int { records.count }
    var original: String { String(decoding: bytes, as: UTF8.self) }
    // Spans index one in-memory view, never the whole paged file.
    private static let spanLimit = Int(Int32.max)

    init(_ source: String, extension ext: String, separator chosen: DataSeparator? = nil) throws {
        guard source.utf8.count <= Self.spanLimit else { throw KError("数据太大，请使用文本视图。") }
        let data = Array(source.utf8)
        bytes = data
        let sep = chosen ?? DataSeparator.detect(data, extension: ext)
        separator = sep
        var i = 0, physical = 0
        let n = data.count
        let key = sep.byte
        let whitespace = sep == .space
        func delimiter(_ b: UInt8) -> Bool { b == key || (whitespace && b == 9) }
        func end(_ b: UInt8) -> Bool { b == 10 || b == 13 }
        while i < n {
            let start = i, firstLine = physical
            let first = fields.count
            if whitespace { while i < n && delimiter(data[i]) { i += 1 } }
            repeat {
                let begin = i
                if i < n && data[i] == 34 {
                    i += 1
                    var closed = false
                    while i < n {
                        let ch = data[i]
                        i += 1
                        if ch == 10 || (ch == 13 && (i == n || data[i] != 10)) { physical += 1 }
                        if ch == 34 {
                            if i < n && data[i] == 34 {
                                i += 1
                                continue
                            }
                            if i == n || delimiter(data[i]) || end(data[i]) { closed = true }
                            break
                        }
                    }
                    if !closed {
                        throw KError("第 \(records.count + 1) 行的引号不匹配。请检查文本或改选分隔符。")
                    }
                } else {
                    while i < n && !delimiter(data[i]) && !end(data[i]) { i += 1 }
                }
                fields.append(Span(begin, i))
                if fields.count - first > 32768 || fields.count > 1_100_000 {
                    throw KError("列数或单元格过多，请缩小数据范围或使用文本视图。")
                }
                if i == n || end(data[i]) { break }
                i += 1
                if whitespace {
                    while i < n && delimiter(data[i]) { i += 1 }
                    if i == n || end(data[i]) { break }
                }
            } while true
            columns = max(columns, fields.count - first)
            records.append(Record(body: Span(start, i), fields: Span(first, fields.count), physical: firstLine))
            physical += 1
            guard records.count <= 250000 else { throw KError("数据超过 25 万行，请先分割文件或使用文本视图。") }
            if i < n {
                let mark = i
                i += 1
                if data[mark] == 13 && i < n && data[i] == 10 { i += 1 }
                if records.count == 1 { eol = Array(data[mark..<i]) }
            }
        }
    }

    func line(_ record:Int) -> Int {
        records.indices.contains(record) ? records[record].physical : 0
    }
    func record(_ physical:Int) -> Int {
        var lo = 0, hi = rows
        while lo < hi {
            let m=(lo+hi)/2
            if records[m].physical <= physical { lo=m+1 } else { hi=m }
        }
        return max(0,lo-1)
    }
    func column(_ record:Int, byte:Int) -> Int {
        guard records.indices.contains(record) else {return 0}
        let r = records[record].fields.range
        for i in r where byte <= Int(fields[i].hi) {return i-r.lowerBound}
        return max(0,r.count-1)
    }
    func fieldOffset(_ record:Int,_ col:Int) ->Int {
        span(record,col)?.range.lowerBound ?? (records.indices.contains(record) ? Int(records[record].body.lo) : 0)
    }
    var headerLikely: Bool {
        guard rows >= 1 else { return false }
        var changed = 0
        for c in 0..<min(columns, 24) {
            let first = value(0, c).trimmingCharacters(in: .whitespaces)
            if first.isEmpty { continue }
            if c == 0 && first.starts(with: "#") { return true }
            if [
                "id", "header", "key", "name", "category", "type", "code", "time", "count", "status",
                "start", "end", "position", "date", "value", "编号", "名称", "记录",
            ].contains(first.lowercased()) || first.lowercased().hasSuffix("_id") {
                return true
            }
            if rows > 1 && Double(first) == nil && Double(value(1, c)) != nil { changed += 1 }
        }
        return changed > 0
    }
    private func span(_ row: Int, _ col: Int) -> Span? {
        guard records.indices.contains(row), col >= 0 else { return nil }
        let f = records[row].fields
        let p = Int(f.lo) + col
        return p < Int(f.hi) ? fields[p] : nil
    }
    func value(_ row: Int, _ col: Int) -> String {
        guard let range = span(row, col)?.range else { return "" }
        let a = bytes[range]
        if a.first == 34 && a.count >= 2 && a.last == 34 {
            return String(decoding: a.dropFirst().dropLast(), as: UTF8.self).replacingOccurrences(
                of: "\"\"", with: "\"")
        }
        return String(decoding: a, as: UTF8.self)
    }
    private func escaped(_ text: String, quote: Bool = false) -> [UInt8] {
        if quote || text.isEmpty && separator == .space
            || text.utf8.contains(where: { $0 == 34 || $0 == 10 || $0 == 13 || separator.matches($0) })
        {
            return Array(("\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"").utf8)
        }
        return Array(text.utf8)
    }
    private func verify(_ count: Int) throws {
        if count > Self.spanLimit { throw KError("当前区域超出表格的索引范围，请改用文本视图。") }
    }
    func setting(_ text: String, at row: Int, _ col: Int) throws -> String {
        guard records.indices.contains(row), (0..<columns).contains(col), !text.utf8.contains(0) else {
            throw KError("无效的单元格内容。")
        }
        try verify(text.utf8.count)
        if value(row, col).utf8.elementsEqual(text.utf8) { return original }
        var out = bytes
        if let range = span(row, col)?.range {
            let mustQuote = bytes[range].first == 34 || (text.isEmpty && records[row].fields.range.count == 1)
            let replacement = escaped(text, quote: mustQuote)
            try verify(bytes.count - range.count + replacement.count)
            out.replaceSubrange(range, with: replacement)
        } else {
            let record = records[row]
            let last = fields[Int(record.fields.hi) - 1]
            var padding = [UInt8]()
            for i in record.fields.range.count...col {
                padding.append(separator.byte)
                padding += escaped(i == col ? text : "")
            }
            try verify(bytes.count + padding.count)
            out.insert(contentsOf: padding, at: Int(last.hi))
        }
        return String(decoding: out, as: UTF8.self)
    }
    private func newline(_ row: Int) -> ArraySlice<UInt8> {
        let end = row + 1 < rows ? Int(records[row + 1].body.lo) : bytes.count
        return bytes[Int(records[row].body.hi)..<end]
    }
    func adding(at row: Int) throws -> String {
        guard (0...rows).contains(row) else { throw KError("插入位置无效") }
        var out = bytes
        var line = [UInt8]()
        for c in 0..<columns {
            if c > 0 { line.append(separator.byte) }
            if separator == .space || columns == 1 { line += [34, 34] }
        }
        if row < rows {
            line += eol
            out.insert(contentsOf: line, at: Int(records[row].body.lo))
        } else {
            let appendEnd = rows > 0 && !newline(rows - 1).isEmpty
            if rows > 0 && !appendEnd { out += eol }
            out += line
            if appendEnd { out += eol }
        }
        try verify(out.count)
        return String(decoding: out, as: UTF8.self)
    }
    func deleting(_ row: Int) -> String {
        guard records.indices.contains(row) else { return original }
        var out = bytes
        let start =
            row > 0 && row == rows - 1 && newline(row).isEmpty
            ? Int(records[row - 1].body.hi) : Int(records[row].body.lo)
        out.removeSubrange(start..<newline(row).endIndex)
        return String(decoding: out, as: UTF8.self)
    }
    func movingRow(_ from: Int, to: Int) -> String {
        guard from != to, records.indices.contains(from), records.indices.contains(to) else { return original }
        var out = [UInt8]()
        out.reserveCapacity(bytes.count)
        for i in 0..<rows {
            let j =
                i == to
                ? from : (from..<max(from, to)).contains(i) ? i + 1 : (min(from, to) < i && i <= from) ? i - 1 : i
            out += bytes[records[j].body.range]
            out += newline(i)
        }
        return String(decoding: out, as: UTF8.self)
    }
    func movingColumn(_ from: Int, to: Int) throws -> String {
        guard from != to, (0..<columns).contains(from), (0..<columns).contains(to) else { return original }
        var order = Array(0..<columns)
        order.insert(order.remove(at: from), at: to)
        var out = [UInt8]()
        out.reserveCapacity(bytes.count)
        for i in 0..<rows {
            let r = records[i]
            let count = r.fields.range.count
            if count <= min(from, to) || (count == 1 && span(i, 0)!.range.isEmpty) {
                out += bytes[r.body.range]
            } else {
                let first = fields[Int(r.fields.lo)]
                let last = fields[Int(r.fields.hi) - 1]
                out += bytes[Int(r.body.lo)..<Int(first.lo)]
                let width = max(count, from < count ? to + 1 : count + 1)
                for c in 0..<min(columns, width) {
                    if c > 0 {
                        if c < count {
                            let left = fields[Int(r.fields.lo) + c - 1]
                            let right = fields[Int(r.fields.lo) + c]
                            out += bytes[Int(left.hi)..<Int(right.lo)]
                        } else {
                            out.append(separator.byte)
                        }
                    }
                    if let range = span(i, order[c])?.range {
                        out += bytes[range]
                    } else if separator == .space {
                        out += [34, 34]
                    }
                }
                out += bytes[Int(last.hi)..<Int(r.body.hi)]
            }
            out += newline(i)
            try verify(out.count)
        }
        return String(decoding: out, as: UTF8.self)
    }
}
