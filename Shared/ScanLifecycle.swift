import Foundation

struct ScanLifecycle {
    enum Phase { case idle, permission, scanning, processing, exporting, saved, failed }
    private(set) var phase: Phase = .idle
    private(set) var attempt: UUID?
    private(set) var status = "准备扫描"
    private(set) var needsSettings = false
    var canStart: Bool { phase == .idle || phase == .failed }
    var isBusy: Bool { [.permission, .scanning, .processing, .exporting].contains(phase) }

    mutating func begin(supported: Bool) -> UUID? {
        guard canStart else { return nil }
        needsSettings = false
        guard supported else { phase = .failed; status = "需要配备 LiDAR 的 iPhone/iPad 真机"; attempt = nil; return nil }
        let id = UUID(); attempt = id; phase = .permission; status = "正在检查相机权限…"
        return id
    }
    mutating func permit(_ id: UUID, allowed: Bool) -> Bool {
        guard attempt == id, phase == .permission else { return false }
        guard allowed else { _ = fail(id, message: "相机权限未允许，请在系统设置中开启", needsSettings: true); return false }
        phase = .scanning; status = "缓慢扫描墙面、门窗和家具"
        return true
    }
    mutating func stop() -> UUID? {
        guard phase == .scanning, let attempt else { return nil }
        phase = .processing; status = "正在处理扫描…"
        return attempt
    }
    mutating func beginExport(_ id: UUID) -> Bool {
        guard attempt == id, phase == .processing else { return false }
        phase = .exporting; status = "正在导出并保存…"
        return true
    }
    mutating func saved(_ id: UUID, semanticRoom:Bool = true) -> Bool {
        guard attempt == id, phase == .exporting else { return false }
        phase = .saved; attempt = nil
        status = semanticRoom ? "已保存实景模型，可以放置设备标记":"实景模型已保存，家具分类尚未完成；可以查看和放置设备标记"
        return true
    }
    @discardableResult mutating func fail(_ id: UUID, message: String, needsSettings: Bool = false) -> Bool {
        guard attempt == id, isBusy else { return false }
        phase = .failed; attempt = nil; status = message + "；原场景已保留"
        self.needsSettings = needsSettings
        return true
    }
    @discardableResult mutating func interrupt() -> Bool {
        guard let attempt, isBusy else { return false }
        return fail(attempt, message: "扫描已中断，请返回前台后重新开始")
    }
}
