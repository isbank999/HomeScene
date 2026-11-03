import AppKit
import Foundation
import Security

/// Developer-only credential setup. Does not call any generation service.
@main @MainActor struct Configure3DProvider {
    static func main() {
        guard CommandLine.arguments.count==2,["tripo","meshy"].contains(CommandLine.arguments[1]) else {
            fputs("Usage: configure-3d-provider tripo|meshy\n",stderr);exit(2)
        }
        let provider=CommandLine.arguments[1],service="com.homescene.generator."+provider
        let app=NSApplication.shared;app.setActivationPolicy(.accessory);app.activate(ignoringOtherApps:true)
        let alert=NSAlert();alert.messageText="HomeScene · \(provider == "tripo" ? "Tripo" : "Meshy") 三维服务"
        alert.informativeText="粘贴此服务的 API 密钥，保存到本机钥匙串。此窗口只保存配置，不上传照片、不生成模型或购买额度。密钥不会写入 App、项目文件或聊天。"
        let field=NSSecureTextField(frame:NSRect(x:0,y:0,width:420,height:28));field.placeholderString="API 密钥";alert.accessoryView=field
        alert.addButton(withTitle:"保存到钥匙串");alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn else { print("Cancelled; no credential saved.");return }
        let value=field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines);field.stringValue=""
        guard !value.isEmpty,value.utf8.count<=4096,!value.contains("\n"),!value.contains("\r"),let data=value.data(using:.utf8) else {
            print("Credential not saved: invalid input.");exit(1)
        }
        let query:[String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:"developer-pilot"]
        let update=SecItemUpdate(query as CFDictionary,[kSecValueData as String:data] as CFDictionary)
        let status:OSStatus
        if update==errSecItemNotFound {
            status=SecItemAdd(query.merging([kSecValueData as String:data,kSecAttrLabel as String:"HomeScene \(provider) developer pilot"]){_,new in new} as CFDictionary,nil)
        } else { status=update }
        guard status==errSecSuccess else { print("Keychain write failed (\(status)); no generation request sent.");exit(1) }
        print("Saved provider credential in Keychain. No upload or generation request sent.")
    }
}
