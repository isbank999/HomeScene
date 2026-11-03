import Foundation
import Combine

struct HomeControlPolicy:Equatable {
    let powerType:String
    let activeType:String
    func supports(_ c:DeviceControl)->Bool { (c.type==powerType || c.type==activeType) && c.readable && c.writable }
}
struct HomeControlAction:Equatable {
    let id:ControlID
    let type:String
    let serviceType:String
    let enabled:Bool
    init(_ control:DeviceControl,enabled:Bool) { id=control.id;type=control.type;serviceType=control.serviceType;self.enabled=enabled }
    func matches(_ c:DeviceControl,policy:HomeControlPolicy)->Bool { c.id==id && c.type==type && c.serviceType==serviceType && policy.supports(c) }
}
enum HomeControlTraffic {
    static func canRefresh(_ id:ControlID,commands:Set<ControlID>,statusReads:Set<ControlID>,adjustments:Set<ControlID>)->Bool {
        !commands.contains(id) && !commands.subtracting(statusReads).union(adjustments).contains(where:{ $0.sameService(as:id) })
    }
}
struct HomeControlStatus:Equatable {
    enum Kind:String { case loading,denied,missing,unsupported,offline,busy,reading,unknown,failed,stale,on,off }
    let kind:Kind
    let canSet:Bool
    let canRead:Bool
    let previousOn:Bool?
    var title:String {
        switch kind {
        case .loading:return "正在加载家庭"
        case .denied:return "未允许家庭访问"
        case .missing:return "当前设备未匹配"
        case .unsupported:return "控制点类型或读写能力已变化"
        case .offline:return "设备离线"
        case .busy:return "正在执行，请等待回读"
        case .reading:return "正在重新读取状态"
        case .unknown:return "状态未确认"
        case .failed:return "上次操作／读取未确认"
        case .stale:return previousOn.map { "上次："+($0 ? "开":"关")+" · 状态较旧" } ?? "状态较旧"
        case .on:return "开"
        case .off:return "关"
        }
    }
    static func evaluate(control:DeviceControl?,ready:Bool,authorized:Bool,busy:Bool,reading:Bool,error:String?,updatedAt:Date?,now:Date,policy:HomeControlPolicy,identityMatches:Bool=true)->Self {
        func result(_ kind:Kind,_ set:Bool=false,_ read:Bool=false,_ previous:Bool?=nil)->Self { .init(kind:kind,canSet:set,canRead:read,previousOn:previous) }
        guard ready else { return result(.loading) };guard authorized else { return result(.denied) }
        guard let control,identityMatches else { return result(.missing) };guard policy.supports(control) else { return result(.unsupported) }
        guard control.reachable else { return result(.offline) }
        if busy { return result(reading ? .reading:.busy) }
        if error != nil { return result(.failed,true,true) }
        guard let value=control.value,value.doubleValue==0 || value.doubleValue==1 else { return result(.unknown,true,true) }
        let on=value.boolValue
        guard let updatedAt,(-5...90).contains(now.timeIntervalSince(updatedAt)) else { return result(.stale,true,true,on) }
        return result(on ? .on:.off,true,true,on)
    }
}
struct HomeControlFavorite:Codable,Equatable,Identifiable {
    let contextID:String
    let control:ControlID
    let type:String
    let serviceType:String
    let name:String
    let homeName:String
    let room:String
    var id:String { contextID+"/"+control.id }
    var isValid:Bool { UUID(uuidString:contextID) != nil && !type.isEmpty && type.count<=100 && !serviceType.isEmpty && serviceType.count<=100 && !name.isEmpty && name.count<=500 && homeName.count<=200 && room.count<=200 }
    func matches(_ c:DeviceControl)->Bool { c.id==control && c.type==type && c.serviceType==serviceType }
}
struct HomeControlFavoritesDocument:Codable,Equatable {
    var version=1
    var id=UUID()
    var revision=0
    var items:[HomeControlFavorite]=[]
    var isValid:Bool { version==1 && revision>=0 && items.count<=100 && Set(items.map(\.id)).count==items.count && items.allSatisfy(\.isValid) }
}
@MainActor final class HomeControlFavorites:ObservableObject {
    @Published private(set) var document=HomeControlFavoritesDocument()
    @Published var error:String?
    let directory:URL
    var file:URL { directory.appendingPathComponent("ControlFavorites.json") }
    init(directory:URL?=nil) {
        self.directory=directory ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("HomeScene/Controls")
        if FileManager.default.fileExists(atPath:file.path) { do { document=try read() } catch { self.error=error.localizedDescription } }
    }
    private func read()throws->HomeControlFavoritesDocument {
        let info=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard info.isRegularFile==true,info.isSymbolicLink != true,(info.fileSize ?? Int.max)<=1_000_000 else { throw Failure.changed }
        let next=try JSONDecoder().decode(HomeControlFavoritesDocument.self,from:Data(contentsOf:file));guard next.isValid else { throw Failure.changed };return next
    }
    func items(contextID:String)->[HomeControlFavorite] { document.items.filter { $0.contextID==contextID } }
    @discardableResult func add(_ c:DeviceControl,contextID:String,policy:HomeControlPolicy,expectedRevision:Int)->Bool {
        guard policy.supports(c) else { error=Failure.invalid.localizedDescription;return false }
        if document.items.contains(where:{ $0.contextID==contextID && $0.control==c.id }) { return true }
        var next=document;next.items.append(.init(contextID:contextID,control:c.id,type:c.type,serviceType:c.serviceType,name:c.name,homeName:c.homeName,room:c.room));return commit(next,expectedRevision:expectedRevision)
    }
    @discardableResult func remove(_ id:String,contextID:String,expectedRevision:Int)->Bool {
        guard document.items.contains(where:{ $0.id==id && $0.contextID==contextID }) else { return false }
        var next=document;next.items.removeAll { $0.id==id };return commit(next,expectedRevision:expectedRevision)
    }
    @discardableResult func move(_ id:String,by offset:Int,contextID:String,expectedRevision:Int)->Bool {
        let local=items(contextID:contextID)
        guard (offset == -1 || offset==1),let i=local.firstIndex(where:{ $0.id==id }),local.indices.contains(i+offset),
              let a=document.items.firstIndex(where:{ $0.id==id }),let b=document.items.firstIndex(where:{ $0.id==local[i+offset].id }) else { return false }
        var next=document;next.items.swapAt(a,b);return commit(next,expectedRevision:expectedRevision)
    }
    private func commit(_ next:HomeControlFavoritesDocument,expectedRevision:Int)->Bool {
        do {
            guard document.revision==expectedRevision else { throw Failure.changed }
            if FileManager.default.fileExists(atPath:file.path) { guard try read()==document else { throw Failure.changed } }
            else { guard document.revision==0 else { throw Failure.changed } }
            var next=next;next.revision += 1;guard next.isValid else { throw Failure.invalid }
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            try JSONEncoder().encode(next).write(to:file,options:.atomic);document=next;error=nil;return true
        } catch { self.error=error.localizedDescription;return false }
    }
    enum Failure:LocalizedError {
        case changed,invalid
        var errorDescription:String? { self == .changed ? "常用设备文件已变化或无法验证，请关闭面板重开；原文件未覆盖。":"收藏无效或已达100条上限，原常用列表保持。" }
    }
}
struct HomeControlCenterItem:Identifiable {
    let control:DeviceControl?
    let favorite:HomeControlFavorite?
    let id:ControlID
    var name:String { control?.name ?? favorite?.name ?? "未匹配设备" }
    var homeName:String { control?.homeName ?? favorite?.homeName ?? "未知家庭" }
    var room:String { control?.room ?? favorite?.room ?? "未知房间" }
    var identityMatches:Bool { guard let favorite,let control else { return favorite==nil };return favorite.matches(control) }
    static func items(controls:[DeviceControl],favorites:[HomeControlFavorite],policy:HomeControlPolicy,favoritesOnly:Bool,search:String,homeID:UUID?,room:String?)->[Self] {
        let devices=controls.filter(policy.supports)
        var result:[Self]
        if favoritesOnly { result=favorites.map { saved in .init(control:devices.first(where:{ $0.id==saved.control }),favorite:saved,id:saved.control) } }
        else { result=devices.map { c in .init(control:c,favorite:favorites.first(where:{ $0.control==c.id }),id:c.id) } }
        let query=search.trimmingCharacters(in:.whitespacesAndNewlines)
        return result.filter { item in (homeID==nil || item.id.home==homeID) && (room==nil || item.room==room) && (query.isEmpty || [item.name,item.homeName,item.room].contains { $0.localizedCaseInsensitiveContains(query) }) }
    }
}
