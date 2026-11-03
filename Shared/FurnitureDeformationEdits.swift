import Foundation

/// Single validated value edits; the placement draft owns history and persistence.
enum FurnitureDeformationEdits {
    static func adding(_ brush:FurnitureLocalDeformation,to options:FurnitureMeshCleanup)->FurnitureMeshCleanup? {
        var next=options;var strokes=next.localDeformations ?? [];guard strokes.count<8 else { return nil };strokes.append(brush);next.localDeformations=strokes
        return next.isValid ? next : nil
    }
    static func replacing(_ index:Int,with brush:FurnitureLocalDeformation,in options:FurnitureMeshCleanup)->FurnitureMeshCleanup? {
        guard var strokes=options.localDeformations,strokes.indices.contains(index) else { return nil }
        strokes[index]=brush;var next=options;next.localDeformations=strokes;return next.isValid ? next : nil
    }
    static func removing(_ index:Int,from options:FurnitureMeshCleanup)->FurnitureMeshCleanup? {
        guard var strokes=options.localDeformations,strokes.indices.contains(index) else { return nil }
        strokes.remove(at:index);var next=options;next.localDeformations=strokes.isEmpty ? nil : strokes;return next.isValid ? next : nil
    }
    static func moving(_ index:Int,by offset:Int,in options:FurnitureMeshCleanup)->FurnitureMeshCleanup? {
        guard var strokes=options.localDeformations,[-1,1].contains(offset),strokes.indices.contains(index),strokes.indices.contains(index+offset) else { return nil }
        strokes.swapAt(index,index+offset);var next=options;next.localDeformations=strokes;return next.isValid ? next : nil
    }
}
