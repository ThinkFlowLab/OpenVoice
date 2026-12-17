"""Entry point for signed CPython; the launcher must set PYTHONPATH to native-dir.

Stdlib extensions keep their original names there; the finder maps renamed third-party modules.
"""
import argparse
import asyncio
import faulthandler
import importlib.abc
import importlib.machinery
import importlib.util
import json
import logging
import os
from pathlib import Path
import signal
import sys
import threading


class SignedExtensions(importlib.abc.MetaPathFinder):
    """Map renamed extensions from app-data packages to signed native libraries."""
    def __init__(self, native_dir, modules):
        self.native_dir, self.modules = native_dir, modules

    def find_spec(self, fullname, path=None, target=None):
        name = self.modules.get(fullname)
        if name is not None:
            return importlib.util.spec_from_file_location(fullname, self.native_dir / name,
                loader=importlib.machinery.ExtensionFileLoader(
                    fullname, str(self.native_dir / name)))


def main():
    faulthandler.enable()
    parser = argparse.ArgumentParser()
    parser.add_argument("--native-dir", type=Path, required=True)
    parser.add_argument("--data-dir", type=Path, required=True)
    parser.add_argument("--lifetime-fd", type=int, required=True)
    args = parser.parse_args()
    payload = Path(__file__).resolve().parents[2]
    sys.path.insert(0, str(payload))
    sys.path.insert(0, str(payload.parent / "python/lib/python3.12/site-packages"))
    modules = json.loads((payload / "native-extensions.json").read_text())
    sys.meta_path.insert(0, SignedExtensions(args.native_dir, modules))
    os.set_inheritable(args.lifetime_fd, False)  # workers must not keep the parent-lifetime pipe open

    def parent_lifetime():
        try:
            while os.read(args.lifetime_fd, 1):
                pass
        finally:
            os.close(args.lifetime_fd)
            os.kill(os.getpid(), signal.SIGTERM)
    threading.Thread(target=parent_lifetime, daemon=True, name="app-lifetime").start()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
    # Fail visibly on a missing/incompatible dependency before launching models.
    for module in ("ctypes", "ssl", "sqlite3", "httpx", "websockets"):
        importlib.import_module(module)
    import numpy
    import pydantic_core
    import fastapi
    from host.harmonyos.service import serve
    logging.info("OHOS Python=%s NumPy=%s pydantic-core=%s FastAPI=%s imports OK",
                 sys.version.split()[0], numpy.__version__, pydantic_core.__version__, fastapi.__version__)
    asyncio.run(serve(args.native_dir, args.data_dir))


if __name__ == "__main__":
    main()
