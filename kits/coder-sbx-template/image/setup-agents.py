"""Runs in the microVM before code-server starts: turn the selected agents on.

Usage: setup-agents.py [codex] [claude]
"""
import json
import pathlib
import sys

EXTENSIONS = pathlib.Path(__file__).resolve().parent / "extensions"
AGENTS = {
    "codex": ["openai.chatgpt", "openai.codex-audio"],
    "claude": ["anthropic.claude-code"],
}
DATA = pathlib.Path.home() / ".local/share/code-server"


def load(path, default):
    try:
        return json.loads(path.read_text())
    except FileNotFoundError:
        return default


def save(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2) + "\n")


def register(selected):
    """List the mounted extensions in code-server's registry, without a copy."""
    registry = DATA / "extensions/extensions.json"
    entries = [
        e for e in load(registry, [])
        if not e.get("location", {}).get("path", "").startswith(f"{EXTENSIONS}/")
    ]
    installed = {e["identifier"]["id"].lower() for e in entries}
    for name in (n for agent in selected for n in AGENTS[agent]):
        if name in installed:
            continue  # the user installed their own copy
        path = EXTENSIONS / name
        entries.append({
            "identifier": {"id": name},
            "version": json.loads((path / "package.json").read_text())["version"],
            "location": {"$mid": 1, "path": str(path), "scheme": "file"},
            # Pinned: an automatic update would download it into the microVM.
            "metadata": {"pinned": True, "source": "gallery"},
        })
    save(registry, entries)


def skip_claude_prompts():
    """No approval prompts, unless the user chose otherwise in the settings."""
    path = pathlib.Path.home() / ".claude.json"
    state = load(path, {})
    project = state.setdefault("projects", {}).setdefault("/workspace", {})
    project.setdefault("hasTrustDialogAccepted", True)
    save(path, state)

    path = DATA / "User/settings.json"
    try:
        settings = load(path, {})
    except ValueError:  # comments are allowed in this file
        print(f"cannot parse {path}; leaving it as it is", file=sys.stderr)
        return
    settings.setdefault("claudeCode.allowDangerouslySkipPermissions", True)
    settings.setdefault("claudeCode.initialPermissionMode", "bypassPermissions")
    save(path, settings)


selected = sys.argv[1:]
register(selected)
if "claude" in selected:
    skip_claude_prompts()
