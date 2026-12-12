# 仅测试打包产物和临时数据，不依赖 PATH 中的 Swift 和 .NET。
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $root
$package = Join-Path $root 'dist/SessionDesk-windows-x64'
$smoke = Join-Path $root '.build/windows-smoke'
$screens = Join-Path $root '.build/screens'
dotnet publish Windows/Smoke/Smoke.csproj -c Release -r win-x64 --self-contained true -p:DebugType=None -o $smoke
Copy-Item -LiteralPath "$package/engine" -Recurse -Destination $smoke -Force
$oldPath = $env:Path
try {
    $env:Path = "$env:SystemRoot\system32;$env:SystemRoot"
    & "$smoke/SessionDesk.Smoke.exe" $screens
    $app = Start-Process -FilePath "$package/SessionDesk.exe" -WorkingDirectory $package -PassThru
    if (-not $app.WaitForInputIdle(30000)) { throw 'Packaged WPF process is not responding.' }
    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    do {
        $app.Refresh()
        if ($app.HasExited -or $app.MainWindowTitle -eq 'Session Desk') { break }
        Start-Sleep -Milliseconds 200
    } until ([DateTime]::UtcNow -gt $deadline)
    if ($app.HasExited -or !$app.MainWindowHandle -or $app.MainWindowTitle -ne 'Session Desk') {
        throw 'Packaged Session Desk did not open the expected window.'
    }
    if (!$app.CloseMainWindow() -or !$app.WaitForExit(15000) -or $app.ExitCode -ne 0) {
        throw 'Packaged Session Desk did not shut down normally.'
    }
    Write-Host 'Packaged application startup/exit passed without Swift or .NET in PATH.'
} finally {
    $env:Path = $oldPath
}
