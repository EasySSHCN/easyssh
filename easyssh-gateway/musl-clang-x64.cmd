@echo off
rem cc-rs CC wrapper: OHOS native llvm clang as x86_64 musl C compiler.
"C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\native\llvm\bin\clang.exe" ^
  -target x86_64-linux-musl ^
  --sysroot="C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\native\sysroot" ^
  -isystem "C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\native\sysroot\usr\include\x86_64-linux-ohos" ^
  %*
