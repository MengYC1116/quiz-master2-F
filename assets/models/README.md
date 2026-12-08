# ONNX 模型目录说明

第 1 层整题框模型（`yolo11s-question-v1.onnx`，约 38 MB，已被 `.gitignore` 排除）请放置到子目录 `assets/models/question/` 下（详见 `assets/models/question/README.md`）。

模型缺失时，`lib/services/yolo_onnx_service.dart` 返回空框并置 `usedFallback: true`，由收集页每会话提示一次并回退到手动框选（不再使用整页占位框）。第 2 层内框模型已按 D-24 暂时移除。
