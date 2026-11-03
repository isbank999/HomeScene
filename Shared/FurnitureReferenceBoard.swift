import SwiftUI

/// A visual reference, not a classifier. The chosen image is decoded at a bounded size.
struct FurnitureReferenceBoard:View {
    let sources:[ReferenceColorSource]
    @State private var selected=""
    var body:some View {
        DisclosureGroup("对照实物参考图（可选）") {
            if sources.isEmpty {
                Text("没有参考图也能选款建模；以后可在房间页补照片，无需重新扫描。").font(.caption).foregroundStyle(.secondary)
            } else {
                Picker("参考图",selection:$selected) { ForEach(sources) { Text($0.title).tag($0.id) } }
                if let source=sources.first(where:{ $0.id==selected }) {
                    ReferenceSourceThumbnail(source:source).frame(maxWidth:.infinity).frame(height:220).id(source.id)
                }
                Text("对照图中的厚薄、腿架与圆角选择近似轮廓。这里由你选款，不自动推断实物型号或尺寸。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.onAppear { if selected.isEmpty { selected=sources.first?.id ?? "" } }
    }
}

struct FurnitureSilhouettePicker:View {
    @Binding var selection:FurnitureCatalogSilhouette
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Text("选择轮廓").font(.headline)
            ForEach(FurnitureCatalogSilhouette.allCases,id:\.self) { value in
                Button { selection=value } label: {
                    HStack {
                        Image(systemName:value.symbol).frame(width:26)
                        VStack(alignment:.leading) {
                            Text(value.title)
                            Text(value.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer();if selection==value { Image(systemName:"checkmark.circle.fill") }
                    }.padding(9).background(selection==value ? Color.accentColor.opacity(0.12):Color.secondary.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius:8)).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }
}
