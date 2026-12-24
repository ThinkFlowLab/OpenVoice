param([Parameter(Mandatory = $true)][string]$DevEcoHome)

$ErrorActionPreference = 'Stop'
$projectDirectory = Split-Path -Parent $PSScriptRoot
$node = Join-Path $DevEcoHome 'tools\node\node.exe'
$ohpm = Join-Path $DevEcoHome 'tools\ohpm\bin\ohpm.bat'
$hvigor = Join-Path $DevEcoHome 'tools\hvigor\bin\hvigorw.js'
$javaHome = Join-Path $DevEcoHome 'jbr'
$sdkHome = Join-Path $DevEcoHome 'sdk'
if (-not (Test-Path -LiteralPath (Join-Path $projectDirectory 'build-profile.json5') -PathType Leaf)) {
    throw 'Missing build-profile.json5. Follow apps/harmonyos/README.md to create and sign the local profile.'
}
foreach ($tool in @($node, $ohpm, $hvigor, "$javaHome\bin\java.exe", "$sdkHome\default")) {
    if (-not (Test-Path -LiteralPath $tool)) {
        throw "Missing DevEco component: $tool. Check -DevEcoHome and the installed SDK."
    }
}
foreach ($runtimeFile in @('entry/src/main/resources/rawfile/host-runtime.zip',
    'entry/libs/arm64-v8a/openvoice-python', 'entry/libs/arm64-v8a/llama-server',
    'entry/libs/arm64-v8a/libopenvoice_vad.so')) {
    if (-not (Test-Path -LiteralPath (Join-Path $projectDirectory $runtimeFile))) {
        throw 'Missing local CPU runtime. Prepare dependencies and run scripts/build-runtime.ps1 before building the HAP. See README.'
    }
}

$previousPath = $env:Path
$previousJavaHome = $env:JAVA_HOME
$previousNodeHome = $env:NODE_HOME
$previousSdkHome = $env:DEVECO_SDK_HOME
Push-Location $projectDirectory
try {
    $env:JAVA_HOME = $javaHome
    $env:NODE_HOME = Split-Path -Parent $node
    $env:DEVECO_SDK_HOME = $sdkHome
    $env:Path = "$env:NODE_HOME;$javaHome\bin;$previousPath"

    & $ohpm install --all
    if ($LASTEXITCODE -ne 0) { throw "OHPM failed with exit code $LASTEXITCODE" }

    & $node $hvigor assembleHap --mode module -p product=default -p module=entry@default -p buildMode=debug --no-daemon
    if ($LASTEXITCODE -ne 0) { throw "Hvigor failed with exit code $LASTEXITCODE" }
} finally {
    Pop-Location
    $env:Path = $previousPath
    $env:JAVA_HOME = $previousJavaHome
    $env:NODE_HOME = $previousNodeHome
    $env:DEVECO_SDK_HOME = $previousSdkHome
}
