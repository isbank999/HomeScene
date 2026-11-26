# 实拍地板重复接缝修正（2026-11-05）

## 本批实现

照片材质的四边明暗不同，直接 REPEAT 后产生宽色块，容易误认为地板三角面变形。已检查相邻面片 UV 连续；去掉地板底面及侧面后接缝仍在。使用同一照片做 2×2 镜像连续贴图、UV 减半后，试渲染中的硬接缝消失。

共享 photo_material_geometry 编译路径接入 repeating_surface.floor_repeat：仅克隆地板使用的材质和纹理，不改原照片、家具共用材质、墙体、门窗、地板顶点及物理纹理尺度。512px 照片块变为 1024px，可导出普通图像，不依赖专用着色器。镜像重复可能产生对称纹理，本项不等于精修木地板验收通过。

新模块已纳入 compiler_digest，旧任务不可悄然换用新编译结果。预览与三维交付调用相同模块。

## 验证

- Blender 非对称纹理测试通过：四条外边及内部拼接连续、源像素未变、家具材质隔离、顶点不变、UV 实际尺度保留、图像打包。
- 67 项相关服务回归通过。现有 HTTP 测试仍有 ResourceWarning，未产生失败。
- 真实预览→隔离测试批准→三维导出及下载校验通过；篡改冻结资产后下载被阻断。见 pipeline-result.json。批准仅用于隔离测试，不是用户对本候选的新批准。
- 前后实际 manifest 比较：layoutDigest、rooms、wallCells、floorRegions、actualVertexBounds、camera、cutawayWalls、objects 完全一致（structure-check.json）。批准归档 9 文件 SHA-256 未变。
- 无 AI 调用，无 App 资料写入，无新版本安装。

## 饰面迁移盘点与未完成项

已只读盘点批准样板，见 approved-surfaces.json：卧室地面使用 Observed_BedroomOak / BedroomOak.png；浴室地面使用 Observed_BathroomFloor / BathroomFloor-Tiled.png；浴室墙面使用 Observed_BathroomWall / BathroomWall-Tiled.png。这些不同于旧方案中的 floorWood、bathTile，不能将旧方案图冒充批准样板。

下一步需要把已批准饰面的来源、区域与纹理尺度纳入受控表面描述，逐区迁移后对照；不得伪造照片采样回执或将本户配色强加给其他用户。浴室饰面、窗帘、墙端黑点仍未完成。当前候选不替换手机和 Mac 小屋，尚未完成真机效果及性能验证。
