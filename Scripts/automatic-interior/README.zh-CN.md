本地候选生成入口（未设为 App 默认）

运行 python3 run.py 配置.json 新输出目录。配置是由开发者提供的可信本地任务，不接收远程可执行路径。submission 为含 layoutData、photosData 和摘要的确认提交；photoPaths 是照片 ID 到本地文件路径的映射；shell 为配套的 Blender 结构壳，随附 shellSHA256、layoutDigest 和 anchors（对象 ID 到壳内锚点名）。library 与 views 是匹配的通用 GLB 目录与标准视图库，model 为本地 CLIP 模型目录，python 与 blender 为本机运行时。结构壳及映射须由上游提供；此工具不生成原始户型。

流程：照片投影及候选检索 → 多视角椅型比较 → 分房间适配床柜 → 柜面投影对照 → 可用木纹的提取 → 贴图、柜体协调色与 GLB 导出。运行只写入新目录，失败保留阶段日志，不写完成回执。产物是候选，不自动应用到 HomeScene。颜色可能是投影估计或展示推定；侧板、柜顶不视作实测同材。缺少独立锚点记录跳过，库外设施保留结构壳原有表示。已选款不等于识别正确；与既有壳同版本的核对不能替代新房间和端上验收。
