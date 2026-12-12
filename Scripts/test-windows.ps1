# 只在隔离配置中启动应用。用中文和空格校验解压目录，不依赖 PATH 中的 Swift 和 .NET。
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $root
$package = Join-Path $root 'dist/SessionDesk-windows-x64'
$smoke = Join-Path $root '.build/windows-smoke'
$screens = Join-Path $root '.build/screens'
$portable = Join-Path $root ('.build/便携 应用-' + [guid]::NewGuid().ToString('N'))
dotnet publish Windows/Smoke/Smoke.csproj -c Release -r win-x64 --self-contained true -p:DebugType=None -o $smoke
Copy-Item -LiteralPath $package -Recurse -Destination $portable
Copy-Item -LiteralPath "$portable/engine" -Recurse -Destination $smoke -Force
$oldPath = $env:Path
try {
    $env:Path = "$env:SystemRoot\system32;$env:SystemRoot"
    & "$smoke/SessionDesk.Smoke.exe" $screens $portable
} finally {
    $env:Path = $oldPath
    Remove-Item -LiteralPath $portable -Recurse -Force
}
