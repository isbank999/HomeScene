# 构建、检查与设备工作流

本文件是整理后的当前操作入口；[此前设备流程记录](Docs/History/DEVELOPMENT_WORKFLOW.zh-CN-before-git-2026-11-03.md)用于追溯。2026-11-03 资料整理和 Git 上传没有安装手机；最近产品批次按用户要求先完成开发、暂缓真机安装。以后按用户最新批次要求执行，不能沿用一次清空或付费授权。

## 打开与构建

在仓库根目录打开 `HomeScene.xcodeproj`。`project.yml` 是 XcodeGen 项目定义；修改源文件归属后可运行 `xcodegen generate`。当前签名团队属于原开发环境，在自己的 Mac 上选择自己的团队和必要的唯一 Bundle ID。仓库没有证书、描述文件或提供商密钥。

不签名的 iOS 编译检查：

```sh
xcodebuild -project HomeScene.xcodeproj -scheme HomeScene \
  -destination 'generic/platform=iOS' -configuration Debug CODE_SIGNING_ALLOWED=NO build
```

Mac Catalyst 检查：

```sh
xcodebuild -project HomeScene.xcodeproj -scheme HomeScene \
  -destination 'generic/platform=macOS,variant=Mac Catalyst' -configuration Debug build
```

Intel Mac 可在上述命令追加 `ARCHS=x86_64 ONLY_ACTIVE_ARCH=YES`；Apple Silicon 选择自身适用架构，不把 Intel 限定写进发布配置。

## 本地原生检查

```sh
xcodebuild -project HomeScene.xcodeproj -scheme HomeSceneTests \
  -destination 'platform=macOS' \
  -only-testing:HomeSceneTests/HomeMaterialDecorTests test
```

这是五项材质/墙画定向检查，不是全量产品测试。另见 [最近验证摘要](Docs/验证摘要-2026-11-03.zh-CN.md)。需要私人留存资料的集成用例在资料缺少时会跳过，应分别记录通过、失败和跳过；不能以合成用例替代真实扫描/效果验收。部分旧测试/开发工具仍依赖原工作区路径，移机后需先审查路径，不宣称所有开发脚本已可移植。

## 真机更新

1. 先完成本批适用检查与正确版本的签名构建，再检查本次设备列表和 Bundle ID；不拿旧产物冒充新安装。
2. 更新前独立备份 App 用户资料并记录文件集合/SHA-256；正常更新不卸载、不清空、不回滚用户的新修改。
3. 安装后普通启动，不带调试/自动扫描/真灯控制参数，再复核资料。
4. 分别记录构建、签名、安装、启动和现场功能验收。连接、锁屏、信任或签名问题明确报告，继续不依赖设备的工作。
5. 清空重装、付费调用和发送新的住宅资料只能使用对应的明确授权，旧单次授权不复用。

`Scripts/install-ios-development.py` 保留原开发环境的备份/安装实现；使用前检查它的工作区路径、设备和输出目录，不直接照抄历史 UDID 或本机路径。

## 服务与资源

已保存小屋、布局核对与 HomeKit 日常控制可在生成服务离线时使用。当前 AI 外观创作和批准后的复杂三维编译仍使用开发 HTTPS/Python/Blender 服务；这不是发布版可要求用户维护的环境，正式云服务尚未完成。不要把示例配置当作已验证可用的模型选型或价格，不要为了构建/归档自动发真实 AI 请求。

新版 `room-photo-appearance-v3` 将当前房间照片选区、贴图像素、分墙材质、编译版本和预览相机冻结。三维交付沿用已确认版本，不再调用模型另画一次。仅用照片 ID 或有效 JSON 不能证明材质识别准确；必须另做真实新房间的外观验收。生成中的半成品不得覆盖现有小屋。

离线编译联调可以运行 `Scripts/verify-universal-room-generation.py --output <新的工作目录> --blender <已安装的Blender可执行文件>`。该脚本只使用自建照片与两套控制户型，验证二维／三维资源、取景和像素一致，不上传资料或调用 AI。它不代替新房间实际效果验收。原生检查需分别记录未启用的受控 TLS 下载用例，不能计作通过。


## 二维出图前检查

1. 核对当前户型版本、房间轮廓、隔墙、门窗和主要家具的位置与朝向。手工修正过的结构以最新确认稿为准。
2. 逐房核对实际选入的照片、可读性与摘要。把墙面、地面、分区和主要家具逐项绑定到能看清该项的同房实拍。机位与缩略图只供找图，风格参考仅供光影和质感对照。
3. 把证据清单放入一次房间外观分析。主要墙地／家具缺失、材质需要分开而渲染器暂时无法表达，或核对项与渲染参数引用的照片不同，暂停输出正式效果图。渲染地面细分不逐片列为强制证据项。小型边桌／矮柜可用明确标注的简化外观继续，引用本房已观察基础材质作为上下文，不冒充该物件的实拍确认；位置和朝向仍锁定。
4. 按确认户型渲染后，核对开口、摆放和使用的实际材质，再给用户确认。二维外观获确认后，三维继续复用同一版参数并单独验收材质与多视角表现。
5. 独立的手工渲染或图像工具试验也记录同一清单。没有完成核对的输出归为结构稿或外观试验。
