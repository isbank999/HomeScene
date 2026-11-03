import Foundation

struct LampAdjustmentOutcome {
    let plan:LampAdjustment
    let confirmed:[ControlID:Double]
    let issue:String?
    var unconfirmed:ControlID?
    var summary:String {
        let values=plan.steps.compactMap { change in confirmed[change.id].map { change.title+" "+change.display($0) } }.joined(separator:"；")
        let prefix="已回读 \(confirmed.count)/\(plan.steps.count) 项"+(values.isEmpty ? "":"："+values)
        if let issue { return prefix+"。后续项已停止；已发命令无法撤回。"+issue }
        return prefix+"。以设备回读为准。"
    }
}

/// One reservation covers the entire per-lamp sequence, including gaps between readbacks.
@MainActor final class LampAdjustmentExecutor {
    private final class Session {
        let token=UUID(),plan:LampAdjustment
        var confirmed:[ControlID:Double]=[:]
        var current:ControlID?
        let completion:(LampAdjustmentOutcome)->Void
        init(_ plan:LampAdjustment,completion:@escaping(LampAdjustmentOutcome)->Void) { self.plan=plan;self.completion=completion }
    }
    private let commands=ControlCommandExecutor()
    private var sessions:[ControlID:Session]=[:]
    var onBusyChange:((Set<ControlID>)->Void)?
    var busy:Set<ControlID> { Set(sessions.keys) }
    @discardableResult func submit(_ plan:LampAdjustment,timeoutSeconds:Double=20,
        availability:@escaping()->ControlCommandIssue?,
        read:@escaping(ControlID)async throws->NSNumber?,write:@escaping(ControlID,NSNumber)async throws->Void,
        onPhase:@escaping(ControlID,ControlCommandPhase)->Void={ _,_ in },
        onStep:@escaping(ControlID,Result<NSNumber?,Error>)->Void={ _,_ in },
        completion:@escaping(LampAdjustmentOutcome)->Void)->Bool {
        guard plan.isValid,!busy.contains(where:{ $0.sameService(as:plan.target.control) }) else { return false }
        let key=plan.target.control,session=Session(plan,completion:completion);sessions[key]=session;onBusyChange?(busy)
        func next(_ index:Int) {
            guard self.sessions[key]?.token==session.token else { return }
            guard index<plan.steps.count else { self.finish(key,issue:nil);return }
            let change=plan.steps[index];session.current=change.id
            let submitted=self.commands.submit(change.id,intent:.number(change.value),timeoutSeconds:timeoutSeconds,availability:availability,
                read:{
                    let value=try await read(change.id)
                    guard let value,change.accepts(value.doubleValue) else { throw ControlCommandIssue.unknownValue };return value
                },write:{ try await write(change.id,$0) },onPhase:{ onPhase(change.id,$0) },completion:{ result in
                    guard self.sessions[key]?.token==session.token else { return }
                    switch result {
                    case .success(let value):
                        if let value {
                            session.confirmed[change.id]=value.doubleValue;onStep(change.id,result)
                            guard self.sessions[key]?.token==session.token else { return };next(index+1)
                        }
                        else { self.finish(key,issue:"设备未返回可用状态。") }
                    case .failure(let error):
                        onStep(change.id,result)
                        guard self.sessions[key]?.token==session.token else { return };self.finish(key,issue:error.localizedDescription)
                    }
                })
            if !submitted { self.finish(key,issue:"控制点正在处理，未继续发送。") }
        }
        next(0);return true
    }
    func cancel(_ power:ControlID,issue:ControlCommandIssue) {
        guard let session=sessions[power] else { return }
        if let current=session.current { commands.cancel(current) }
        finish(power,issue:issue.localizedDescription)
    }
    func cancelAll(issue:ControlCommandIssue) { for key in Array(sessions.keys) { cancel(key,issue:issue) } }
    private func finish(_ key:ControlID,issue:String?) {
        guard let session=sessions.removeValue(forKey:key) else { return }
        onBusyChange?(busy);session.completion(.init(plan:session.plan,confirmed:session.confirmed,issue:issue,unconfirmed:issue != nil ? session.current.flatMap { session.confirmed[$0]==nil ? $0:nil }:nil))
    }
}
