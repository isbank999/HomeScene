import Foundation

/// A public .ready event can precede the camera view and its first tracked
/// frames. Area capture may begin only after all three stay ready together.
struct NativeAreaStartupGate:Sendable {
    enum State:Sendable { case initializing,ready,capturing,terminal }
    private(set) var issued=false
    private(set) var cancelled=false
    private var stableSince:Double?
    mutating func sample(state:State,previewAttached:Bool,trackingNormal:Bool,foreground:Bool,now:Double)->Bool {
        guard !issued,!cancelled,now.isFinite else { return false }
        guard state == .ready,previewAttached,trackingNormal,foreground else { stableSince=nil;return false }
        guard let since=stableSince,now>=since else { stableSince=now;return false }
        guard now-since>=0.4 else { return false }
        issued=true;return true
    }
    mutating func cancel() { cancelled=true;stableSince=nil }
}
