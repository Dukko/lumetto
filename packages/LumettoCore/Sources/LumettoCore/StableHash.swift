/// FNV-1a. `hashValue` differs from one launch to the next, this doesn't.
public func stableHash(_ text: String) -> UInt64 {
    text.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
}
