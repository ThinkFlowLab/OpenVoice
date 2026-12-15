"""Fetch optional pstack reading material into this checkout."""

from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.request import urlopen

REVISION = "7ec19946f5c1ff5b82155f0b52f60f3c57781abe"
BASE = f"https://raw.githubusercontent.com/cursor/plugins/{REVISION}/pstack"
GUIDES = (
    "blast-radius", "benchmark-checklist", "principle-explain-the-number",
    "show-me-your-work", "create-verification-skill", "maintain-verification-skill",
    "correct", "principle-encode-lessons-in-structure", "principle-prove-it-works",
    "technical-writing",
)
FILES = (
    "LICENSE",
    *(f"skills/{guide}/SKILL.md" for guide in GUIDES),
    *(f"skills/create-verification-skill/references/feature-map-example/{name}.md"
      for name in ("README", "create-note", "search")),
)


def install(root):
    target = root / "upstream"
    if target.exists() or target.is_symlink():
        raise SystemExit(f"{target} already exists. Review it before replacing it.")
    with TemporaryDirectory(dir=root) as temp:
        staged = Path(temp) / "upstream"
        for name in FILES:
            with urlopen(f"{BASE}/{name}", timeout=30) as response:
                data = response.read()
            if not data.decode("utf-8").strip():
                raise ValueError(f"Empty guide or license: {name}")
            path = staged / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        staged.rename(target)
    print(f"Installed {len(GUIDES)} guides at {target} from {REVISION}")


if __name__ == "__main__":
    install(Path(__file__).resolve().parent)
