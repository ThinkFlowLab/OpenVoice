/// The whole state machine the UI cares about. Tap-to-toggle, hands-free:
/// `.listening` covers the whole session (however many speech segments it
/// ends up containing), not just a single held-down utterance — see
/// DictationController.handsFreeMode for the per-segment bookkeeping.
enum DictationStatus: Equatable {
    case idle
    case listening
    case transcribing
    case error(String)
}
