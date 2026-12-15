"""Compare the native scorer with the shared reference on a compatible host."""
import os

import pytest

from host.harmonyos.vad import NativeVAD
from host.sessions.vad import CHUNK_BYTES, SileroVAD


def test_native_silero_reset_and_scores():
    library = os.environ.get("OPENVOICE_TEST_VAD_LIB")
    if not library:
        pytest.skip("Set OPENVOICE_TEST_VAD_LIB to a loadable native scorer")
    scorer = NativeVAD(library)
    try:
        with pytest.raises(ValueError, match="512"):
            scorer(bytes(CHUNK_BYTES - 1))
        chunks = [bytes(CHUNK_BYTES), bytes(range(256)) * 4, bytes(CHUNK_BYTES)]
        reference = SileroVAD()
        expected = [reference(chunk) for chunk in chunks]
        for _ in range(2):
            assert [scorer(chunk) for chunk in chunks] == pytest.approx(expected, abs=1e-5)
            scorer.reset()
    finally:
        scorer.close()
