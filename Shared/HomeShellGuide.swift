import SwiftUI
import RealityKit
import UIKit

/// A self-contained demonstration. It never receives a HomeStore or real device identifier.
struct HomeShellGuide:View {
    let onCreate:()->Void
    @Environment(\.dismiss) private var dismiss
    @State private var page=0
    @State private var lampOn=false
    var body:some View {
        NavigationStack {
            VStack(spacing:20) {
                TabView(selection:$page) {
                    introduction.tag(0)
                    interaction.tag(1)
                    confirmation.tag(2)
                }.tabViewStyle(.page(indexDisplayMode:.never))
                HStack(spacing:7) { ForEach(0..<3,id:\.self) { index in Capsule().fill(index==page ? HomeShellStyle.accent:HomeShellStyle.accent.opacity(0.18)).frame(width:index==page ? 20:7,height:7) } }.accessibilityLabel("引导第 \(page+1) 页，共 3 页")
                Button(page==2 ? "创建我的小屋":"继续") {
                    if page==2 { onCreate() } else { withAnimation { page += 1 } }
                }.buttonStyle(.borderedProminent).controlSize(.large).frame(maxWidth:.infinity)
                Button("稍后再说") { dismiss() }.font(.callout)
            }.padding(24).background(HomeShellStyle.canvas.ignoresSafeArea())
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("跳过") { dismiss() } } }
                .tint(HomeShellStyle.accent)
        }
    }
    private var introduction:some View {
        VStack(spacing:24) {
            Image(systemName:"viewfinder").font(.system(size:75,weight:.ultraLight)).foregroundStyle(HomeShellStyle.accent)
            Text("从家的布局开始").font(.largeTitle.bold())
            Text("用 iPhone 按房间扫描，自动留下户型、家具位置和多方位照片。核对布局后，继续生成家的方案。")
                .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Label("扫描自动留图，补拍为可选",systemImage:"checkmark.circle").font(.callout)
        }.padding().frame(maxWidth:650)
    }
    private var interaction:some View {
        VStack(spacing:18) {
            Text("试着转一转小屋").font(.title.bold())
            HomeGuideModel(lampOn:lampOn).frame(minHeight:220,maxHeight:380).clipShape(RoundedRectangle(cornerRadius:26))
                .accessibilityLabel("可拖动旋转、双指缩放的示例小屋")
            Text("拖动旋转，双指缩放。选择设备，再打开控制卡片。").foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button { lampOn.toggle() } label:{ Label(lampOn ? "关闭示例灯":"打开示例灯",systemImage:lampOn ? "lightbulb.fill":"lightbulb") }.buttonStyle(.bordered)
            Text("这是交互示例，不会控制家里的灯。") .font(.caption).foregroundStyle(.secondary)
        }.padding(.bottom,30).frame(maxWidth:650)
    }
    private var confirmation:some View {
        VStack(alignment:.leading,spacing:28) {
            Text("先看方案，再拥有小屋").font(.largeTitle.bold())
            row("1","核对户型","确认房间形状、相对位置与主要摆设。")
            row("2","看二维方案","AI 参考照片整理杂物，保留主要家具款式和颜色。")
            row("3","确认后生成三维","满意再生成，下载后放置灯具控制点。")
            Text("可以随时退出；已有小屋和设备绑定会继续保留。") .font(.callout).foregroundStyle(.secondary)
        }.padding().frame(maxWidth:650)
    }
    private func row(_ number:String,_ title:String,_ detail:String)->some View {
        HStack(alignment:.top,spacing:16) {
            Text(number).font(.headline).frame(width:34,height:34).background(.white,in:Circle())
            VStack(alignment:.leading,spacing:6) { Text(title).font(.headline);Text(detail).foregroundStyle(.secondary) }
        }
    }
}

private struct HomeGuideModel:UIViewRepresentable {
    let lampOn:Bool
    func makeCoordinator()->Coordinator { Coordinator() }
    func makeUIView(context:Context)->ARView {
        let view=ARView(frame:.zero,cameraMode:.nonAR,automaticallyConfigureSession:false)
        view.environment.background = .color(UIColor(red:0.955,green:0.948,blue:0.925,alpha:1))
        context.coordinator.build(view)
        view.addGestureRecognizer(UIPanGestureRecognizer(target:context.coordinator,action:#selector(Coordinator.pan(_:))))
        view.addGestureRecognizer(UIPinchGestureRecognizer(target:context.coordinator,action:#selector(Coordinator.pinch(_:))))
        return view
    }
    func updateUIView(_ view:ARView,context:Context) { context.coordinator.setLamp(lampOn) }
    @MainActor final class Coordinator:NSObject {
        let anchor=AnchorEntity(world:.zero),camera=PerspectiveCamera(),lamp=ModelEntity()
        var yaw:Float=0.65,pitch:Float=0.65,radius:Float=7.3
        func build(_ view:ARView) {
            view.scene.addAnchor(anchor);anchor.addChild(camera)
            box([4,0.12,3],[0,-0.08,0],UIColor(red:0.80,green:0.70,blue:0.57,alpha:1))
            box([4,2.3,0.10],[0,1.1,-1.5],UIColor(red:0.94,green:0.91,blue:0.84,alpha:1))
            box([0.10,2.3,3],[-2,1.1,0],UIColor(red:0.90,green:0.87,blue:0.79,alpha:1))
            box([1.6,0.85,0.75],[0.7,0.43,-0.95],UIColor(red:0.52,green:0.35,blue:0.23,alpha:1))
            box([1.55,0.08,0.8],[0.7,0.90,-0.95],UIColor(red:0.64,green:0.46,blue:0.29,alpha:1))
            box([0.65,0.12,0.62],[0.7,0.5,0],UIColor(red:0.68,green:0.41,blue:0.24,alpha:1))
            box([0.65,0.65,0.1],[0.7,0.83,0.28],UIColor(red:0.68,green:0.41,blue:0.24,alpha:1))
            for x:Float in [0.45,0.95] { for z:Float in [-0.21,0.21] { box([0.06,0.5,0.06],[x,0.2,z],.darkGray) } }
            box([1.45,0.85,0.12],[-0.3,1.45,-1.42],UIColor(red:0.67,green:0.80,blue:0.84,alpha:1))
            lamp.model = .init(mesh:.generateSphere(radius:0.14),materials:[UnlitMaterial(color:.white)])
            lamp.position=[1.23,1.10,-0.95];anchor.addChild(lamp)
            let light=DirectionalLight();light.light.intensity=1800;light.look(at:[0,0,0],from:[3,6,4],relativeTo:nil);anchor.addChild(light)
            updateCamera()
        }
        private func box(_ size:SIMD3<Float>,_ position:SIMD3<Float>,_ color:UIColor) {
            let item=ModelEntity(mesh:.generateBox(size:size,cornerRadius:0.035),materials:[SimpleMaterial(color:color,roughness:0.8,isMetallic:false)])
            item.position=position;anchor.addChild(item)
        }
        func setLamp(_ on:Bool) { lamp.model?.materials=[UnlitMaterial(color:on ? UIColor.systemYellow:UIColor.white)] }
        func updateCamera() {
            let center=SIMD3<Float>(0,0.65,0)
            camera.look(at:center,from:center+[radius*cos(pitch)*sin(yaw),radius*sin(pitch),radius*cos(pitch)*cos(yaw)],relativeTo:nil)
        }
        @objc func pan(_ gesture:UIPanGestureRecognizer) {
            let delta=gesture.translation(in:gesture.view);gesture.setTranslation(.zero,in:gesture.view)
            yaw -= Float(delta.x)*0.008;pitch=min(1.3,max(0.15,pitch+Float(delta.y)*0.006));updateCamera()
        }
        @objc func pinch(_ gesture:UIPinchGestureRecognizer) { radius=min(12,max(4,radius/Float(gesture.scale)));gesture.scale=1;updateCamera() }
    }
}

struct HomeLocalCreationScreen:View {
    let onImport:()->Void
    var onModelAdopted:(()->Void)?=nil
    @Environment(\.dismiss) private var dismiss
    @State private var scanning=false
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:24) {
                    Text("留下布局，创造家的样子").font(.largeTitle.bold())
                    Text("扫描时自动记录户型和多方位照片。核对布局、确认二维方案后，再生成三维小屋。") .font(.title3).foregroundStyle(.secondary)
                    VStack(alignment:.leading,spacing:20) {
                        Label("扫描与核对户型",systemImage:"viewfinder")
                        Label("自动整理参考照片",systemImage:"photo.on.rectangle")
                        Label("确认二维方案",systemImage:"square.grid.2x2")
                        Label("生成小屋并放置控制点",systemImage:"house")
                    }.font(.headline).padding(24).frame(maxWidth:.infinity,alignment:.leading).background(.white.opacity(0.8),in:RoundedRectangle(cornerRadius:24))
                    #if !targetEnvironment(macCatalyst)
                    Button("扫描户型") { scanning=true }.buttonStyle(.borderedProminent).controlSize(.large)
                    Text("本次先保存在独立草稿，当前小屋不会被替换。") .font(.caption).foregroundStyle(.secondary)
                    #else
                    Text("请用支持 LiDAR 的 iPhone 扫描，再将小屋文件传到 Mac。") .foregroundStyle(.secondary)
                    #endif
                    Button("导入已有小屋",action:onImport).buttonStyle(.bordered)
                    Text("扫描会自动留图，核对户型后准备 AI 方案；手动照片为可选。资料先保存在本机，确认范围与费用后才提交生成。") .font(.caption).foregroundStyle(.secondary)
                }.padding(24).frame(maxWidth:680)
            }.frame(maxWidth:.infinity).background(HomeShellStyle.canvas.ignoresSafeArea()).navigationTitle("创建小屋").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { dismiss() } } }
                #if !targetEnvironment(macCatalyst)
                .fullScreenCover(isPresented:$scanning) { HomeStructureCaptureScreen(onModelAdopted:onModelAdopted) }
                #endif
        }.tint(HomeShellStyle.accent)
    }
}
