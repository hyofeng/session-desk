# 在 Windows x64 上构建独立的便携目录。仅需要 Visual Studio 2022、Swift、.NET SDK 和 vcpkg。
param([switch]$SkipCoreBuild)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $root
if (-not $SkipCoreBuild) { & "$PSScriptRoot/windows-core.ps1" }
$env:SESSION_DESK_DEPS = Join-Path $root 'Windows/vcpkg_installed/x64-windows-static-md'
$bin = (swift build -c release --show-bin-path | Select-Object -Last 1).Trim()
$hostExe = Join-Path $bin 'SessionDeskHost.exe'
if (-not (Test-Path -LiteralPath $hostExe)) { throw "Missing engine at $hostExe" }

# 每次生成到新的目录，避免把用户已有的文件打包。
$build = Join-Path $root ('.build/package-' + [guid]::NewGuid().ToString('N'))
$engine = Join-Path $build 'engine'
$licenses = Join-Path $build 'licenses'
New-Item -ItemType Directory -Path $engine,$licenses | Out-Null
dotnet publish Windows/SessionDesk/SessionDesk.csproj -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true -p:DebugType=None -o $build
Copy-Item -LiteralPath $hostExe -Destination $engine

# 只收集实际导入的 Swift / VC 运行库，排除编译器、Windows 系统文件及 CLI。
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs) { throw 'Visual Studio C++ build tools not found.' }
$dumpbin = Get-Item "$vs\VC\Tools\MSVC\*\bin\Hostx64\x64\dumpbin.exe" | Sort-Object FullName -Descending | Select-Object -First 1
$redist = Get-Item "$vs\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" | Sort-Object FullName -Descending | Select-Object -First 1
if (-not $dumpbin -or -not $redist) { throw 'Missing MSVC dumpbin.exe or x64 redistributables.' }
$runtime = $env:Path.Split(';') | Where-Object {
    $_ -and (Test-Path -LiteralPath (Join-Path $_ 'swiftCore.dll'))
} | Select-Object -First 1
if (-not $runtime) { throw 'Swift runtime with swiftCore.dll must be on PATH.' }
$available = @{}
foreach ($dir in @($runtime, $redist.FullName)) {
    foreach ($dll in Get-ChildItem -LiteralPath $dir -Filter '*.dll') { $available[$dll.Name] = $dll.FullName }
}
$queue = [Collections.Generic.Queue[string]]::new()
$queue.Enqueue($hostExe)
$seen = @{}
while ($queue.Count -gt 0) {
    $binary = $queue.Dequeue()
    foreach ($line in (& $dumpbin.FullName /nologo /dependents $binary)) {
        if ($line.Trim() -notmatch '^[a-zA-Z0-9._+-]+\.dll$') { continue }
        $name = $line.Trim()
        if ($seen.ContainsKey($name)) { continue }
        $seen[$name] = $true
        if ($available.ContainsKey($name)) {
            Copy-Item -LiteralPath $available[$name] -Destination $engine
            $queue.Enqueue($available[$name])
        } elseif ($name -match '^(swift|Foundation|dispatch|BlocksRuntime|icu|vcruntime|msvcp)') {
            throw "Native dependency not resolved: $name"
        }
    }
}
if (-not (Test-Path "$engine/swiftCore.dll")) { throw 'Missing Swift runtime in the portable package.' }
Copy-Item 'Packaging/*-LICENSE.txt' -Destination $licenses
foreach ($port in 'libyaml','sqlite3','zstd','simdjson') {
    Copy-Item -LiteralPath "$env:SESSION_DESK_DEPS/share/$port/copyright" -Destination "$licenses/$port-notice.txt"
}
foreach ($dllLicense in Get-ChildItem -LiteralPath $runtime -File -Include '*.txt','*.md') {
    if ($dllLicense.Name -match 'LICENSE|NOTICE') { Copy-Item -LiteralPath $dllLicense.FullName -Destination $licenses }
}
$packageCache = (dotnet nuget locals global-packages --list --force-english-output) -replace '^global-packages:\s*',''
foreach ($pack in 'microsoft.netcore.app.runtime.win-x64','microsoft.windowsdesktop.app.runtime.win-x64') {
    $version = Get-ChildItem -LiteralPath (Join-Path $packageCache $pack) -Directory -Filter '10.0.*' |
        Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
    foreach ($notice in Get-ChildItem -LiteralPath $version.FullName -File -Filter '*.txt') {
        Copy-Item -LiteralPath $notice.FullName -Destination (Join-Path $licenses "$pack-$($notice.Name)")
    }
}

$dist = Join-Path $root 'dist'
New-Item -ItemType Directory -Path $dist -Force | Out-Null
$package = Join-Path $dist 'SessionDesk-windows-x64'
if (Test-Path $package) {
    throw "Move the previous output at $package before building again. New output: $build"
}
Move-Item -LiteralPath $build -Destination $package
Write-Host "Portable output: $package"
