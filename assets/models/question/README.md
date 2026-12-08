# 第 1 层整题框 YOLO 模型放置说明

本目录用于存放自动切题（第 1 层整题框检测）所需的本地 ONNX 模型文件（已被 `.gitignore` 排除，不进 git 仓库）：

- **文件名**：`yolo11s-question-v1.onnx`
- **完整路径**：`assets/models/question/yolo11s-question-v1.onnx`
- **文件大小**：38,432,570 字节（约 38 MB，YOLO11s，输入 `1×3×1280×1280`）

> 说明：仓库干净检出后默认不包含此 `.onnx` 文件，保留本说明文件以确保 `pubspec.yaml` 中声明的 `assets/models/question/` 资产目录始终存在、不阻塞构建。模型缺失时收集页每会话提示一次并回退到手动框选，不会崩溃。
