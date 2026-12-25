import Foundation

/// Find changes in the original byte coordinates, never in Unicode character
/// indices. Both inputs correspond to just one previously visited block.
enum ByteDelta {
    struct Edit: Equatable {
        let source: Range<Int>
        let replacement: Range<Int>
    }

    static func edits(_ original:Data, _ value:Data) -> [Edit] {
        let old = [UInt8](original), new = [UInt8](value)
        var x = 0, end = old.count, stop = new.count
        while x < min(end,stop) && old[x] == new[x] { x += 1 }
        while end > x && stop > x && old[end-1] == new[stop-1] {end -= 1;stop -= 1}
        if x == end && x == stop { return [] }
        if x == end || x == stop { return [Edit(source:x..<end,replacement:x..<stop)] }
        if let exact = shortest(old,new,x,end,stop) { return exact }

        // Large pastes fall back to monotone exact anchors rather than an
        // unbounded diff matrix. Index only the original (<= one source block).
        func token(_ a:[UInt8], _ p:Int) -> UInt64 {
            var n:UInt64 = 0
            for k in 0..<8 { n = (n << 8) | UInt64(a[p+k]) }
            return n
        }
        var result = [Edit](), y = x
        var anchors = [UInt64:[Int]]()
        if end-x >= 8 {
            for i in stride(from:x,through:end-8,by:4) { anchors[token(old,i),default:[]].append(i) }
        }
        while x < end && y < stop {
            if old[x] == new[y] { x += 1; y += 1; continue }
            let a = x, b = y
            // Dense same-length substitutions retain even short equal runs.
            if end-x == stop-y {
                var k = 1
                while k < min(32,end-x) && old[x+k] != new[y+k] { k += 1 }
                if k < min(32,end-x) && (end-x-k < 8 || token(old,x+k)==token(new,y+k)) {
                    x += k; y += k
                    result.append(Edit(source:a..<x,replacement:b..<y))
                    continue
                }
            }
            var found = false
            while y+8 <= stop && x+8 <= end {
                if let list = anchors[token(new,y)] {
                    var lo = 0, hi = list.count
                    while lo < hi {
                        let mid = (lo + hi)/2
                        if list[mid] < x {lo = mid+1} else {hi = mid}
                    }
                    if lo < list.count {
                        x = list[lo]
                        while x > a && y > b && old[x-1] == new[y-1] {x-=1;y-=1}
                        found = true; break
                    }
                }
                y += 1
            }
            if !found {
                if end-a == stop-b {
                    x = a; y = b
                    while x < end {
                        if old[x] == new[y] { x+=1;y+=1; continue }
                        let i = x, j = y
                        while x < end && old[x] != new[y] {x+=1;y+=1}
                        result.append(Edit(source:i..<x,replacement:j..<y))
                    }
                    return result
                }
                return result + [Edit(source:a..<end,replacement:b..<stop)]
            }
            result.append(Edit(source:a..<x,replacement:b..<y))
        }
        if x < end || y < stop {result.append(Edit(source:x..<end,replacement:y..<stop))}
        return result
    }

    // Bounded Myers diff handles widely separated substitutions, insertions
    // and deletions, even in repetitive tables. Cap trace storage at 129 rows.
    private static func shortest(_ a:[UInt8], _ b:[UInt8], _ start:Int, _ stop:Int, _ end:Int) -> [Edit]? {
        let n = stop-start, m = end-start, limit = 128, base = limit+1
        guard abs(n-m) <= limit else {return nil}
        var v = [Int](repeating:0,count:2*limit+3)
        var trace = [[Int]]()
        for d in 0...limit {
            trace.append(v)
            for k in stride(from:-d,through:d,by:2) {
                let i = base+k
                var x = (k == -d || (k != d && v[i-1] < v[i+1])) ? v[i+1] : v[i-1]+1
                var y = x-k
                while x < n && y < m && a[start+x] == b[start+y] {x += 1; y += 1}
                v[i] = x
                if x < n || y < m {continue}
                var result = [Edit]()
                for step in stride(from:d,through:1,by:-1) {
                    let diagonal = x-y, at = base+diagonal, prior = trace[step]
                    let insert = diagonal == -step || (diagonal != step && prior[at-1] < prior[at+1])
                    let prev = diagonal + (insert ? 1 : -1)
                    x = prior[base+prev]; y = x-prev
                    let l = start+x, r = start+y
                    var left = l+(insert ? 0 : 1), right = r+(insert ? 1 : 0)
                    if let later = result.last, later.source.lowerBound == left, later.replacement.lowerBound == right {
                        left = later.source.upperBound; right = later.replacement.upperBound; result.removeLast()
                    }
                    result.append(Edit(source:l..<left,replacement:r..<right))
                }
                return result.reversed()
            }
        }
        return nil
    }
}
