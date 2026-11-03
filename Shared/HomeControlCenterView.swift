import SwiftUI

struct HomeControlCenterScreen:View {
    @ObservedObject var home:HomeStore
    @ObservedObject var project:WholeHomeStore
    @ObservedObject var scene:SceneStore
    @StateObject private var favorites=HomeControlFavorites()
    @State private var lamps=false
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            TimelineView(.periodic(from:.now,by:15)) { timeline in
                HomeControlCenterContent(controls:home.controls,ready:home.ready,authorized:home.authorized,busy:home.busy,reading:home.readingControls,errors:home.controlErrors,updated:home.statusUpdates,contextID:home.bindingContextID,now:timeline.date,policy:.homeKit,favorites:favorites,onSet:{ home.setPower($0) },onRead:{ home.refreshStatus($0) },onRefresh:{ home.refresh() },onLampPanel:{ lamps=true },message:home.message)
            }.navigationTitle("常用控制")
            .toolbar { Button("关闭") { dismiss() } }
            .sheet(isPresented:$lamps) { FurnitureLampControlScreen(project:project,scene:scene,home:home) }
        }
    }
}

/// Injected actions keep previews and isolated verification away from real devices.
struct HomeControlCenterContent:View {
    let controls:[DeviceControl]
    let ready:Bool
    let authorized:Bool
    let busy:Set<ControlID>
    let reading:Set<ControlID>
    let errors:[ControlID:String]
    let updated:[ControlID:Date]
    let contextID:String
    let now:Date
    let policy:HomeControlPolicy
    @ObservedObject var favorites:HomeControlFavorites
    let onSet:(HomeControlAction)->Void
    let onRead:(ControlID)->Void
    let onRefresh:()->Void
    let onLampPanel:()->Void
    var message:String?=nil
    @State private var favoritesOnly=true
    @State private var search=""
    @State private var homeID:UUID?
    @State private var room:String?
    private var saved:[HomeControlFavorite] { favorites.items(contextID:contextID) }
    private var items:[HomeControlCenterItem] { HomeControlCenterItem.items(controls:controls,favorites:saved,policy:policy,favoritesOnly:favoritesOnly,search:search,homeID:homeID,room:room) }
    private var all:[HomeControlCenterItem] { HomeControlCenterItem.items(controls:controls,favorites:saved,policy:policy,favoritesOnly:false,search:"",homeID:nil,room:nil) }
    private var homeIDs:[UUID] { Array(Set((all.map(\.id.home)+saved.map(\.control.home)))).sorted { $0.uuidString<$1.uuidString } }
    private var roomNames:[String] { Array(Set((all.filter { homeID==nil || $0.id.home==homeID }.map(\.room)+saved.filter { homeID==nil || $0.control.home==homeID }.map(\.room)))).sorted() }
    var body:some View {
        Form {
            Section {
                Text("无需先建模，也可找到和收藏家庭中的设备。只有点“开”或“关”才发送控制；收藏、搜索和刷新不切设备。")
                HStack { Button("刷新设备与状态",action:onRefresh);Button("灯模型 / 亮度·色温",action:onLampPanel) }.buttonStyle(.bordered)
                if !ready { ProgressView("正在加载家庭…") }
                else if !authorized { Text("请在系统设置允许家庭访问，再返回刷新。常用记录会保留，不自动重试控制。").foregroundStyle(.orange) }
                if let message,!errors.values.contains(message) { Text(message).foregroundStyle(.orange) }
            }
            Section("筛选") {
                Toggle("只看常用",isOn:$favoritesOnly)
                TextField("搜索设备、家庭或房间",text:$search)
                Picker("家庭",selection:$homeID) {
                    Text("全部家庭").tag(UUID?.none)
                    ForEach(homeIDs,id:\.self) { id in Text(homeName(id)+" ["+String(id.uuidString.prefix(6))+"]").tag(Optional(id)) }
                }
                Picker("房间",selection:$room) { Text("全部房间").tag(String?.none);ForEach(roomNames,id:\.self) { Text($0).tag(Optional($0)) } }
                Text("\(items.count) 个控制点 · 常用 \(saved.count) 个").font(.caption).foregroundStyle(.secondary)
            }
            Section(favoritesOnly ? "常用设备":"家庭设备") {
                ForEach(items) { item in
                    HomeControlCenterRow(item:item,status:status(item),updated:updated[item.id],error:errors[item.id],onSet:{ enabled in if let c=item.control { onSet(.init(c,enabled:enabled)) } },onRead:{ onRead(item.id) },onRefresh:onRefresh)
                    favoriteButtons(item)
                }
                if items.isEmpty { Text("没有符合筛选的设备。可查看全部设备，或清除搜索／家庭／房间条件。").foregroundStyle(.secondary);Button("查看全部并清除筛选") { favoritesOnly=false;search="";homeID=nil;room=nil } }
            }
            if let error=favorites.error { Text(error).foregroundStyle(.red) }
            Section {
                Text("状态超过90秒会标为较旧。重新读取只查询状态，不重放失败命令；结果未知时可明确指定开或关，再等待回读。设备离线、权限未允许或处理中不发送。")
                Text("这里只提供设备已暴露的开关，温度与空调模式尚未接入。常用列表仅保存在本机，不建立模型绑定，也不随场景包传输。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { if saved.isEmpty { favoritesOnly=false } }
        .onChange(of:homeID) { _,_ in room=nil }
        .onChange(of:homeIDs) { _,ids in if let homeID,!ids.contains(homeID) { self.homeID=nil;room=nil } }
    }
    private func status(_ item:HomeControlCenterItem)->HomeControlStatus { .evaluate(control:item.control,ready:ready,authorized:authorized,busy:busy.contains(where:{ $0.sameService(as:item.id) }),reading:reading.contains(where:{ $0.sameService(as:item.id) }),error:errors[item.id],updatedAt:updated[item.id],now:now,policy:policy,identityMatches:item.identityMatches) }
    private func homeName(_ id:UUID)->String { all.first(where:{ $0.id.home==id })?.homeName ?? saved.first(where:{ $0.control.home==id })?.homeName ?? "未匹配家庭" }
    @ViewBuilder private func favoriteButtons(_ item:HomeControlCenterItem)->some View {
        HStack {
            if let favorite=item.favorite {
                Button("移出常用") { _=favorites.remove(favorite.id,contextID:contextID,expectedRevision:favorites.document.revision) }
                if favoritesOnly,search.isEmpty,homeID==nil,room==nil {
                    Button("上移") { _=favorites.move(favorite.id,by:-1,contextID:contextID,expectedRevision:favorites.document.revision) }.disabled(saved.first?.id==favorite.id)
                    Button("下移") { _=favorites.move(favorite.id,by:1,contextID:contextID,expectedRevision:favorites.document.revision) }.disabled(saved.last?.id==favorite.id)
                }
            } else if let control=item.control {
                Button("加入常用",systemImage:"star") { _=favorites.add(control,contextID:contextID,policy:policy,expectedRevision:favorites.document.revision) }
            }
        }.buttonStyle(.borderless)
    }
}
struct HomeControlCenterRow:View {
    let item:HomeControlCenterItem
    let status:HomeControlStatus
    let updated:Date?
    let error:String?
    let onSet:(Bool)->Void
    let onRead:()->Void
    let onRefresh:()->Void
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Text(item.name).font(.headline)
            Text(item.homeName+" / "+item.room+" ["+String(item.id.characteristic.uuidString.prefix(6))+"]").font(.caption).foregroundStyle(.secondary)
            Text(status.title).foregroundStyle(status.canSet ? .primary:.secondary)
            if let updated { Text("最近更新："+updated.formatted(date:.omitted,time:.standard)).font(.caption).foregroundStyle(.secondary) }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("开") { onSet(true) }.disabled(!status.canSet)
                Button("关") { onSet(false) }.disabled(!status.canSet)
                Button("重新读取状态",action:onRead).disabled(!status.canRead)
                if status.kind == .offline || status.kind == .missing { Button("刷新设备列表",action:onRefresh) }
            }.buttonStyle(.bordered)
            if status.kind == .missing { Text("保留常用记录，不按同名设备自动改绑。可刷新，或移出常用后选择当前真实设备。").font(.caption).foregroundStyle(.secondary) }
        }.padding(.vertical,6)
    }
}
