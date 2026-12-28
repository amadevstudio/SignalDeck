"""Install or undo a transparent SignalDeck filter for named Claude profiles."""
import argparse
import json
import os
from pathlib import Path
import shlex
import stat
import tempfile

HELPER = "/Applications/SignalDeck.app/Contents/MacOS/sd-statusline"
MARKER = "# SignalDeck statusLine v1"
EMPTY = "/bin/cat >/dev/null"


def command_for(folder, helper, original):
    # The final subshell owns stdout, stderr and the exit code. Keep the
    # original command literal, including newlines, quotes and shell syntax.
    exe = shlex.quote(str(helper))
    return (f"{MARKER}\nif [ -x {exe} ]; then {exe} {shlex.quote(str(folder))} 2>/dev/null; "
            f"else /bin/cat; fi | (\n{original}\n)")


def prepare(folder, helper, remove):
    folder = folder.expanduser().resolve(strict=True)
    file = folder / "settings.json"
    if file.is_symlink() or not file.is_file():
        raise ValueError(f"Expected a regular settings file in {folder}")
    before = file.read_bytes()
    settings = json.loads(before)
    line = settings.get("statusLine", {"type": "command", "command": EMPTY})
    if not isinstance(line, dict) or line.get("type") != "command" or not isinstance(line.get("command"), str):
        raise ValueError(f"Unsupported statusLine in {file}")
    cmd = line["command"]
    installed = cmd.startswith(MARKER + "\n")
    if installed != remove:
        return None
    if installed:
        _, separator, original = cmd.partition(" | (\n")
        if not separator or not original.endswith("\n)"):
            raise ValueError(f"Edited SignalDeck wrapper in {file}")
        original = original[:-2]
        if original == EMPTY and cmd.startswith(MARKER + "\n# created\n"):
            del settings["statusLine"]
        else:
            line["command"] = original
    else:
        wrapped = command_for(folder, helper, cmd)
        if "statusLine" not in settings:
            wrapped = wrapped.replace(MARKER, MARKER + "\n# created", 1)
        settings["statusLine"] = dict(line, command=wrapped)
    after = (json.dumps(settings, ensure_ascii=False, indent=2) + "\n").encode()
    return file, before, after


def replace(file, before, after):
    temp = tempfile.NamedTemporaryFile(dir=file.parent, delete=False)
    try:
        with temp:
            os.fchmod(temp.fileno(), stat.S_IMODE(file.stat().st_mode))
            temp.write(after)
        if file.is_symlink() or file.read_bytes() != before:
            raise RuntimeError(f"Settings changed during installation in {file}")
        os.replace(temp.name, file)
    finally:
        Path(temp.name).unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--helper", type=Path, default=Path(HELPER))
    parser.add_argument("--remove", action="store_true")
    parser.add_argument("folders", type=Path, nargs="+")
    args = parser.parse_args()
    changes = [prepare(folder, args.helper, args.remove) for folder in args.folders]
    done = []
    try:
        for change in filter(None, changes):
            replace(*change)
            done.append(change)
    except Exception:
        for file, before, after in reversed(done):
            replace(file, after, before)
        raise
    print(f"Changed {len(done)} Claude profile(s)")


if __name__ == "__main__":
    main()
