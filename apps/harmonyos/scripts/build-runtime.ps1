param(
    [Parameter(Mandatory = $true)][string]$DevEcoHome,
    [Parameter(Mandatory = $true)][string]$InputDirectory
)
$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$native = Join-Path $DevEcoHome 'sdk/default/openharmony/native'
$cmake = Join-Path $native 'build-tools/cmake/bin/cmake.exe'
$build = Join-Path $project '.runtime-build'
& python "$PSScriptRoot/prepare-runtime.py" prepare --inputs $InputDirectory
if ($LASTEXITCODE -ne 0) { throw 'Runtime input preparation failed' }
$options = @('-G', 'Ninja', "-DCMAKE_TOOLCHAIN_FILE=$native/build/cmake/ohos.toolchain.cmake",
    '-DOHOS_ARCH=arm64-v8a', '-DOHOS_PLATFORM=OHOS', '-DCMAKE_BUILD_TYPE=Release',
    "-DCMAKE_MAKE_PROGRAM=$native/build-tools/cmake/bin/ninja.exe")
& $cmake -S "$build/llama-source" -B "$build/llama-server" @options `
    '-DGGML_NATIVE=OFF' '-DGGML_CPU_ARM_ARCH=armv8-a' '-DGGML_OPENMP=OFF' '-DGGML_VULKAN=OFF' `
    '-DLLAMA_OPENSSL=OFF' '-DLLAMA_SUBPROCESS=OFF' '-DLLAMA_BUILD_TESTS=OFF' `
    '-DLLAMA_BUILD_COMMIT=17f0240b' '-DLLAMA_BUILD_NUMBER=0' `
    '-DLLAMA_BUILD_SERVER=ON' '-DLLAMA_BUILD_UI=OFF' '-DLLAMA_USE_PREBUILT_UI=OFF' '-DBUILD_SHARED_LIBS=OFF'
if ($LASTEXITCODE -ne 0) { throw 'llama-server configuration failed' }
& $cmake --build "$build/llama-server" --target llama-server -j 8
if ($LASTEXITCODE -ne 0) { throw 'llama-server build failed' }
& $cmake -S "$project/../../host/harmonyos/native" -B "$build/vad" @options `
    "-DORT_ROOT=$build/ort/onnxruntime-ohos-arm64-v8a-1.27.0"
if ($LASTEXITCODE -ne 0) { throw 'Native VAD configuration failed' }
& $cmake --build "$build/vad" -j 8
if ($LASTEXITCODE -ne 0) { throw 'Native VAD build failed' }
& python "$PSScriptRoot/prepare-runtime.py" package --native-sdk $native --inputs $InputDirectory
if ($LASTEXITCODE -ne 0) { throw 'Runtime packaging or dependency validation failed' }
