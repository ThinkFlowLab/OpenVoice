"""Prepare pinned OHOS dependencies and package executable code in signed native libs."""
import argparse
import ast
import hashlib
import io
import json
from pathlib import Path
import shutil
import subprocess
import tarfile
import zipfile

from runtime_inputs import LOCK, checked, sha256, verify_inputs

PROJECT = Path(__file__).resolve().parents[1]
REPO = PROJECT.parents[1]
BUILD = PROJECT / ".runtime-build"


def copy(file, destination):
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(file, destination)


def host_resource(file):
    relative = file.relative_to(REPO / "host")
    return relative.parts[0] != "macos-rust" and (
        file.suffix == ".py" or relative.parts[:2] == ("sessions", "prompts") or
        file.name in ("silero_vad_16k_op15.onnx", "LICENSE-silero-vad"))


def prepare(inputs):
    lock = json.loads(LOCK.read_text())
    verify_inputs(inputs, inputs)
    archives = {item["file"].split("-", 1)[0]: inputs / item["file"] for item in lock["archives"]}
    # Build the pinned upstream source without probe-specific timing/debug changes.
    source = BUILD / "llama-source"
    with zipfile.ZipFile(archives["llama.cpp"]) as archive:
        for info in archive.infolist():
            relative = Path(*Path(info.filename).parts[1:])
            if not relative.parts or info.is_dir():
                continue
            if relative.parts[0] == "ui" and str(relative).replace("\\", "/") not in (
                    "ui/apps/chat/CMakeLists.txt", "ui/apps/chat/ui.cpp.in", "ui/apps/chat/ui.h.in"):
                continue
            if ".." in relative.parts or relative.is_absolute():
                raise ValueError("Invalid source archive path")
            target = source / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(archive.read(info))
    affinity = source / "ggml/src/ggml-cpu/ggml-cpu.c"
    text = affinity.read_text(encoding="utf-8")
    marker = "#elif defined(__linux__)\n// TODO: this may not work on BSD"
    if text.count(marker) != 1:
        raise ValueError("Pinned llama.cpp CPU affinity patch no longer applies")
    affinity.write_text(text.replace(marker, "#elif defined(__linux__) && !defined(__OHOS__)\n// TODO: this may not work on BSD"),
                        encoding="utf-8", newline="\n")
    # Do not execute target tools on the build machine.
    with tarfile.open(archives["cpython"]) as archive:
        for member in archive.getmembers():
            if member.isfile() and member.name.startswith(("python/lib/", "python/bin/python3.12", "python/licenses/")):
                relative = Path(member.name)
                if ".." in relative.parts:
                    raise ValueError("Invalid Python archive path")
                target = BUILD / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(archive.extractfile(member).read())
    # Some CPython archives use symlinks for libpython and shared dependencies.
    with tarfile.open(archives["cpython"]) as archive:
        members = {m.name: m for m in archive.getmembers()}
        for member in members.values():
            if member.issym() and member.name.startswith("python/lib/"):
                target_name = str((Path(member.name).parent / member.linkname).as_posix())
                target = members.get(target_name)
                if target and target.isfile():
                    destination = BUILD / member.name
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    destination.write_bytes(archive.extractfile(target).read())
    with zipfile.ZipFile(inputs / "onnxruntime-ohos-arm64-v8a-1.27.0.zip") as archive:
        archive.extractall(BUILD / "ort")
    print("Prepared pinned CPython, ORT and CPU llama.cpp sources")


def package(native_sdk, inputs):
    lock = json.loads(LOCK.read_text())
    libs = PROJECT / "entry/libs/arm64-v8a"
    payload = BUILD / "payload"
    # Only these generated directories are replaced, never model or experimental files.
    for directory in (libs, payload):
        if directory.exists():
            if not directory.resolve().is_relative_to(PROJECT):
                raise ValueError("Generated directory escaped the project")
            shutil.rmtree(directory)
        directory.mkdir(parents=True)
    extensions = {}

    def native(file, name=None):
        name = name or file.name
        target = libs / name
        if target.exists() and sha256(target) != sha256(file):
            raise ValueError(f"Native filename collision: {name}")
        copy(file, target)
        return name

    python = BUILD / "python"
    native(python / "bin/python3.12", "openvoice-python")
    for file in (python / "lib").glob("*.so*"):
        # The interpreter needs the versioned SONAME, not the duplicate development aliases.
        if file.is_file() and file.name not in ("libpython3.12.so", "libpython3.so"):
            native(file)
    for file in (python / "lib/python3.12").rglob("*"):
        relative = file.relative_to(python)
        if not file.is_file() or any(p in relative.parts for p in ("__pycache__", "site-packages", "test", "tests", "idlelib", "turtledemo", "ensurepip")):
            continue
        if ".so" in file.name:
            if not file.name.startswith(("_test", "_xx", "_tkinter")):
                native(file)
        elif file.suffix != ".pyc":
            copy(file, payload / "python" / relative)
    for item in lock["wheels"]:
        wheel = checked(inputs / item["file"], item["sha256"])
        if not wheel.name.endswith(("-py3-none-any.whl", "-cp312-cp312-ohos_aarch64.whl")):
            raise ValueError(f"Wheel is not pure Python or OHOS CPython 3.12: {wheel.name}")
        with zipfile.ZipFile(wheel) as archive:
            for info in archive.infolist():
                relative = Path(info.filename)
                if info.is_dir():
                    continue
                if relative.is_absolute() or ".." in relative.parts:
                    raise ValueError("Invalid wheel member path")
                if ".so" in relative.name:
                    # Retain dependency SONAMEs; extension modules are mapped by their full Python name.
                    is_extension = ".cpython-" in relative.name or relative.name.endswith(".abi3.so")
                    name = "__".join(relative.parts) if is_extension else relative.name
                    (libs / name).write_bytes(archive.read(info))
                    if is_extension:
                        module = ".".join((*relative.parts[:-1], relative.name.split(".")[0]))
                        extensions[module] = name
                else:
                    target = payload / "python/lib/python3.12/site-packages" / relative
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_bytes(archive.read(info))
    # Package production Host modules, not tests, experiments or downloaded models.
    for file in (REPO / "host").rglob("*"):
        if not file.is_file() or "__pycache__" in file.parts or file.name.startswith("test_"):
            continue
        relative = file.relative_to(REPO)
        if host_resource(file):
            copy(file, payload / "app" / relative)
    (payload / "app/native-extensions.json").write_text(json.dumps(extensions, indent=2) + "\n")
    copy(BUILD / "llama-server/bin/llama-server", libs / "llama-server")
    copy(BUILD / "vad/libopenvoice_vad.so", libs / "libopenvoice_vad.so")
    ort = BUILD / "ort/onnxruntime-ohos-arm64-v8a-1.27.0"
    copy(ort / "lib/libonnxruntime.so", libs / "libonnxruntime.so")
    copy(native_sdk / "llvm/lib/aarch64-linux-ohos/libc++_shared.so", libs / "libc++_shared.so")
    for file in (python / "licenses").rglob("*"):
        if file.is_file():
            copy(file, payload / "licenses/python" / file.relative_to(python / "licenses"))
    for file in (BUILD / "llama-source").glob("LICENSE*"):
        if file.is_file():
            copy(file, payload / "licenses/llama.cpp" / file.name)
    for name in ("LICENSE", "ThirdPartyNotices.txt"):
        copy(ort / name, payload / "licenses/onnxruntime" / name)
    for file in (BUILD / "llama-source/licenses").rglob("*"):
        if file.is_file():
            copy(file, payload / "licenses/llama.cpp" / file.relative_to(BUILD / "llama-source"))
    # Fail before signing if any target extension requires an unprovided third-party library.
    needed = set()
    for file in libs.iterdir():
        if file.read_bytes()[:4] != b"\x7fELF":
            raise ValueError(f"Not an ELF: {file.name}")
        result = subprocess.run([str(native_sdk / "llvm/bin/llvm-readelf.exe"), "-h", "-d", str(file)],
                                check=True, capture_output=True, text=True).stdout
        if "AArch64" not in result:
            raise ValueError(f"Not an AArch64 ELF: {file.name}")
        import re
        needed.update(re.findall(r"Shared library: \[([^]]+)\]", result))
    missing = needed - {f.name for f in libs.iterdir()} - {"libc.so", "libdl.so", "libm.so"}
    if missing:
        raise ValueError(f"Unresolved target native dependencies: {sorted(missing)}")
    raw = PROJECT / "entry/src/main/resources/rawfile/host-runtime.zip"
    raw.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(raw, "w", zipfile.ZIP_DEFLATED) as archive:
        for file in sorted(payload.rglob("*")):
            if file.is_file():
                archive.write(file, file.relative_to(payload).as_posix())
    manifest = {"payload_sha256": sha256(raw), "native": {f.name: sha256(f) for f in sorted(libs.iterdir())},
                "extensions": extensions}
    (BUILD / "package-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"Packaged {len(manifest['native'])} signed native files, {len(extensions)} mapped extensions; dependency closure OK")


def verify(hap):
    manifest = json.loads((BUILD / "package-manifest.json").read_text())
    with zipfile.ZipFile(hap) as archive:
        module = json.loads(archive.read("module.json"))["module"]
        if "extensionAbilities" in module:
            raise ValueError("Unexpected extension abilities in CPU Host package")
        permissions = {item["name"] for item in module["requestPermissions"]}
        source_module = json.loads((PROJECT / "entry/src/main/module.json5").read_text(encoding="utf-8"))["module"]
        expected = {item["name"] for item in source_module["requestPermissions"]}
        if permissions != expected:
            raise ValueError(f"Unexpected application permissions: {permissions}")
        executables = {item["path"] for item in module["executableBinaryPaths"]}
        if executables != {"libs/arm64-v8a/openvoice-python", "libs/arm64-v8a/llama-server"}:
            raise ValueError("Wrong signed executable declarations")
        names = set(archive.namelist())
        for name, digest in manifest["native"].items():
            path = "libs/arm64-v8a/" + name
            if path not in names or archive.read(path)[:4] != b"\x7fELF":
                raise ValueError(f"Missing native ELF in HAP: {name}")
            if hashlib.sha256(archive.read(path)).hexdigest() != digest:
                raise ValueError(f"Native runtime was modified during packaging: {name}")
        resource = archive.read("resources/rawfile/host-runtime.zip")
        if hashlib.sha256(resource).hexdigest() != manifest["payload_sha256"]:
            raise ValueError("HAP contains a stale Python payload")
    count = 0
    with zipfile.ZipFile(io.BytesIO(resource)) as payload:
        for name in payload.namelist():
            if ".so" in Path(name).name or name.endswith(".pyc"):
                raise ValueError(f"Executable code was extracted into Python data: {name}")
            if name.endswith(".py"):
                ast.parse(payload.read(name), filename=name, feature_version=(3, 12))
                count += 1
        for file in (REPO / "host").rglob("*"):
            if file.is_file() and "__pycache__" not in file.parts and not file.name.startswith("test_") and host_resource(file):
                name = "app/" + file.relative_to(REPO).as_posix()
                if payload.read(name) != file.read_bytes():
                    raise ValueError(f"Stale Host source in HAP: {name}")
        modules = json.loads(payload.read("app/native-extensions.json"))
        if modules != manifest["extensions"]:
            raise ValueError("Native import map mismatch")
    print(f"HAP payload matches source; {count} Python modules parse with Python 3.12 grammar")
    print(f"{len(manifest['native'])} runtime ELF files and {len(modules)} package extensions present; permission/declaration checks OK")
    print("HAP signature verification and device runtime validation are separate steps")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("prepare", "package", "verify"))
    parser.add_argument("--inputs", type=Path)
    parser.add_argument("--native-sdk", type=Path)
    parser.add_argument("--hap", type=Path)
    args = parser.parse_args()
    if args.action == "prepare":
        if args.inputs is None:
            parser.error("prepare requires --inputs")
        BUILD.mkdir(parents=True, exist_ok=True)
        prepare(args.inputs.resolve())
    elif args.action == "package":
        if args.native_sdk is None or args.inputs is None:
            parser.error("package requires --native-sdk and --inputs")
        package(args.native_sdk, args.inputs.resolve())
    else:
        if args.hap is None:
            parser.error("verify requires --hap")
        verify(args.hap)
