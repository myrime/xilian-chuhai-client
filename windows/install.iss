; 犀联出海 Windows 客户端安装脚本（Inno Setup 6）
; 编译出 build\windows\x64\runner\Release 后，用 ISCC.exe 打包成 setup.exe
; ★ 版本号规则（老大 2026-12-14）：每次新增功能 patch 位 +1，同步改下面 AppVersion + OutputBaseFilename，
;   以及 lib/config.dart 的 appVersion、pubspec.yaml 的 version 三处，保持一致。

[Setup]
AppName=犀联出海
AppVersion=0.1.23
AppPublisher=犀联出海
AppPublisherURL=https://shop.the9.city
DefaultDirName={autopf}\XilianApp
DefaultGroupName=犀联出海
OutputDir=..\installer
OutputBaseFilename=XilianApp-Setup-0.1.23
Compression=lzma2
SolidCompression=yes
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
UninstallDisplayIcon={app}\xilian_app_client.exe
; ★ 安装包 setup.exe 本身图标也用犀联图标
SetupIconFile=..\windows\runner\resources\app_icon.ico
; ★ TUN 接管需管理员权限（创建虚拟网卡 + 改路由表）
PrivilegesRequired=admin

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion createallsubdirs
Source: "..\mihomo\mihomo.exe"; DestDir: "{app}\mihomo"; Flags: ignoreversion

[Icons]
Name: "{group}\犀联出海"; Filename: "{app}\xilian_app_client.exe"
Name: "{autodesktop}\犀联出海"; Filename: "{app}\xilian_app_client.exe"

[Run]
; ★ runascurrentuser：以安装器权限(admin)启动 requireAdministrator 的 exe，避免 740
Filename: "{app}\xilian_app_client.exe"; Description: "启动犀联出海"; Flags: nowait postinstall skipifsilent runascurrentuser
