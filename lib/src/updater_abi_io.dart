import 'dart:ffi' show Abi;

/// 当前进程的架构名，小写，例如 `arm64`、`x64`。
String currentAbi() => Abi.current().toString().toLowerCase();
