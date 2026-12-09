"""Download a Hugging Face model into the local cache, reporting progress.

    python download_model.py <repo>

Prints `progress <done> <total>` (bytes) about twice a second, then `done <snapshot directory>`. The macOS app runs
it with its bundled runtime when the user downloads a model from the Model tab (#142); the model servers then find the
model in the same cache. A download that stopped can be started again: files already there aren't fetched again.
"""
import argparse
import threading
from pathlib import Path

from huggingface_hub import HfApi, snapshot_download
from huggingface_hub.constants import HF_HUB_CACHE

p = argparse.ArgumentParser(description=__doc__)
p.add_argument("repo")
a = p.parse_args()

info = HfApi().model_info(a.repo, files_metadata=True)
sizes = {s.rfilename: s.size or 0 for s in info.siblings}
total = sum(sizes.values())
folder = Path(HF_HUB_CACHE) / ("models--" + a.repo.replace("/", "--"))
snapshot = folder / "snapshots" / info.sha
result = {}


def download():
    try:
        # The default revision, main, so the cache records refs/main: the model servers run offline and find the
        # model through it, as after `hf download`.
        result["path"] = snapshot_download(a.repo)
    except Exception as e:  # raised again on the main thread, so the exit status says it failed
        result["error"] = e


def size(path):
    try:
        return path.stat().st_size
    except OSError:  # renamed into place as it finished
        return 0


worker = threading.Thread(target=download, daemon=True)
worker.start()
while worker.is_alive():
    # Finished files are in the snapshot; one still downloading is a growing .incomplete blob.
    done = sum(n for name, n in sizes.items() if (snapshot / name).exists())
    done += sum(size(f) for f in folder.glob("blobs/*.incomplete"))
    print(f"progress {min(done, total)} {total}", flush=True)
    worker.join(0.5)
if "error" in result:
    raise result["error"]
print(f"progress {total} {total}", flush=True)
print("done", result["path"], flush=True)
