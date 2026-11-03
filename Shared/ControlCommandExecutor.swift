import Foundation

enum ControlCommandPhase: String { case reading = "正在读取", writing = "正在写入", confirming = "正在确认状态" }
enum ControlCommandIssue: LocalizedError {
    case permissionDenied, offline, targetChanged, unknownValue, timeout
    var errorDescription: String? {
        switch self {
        case .permissionDenied: return "家庭权限已撤销"
        case .offline: return "设备已离线"
        case .targetChanged: return "控制点已移除或发生变化，请刷新"
        case .unknownValue: return "设备未返回可用状态"
        case .timeout: return "请求超时，实际状态尚未确认，请刷新后检查"
        }
    }
}
struct ControlCommandFailure: LocalizedError {
    let phase: ControlCommandPhase
    let underlying: Error
    var errorDescription: String? { "\(phase.rawValue)失败：\(underlying.localizedDescription)" }
}

/// Single-target mutual exclusion, stage checks and stale-callback suppression.
/// Cancelling or timing out cannot retract a write already sent to HomeKit.
@MainActor
final class ControlCommandExecutor {
    enum Intent { case toggle(active: Bool), setPower(Bool,active:Bool), number(Double), readOnly }
    var onBusyChange: ((Set<ControlID>) -> Void)?
    private var tokens: [ControlID: UUID] = [:]
    private var phases: [ControlID: ControlCommandPhase] = [:]
    private var deadlines: [ControlID: Task<Void, Never>] = [:]
    var busy: Set<ControlID> { Set(tokens.keys) }

    @discardableResult
    func submit(_ id: ControlID, intent: Intent, readable: Bool = true, timeoutSeconds: Double = 20,
                availability: @escaping () -> ControlCommandIssue?,
                read: @escaping () async throws -> NSNumber?,
                write: @escaping (NSNumber) async throws -> Void,
                onPhase: @escaping (ControlCommandPhase) -> Void = { _ in },
                completion: @escaping (Result<NSNumber?, Error>) -> Void) -> Bool {
        guard tokens[id] == nil else { return false }
        let token = UUID()
        tokens[id] = token
        phases[id] = .reading
        onBusyChange?(busy)
        deadlines[id] = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(max(timeoutSeconds, 0.001) * 1_000_000_000)) }
            catch { return }
            guard let self, self.tokens[id] == token else { return }
            self.finish(id, token: token, result: .failure(ControlCommandFailure(phase: self.phases[id] ?? .reading, underlying: ControlCommandIssue.timeout)), completion: completion)
        }
        Task { @MainActor in
            @MainActor func check() throws {
                guard tokens[id] == token else { throw CancellationError() }
                if let issue = availability() { throw issue }
            }
            @MainActor func phase(_ value: ControlCommandPhase) { phases[id] = value; onPhase(value) }
            do {
                try check()
                let value: NSNumber
                switch intent {
                case .readOnly:
                    phase(.reading)
                    guard readable,let actual=try await read(),actual.doubleValue.isFinite else { throw ControlCommandIssue.unknownValue }
                    try check()
                    finish(id,token:token,result:.success(actual),completion:completion)
                    return
                case .setPower(let enabled,let active):
                    value=active ? NSNumber(value:enabled ? 1:0):NSNumber(value:enabled)
                case .toggle(let active):
                    phase(.reading)
                    guard readable, let previous = try await read(), previous.doubleValue == 0 || previous.doubleValue == 1 else {
                        throw ControlCommandIssue.unknownValue
                    }
                    try check()
                    value = active ? NSNumber(value: previous.intValue == 0 ? 1 : 0) : NSNumber(value: !previous.boolValue)
                case .number(let number):
                    guard number.isFinite else { throw ControlCommandIssue.unknownValue }
                    value = NSNumber(value: number)
                }
                try check()
                phase(.writing)
                try await write(value)
                try check()
                var confirmed: NSNumber?
                if readable {
                    phase(.confirming)
                    confirmed = try await read()
                    try check()
                    guard let actual = confirmed, actual.doubleValue.isFinite else { throw ControlCommandIssue.unknownValue }
                    switch intent {
                    case .toggle,.setPower:guard actual.doubleValue==0 || actual.doubleValue==1 else { throw ControlCommandIssue.unknownValue }
                    default:break
                    }
                }
                finish(id, token: token, result: .success(confirmed), completion: completion)
            } catch {
                guard tokens[id] == token else { return }
                finish(id, token: token, result: .failure(ControlCommandFailure(phase: phases[id] ?? .reading, underlying: error)), completion: completion)
            }
        }
        return true
    }
    func cancel(_ id: ControlID) {
        tokens.removeValue(forKey: id)
        phases.removeValue(forKey: id)
        deadlines.removeValue(forKey: id)?.cancel()
        onBusyChange?(busy)
    }
    func cancelAll() {
        for deadline in deadlines.values { deadline.cancel() }
        deadlines.removeAll(); phases.removeAll(); tokens.removeAll()
        onBusyChange?(busy)
    }
    private func finish(_ id: ControlID, token: UUID, result: Result<NSNumber?, Error>, completion: (Result<NSNumber?, Error>) -> Void) {
        guard tokens[id] == token else { return }
        cancel(id)
        completion(result)
    }
}
