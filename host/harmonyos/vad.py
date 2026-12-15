"""Native ORT CPU scorer; the existing Host still owns segmentation and partials."""
import ctypes as C
from pathlib import Path

from ..sessions.vad import CHUNK_BYTES, MODEL


class NativeVAD:
    def __init__(self, library, model=MODEL):
        self.handle = None
        self.lib = C.CDLL(str(library))
        self.lib.openvoice_vad_create.argtypes = [C.c_char_p]
        self.lib.openvoice_vad_create.restype = C.c_void_p
        self.lib.openvoice_vad_destroy.argtypes = [C.c_void_p]
        self.lib.openvoice_vad_destroy.restype = None
        self.lib.openvoice_vad_reset.argtypes = [C.c_void_p]
        self.lib.openvoice_vad_reset.restype = C.c_int
        self.lib.openvoice_vad_score.restype = C.c_int
        self.lib.openvoice_vad_score.argtypes = [C.c_void_p, C.c_char_p, C.c_size_t, C.POINTER(C.c_float)]
        self.lib.openvoice_vad_error.argtypes = []
        self.lib.openvoice_vad_error.restype = C.c_char_p
        self.handle = self.lib.openvoice_vad_create(str(Path(model)).encode())
        if not self.handle:
            self._failed()

    def _failed(self):
        raise RuntimeError(self.lib.openvoice_vad_error().decode("utf-8", errors="replace"))

    def reset(self):
        if self.lib.openvoice_vad_reset(self.handle):
            self._failed()

    def __call__(self, chunk: bytes) -> float:
        if len(chunk) != CHUNK_BYTES:
            raise ValueError("Expected exactly 512 PCM16 LE samples")
        score = C.c_float()
        if self.lib.openvoice_vad_score(self.handle, chunk, len(chunk), C.byref(score)):
            self._failed()
        return score.value

    def close(self):
        if self.handle:
            self.lib.openvoice_vad_destroy(self.handle)
            self.handle = None

    def __del__(self):
        self.close()
