@echo off
setlocal
chcp 65001 >nul
pushd "%~dp0.." || exit /b 1
if not defined PUB_HOSTED_URL set "PUB_HOSTED_URL=https://pub.flutter-io.cn"
set "CL=%CL% /utf-8"
set "RELEASE_DIR=build\windows\x64\runner\Release"
set "PACKAGE_PATH=%CD%\build\Croon-Windows-x64.zip"

echo [1/2] 正在构建 Windows x64 正式版...
call flutter build windows --release
if errorlevel 1 goto failed

echo [2/2] 正在检查运行文件并打包...
powershell.exe -NoProfile -NonInteractive -Command ^
  "$ErrorActionPreference = 'Stop'; Add-Type -AssemblyName System.IO.Compression.FileSystem;" ^
  "$root = (Resolve-Path -LiteralPath $env:RELEASE_DIR).Path; $zip = $env:PACKAGE_PATH;" ^
  "$tmp = $zip + '.' + [guid]::NewGuid() + '.tmp';" ^
  "try {" ^
  "  [IO.Compression.ZipFile]::CreateFromDirectory($root, $tmp);" ^
  "  $archive = [IO.Compression.ZipFile]::OpenRead($tmp);" ^
  "  try {" ^
  "    $files = @{}; foreach ($entry in $archive.Entries) { $files[$entry.FullName.Replace('\','/')] = $entry.Length };" ^
  "    foreach ($name in 'croon_client.exe','flutter_windows.dll','data/app.so','data/icudtl.dat','data/flutter_assets/AssetManifest.bin') {" ^
  "      if (!$files[$name]) { throw ('Missing or empty: ' + $name) }" ^
  "    }" ^
  "  } finally { $archive.Dispose() };" ^
  "  if ([IO.File]::Exists($zip)) { [IO.File]::Replace($tmp, $zip, [NullString]::Value) } else { [IO.File]::Move($tmp, $zip) }" ^
  "} finally { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }"
if errorlevel 1 goto failed
echo 打包完成 "%PACKAGE_PATH%"
echo 可直接运行 "%CD%\%RELEASE_DIR%\croon_client.exe"
set "RESULT=0"
goto done

:failed
echo 打包失败，请检查上方错误。如果客户端正在运行，请关闭后重试。
set "RESULT=1"

:done
popd
if /i not "%~1"=="--no-pause" pause
exit /b %RESULT%
