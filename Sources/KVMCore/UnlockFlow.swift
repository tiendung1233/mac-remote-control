import Foundation

/// Steps of unlocking the Mac mini with Touch ID, by menu or on the way over. Main thread only.
/// While it runs, mouse and keyboard stay on the MacBook, so the prompt can always be answered or cancelled there.
public final class UnlockFlow<Crossing> {
    public enum Answer {
        case approved
        /// Cancelled by the person or no match: they want to type the password themselves.
        case declined
        /// macOS or this app took the prompt away.
        case dropped
    }
    private enum Phase { case idle, asking, waiting, sent }

    /// Shows the Touch ID prompt / takes it away.
    public var ask: ((@escaping (Answer) -> Void) -> Void)?
    public var stopAsking: (() -> Void)?
    /// Asks the Mac mini to get its lock screen ready. The password is sent only when it answers with a key.
    public var request: (() -> Void)?
    public var sendPassword: ((Data) -> Void)?
    /// Goes over to the Mac mini, without asking again.
    public var cross: ((Crossing) -> Void)?
    /// Something to tell; the flag says whether control goes over, where a dialog on the MacBook would be in the way.
    public var tell: ((String, Bool) -> Void)?
    public var schedule: (Double, @escaping () -> Void) -> Void = { s, f in DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }
    public var now: () -> Double = { ProcessInfo.processInfo.systemUptime }

    public static var promptTime: Double { 30 }
    public static var answerTime: Double { 25 }
    /// After a declined or failed attempt the next switch within this time does not ask: the pointer may just bounce.
    public static var quietTime: Double { 10 }

    private var phase = Phase.idle, crossing: Crossing?, id = 0, quietUntil = 0.0
    public init() {}
    public var busy: Bool { phase != .idle }

    /// On the way to a locked Mac mini: whether to ask now. `possible` is everything that must hold besides timing.
    public func shouldAsk(possible: Bool) -> Bool { possible && !busy && now() >= quietUntil }

    /// `crossing`: go over afterwards; nil when started from the menu.
    public func begin(_ c: Crossing?) {
        guard !busy else { return }
        id += 1
        let mine = id
        phase = .asking
        crossing = c
        schedule(Self.promptTime) { [weak self] in // nobody there: do not leave a prompt around
            guard let self, self.id == mine, self.phase == .asking else { return }
            self.abort()
        }
        ask? { [weak self] a in
            guard let self, self.id == mine, self.phase == .asking else { return }
            switch a {
            case .approved:
                self.phase = .waiting
                self.schedule(Self.answerTime) { [weak self] in
                    guard let self, self.id == mine else { return }
                    self.failed("Mac mini không trả lời.")
                }
                self.request?()
            case .declined: self.finish(goOver: true, quiet: true)
            case .dropped: self.finish(goOver: false, quiet: true)
            }
        }
    }

    public func ready(key: Data) {
        guard phase == .waiting else { return }
        phase = .sent
        sendPassword?(key)
    }
    public func unlocked() { if phase == .sent { finish(goOver: true, quiet: false) } }
    /// Somebody else unlocked it meanwhile: nothing to complain about on the way over.
    public func alreadyOpen(_ why: String) {
        if crossing != nil, phase != .asking { finish(goOver: true, quiet: false) } else { failed(why) }
    }
    /// Goes over all the same, so the password can be typed by hand.
    public func failed(_ why: String) {
        guard busy else { return }
        let over = crossing != nil
        finish(goOver: true, quiet: true)
        tell?(why, over)
    }

    /// Hotkey pressed meanwhile. Before the fingerprint it means "let me type it"; afterwards the answer comes any moment.
    public func hotkey(_ c: Crossing) {
        guard phase == .asking else { return }
        crossing = c
        finish(goOver: true, quiet: true)
    }

    /// Emergency exit, lock, sleep, switched off: stop and stay on the MacBook.
    public func abort() { if busy { finish(goOver: false, quiet: true) } }

    private func finish(goOver: Bool, quiet: Bool) {
        let c = crossing, wasAsking = phase == .asking
        phase = .idle
        crossing = nil
        id += 1
        if quiet { quietUntil = now() + Self.quietTime }
        if wasAsking { stopAsking?() }
        if goOver, let c { cross?(c) }
    }
}
