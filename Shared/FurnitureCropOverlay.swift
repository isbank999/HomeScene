import SwiftUI

/// Only the six handles intercept input; the wire frame leaves orbit gestures available.
struct FurnitureCropOverlay:View {
    let projection:FurnitureCropProjection
    @Binding var options:FurnitureMeshCleanup
    let drag:(FurnitureCropFace,FurnitureMeshCleanup,CGPoint,CGPoint)->FurnitureMeshCleanup?
    let editing:(Bool)->Void
    var body:some View {
        ZStack(alignment:.topLeading) {
            Canvas { context,_ in
                for (a,b) in FurnitureCropFrame.edges {
                    var edge=Path();edge.move(to:projection.corners[a]);edge.addLine(to:projection.corners[b])
                    context.stroke(edge,with:.color(.yellow),style:StrokeStyle(lineWidth:2,dash:[6,3]))
                }
                for handle in projection.handles {
                    var leader=Path();leader.move(to:handle.anchor);leader.addLine(to:handle.point)
                    context.stroke(leader,with:.color([Color.red,.green,.cyan][handle.face.axis].opacity(0.8)),lineWidth:1)
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
            ForEach(projection.handles) { handle in
                FurnitureCropHandle(handle:handle,options:$options,drag:drag,editing:editing)
            }
        }.clipped()
    }
}

private struct FurnitureCropHandle:View {
    let handle:FurnitureCropProjection.Handle
    @Binding var options:FurnitureMeshCleanup
    let drag:(FurnitureCropFace,FurnitureMeshCleanup,CGPoint,CGPoint)->FurnitureMeshCleanup?
    let editing:(Bool)->Void
    @State private var startOptions:FurnitureMeshCleanup?
    private var color:Color { [Color.red,.green,.cyan][handle.face.axis] }
    private var label:some View {
        Text(handle.face.title).font(.caption2.bold())
            .foregroundStyle(.white).padding(.horizontal,5).padding(.vertical,7)
            .background(color.opacity(handle.draggable ? 0.9 : 0.35),in:Capsule())
            .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
            .accessibilityLabel("拖动调整"+handle.face.title)
            .accessibilityValue(String(format:"%.1f%%",handle.face.fraction(in:options)*100))
            .accessibilityHint(handle.draggable ? "也可使用调整操作，以百分之一为步进" : "请转动视角后调整，或填写百分比")
            .accessibilityAdjustableAction { direction in
                let delta:Double=direction == .increment ? 0.01 : -0.01
                if let next=handle.face.setting(handle.face.fraction(in:options)+delta,in:options) { options=next }
            }
    }
    private var gesture:some Gesture {
        DragGesture(minimumDistance:0,coordinateSpace:.named("furniture-crop-preview"))
            .onChanged { value in
                guard handle.draggable else { return }
                if startOptions == nil { startOptions=options;editing(true) }
                guard let startOptions,let next=drag(handle.face,startOptions,value.startLocation,value.location) else { return }
                options=next
            }.onEnded { _ in finishDrag() }
    }
    var body:some View { label.highPriorityGesture(gesture).position(handle.point).onDisappear { finishDrag() } }
    private func finishDrag() { if startOptions != nil { startOptions=nil;editing(false) } }
}
