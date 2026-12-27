# 在 Windows x64 上安装 Flutter 与 Rust 并打包便携版，内容与发布工作流一致。
# 用法：powershell -ExecutionPolicy Bypass -File tool\cloud_win_build.ps1 [-InstallTools]
# -InstallTools 会在缺少时安装 Visual Studio 2022 Build Tools（C++ 桌面开发）和 NuGet，
# 使用它表示你同意 Visual Studio Build Tools 的许可条款。需要管理员权限。
# 本文件必须保存为带 BOM 的 UTF-8：Windows PowerShell 5.1 会把无 BOM 的文件按系统代码页读取，
# 中文乱码后会出现被当成引号的字符，脚本无法解析。
param([switch]$InstallTools)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Set-Location (Split-Path $PSScriptRoot -Parent)

# 与 .github/workflows/test-release.yml 保持一致；校验值见
# https://storage.googleapis.com/flutter_infra_release/releases/releases_windows.json
$flutterVersion = '3.47.3'
$flutterSha256 = '44822ab53afb543c6fb446c078ba4f495e3eeddaafb88d879bde606447ddce24'

function Invoke-Checked([string]$exe, [string[]]$arguments) {
    # 成败只看退出码。调用方重定向输出时，PowerShell 5.1 会把 rustup 等写到 stderr 的进度当成错误。
    $ErrorActionPreference = 'Continue'
    & $exe @arguments
    if ($LASTEXITCODE -ne 0) { throw "$exe $arguments 失败，退出码 $LASTEXITCODE" }
}

function Get-VsPath {
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vswhere) {
        & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    }
}

$work = Join-Path $env:TEMP 'venera-build-tools'
New-Item -ItemType Directory -Force $work | Out-Null

if (-not (Get-VsPath)) {
    if (-not $InstallTools) { throw '缺少 Visual Studio C++ 生成工具；加 -InstallTools 安装。' }
    Write-Host '==> 安装 Visual Studio Build Tools'
    Invoke-WebRequest 'https://aka.ms/vs/17/release/vs_buildtools.exe' -OutFile "$work\vs_buildtools.exe"
    $p = Start-Process "$work\vs_buildtools.exe" -Wait -PassThru -ArgumentList `
        '--quiet', '--wait', '--norestart', '--nocache', `
        '--add', 'Microsoft.VisualStudio.Workload.VCTools', '--includeRecommended'
    if ($p.ExitCode -notin 0, 3010) { throw "Build Tools 安装失败，退出码 $($p.ExitCode)" }
}

if (-not (Get-Command nuget -ErrorAction SilentlyContinue)) {
    if (-not (Test-Path "$work\nuget.exe")) {
        if (-not $InstallTools) { throw '缺少 nuget.exe；加 -InstallTools 下载。' }
        Invoke-WebRequest 'https://dist.nuget.org/win-x86-commandline/latest/nuget.exe' -OutFile "$work\nuget.exe"
    }
    $env:PATH = "$work;$env:PATH"
}

$flutterHome = Join-Path $env:USERPROFILE "flutter-$flutterVersion"
if (-not (Test-Path "$flutterHome\flutter\bin\flutter.bat")) {
    Write-Host "==> 安装 Flutter $flutterVersion"
    Invoke-WebRequest "https://storage.googleapis.com/flutter_infra_release/releases/stable/windows/flutter_windows_$flutterVersion-stable.zip" -OutFile "$work\flutter.zip"
    if ((Get-FileHash "$work\flutter.zip" -Algorithm SHA256).Hash -ne $flutterSha256) { throw 'Flutter 校验值不符' }
    Expand-Archive "$work\flutter.zip" $flutterHome -Force
}
$env:PATH = "$flutterHome\flutter\bin;$env:USERPROFILE\.cargo\bin;$env:PATH"

if (-not (Get-Command rustup -ErrorAction SilentlyContinue)) {
    Write-Host '==> 安装 rustup'
    Invoke-WebRequest 'https://win.rustup.rs/x86_64' -OutFile "$work\rustup-init.exe"
    Invoke-Checked "$work\rustup-init.exe" @('-y', '--profile', 'minimal')
}
$channel = (Select-String '^channel *= *"(.*)"' rust-toolchain.toml).Matches[0].Groups[1].Value
Invoke-Checked rustup @('toolchain', 'install', $channel, '--profile', 'minimal', '--no-self-update')

Invoke-Checked flutter @('pub', 'get', '--enforce-lockfile')
Invoke-Checked flutter @('build', 'windows', '--release', '--no-pub')

$version = (Select-String '^version: *([^+]+)' pubspec.yaml).Matches[0].Groups[1].Value
$release = 'build\windows\x64\runner\Release'
$headless = "$release\headless"
New-Item -ItemType Directory -Force $headless, cloud-dist | Out-Null
Copy-Item docker/api_server.py, docker/ipc_client.py, docker/headless_client.py, docker/ai_filter.py, docker/mcp_tools.py, docker/mcp_server.py, docker/login_page.py, docker/ai-tags.env.example, docker/ai-profiles.example.json -Destination $headless
Copy-Item doc/headless_doc.md, doc/docker_headless.md, doc/headless_auth.md, doc/headless_ai.md, doc/headless_manage.md, doc/task_notify.md, doc/headless_doc.en.md, doc/docker_headless.en.md, doc/headless_auth.en.md, doc/headless_ai.en.md, doc/headless_manage.en.md, doc/task_notify.en.md, doc/headless_account.md, doc/headless_account.en.md, doc/headless_settings.md, doc/headless_settings.en.md, doc/headless_library.md, doc/headless_library.en.md -Destination $headless

$name = "venera-netmatic-v$version-windows-x64.zip"
Remove-Item cloud-dist\*-windows-x64.zip -ErrorAction SilentlyContinue
Compress-Archive -Path "$release\*" -DestinationPath "cloud-dist\$name"
$hash = (Get-FileHash "cloud-dist\$name" -Algorithm SHA256).Hash.ToLower()
"$hash  $name" | Set-Content cloud-dist\SHA256SUMS-windows.txt
Get-Content cloud-dist\SHA256SUMS-windows.txt
Get-ChildItem cloud-dist
