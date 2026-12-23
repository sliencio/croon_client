#define ClientExe "croon_client.exe"
#define ReleaseDir AddBackslash(SourcePath) + "..\build\windows\x64\runner\Release\"
#define ClientVersion GetFileVersion(ReleaseDir + ClientExe)

[Setup]
AppId=sliencio.croon_client
AppName=沐声
AppVersion={#ClientVersion}
VersionInfoVersion={#ClientVersion}
AppPublisher=sliencio
AppPublisherURL=https://github.com/sliencio/croon_client
DefaultDirName={localappdata}\Programs\Croon
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
DisableProgramGroupPage=yes
DisableDirPage=auto
DisableFinishedPage=yes
UninstallDisplayIcon={app}\{#ClientExe}
SetupIconFile=..\windows\runner\resources\app_icon.ico
OutputDir=..\build
OutputBaseFilename=Croon-Setup-x64
Compression=lzma2
SolidCompression=yes
CloseApplications=yes
RestartApplications=no

[Files]
Source: "{#ReleaseDir}*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userprograms}\沐声"; Filename: "{app}\{#ClientExe}"; WorkingDir: "{app}"
Name: "{userdesktop}\沐声"; Filename: "{app}\{#ClientExe}"; WorkingDir: "{app}"

[Run]
Filename: "{app}\{#ClientExe}"; WorkingDir: "{app}"; Flags: nowait

[Code]
function OpenProcess(Access: Cardinal; Inherit: Boolean; ProcessId: Cardinal): THandle;
  external 'OpenProcess@kernel32.dll stdcall';
function WaitForSingleObject(Handle: THandle; Milliseconds: Cardinal): Cardinal;
  external 'WaitForSingleObject@kernel32.dll stdcall';
function CloseHandle(Handle: THandle): Boolean;
  external 'CloseHandle@kernel32.dll stdcall';

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  ProcessId: Integer;
  Handle: THandle;
begin
  Result := '';
  ProcessId := StrToIntDef(ExpandConstant('{param:CROONPID|0}'), 0);
  if ProcessId <= 0 then Exit;
  { 等待发起更新的客户端保存进度并退出。 }
  Handle := OpenProcess($00100000, False, ProcessId);
  if Handle = 0 then Exit;
  try
    if WaitForSingleObject(Handle, 15000) <> 0 then
      Result := '请完全退出沐声后重试。';
  finally
    CloseHandle(Handle);
  end;
end;
