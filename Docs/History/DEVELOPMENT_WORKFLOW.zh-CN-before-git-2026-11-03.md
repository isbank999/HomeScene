# 每批开发与设备安装

用户已于2026-10-21明确要求：每次开发完成，都把iOS开发版安装到已连接的iPhone。此前“只测Mac”限制已取消，不再逐次询问安装许可。

1. 完成对应代码和必要的自动检查，再构建签名的iOS版本；Mac按本批范围构建验证。构建失败不安装旧产物冒充新版。
2. 检查连接设备与开发版Bundle ID。当前开发标识为com.example.HomeScene，设备由本批设备列表确认，不按过期连接状态判断。
3. 先复制手机Documents到本批独立备份目录，记录文件集合与SHA-256，再更新同一个App，不能卸载或清数据。
4. 普通启动时不携带测试／扫描／设备控制参数；再次复制Documents，核对原场景与绑定。用户期间的新修改只记录、保留，不自动回滚。
5. 分别记录签名构建、安装、启动和现场功能验收。安装／启动成功不等于LiDAR效果、设备开关或性能验收通过。手机不可用、锁屏、信任或钥匙串阻挡时明确说明实际阶段，继续不依赖该问题的工作。

可复用安装工具（在工作区根目录执行，用本次设备ID和全新输出目录替换参数）：

```sh
python3 outputs/HomeScene/Scripts/install-ios-development.py \
  --device DEVICE_ID \
  --output-dir work/BATCH_NAME/ios-deployment
```

工具只针对本项目开发Bundle，先严格检查已构建App的签名，备份／安装／普通启动／复核并输出deployment.json。默认更新不编译、不卸载、不还原备份、不替用户扫描，也不写HomeKit。连接失败或启动失败返回错误并保留已完成阶段的报告；如安装已成功但启动未成功，应分别报告，不能重复询问已经获得的安装授权。

2026-10-23：已配对设备可能通过Wi-Fi传输，不能把文件仍在复制时的45秒超时当成手机未连接。安装工具备份默认120秒，可用`--backup-timeout 180`（15～300秒）调整。安装仍必须等完整备份成功；保留失败尝试报告，使用新的输出目录重试，不用零散文件冒充完整备份。复核采用同样的等待时间，文件有用户期间的改动也只记录、保留，不恢复旧数据。

2026-10-28：本机为Intel Mac，普通Catalyst开发回归可在构建命令追加`ARCHS=x86_64 ONLY_ACTIVE_ARCH=YES`，减少反复编译未运行的arm64切片。不要改项目Release的通用架构支持；报告明确实际构建／运行的平台。完整双架构构建确实在运行时，继续观察原构建进程，不因耗时长或一次观察超时重复启动。

2026-10-28续签：严格codesign通过不代表嵌入的开发描述文件尚未过期。安装工具现在先核对其ExpirationDate，过期或不足5分钟就停在备份／安装之前，不输出描述文件正文或凭据。本次用户登录Xcode后，泛用`-target`构建仍提示团队没有设备；改用`-scheme HomeScene -destination 'id=真实iPhone的UDID'`并保留`-allowProvisioningUpdates -allowProvisioningDeviceRegistration`后续签／构建成功。UDID来自本次设备列表，不把CoreDevice会话UUID当UDID。沿用相同团队与Bundle ID，不卸载或重建用户资料。

2026-10-29清空例外：仅在用户本次明确要求清空重扫后，使用`--reset-app-data --reset-reason`，完整备份并校验Documents、Application Support及Preferences之后，才允许卸载本项目开发App。此次清空已完成，不能把这次授权沿用到后续批次；普通更新继续保资料。
