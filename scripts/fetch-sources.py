import argparse
import json
import re
import subprocess
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / "sources"
COMPONENTS = {"personal", "events", "chat", "crawler", "notifications", "frontend"}


def git(directory, *arguments, capture=False):
    result = subprocess.run(
        ["git", "-C", str(directory), *arguments],
        check=True,
        text=True,
        stdout=subprocess.PIPE if capture else None,
    )
    return result.stdout.strip() if capture else None


def checkout(name, revision):
    directory = SOURCES / name
    remote = f"https://github.com/VsemoGosi-Adventure/{name}.git"
    if directory.exists():
        if not (directory / ".git").is_dir():
            raise SystemExit(f"{directory} is not a managed Git checkout.")
        if git(directory, "remote", "get-url", "origin", capture=True) != remote:
            raise SystemExit(f"Unexpected origin for {directory}.")
        changes = git(directory, "status", "--porcelain", "--untracked-files=normal", capture=True).splitlines()
        if name == "frontend":
            generated = {"?? node_modules/", "?? .expo/"}
            changes = [line for line in changes if line not in generated]
        if changes:
            raise SystemExit(f"{directory} has local changes. Preserve them before updating sources.")
        current = subprocess.run(
            ["git", "-C", str(directory), "rev-parse", "--verify", "HEAD"],
            text=True,
            capture_output=True,
        )
        if current.returncode == 0 and current.stdout.strip() == revision:
            print(f"{name}: {revision} (already present)", flush=True)
            return
    else:
        directory.mkdir()
        git(directory, "-c", "init.defaultBranch=main", "init", "--quiet")
        git(directory, "remote", "add", "origin", remote)

    git(directory, "fetch", "--depth=1", "--no-tags", "origin", revision)
    if git(directory, "rev-parse", "FETCH_HEAD", capture=True) != revision:
        raise SystemExit(f"Unexpected checkout revision for {name}.")
    git(directory, "-c", "advice.detachedHead=false", "checkout", "--detach", revision)


def main():
    parser = argparse.ArgumentParser(description="Fetch immutable Adventure source revisions.")
    parser.add_argument("components", nargs="*", metavar="COMPONENT")
    selected = parser.parse_args().components
    unknown = set(selected) - COMPONENTS
    if unknown:
        parser.error(f"unknown components: {', '.join(sorted(unknown))}")
    lock = json.loads((ROOT / "sources.lock.json").read_text(encoding="utf-8"))
    if not isinstance(lock, dict) or set(lock) != COMPONENTS:
        raise SystemExit("sources.lock.json must list exactly the supported components.")
    if any(not isinstance(sha, str) or not re.fullmatch(r"[0-9a-f]{40}", sha) for sha in lock.values()):
        raise SystemExit("Each source revision must be a full Git SHA.")
    SOURCES.mkdir(exist_ok=True)
    for name in selected or lock:
        checkout(name, lock[name])


if __name__ == "__main__":
    main()
