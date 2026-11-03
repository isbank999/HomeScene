#if DEBUG
import SwiftUI

/// Explicit developer route, always requires an isolated draft directory argument.
struct DebugHomeFloorReview:View {
    @State private var draft:HomeStructureDraft?
    @State private var files:HomeStructureDraftFiles?
    @State private var error:String?
    var body:some View {
        Group {
            if let draft,let files { HomeFloorReviewScreen(files:files,draft:draft) }
            else if let error { Text(error).padding() }
            else { ProgressView("正在读取验证副本…") }
        }.task {
            let args=CommandLine.arguments
            guard let i=args.firstIndex(of:"--probe-drafts"),args.indices.contains(i+1) else { error="Missing isolated --probe-drafts directory";return }
            let files=HomeStructureDraftFiles(root:URL(fileURLWithPath:args[i+1]))
            do { guard let draft=try files.recent().first else { throw HomeFloorPlan.Failure.source };self.files=files;self.draft=draft }
            catch { self.error=error.localizedDescription }
        }
    }
}
#endif
