import SwiftUI

struct FurnitureBrushOverlay:View {
    let projection:FurnitureBrushProjection
    @Binding var brush:FurnitureLocalDeformation
    let drag:(FurnitureLocalDeformation,CGPoint,CGPoint)->FurnitureLocalDeformation?
    let editing:(Bool)->Void
    @State private var initial:FurnitureLocalDeformation?
    var body:some View {
        ZStack(alignment:.topLeading) {
            Canvas { context,_ in
                for ring in projection.rings {
                    guard let first=ring.first else { continue };var path=Path();path.move(to:first)
                    for point in ring.dropFirst() { path.addLine(to:point) }
                    context.stroke(path,with:.color(.purple.opacity(0.9)),style:StrokeStyle(lineWidth:2,dash:[5,3]))
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
            Image(systemName:"plus.circle.fill").font(.system(size:28)).foregroundStyle(.white,.purple)
                .frame(width:44,height:44).contentShape(Circle())
                .accessibilityLabel("拖动局部修形中心").accessibilityHint("沿当前视平面移动；深度也可用中心滑块调整")
                .highPriorityGesture(DragGesture(minimumDistance:0,coordinateSpace:.named("furniture-crop-preview"))
                    .onChanged { value in
                        if initial==nil { initial=brush;editing(true) }
                        if let initial,let next=drag(initial,value.startLocation,value.location) { brush=next }
                    }.onEnded { _ in finish() })
                .position(projection.center)
        }.clipped().onDisappear { finish() }
    }
    private func finish() { if initial != nil { initial=nil;editing(false) } }
}
