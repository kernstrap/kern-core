// LOCAL PATCH (Kern): "Reset strap data" for a second-hand strap. After a reset, strap history dated before
// the reset moment is the previous owner's (or the old data the wearer chose to throw away); the offload
// skips it instead of storing it again.

extension Streams {
    /// Removes every sample dated before `floor` (unix seconds) from every stream and returns how many were
    /// removed. The diagnostic fields are left as they are.
    @discardableResult
    public mutating func dropRecords(before floor: Int) -> Int {
        var removed = 0
        func keep<T>(_ list: inout [T], _ ts: (T) -> Int) {
            let before = list.count
            list.removeAll { ts($0) < floor }
            removed += before - list.count
        }
        keep(&hr) { $0.ts }
        keep(&rr) { $0.ts }
        keep(&spo2) { $0.ts }
        keep(&skinTemp) { $0.ts }
        keep(&resp) { $0.ts }
        keep(&gravity) { $0.ts }
        keep(&steps) { $0.ts }
        keep(&sleepState) { $0.ts }
        keep(&ppgHr) { $0.ts }
        keep(&ppgWaveform) { $0.ts }
        keep(&ecgWaveform) { $0.ts }
        keep(&v18Aux) { $0.ts }
        keep(&events) { $0.ts }
        keep(&battery) { $0.ts }
        return removed
    }
}
