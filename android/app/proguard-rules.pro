# EasySSH Android — proguard 占位（release 暂不 minify）
# 后续接入 minify 时的保留规则：
# -keep class easyssh_android.** { *; }          # UniFFI 生成绑定
# -keep class cn.easyssh.app.bridge.** { *; }    # JNI 入口
