import SwiftUI

struct ScanOutlineRepairScreen:View {
    let source:ScanOutlineRepairSource
    var changed:(Bool)->Void
    var finish:(ScanOutlineResolution)->Void
    @State private var selection=ScanWallSelection()
    @State private var design:ManualRoomDesignDraft?
    @State private var selectedAtGeneration:[ScanWallChoice]=[]
    @State private var checked=false
    @State private var removedChecked=false
    @State private var error:String?
    private var removed:Set<UUID> { source.openings(selectedAtGeneration).subtracting(Set(design?.plan.openings.map(\.id) ?? [])) }
    var body:some View {
        Form {
            Section("先确定外圈墙") {
                Text("扫描包含断口或分支，需要手动确定房间外圈。沿外圈顺时针或逆时针依次点击墙号，方向不对可反向；未选墙按原高度、位置和门窗保留，之后再处理内墙。")
                Text("灰色虚线是原扫描。这里不会替你判断真实户型，也不要求尺量；明显缺失的大段墙，请先核对实物。").font(.caption).foregroundStyle(.secondary)
                if design==nil {
                    ScanWallSelectionCanvas(walls:source.walls,selection:selection.walls) { id in
                        var next=selection.walls
                        if let i=next.firstIndex(where:{ $0.id==id }) { next.remove(at:i) } else { next.append(.init(id:id)) }
                        selection.set(next);error=nil
                    }.frame(height:320)
                    HStack {
                        Button("撤销") { selection.undo() }.disabled(!selection.canUndo)
                        Button("重做") { selection.redo() }.disabled(!selection.canRedo)
                        Button("清空选择") { selection.set([]) }.disabled(selection.walls.isEmpty)
                    }
                    ForEach(Array(selection.walls.enumerated()),id:\.element.id) { i,choice in
                        HStack {
                            Text("第\(i+1)段 · 原墙\(wallNumber(choice.id)) · \(choice.reversed ? "反向":"正向")")
                            Spacer()
                            Button("反向") { var next=selection.walls;next[i].reversed.toggle();selection.set(next) }
                            Button("上移") { move(i,-1) }.disabled(i==0)
                            Button("下移") { move(i,1) }.disabled(i==selection.walls.count-1)
                            Button("移出外圈") { var next=selection.walls;next.remove(at:i);selection.set(next) }
                        }
                    }
                    Text("已选 \(selection.walls.count) 面外圈墙；另外 \(source.retained(selection.walls).count) 面墙原样保留。箭头表示当前选用方向。").font(.caption)
                    Button("按此顺序生成修补轮廓") { generate() }.disabled(selection.walls.count<3)
                    Text("生成时将25厘米内的相邻端点取中点；更大断口会新增连接段，下一页可见并可调整。交叉或折返的顺序会提示修改，不会自动重排。").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("返回重新选择外圈墙") { design=nil;checked=false;removedChecked=false;error=nil }
                }
            }
            if let draft=design {
                Section("连接段与保留墙") {
                    let ids=Set(source.walls.map(\.id)),bridges=draft.plan.vertices.filter { !ids.contains($0.id) }
                    if bridges.isEmpty { Text("没有新增连接段。") }
                    ForEach(bridges) { point in Text(String(format:"新增连接段 · %.2f 米",draft.plan.length(point.id))).foregroundStyle(.orange) }
                    Text("\(source.retained(selectedAtGeneration).count) 面未选墙及其门窗保留原模型，统一层高仅作用于新外圈墙。内墙可能需要后续单独调整，预览时请留意交接。")
                }
                ManualPlanEditor(draft:Binding(get:{ design! },set:{ design=$0;checked=false;removedChecked=false }),height:source.height,underlay:source.walls,interiorEditing:false,presets:false)
                Section("核对后进入更新预览") {
                    Text("原门窗按所属墙转入，可调整尺寸和位置。若提示越界或重叠，先修改；门洞可直接显示为空洞，无需连接相邻房间。")
                    if !removed.isEmpty {
                        Text("已移除 \(removed.count) 个原门窗／通道；不会转移到别的墙。").foregroundStyle(.orange)
                        Toggle("确认移除以上原门窗／通道",isOn:$removedChecked)
                    }
                    Toggle("已核对外轮廓、连接段与保留墙面",isOn:$checked)
                    Button("使用此轮廓，继续调整与预览") { complete() }.disabled(!checked || (!removed.isEmpty && !removedChecked))
                    Text("此步不保存。下一步仍需生成三维预览、对比原房间，并明确“备份并更新”。").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .buttonStyle(.borderless)
        .onChange(of:selection.walls) { _,value in changed(!value.isEmpty || design != nil) }
        .onChange(of:design?.plan) { _,value in changed(value != nil || !selection.walls.isEmpty) }
        #if DEBUG
        .task {
            guard CommandLine.arguments.contains("--outline-repair-seed-probe") else { return }
            let count=source.walls.count,indices=count==4 ? [0,2,1,3]:count==11 ? [0,2,5,4,6,3,1,8,7,10]:Array(0..<count)
            selection.set(indices.map { .init(id:source.walls[$0].id) });generate()
            if CommandLine.arguments.contains("--outline-repair-continue-probe"),design != nil { checked=true;complete() }
        }
        #endif
    }
    private func wallNumber(_ id:UUID)->Int { (source.walls.firstIndex { $0.id==id } ?? -1)+1 }
    private func move(_ i:Int,_ offset:Int) { var next=selection.walls;next.swapAt(i,i+offset);selection.set(next) }
    private func generate() {
        do { design=ManualRoomDesignDraft(try source.makePlan(selection.walls));selectedAtGeneration=selection.walls;checked=false;removedChecked=false;error=nil }
        catch { self.error=error.localizedDescription }
    }
    private func complete() {
        guard let design,checked,removed.isEmpty || removedChecked else { return }
        let resolution=ScanOutlineResolution(choices:selectedAtGeneration,plan:design.plan,removedOpenings:removed)
        do { _=try source.record(resolution);finish(resolution) } catch { self.error=error.localizedDescription }
    }
}
private struct ScanWallSelectionCanvas:View {
    let walls:[PlanSurface]
    let selection:[ScanWallChoice]
    var select:(UUID)->Void
    var body:some View {
        GeometryReader { geometry in
            let xs=walls.flatMap { [$0.startX,$0.endX] },zs=walls.flatMap { [$0.startZ,$0.endZ] }
            let minX=xs.min() ?? -2,maxX=xs.max() ?? 2,minZ=zs.min() ?? -2,maxZ=zs.max() ?? 2
            let scale=min((geometry.size.width-80)/max(1,maxX-minX),(geometry.size.height-80)/max(1,maxZ-minZ))
            let point:(Double,Double)->CGPoint={ x,z in CGPoint(x:geometry.size.width/2+(x-(minX+maxX)/2)*scale,y:geometry.size.height/2+(z-(minZ+maxZ)/2)*scale) }
            ZStack {
                Color(white:0.96)
                ForEach(Array(walls.enumerated()),id:\.element.id) { i,wall in
                    let start=point(wall.startX,wall.startZ),end=point(wall.endX,wall.endZ),index=selection.firstIndex { $0.id==wall.id }
                    Path { $0.move(to:start);$0.addLine(to:end) }.stroke(index==nil ? Color.gray:Color.blue,style:StrokeStyle(lineWidth:6,dash:index==nil ? [6,4]:[])).allowsHitTesting(false)
                    let backwards=index.map { selection[$0].reversed } ?? false
                    let a=backwards ? end:start,b=backwards ? start:end,dx=b.x-a.x,dz=b.y-a.y,l=max(1,hypot(dx,dz))
                    Path { path in
                        let tip=CGPoint(x:a.x+dx*0.78,y:a.y+dz*0.78)
                        path.move(to:CGPoint(x:tip.x-dx/l*10+dz/l*5,y:tip.y-dz/l*10-dx/l*5));path.addLine(to:tip)
                        path.addLine(to:CGPoint(x:tip.x-dx/l*10-dz/l*5,y:tip.y-dz/l*10+dx/l*5))
                    }.stroke(index==nil ? Color.gray:Color.blue,lineWidth:3).allowsHitTesting(false)
                    Button { select(wall.id) } label: {
                        Text("墙\(i+1)"+(index.map { " [\($0+1)]" } ?? "" )).font(.caption.bold()).padding(6).background(.regularMaterial,in:RoundedRectangle(cornerRadius:6))
                    }.buttonStyle(.plain).foregroundStyle(index==nil ? Color.primary:Color.blue).position(x:(start.x+end.x)/2,y:(start.y+end.y)/2)
                }
            }.clipShape(RoundedRectangle(cornerRadius:10))
        }
    }
}
