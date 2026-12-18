"""Reject UTF-8 BOMs in tracked HarmonyOS text files."""
from pathlib import Path
import subprocess

UTF8_BOM = b"\xef\xbb\xbf"
TEXT_SUFFIXES = {
    ".cjs", ".cpp", ".ets", ".json", ".json5", ".md", ".ps1", ".py", ".ts", ".txt"
}


def is_text_file(path: Path) -> bool:
    return path.name == ".gitignore" or path.suffix.lower() in TEXT_SUFFIXES


def has_utf8_bom(data: bytes) -> bool:
    return data.startswith(UTF8_BOM)


def find_bom_files(paths: list[Path]) -> list[Path]:
    return [path for path in paths if is_text_file(path) and path.is_file() and has_utf8_bom(path.read_bytes())]


def tracked_harmonyos_files(repo_root: Path) -> list[Path]:
    result = subprocess.run(
        ["git", "-C", str(repo_root), "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "apps/harmonyos"],
        check=True,
        stdout=subprocess.PIPE,
    )
    return [repo_root / Path(name.decode("utf-8")) for name in result.stdout.split(b"\0") if name]


def main() -> int:
    repo_root = Path(__file__).resolve().parents[3]
    offenders = find_bom_files(tracked_harmonyos_files(repo_root))
    if offenders:
        for path in offenders:
            print(f"::error file={path.relative_to(repo_root).as_posix()}::UTF-8 BOM is not allowed in apps/harmonyos text files")
        return 1
    print("No UTF-8 BOM found in apps/harmonyos text files.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())