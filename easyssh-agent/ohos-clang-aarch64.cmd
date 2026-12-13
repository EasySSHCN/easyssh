@echo off
rem easyssh-agent 交叉构建: cc-rs 用的 OHOS clang 封装（aarch64）
rem cc-rs 的 CC_ 环境变量按空白拆分，带空格路径无法直接传，因此用此 .cmd 包一层。
"C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\native\llvm\bin\clang.exe" ^
  -target aarch64-linux-ohos ^
  --sysroot="C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\native\sysroot" ^
  -D__MUSL__ ^
  %*
