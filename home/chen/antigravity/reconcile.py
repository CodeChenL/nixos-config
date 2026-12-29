#!/usr/bin/env python3
"""Reconcile mutable Antigravity CLI/App config files with Nix declarations.

Merges Nix-managed keys into:
  - ~/.gemini/config/config.json        (userSettings + managed plugins; preserves sidecars, hostnames, migrations)
  - ~/.gemini/config/mcp_config.json    (mcpServers + runtime Context7 API key; preserves UI-added servers)
  - ~/.gemini/cache/agy-fast/config.json (agy-fast settings as a regular 0600 file; preserves user tweaks)
  - ~/.config/Antigravity/app_storage.json (desktop App shell prefs when enabled; preserves session/account state)
  - ~/.gemini/antigravity/plugin_data/agy-powertools/settings.json (desktop Powertools guardrails; preserves UI prefs)

Tracks previously managed keys in ~/.gemini/config/.nixos-managed.json so keys
removed from Nix are cleaned up cleanly without touching user/UI state.
"""

from __future__ import annotations

import argparse
import errno
import json
import os
import stat
import sys
import tempfile
from pathlib import Path
from typing import Any


MANAGED_STATE_NAME = ".nixos-managed.json"


class ReconcileError(RuntimeError):
    pass


def strip_jsonc(text: str) -> str:
    """Strip // and /* */ comments and trailing commas from JSONC text."""
    text = text.removeprefix("\ufeff")
    out: list[str] = []
    i = 0
    n = len(text)
    in_string = False
    escaped = False
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if in_string:
            out.append(ch)
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                in_string = False
            i += 1
            continue
        if ch == '"':
            in_string = True
            out.append(ch)
            i += 1
            continue
        if ch == "/" and nxt == "/":
            i += 2
            while i < n and text[i] != "\n":
                i += 1
            continue
        if ch == "/" and nxt == "*":
            end = text.find("*/", i + 2)
            if end == -1:
                raise json.JSONDecodeError("Unterminated block comment", text, i)
            out.append(" ")
            i = end + 2
            continue
        # Look back after stripping comments, including comments after the comma.
        if ch in "}]":
            while out and out[-1] in " \t\r\n":
                out.pop()
            if out and out[-1] == ",":
                out.pop()
        out.append(ch)
        i += 1
    return "".join(out)


def load_json_object(path: Path, allow_empty: bool = False) -> dict[str, Any]:
    # Read through an existing link, but replace the link itself when writing.
    if not path.exists():
        return {}
    raw = path.read_text(encoding="utf-8")
    if not raw.strip():
        if allow_empty:
            return {}
        raise ReconcileError(f"{path} is empty")
    try:
        parsed = json.loads(strip_jsonc(raw))
    except json.JSONDecodeError as exc:
        raise ReconcileError(f"{path} contains invalid JSON: {exc}") from exc
    if not isinstance(parsed, dict):
        raise ReconcileError(f"{path} must contain a JSON object")
    return parsed


def read_secret_line(path: Path) -> str | None:
    """Read a single-line secret from a 0600 user-owned non-symlink regular file."""
    uid = os.getuid()
    try:
        before = os.lstat(path)
    except OSError as exc:
        if exc.errno == errno.ENOENT:
            return None
        raise

    def validate(st: os.stat_result) -> None:
        if not stat.S_ISREG(st.st_mode):
            raise ReconcileError(f"secret {path} must be a non-symlink regular file")
        if stat.S_IMODE(st.st_mode) != 0o600:
            raise ReconcileError(f"secret {path} must have mode 0600")
        if st.st_uid != uid:
            raise ReconcileError(f"secret {path} must be owned by current user")

    validate(before)
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(path, flags)
    try:
        after = os.fstat(fd)
        validate(after)
        if (after.st_dev, after.st_ino) != (before.st_dev, before.st_ino):
            raise ReconcileError(f"secret {path} changed while opening")
        chunks: list[bytes] = []
        while True:
            chunk = os.read(fd, 4096)
            if not chunk:
                break
            chunks.append(chunk)
        raw = b"".join(chunks)
    finally:
        os.close(fd)

    try:
        value = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ReconcileError(f"secret {path} must be valid UTF-8") from exc
    if value.endswith("\n"):
        value = value[:-1]
    if value.endswith("\r"):
        value = value[:-1]
    if not value or "\x00" in value or "\n" in value or "\r" in value:
        raise ReconcileError(f"secret {path} must contain one non-empty line")
    return value


def ensure_dir(path: Path, mode: int = 0o700) -> None:
    path.mkdir(parents=True, exist_ok=True)
    # Only set permissions if we created or own the directory and it isn't a symlink.
    if not path.is_symlink():
        st = os.lstat(path)
        if st.st_uid == os.getuid() and stat.S_IMODE(st.st_mode) & 0o077 and mode == 0o700:
            os.chmod(path, mode)


def write_json_atomic(path: Path, data: dict[str, Any], mode: int = 0o600, dir_mode: int = 0o700) -> bool:
    """Atomically write JSON only when content, symlink status, or mode differs."""
    rendered = json.dumps(data, indent=2, ensure_ascii=False, sort_keys=True) + "\n"
    ensure_dir(path.parent, mode=dir_mode)

    try:
        st = os.lstat(path)
        if stat.S_ISREG(st.st_mode):
            if path.read_text(encoding="utf-8") == rendered:
                if stat.S_IMODE(st.st_mode) != mode:
                    os.chmod(path, mode)
                return False
    except OSError as exc:
        if exc.errno != errno.ENOENT:
            raise

    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=path.parent)
    tmp_path = Path(tmp_name)
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(rendered)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp_path, path)
    except Exception:
        try:
            tmp_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise
    return True


def load_managed_state(path: Path) -> dict[str, list[str]]:
    raw = load_json_object(path, allow_empty=True)
    result: dict[str, list[str]] = {
        "userSettings": [],
        "plugins": [],
        "mcpServers": [],
        "appStorage": [],
        "agyFastConfig": [],
        "agyPowertoolsSettings": [],
    }
    for section in result:
        val = raw.get(section)
        if isinstance(val, list) and all(isinstance(item, str) for item in val):
            result[section] = list(val)
    return result


def reconcile_section(
    target: dict[str, Any],
    desired: dict[str, Any],
    previously_managed: list[str],
) -> list[str]:
    for key in previously_managed:
        if key not in desired:
            target.pop(key, None)
    for key, value in desired.items():
        target[key] = value
    return sorted(desired.keys())


def main() -> int:
    parser = argparse.ArgumentParser(description="Reconcile Antigravity config files")
    parser.add_argument("--gemini-config-dir", required=True)
    parser.add_argument("--spec", required=True)
    args = parser.parse_args()

    gemini_dir = Path(args.gemini_config_dir)
    spec = load_json_object(Path(args.spec))

    state_path = gemini_dir / MANAGED_STATE_NAME
    previous = load_managed_state(state_path)
    next_managed = previous.copy()

    # 1. Reconcile ~/.gemini/config/config.json (userSettings + managed plugins; preserve sidecars/hostnames).
    desired_user_settings = spec.get("userSettings") or {}
    if not isinstance(desired_user_settings, dict):
        raise ReconcileError("spec.userSettings must be an object")
    desired_plugins = spec.get("plugins") or {}
    if not isinstance(desired_plugins, dict):
        raise ReconcileError("spec.plugins must be an object")
    config_path = gemini_dir / "config.json"
    config_data = load_json_object(config_path, allow_empty=True)
    user_settings = config_data.get("userSettings")
    if user_settings is None:
        user_settings = {}
    if not isinstance(user_settings, dict):
        raise ReconcileError(f"{config_path}: userSettings must be an object")
    next_managed["userSettings"] = reconcile_section(
        user_settings, desired_user_settings, previous["userSettings"]
    )
    config_data["userSettings"] = user_settings

    plugins = config_data.get("plugins")
    if plugins is None:
        plugins = {}
    if not isinstance(plugins, dict):
        raise ReconcileError(f"{config_path}: plugins must be an object")
    for key in previous["plugins"]:
        if key not in desired_plugins:
            plugins.pop(key, None)
    for key, value in desired_plugins.items():
        existing = plugins.get(key)
        if isinstance(existing, dict) and isinstance(value, dict):
            merged = dict(existing)
            merged.update(value)
            plugins[key] = merged
        else:
            plugins[key] = value
    next_managed["plugins"] = sorted(desired_plugins.keys())
    if plugins:
        config_data["plugins"] = plugins
    else:
        config_data.pop("plugins", None)

    # 2. Reconcile ~/.gemini/config/mcp_config.json (mcpServers + optional Context7 secret).
    desired_mcp = dict(spec.get("mcpServers") or {})
    context7_spec = spec.get("context7")
    if isinstance(context7_spec, dict):
        secret_file = Path(context7_spec["secretFile"])
        api_key = read_secret_line(secret_file)
        if api_key is not None:
            entry: dict[str, Any] = {
                "serverUrl": context7_spec["serverUrl"],
                "headers": {"CONTEXT7_API_KEY": api_key},
            }
            if "timeoutSeconds" in context7_spec:
                entry["timeoutSeconds"] = context7_spec["timeoutSeconds"]
            desired_mcp["context7"] = entry

    mcp_path = gemini_dir / "mcp_config.json"
    mcp_data = load_json_object(mcp_path, allow_empty=True)
    mcp_servers = mcp_data.get("mcpServers")
    if mcp_servers is None:
        mcp_servers = {}
    if not isinstance(mcp_servers, dict):
        raise ReconcileError(f"{mcp_path}: mcpServers must be an object")
    next_managed["mcpServers"] = reconcile_section(
        mcp_servers, desired_mcp, previous["mcpServers"]
    )
    mcp_data["mcpServers"] = mcp_servers

    # Validate all inputs before changing any file. Each replacement is atomic;
    # publish the ownership record only once all target writes have succeeded.
    updates = [(config_path, config_data, 0o755), (mcp_path, mcp_data, 0o755)]
    for section in ("appStorage", "agyFastConfig", "agyPowertoolsSettings"):
        if section not in spec:
            continue
        path = spec.get(f"{section}Path")
        desired = spec[section]
        if not isinstance(path, str) or not isinstance(desired, dict):
            raise ReconcileError(f"spec.{section} requires a path and an object")
        target = Path(path)
        data = load_json_object(target, allow_empty=True)
        next_managed[section] = reconcile_section(data, desired, previous[section])
        updates.append((target, data, 0o700))

    for target, data, dir_mode in updates:
        write_json_atomic(target, data, dir_mode=dir_mode)
    write_json_atomic(state_path, next_managed, dir_mode=0o755)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ReconcileError as exc:
        print(f"antigravity reconcile: {exc}", file=sys.stderr)
        sys.exit(1)
