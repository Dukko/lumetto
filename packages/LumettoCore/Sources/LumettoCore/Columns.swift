/// Puts overlapping stretches of a day side by side. Give them sorted by start; the answer is in the
/// same order: which column each one takes, and how many its group of overlapping ones needs.
public func sideBySide(_ spans: [(start: Int, end: Int)]) -> [(column: Int, columns: Int)] {
    var out: [(column: Int, columns: Int)] = []
    var ends: [Int] = [], clusterStart = 0, clusterEnd = Int.min
    func close() {
        for i in clusterStart..<out.count { out[i].columns = ends.count }
        clusterStart = out.count
        ends = []
    }
    for span in spans {
        if span.start >= clusterEnd { close() }
        let column = ends.firstIndex { $0 <= span.start } ?? ends.count
        if column == ends.count { ends.append(span.end) } else { ends[column] = span.end }
        out.append((column, 1))
        clusterEnd = max(clusterEnd, span.end)
    }
    close()
    return out
}
