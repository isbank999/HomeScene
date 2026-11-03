# iPhone原生区域采集接入验证

- tests-final.log：NativeAreaCaptureTests 11、NativeRoomTests 8、SolidScanRecoveryTests 7、SolidScanMeshTests 6，共32项，0失败／跳过。
- 区域传感／系统生成使用替身；原始载荷、90机位、事务和两种包链路已验。另以真实PhotogrammetrySample读取普通JPEG，确认不会伪造传感信息。没有本批真实HEIC或真机采集质量结论。
- 最终构建：work/v13-native-area/ios2.log及mac2.log；两端严格签名。
- ios-deployment/deployment.json：同Bundle备份／安装／普通启动／再备份；84文件与哈希一致。没有触发相机或HomeKit。
- 源码归档source-final.tgz、changes.patch和完整日志只在work；此目录仅保留数值和哈希。
- 真机入口：添加 → 重新扫描当前房间 → 开始扫描；先移动扫桌椅和一小段墙至少12张，完成后等待本机生成，只看草稿，先不确认替换。现场结果另行记录。
