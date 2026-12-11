#!/usr/bin/env bash
# Takes out of the bundled runtime or host what the app never uses, then
# compiles what's left (#200):
#   ./scripts/trim-bundle.sh runtime <site-packages>
#   ./scripts/trim-bundle.sh host <host dir with python/ and site-packages/>
# Each removal was checked by importing every module the model servers and
# the host load, and by running a torch, mlx and numba computation, audio
# loading and the tokenizer. The .pyc use unchecked hashes: copying the
# bundle (cp -R, the DMG) changes the files' times, which made Python ignore
# timestamp-checked .pyc and recompile everything at every start.
set -euo pipefail

KIND="$1"
DIR="$2"

tests() { find "$@" -type d \( -name tests -o -name test \) -prune -exec rm -rf {} +; }
# Local symbols only: the app re-signs every binary after this (build-app.sh).
strip_binaries() { find "$@" -type f \( -name '*.so' -o -name '*.dylib' \) -exec strip -x {} + 2>/dev/null || true; }
# compileall exits non-zero for any file it can't compile (some packages ship such files), so check it made some.
compiled() { [ -n "$(find "$@" -name '*.pyc' -print -quit)" ] || { echo "error: nothing compiled in $*" >&2; exit 1; }; }

case "$KIND" in
runtime)
    PYTHON="${PYTHON:?set PYTHON to the host Python}"
    # Callers pass paths relative to apps/macos: make it absolute before changing directory.
    PYTHON="$(cd "$(dirname "$PYTHON")" && pwd)/$(basename "$PYTHON")"
    [ -x "$PYTHON" ] || { echo "error: no Python at $PYTHON" >&2; exit 1; }
    cd "$DIR"
    # Installed as dependencies, never imported by the servers.
    rm -rf sklearn scikit_learn-*.dist-info anthropic anthropic-*.dist-info mlx_audio mlx_audio-*.dist-info \
        pyarrow pyarrow-*.dist-info pandas pandas-*.dist-info datasets datasets-*.dist-info \
        narwhals narwhals-*.dist-info sentry_sdk sentry_sdk-*.dist-info bin \
        pycountry/locales torch/bin/protoc torch/bin/protoc-* mlx/include tvm_ffi/include numpy/_core/include
    tests .
    strip_binaries .
    "$PYTHON" -m compileall -q -j 0 --invalidation-mode unchecked-hash . >/dev/null 2>&1 || true
    compiled .
    ;;
host)
    cd "$DIR"
    rm -rf python/lib/python3*/site-packages/pip python/lib/python3*/site-packages/pip-*.dist-info \
        site-packages/onnxruntime/transformers site-packages/onnxruntime/quantization site-packages/onnxruntime/tools
    tests site-packages python/lib
    strip_binaries site-packages python
    python/bin/python3 -m compileall -q -j 0 --invalidation-mode unchecked-hash site-packages python/lib >/dev/null || true
    compiled site-packages python/lib
    ;;
*)
    echo "usage: $0 runtime|host <dir>" >&2
    exit 2
    ;;
esac
