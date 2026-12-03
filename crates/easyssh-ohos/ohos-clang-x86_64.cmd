@echo off
rem EasySSH H2 POC: cc-rs 用的 OHOS clang 封装（x86_64，模拟器）
"C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\native\llvm\bin\clang.exe" ^
  -target x86_64-linux-ohos ^
  --sysroot="C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\native\sysroot" ^
  -D__MUSL__ ^
  %*
