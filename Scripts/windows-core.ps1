# 在 Windows x64 的 PowerShell 7 中运行。调用方获得本次构建的依赖位置。
param([switch]$Test)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $root
if (-not $IsWindows -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
    throw 'Windows x64 and PowerShell 7 are required.'
}

$vcpkgRoot = if ($env:VCPKG_ROOT) { $env:VCPKG_ROOT } else { $env:VCPKG_INSTALLATION_ROOT }
if (-not $vcpkgRoot) { throw 'Set VCPKG_ROOT to a bootstrapped vcpkg checkout.' }
$triplet = 'x64-windows-static-md'
$destination = Join-Path $root 'Windows/vcpkg_installed'
$env:SESSION_DESK_DEPS = Join-Path $destination $triplet
& (Join-Path $vcpkgRoot 'vcpkg.exe') install "--x-manifest-root=$root\Windows" "--x-install-root=$destination" "--triplet=$triplet"
$env:Path = "$(Join-Path $env:SESSION_DESK_DEPS 'tools/zstd');$env:Path"
swift --version
swift build -c release --product SessionDeskHost
if ($Test) {
    Get-Command codex.exe,zstd.exe -ErrorAction Stop | Select-Object Name,Source
    # Swift 6.4.3 的 Windows Swift Build 发布版可能没有发现任何 @Test。
    # 单独构建测试运行器，并检查实际执行数，空测试不能算通过。
    $tests = Join-Path $root '.build/windows-tests'
    $report = Join-Path $root '.build/windows-tests.log'
    swift test --build-system native --scratch-path $tests --enable-swift-testing --disable-xctest 2>&1 |
        Tee-Object -FilePath $report
    $result = [regex]::Match((Get-Content -LiteralPath $report -Raw), 'Test run with (\d+) tests')
    if (!$result.Success -or [int]$result.Groups[1].Value -lt 31) {
        throw 'Swift Testing did not run the complete core test suite.'
    }
}
