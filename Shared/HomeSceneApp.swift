import SwiftUI
@main
struct HomeSceneApp: App {
    private let services = AppServices.development
    @StateObject private var home = HomeStore()
    @StateObject private var scene = SceneStore()
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if CommandLine.arguments.contains("--lamp-lighting-check") { DebugRefinedLampLighting() }
            else if CommandLine.arguments.contains("--install-refined-model") { DebugRefinedModelInstaller().environmentObject(home).environmentObject(scene) }
            else if CommandLine.arguments.contains("--native-texture-probe") { DebugNativeTextureProbe() }
            else if CommandLine.arguments.contains("--photo-camera-probe") {
                #if !targetEnvironment(macCatalyst)
                DebugHomePhotoCameraProbe()
                #else
                Text("相机检查仅在iOS运行")
                #endif
            }
            else if CommandLine.arguments.contains("--photo-map-probe") {
                #if !targetEnvironment(macCatalyst)
                DebugHomePhotoMapProbe()
                #else
                Text("拍摄定位地图检查仅在iOS运行")
                #endif
            }
            else if CommandLine.arguments.contains("--home-geometry-probe") {
                #if !targetEnvironment(macCatalyst)
                DebugHomeStructureGeometryProbe()
                #else
                Text("结构核对仅在iOS运行")
                #endif
            }
            else if CommandLine.arguments.contains("--local-miniature-probe") { DebugLocalMiniatureProbe() }
            else if CommandLine.arguments.contains("--home-floor-review-probe") { DebugHomeFloorReview() }
            else if CommandLine.arguments.contains("--design-service-probe") { DebugHomeGeneratorProbe().environmentObject(home).environmentObject(scene) }
            else { HomeShellView(featureAccess:services.featureAccess).environmentObject(home).environmentObject(scene) }
            #else
            HomeShellView(featureAccess:services.featureAccess).environmentObject(home).environmentObject(scene)
            #endif
        }
    }
}
