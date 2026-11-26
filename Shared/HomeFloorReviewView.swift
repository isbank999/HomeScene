import SwiftUI
#if !targetEnvironment(macCatalyst)
import ARKit
import RoomPlan
#endif

@MainActor final class HomeFloorReviewModel:ObservableObject {
    @Published var edit:HomeFloorPlanEdit?
    @Published var error:String?
    @Published var busy=false
    @Published var reviewingNewMerge=false
    @Published var reviewingInteriorRepair=false
    private var savedDigest:String?
    let files:HomeFloorPlanFiles
    let draft:HomeStructureDraft
    init(files:HomeStructureDraftFiles,draft:HomeStructureDraft) { self.files = .init(capture:files);self.draft=draft }
    func load()async {
        guard edit==nil,!busy else { return };busy=true;defer { busy=false }
        let files=self.files,draft=self.draft
        do {
            #if !targetEnvironment(macCatalyst)
            try await HomeStructureFloorGeometryBuilder.prepare(files:files,draft:draft)
            #endif
            let result=try await Task.detached(priority:.userInitiated) { try files.load(draft:draft) }.value
            guard !Task.isCancelled else { return };edit = .init(result.plan);savedDigest=result.savedDigest;reviewingNewMerge=result.reviewingNewMerge;reviewingInteriorRepair=result.reviewingInteriorRepair;error=nil
        } catch { self.error=error.localizedDescription }
    }
    func set(_ value:HomeFloorPlan) { guard !busy,var edit else { return };edit.set(value);self.edit=edit;error=nil }
    func undo() { guard !busy,var edit else { return };edit.undo();self.edit=edit;error=nil }
    func redo() { guard !busy,var edit else { return };edit.redo();self.edit=edit;error=nil }
    func confirm()async->HomeFloorPlan? {
        guard !busy,let edit else { return nil }
        if !edit.hasChanges,edit.value.acceptedAt != nil { return edit.value }
        busy=true;defer { busy=false }
        let files=self.files,draft=self.draft,expected=savedDigest,value=edit.value
        do {
            let result=try await Task.detached(priority:.userInitiated) { try files.confirm(value,draft:draft,expectedDigest:expected) }.value
            guard !Task.isCancelled else { return nil };self.edit = .init(result.plan);savedDigest=result.savedDigest
            reviewingNewMerge=false;reviewingInteriorRepair=false;error=nil;return result.plan
        } catch { self.error=error.localizedDescription;return nil }
    }
}
struct HomePlanSelection:Equatable {
    enum Kind { case wall,corner,opening }
    let roomID:UUID
    let objectID:UUID
    let kind:Kind
}
struct HomeFloorReviewScreen:View {
    let files:HomeStructureDraftFiles
    let draft:HomeStructureDraft
    #if !targetEnvironment(macCatalyst)
    var photoSession:ARSession?=nil
    #endif
    var stopPositioning:(()->Void)?=nil
    var onModelAdopted:(()->Void)?=nil
    @State private var positioningEnded=false
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model:HomeFloorReviewModel
    @State private var selectedRoom:UUID?
    @State private var selection:HomePlanSelection?
    @State private var editing=false
    @State private var closing=false
    @State private var photos:HomeFloorPlan?
    @State private var design:HomeFloorPlan?
    init(files:HomeStructureDraftFiles,draft:HomeStructureDraft,onModelAdopted:(()->Void)?=nil) {
        self.files=files;self.draft=draft;_model=StateObject(wrappedValue:.init(files:files,draft:draft))
        self.onModelAdopted=onModelAdopted
    }
    #if !targetEnvironment(macCatalyst)
    init(files:HomeStructureDraftFiles,draft:HomeStructureDraft,photoSession:ARSession?,stopPositioning:(()->Void)?=nil,onModelAdopted:(()->Void)?=nil) {
        self.init(files:files,draft:draft,onModelAdopted:onModelAdopted);self.photoSession=photoSession;self.stopPositioning=stopPositioning
    }
    #endif
    private var issue:String? {
        guard let value=model.edit?.value else { return nil }
        do { _ = try value.validated();return nil } catch { return error.localizedDescription }
    }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    Text("看看家的布局对不对").font(.largeTitle.bold())
                    Text("核对房间形状、门窗和大件摆放。大致正确就可以继续，不用拿尺子逐项量。") .foregroundStyle(.secondary)
                    if let edit=model.edit {
                        HStack {
                            Menu {
                                Button("全屋") { selectedRoom=nil;selection=nil }
                                ForEach(edit.value.rooms) { room in Button(room.name) { selectedRoom=room.id;selection=nil } }
                            } label:{ Label(edit.value.rooms.first(where:{ $0.id==selectedRoom })?.name ?? "全屋",systemImage:"chevron.down") }
                            Spacer()
                            Button(editing ? "完成调整":"调整户型",systemImage:editing ? "checkmark":"hand.draw") { editing.toggle();selection=nil }
                        }
                        HomeFloorPlanCanvas(plan:edit.value,selectedRoom:selectedRoom,editing:editing,selection:selection,onSelect:{ selection=$0;if let id=$0?.roomID { selectedRoom=id } },onChange:model.set)
                            .frame(height:380).clipShape(RoundedRectangle(cornerRadius:24))
                        if editing {
                            Text("拖墙角改长短和转角，拖墙面改宽深；门窗可沿墙拖动。已关联的共用墙会一起调整。") .font(.callout).foregroundStyle(.secondary)
                            HStack {
                                Button("撤销",systemImage:"arrow.uturn.backward",action:model.undo).disabled(!edit.canUndo)
                                Button("重做",systemImage:"arrow.uturn.forward",action:model.redo).disabled(!edit.canRedo)
                            }.buttonStyle(.bordered)
                            selectedControls(edit.value)
                        }
                        if let issue { Label(issue,systemImage:"exclamationmark.circle").font(.callout).foregroundStyle(.orange) }
                        if model.reviewingNewMerge { Text("新增房间后，系统已重新合并全屋布局。上一次的手动调整仍保留在旧版本中，请核对本次布局再继续。") .font(.callout).foregroundStyle(.secondary) }
                        if model.reviewingInteriorRepair { Text("已从原扫描找回之前未显示的内部隔墙和门窗。请核对这份修正稿；旧户型与照片仍保留，无需重扫。") .font(.callout).foregroundStyle(.secondary) }
                        if edit.value.manuallyAdjusted { Text("调整的是方案轮廓，原扫描和相机机位保持原样。请同时看一眼门窗与大件位置。") .font(.caption).foregroundStyle(.secondary) }
                        if edit.value.rooms.contains(where:{ $0.sourceObjects.filter { $0.kind == .wall }.count<3 }) { Label("有房间识别到的墙较少，请仔细核对轮廓，必要时补扫。",systemImage:"viewfinder").font(.callout).foregroundStyle(.secondary) }
                        Button("户型大致正确，继续") {
                            Task {
                                if let value=await model.confirm() {
                                    editing=false
                                    let storage=HomeRoomPhotoFiles(capture:files),draft=self.draft
                                    do {
                                        let document=try await Task.detached(priority:.userInitiated) { try storage.attachAutomatic(draft:draft,layout:value) }.value
                                        if value.rooms.allSatisfy({ room in document.photos.contains { $0.roomID==room.id && $0.layoutID==value.id } }) { design=value }
                                        else { photos=value }
                                    } catch { model.error="自动照片暂未整理完成，已保存的扫描和照片仍在。";photos=value }
                                }
                            }
                        }.buttonStyle(.borderedProminent).controlSize(.large).disabled(issue != nil || model.busy)
                        Text("只保存独立的户型版本，不替换现有小屋。") .font(.caption).foregroundStyle(.secondary)
                    } else if model.busy { ProgressView("正在整理户型…").frame(maxWidth:.infinity,minHeight:300) }
                    if let error=model.error { Text(error).foregroundStyle(.secondary) }
                }.padding(24).frame(maxWidth:850)
            }.frame(maxWidth:.infinity).background(HomeShellStyle.canvas.ignoresSafeArea())
                .navigationTitle("核对户型").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { if model.edit?.hasChanges==true { closing=true } else { dismiss() } } } }
                .confirmationDialog("放弃本页尚未确认的调整？",isPresented:$closing,titleVisibility:.visible) {
                    Button("放弃调整并关闭",role:.destructive) { dismiss() }
                    Button("继续调整",role:.cancel) {}
                } message:{ Text("原扫描与已确认户型仍保留。") }
                .interactiveDismissDisabled(model.edit?.hasChanges==true || model.busy)
                .task { await model.load() }
                .sheet(isPresented:Binding(get:{ photos != nil },set:{ if !$0 { photos=nil } })) {
                    if let photos {
                        #if !targetEnvironment(macCatalyst)
                        HomeRoomPhotosScreen(files:files,draft:draft,layout:photos,photoSession:positioningEnded ? nil:photoSession,stopPositioning:{ positioningEnded=true;stopPositioning?() },onModelAdopted:onModelAdopted)
                        #else
                        HomeRoomPhotosScreen(files:files,draft:draft,layout:photos,onModelAdopted:onModelAdopted)
                        #endif
                    }
                }
                .sheet(isPresented:Binding(get:{ design != nil },set:{ if !$0 { design=nil } })) {
                    if let design { HomeDesignPreviewScreen(files:files,draft:draft,layout:design,onBeginGeneration:{ positioningEnded=true;stopPositioning?() },onModelAdopted:onModelAdopted) }
                }
                .background {
                    #if DEBUG
                    DebugSimpleHomeCapture(name:"floor-review",ready:model.edit != nil && !model.busy,details:["roomCount":model.edit?.value.rooms.count ?? 0,"validLayout":issue==nil,"automaticHomeKitWrites":0])
                    #endif
                }
        }.tint(HomeShellStyle.accent).preferredColorScheme(.light)
    }
    @ViewBuilder private func selectedControls(_ value:HomeFloorPlan)->some View {
        if let selection,let room=value.rooms.first(where:{ $0.id==selection.roomID }) {
            if selection.kind == .wall { Text(String(format:"这面墙约 %.2f 米",room.plan.length(selection.objectID))).font(.callout) }
            if selection.kind == .opening {
                let opening=room.plan.openings.first { $0.id==selection.objectID }
                VStack(alignment:.leading,spacing:12) {
                    Picker("所在墙面",selection:Binding<UUID?>(get:{ opening?.wallID },set:{ id in
                        guard let id else { return }
                        var next=value;next.moveOpening(roomID:room.id,openingID:selection.objectID,wallID:id,position:0.5);model.set(next)
                    })) { Text("请选择墙面").tag(UUID?.none);ForEach(Array(room.plan.vertices.enumerated()),id:\.element.id) { i,p in Text("墙 \(i+1)").tag(UUID?.some(p.id)) } }
                    if let opening {
                        Stepper("\(opening.kind.title)宽约 \(opening.width.formatted(.number.precision(.fractionLength(2)))) 米",value:Binding(get:{ opening.width },set:{ width in
                            var next=value;next.moveOpening(roomID:room.id,openingID:opening.id,wallID:opening.wallID,position:opening.position,width:width);model.set(next)
                        }),in:0.2...8,step:0.05)
                    } else { Text("这个门窗还没接到墙上，请选择所在墙面或拖到墙边。") .font(.callout).foregroundStyle(.orange) }
                }.padding(16).background(.white,in:RoundedRectangle(cornerRadius:18))
            }
        }
    }
}

struct HomeFloorPlanCanvas:View {
    let plan:HomeFloorPlan
    let selectedRoom:UUID?
    let editing:Bool
    let selection:HomePlanSelection?
    let onSelect:(HomePlanSelection?)->Void
    let onChange:(HomeFloorPlan)->Void
    var emphasizedObjects:Set<UUID>=[]
    @State private var start:HomeFloorPlan?
    @State private var dragged:HomeFloorPlan?
    @State private var target:HomePlanSelection?
    @State private var zoom:CGFloat=1
    @State private var zoomBase:CGFloat=1
    private var shown:HomeFloorPlan { dragged ?? plan }
    private func bounds(_ value:HomeFloorPlan)->(Double,Double,Double,Double) {
        let vertices=value.rooms.flatMap { $0.plan.vertices },xs=vertices.map(\.x),zs=vertices.map(\.z)
        let a=xs.min() ?? -2,b=xs.max() ?? 2,c=zs.min() ?? -2,d=zs.max() ?? 2
        return ((a+b)/2,(c+d)/2,max(1,b-a),max(1,d-c))
    }
    var body:some View {
        GeometryReader { geometry in
            let box=bounds(start ?? plan),scale=min((geometry.size.width-70)/box.2,(geometry.size.height-70)/box.3)*zoom
            let point:(ManualPlanPoint)->CGPoint={ .init(x:geometry.size.width/2+($0.x-box.0)*scale,y:geometry.size.height/2+($0.z-box.1)*scale) }
            Canvas { context,_ in
                for room in shown.rooms {
                    let p=room.plan,active=selectedRoom==nil || selectedRoom==room.id
                    var outline=Path();if let a=p.vertices.first { outline.move(to:point(a));for b in p.vertices.dropFirst() { outline.addLine(to:point(b)) };outline.closeSubpath() }
                    context.fill(outline,with:.color(active ? Color(red:0.93,green:0.88,blue:0.78):Color(white:0.94)))
                    for object in room.furniture {
                        let t=object.transform,w=object.dimensions[0]/2,d=object.dimensions[2]/2
                        let corners=[(-w,-d),(w,-d),(w,d),(-w,d)].map { x,z in ManualPlanPoint(x:t[12]+t[0]*x+t[8]*z,z:t[14]+t[2]*x+t[10]*z) }
                        var furniture=Path();furniture.move(to:point(corners[0]));for c in corners.dropFirst() { furniture.addLine(to:point(c)) };furniture.closeSubpath()
                        let emphasized=emphasizedObjects.contains(object.id)
                        context.fill(furniture,with:.color(emphasized ? HomeShellStyle.accent.opacity(0.3):.white.opacity(active ? 0.8:0.4)))
                        context.stroke(furniture,with:.color(emphasized ? HomeShellStyle.accent:.brown.opacity(0.25)),lineWidth:emphasized ? 3:1)
                    }
                    for a in p.vertices {
                        if let edge=p.edge(a.id) {
                            var line=Path();line.move(to:point(edge.0));line.addLine(to:point(edge.1))
                            let selected=selection?.roomID==room.id && selection?.objectID==a.id
                            context.stroke(line,with:.color(selected ? HomeShellStyle.accent:active ? .brown:.gray.opacity(0.5)),style:.init(lineWidth:selected ? 7:5,lineCap:.round))
                            if editing,active {
                                let q=point(a),dot=Path(ellipseIn:CGRect(x:q.x-7,y:q.y-7,width:14,height:14))
                                context.fill(dot,with:.color(.white));context.stroke(dot,with:.color(HomeShellStyle.accent),lineWidth:2)
                            }
                        }
                    }
                    for wall in room.internalWalls {
                        let (a,b)=HomeFloorRoom.segment(wall)
                        var line=Path();line.move(to:point(a));line.addLine(to:point(b))
                        context.stroke(line,with:.color(active ? .brown:.gray.opacity(0.5)),style:.init(lineWidth:5,lineCap:.round))
                    }
                    for opening in p.openings {
                        if let (a,b)=p.edge(opening.wallID) {
                            let l=p.length(opening.wallID),r=opening.width/max(0.01,l)/2
                            let from=ManualPlanPoint(x:a.x+(b.x-a.x)*(opening.position-r),z:a.z+(b.z-a.z)*(opening.position-r))
                            let to=ManualPlanPoint(x:a.x+(b.x-a.x)*(opening.position+r),z:a.z+(b.z-a.z)*(opening.position+r))
                            var line=Path();line.move(to:point(from));line.addLine(to:point(to))
                            context.stroke(line,with:.color(opening.kind == .window ? .cyan:.orange),style:.init(lineWidth:8,lineCap:.round))
                        }
                    }
                    for opening in room.unplacedOpenings {
                        let q=point(.init(x:opening.transform[12],z:opening.transform[14]))
                        context.fill(Path(ellipseIn:.init(x:q.x-9,y:q.y-9,width:18,height:18)),with:.color(.orange))
                    }
                    for passage in room.internalPassages {
                        let t=passage.transform,h=passage.dimensions[0]/2
                        var line=Path();line.move(to:point(.init(x:t[12]-t[0]*h,z:t[14]-t[2]*h)));line.addLine(to:point(.init(x:t[12]+t[0]*h,z:t[14]+t[2]*h)))
                        context.stroke(line,with:.color(passage.kind == .window ? .cyan:.orange),style:.init(lineWidth:8,lineCap:.round))
                    }
                    if emphasizedObjects.isEmpty,let center=p.interiorPoint { context.draw(Text(room.name).font(.caption.bold()).foregroundColor(.primary),at:point(center)) }
                    for object in room.furniture where emphasizedObjects.contains(object.id) {
                        if let number=emphasizedObjects.sorted(by:{ $0.uuidString<$1.uuidString }).firstIndex(of:object.id) {
                            let center=point(.init(x:object.transform[12],z:object.transform[14]))
                            context.fill(Path(ellipseIn:.init(x:center.x-11,y:center.y-11,width:22,height:22)),with:.color(HomeShellStyle.accent))
                            context.draw(Text("\(number+1)").font(.caption.bold()).foregroundColor(.white),at:center)
                        }
                    }
                }
            }.background(Color(red:0.97,green:0.96,blue:0.93)).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onChanged { event in
                    if start==nil {
                        start=plan;target=hit(event.startLocation,scale:scale,point:point);onSelect(target)
                    }
                    guard editing,let target,let initial=start,hypot(event.translation.width,event.translation.height)>3 else { return }
                    var next=initial
                    let dx=Double(event.translation.width/scale),dz=Double(event.translation.height/scale)
                    switch target.kind {
                    case .corner:
                        if let a=initial.rooms.first(where:{ $0.id==target.roomID })?.plan.vertices.first(where:{ $0.id==target.objectID }) { next.moveCorner(roomID:target.roomID,cornerID:target.objectID,x:a.x+dx,z:a.z+dz) }
                    case .wall:next.moveWall(roomID:target.roomID,wallID:target.objectID,dx:dx,dz:dz)
                    case .opening:
                        guard let room=initial.rooms.first(where:{ $0.id==target.roomID }) else { return }
                        let world=ManualPlanPoint(x:box.0+Double(event.location.x-geometry.size.width/2)/scale,z:box.1+Double(event.location.y-geometry.size.height/2)/scale)
                        let edges=room.plan.vertices.compactMap { a -> (UUID,Double,Double)? in
                            guard let (a,b)=room.plan.edge(a.id) else { return nil };let l=room.plan.length(a.id),u=((world.x-a.x)*(b.x-a.x)+(world.z-a.z)*(b.z-a.z))/(l*l)
                            return (a.id,u,abs(ManualRoomPlan.orient(a,b,world))/l)
                        }.filter { (-0.05...1.05).contains($0.1) }.sorted { $0.2<$1.2 }
                        if let edge=edges.first,edge.2<0.6 { next.moveOpening(roomID:room.id,openingID:target.objectID,wallID:edge.0,position:edge.1) }
                    }
                    dragged=next
                }.onEnded { _ in if let dragged { onChange(dragged) };start=nil;dragged=nil;target=nil })
                .simultaneousGesture(MagnificationGesture().onChanged { value in zoom=min(4,max(0.7,zoomBase*value)) }.onEnded { _ in zoomBase=zoom })
                .overlay(alignment:.bottomTrailing) { Button("适应画面",systemImage:"arrow.up.left.and.arrow.down.right") { zoom=1;zoomBase=1 }.font(.caption).padding(10).background(.regularMaterial,in:Capsule()).padding(10) }
                .accessibilityLabel(editing ? "户型编辑图，可拖墙角、墙面和门窗":"全屋户型核对图，可双指缩放")
        }
    }
    private func hit(_ location:CGPoint,scale:Double,point:(ManualPlanPoint)->CGPoint)->HomePlanSelection? {
        func distance(_ p:ManualPlanPoint)->CGFloat { let p=point(p);return hypot(p.x-location.x,p.y-location.y) }
        let rooms=plan.rooms.sorted { ($0.id==selectedRoom ? 0:1)<($1.id==selectedRoom ? 0:1) }
        for room in rooms {
            if editing,let vertex=room.plan.vertices.min(by:{ distance($0)<distance($1) }),distance(vertex)<19 { return .init(roomID:room.id,objectID:vertex.id,kind:.corner) }
            for opening in room.plan.openings {
                if let (a,b)=room.plan.edge(opening.wallID),distance(.init(x:a.x+(b.x-a.x)*opening.position,z:a.z+(b.z-a.z)*opening.position))<22 { return .init(roomID:room.id,objectID:opening.id,kind:.opening) }
            }
            for opening in room.unplacedOpenings where distance(.init(x:opening.transform[12],z:opening.transform[14]))<22 { return .init(roomID:room.id,objectID:opening.id,kind:.opening) }
            for a in room.plan.vertices {
                let (a,b)=room.plan.edge(a.id)!,pa=point(a),pb=point(b),dx=pb.x-pa.x,dy=pb.y-pa.y,l=dx*dx+dy*dy
                let u=l>0 ? ((location.x-pa.x)*dx+(location.y-pa.y)*dy)/l:-1
                if (0...1).contains(u),hypot(location.x-pa.x-u*dx,location.y-pa.y-u*dy)<15 { return .init(roomID:room.id,objectID:a.id,kind:.wall) }
            }
        }
        return nil
    }
}
