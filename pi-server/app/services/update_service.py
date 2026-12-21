from __future__ import annotations

import asyncio
import io
import logging
import os
import platform
import re
import shutil
import subprocess
import tarfile
import tempfile
import zipfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Optional, Tuple
from urllib.parse import urlsplit

from ..database import Database

logger = logging.getLogger(__name__)


def _parse_semver(value: str) -> tuple[Tuple[int, ...], bool, tuple]:
    release, _, prerelease = value.strip().lstrip("vV").split("+", 1)[0].partition("-")
    numbers = tuple(int(part) for part in re.findall(r"\d+", release))
    numbers += (0,) * max(0, 3 - len(numbers))
    identifiers = tuple(
        (0, int(part)) if part.isdecimal() else (1, part)
        for part in prerelease.split(".")
    )
    return numbers, not prerelease, identifiers


def is_newer_version(latest: str, current: str) -> bool:
    return _parse_semver(latest) > _parse_semver(current)


def _display_repo_url(repo_url: str) -> str:
    try:
        parsed = urlsplit(repo_url)
    except ValueError:
        return "[invalid repository URL]"
    if parsed.netloc:
        return parsed._replace(netloc=parsed.netloc.rsplit("@", 1)[-1], query="", fragment="").geturl()
    return repo_url


class UpdateService:
    """
    Manages app versioning and safe remote OTA updates for Raspberry Pi 2:
      - Reads current version from VERSION file (fallback 1.0.0)
      - Mode A: Git remote check & pull (`git fetch` / `git pull` -> sync code -> pip -> restart services)
      - Mode B: Direct `.zip` or `.tar.gz` OTA bundle upload over HTTPS / Cloudflare Zero Trust
      - Preserves `.env`, `firebase-service-account.json`, SQLite `data/`, and `dvr-voice/config.yaml`!
    """

    def __init__(
        self,
        db: Database,
        version_file_path: str,
        repo_url: str = "",
        branch: str = "main",
        dry_run: bool = False,
    ) -> None:
        self._db = db
        self._version_file = os.path.abspath(version_file_path)
        self._project_root = os.path.dirname(self._version_file)
        self._dry_run = dry_run
        self._is_linux = platform.system().lower() == "linux"
        self._lock = asyncio.Lock()

        # Persist repo_url & branch in SQLite so they can be changed remotely from the UI
        if repo_url and not self._db.get_setting("update_repo_url"):
            self._db.set_setting("update_repo_url", repo_url.strip())
        if branch and not self._db.get_setting("update_branch"):
            self._db.set_setting("update_branch", branch.strip())

        self._update_in_progress = False
        self._update_available = False
        self._latest_version: Optional[str] = None
        self._last_checked_at: Optional[datetime] = None
        self._last_status = "idle"
        self._last_log = ""

    def get_current_version(self) -> str:
        if os.path.isfile(self._version_file):
            try:
                with open(self._version_file, "r", encoding="utf-8") as f:
                    text = f.read().strip()
                    if text:
                        return text
            except OSError:
                pass
        return "1.0.0"

    def get_git_commit(self) -> str:
        git_dir = os.path.join(self._project_root, ".git")
        if not os.path.exists(git_dir) or not shutil.which("git"):
            return "local"
        res = subprocess.run(
            ["git", "-C", self._project_root, "rev-parse", "--short", "HEAD"],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        return (res.stdout or "").strip() if res.returncode == 0 else "local"

    def get_repo_url(self) -> str:
        return self._db.get_setting("update_repo_url", "") or ""

    def get_branch(self) -> str:
        return self._db.get_setting("update_branch", "main") or "main"

    def set_repo_config(self, repo_url: str, branch: str) -> dict:
        repo_url = repo_url.strip()
        current = self.get_repo_url()
        if repo_url != _display_repo_url(current):
            self._db.set_setting("update_repo_url", repo_url)
        self._db.set_setting("update_branch", branch.strip() or "main")
        self._db.add_event(
            category="system",
            action="update_repo_configured",
            details=f"OTA update repo set to '{_display_repo_url(repo_url) or 'upload-only'}' (branch={branch.strip() or 'main'})",
        )
        return self.get_status()

    def get_status(self) -> dict:
        return {
            "current_version": self.get_current_version(),
            "git_commit": self.get_git_commit(),
            "repo_url": _display_repo_url(self.get_repo_url()),
            "branch": self.get_branch(),
            "update_available": self._update_available,
            "latest_version": self._latest_version,
            "last_checked_at": self._last_checked_at,
            "update_in_progress": self._update_in_progress,
            "last_update_status": self._last_status,
            "last_update_log": self._last_log,
        }

    async def check_for_updates(self) -> dict:
        async with self._lock:
            return await asyncio.to_thread(self._check_for_updates_sync)

    def _check_for_updates_sync(self, staging_dir: Optional[str] = None) -> dict:
        current = self.get_current_version()
        repo_url = self.get_repo_url()
        branch = self.get_branch()
        self._last_checked_at = datetime.now(timezone.utc)
        self._latest_version = None
        self._update_available = False

        if self._dry_run:
            self._latest_version = current
            self._last_status = "up_to_date"
            self._last_log = f"[DRY-RUN] Current version v{current} is up to date."
            return self.get_status()

        if not repo_url:
            self._latest_version = current
            self._last_status = "upload_mode"
            self._last_log = "No Git repo URL configured. Use direct .zip/.tar.gz OTA upload or set a Git repo URL."
            return self.get_status()

        if not shutil.which("git"):
            self._last_status = "error"
            self._last_log = "git is not installed on this device."
            return self.get_status()

        try:
            if staging_dir is None:
                with tempfile.TemporaryDirectory(prefix="fh_git_") as checkout:
                    latest = self._read_remote_version(repo_url, branch, checkout)
            else:
                latest = self._read_remote_version(repo_url, branch, staging_dir)
        except (OSError, ValueError, subprocess.SubprocessError):
            self._last_status = "error"
            self._last_log = "Could not check the configured Git repository and branch for a controller update."
            return self.get_status()

        self._latest_version = latest
        self._update_available = is_newer_version(latest, current)
        self._last_status = "update_available" if self._update_available else "up_to_date"
        self._last_log = (
            f"Update available: v{current} -> v{latest}"
            if self._update_available
            else f"Already on latest version v{current}"
        )
        return self.get_status()

    @staticmethod
    def _read_remote_version(repo_url: str, branch: str, staging_dir: str) -> str:
        subprocess.run(
            ["git", "clone", "--depth=1", "--branch", branch, "--", repo_url, staging_dir],
            check=True,
            capture_output=True,
            text=True,
            timeout=45,
            env={**os.environ, "GIT_TERMINAL_PROMPT": "0"},
        )
        checkout = Path(staging_dir)
        version_file = checkout / "VERSION"
        if version_file.is_symlink():
            raise ValueError("VERSION must be a regular file")
        version = version_file.read_text(encoding="utf-8").strip()
        if not version or not (checkout / "pi-server" / "app").is_dir():
            raise ValueError("Git repository does not contain a controller update")
        return version

    async def apply_git_update(self) -> dict:
        async with self._lock:
            self._update_in_progress = True
            try:
                status = await asyncio.to_thread(self._apply_git_update_sync)
                return status
            finally:
                self._update_in_progress = False

    def _apply_git_update_sync(self) -> dict:
        if self._dry_run:
            self._last_status = "updated_dry_run"
            self._last_log = "[DRY-RUN] Simulated Git OTA update & service restart."
            return self.get_status()

        with tempfile.TemporaryDirectory(prefix="fh_git_") as staging_dir:
            status = self._check_for_updates_sync(staging_dir)
            if not status["update_available"]:
                raise RuntimeError(self._last_log)
            try:
                return self._install_from_directory(staging_dir, source_label="git")
            except ValueError as exc:
                raise RuntimeError(str(exc)) from exc

    async def apply_uploaded_archive(self, filename: str, raw_bytes: bytes) -> dict:
        if not raw_bytes:
            raise ValueError("Uploaded archive is empty")
        async with self._lock:
            self._update_in_progress = True
            try:
                return await asyncio.to_thread(self._apply_archive_sync, filename, raw_bytes)
            finally:
                self._update_in_progress = False

    def _apply_archive_sync(self, filename: str, raw_bytes: bytes) -> dict:
        lower = filename.lower()
        with tempfile.TemporaryDirectory(prefix="fh_ota_") as tmpdir:
            if lower.endswith(".zip"):
                with zipfile.ZipFile(io.BytesIO(raw_bytes)) as zf:
                    for member in zf.namelist():
                        if member.startswith("/") or ".." in member.split("/"):
                            raise ValueError(f"Unsafe path in zip archive: {member}")
                    zf.extractall(tmpdir)
            elif lower.endswith(".tar.gz") or lower.endswith(".tgz"):
                with tarfile.open(fileobj=io.BytesIO(raw_bytes), mode="r:gz") as tf:
                    for member in tf.getmembers():
                        if (not (member.isdir() or member.isfile()) or member.name.startswith("/")
                                or ".." in member.name.split("/")):
                            raise ValueError(f"Unsafe path in tar archive: {member.name}")
                    tf.extractall(tmpdir)
            else:
                raise ValueError("Update bundle must be a .zip or .tar.gz archive")

            # Support archives with either top-level pi-server/ or a single wrapper folder
            src_root = tmpdir
            if not os.path.isdir(os.path.join(tmpdir, "pi-server")):
                entries = [e for e in os.listdir(tmpdir) if not e.startswith(".")]
                if len(entries) == 1 and os.path.isdir(os.path.join(tmpdir, entries[0], "pi-server")):
                    src_root = os.path.join(tmpdir, entries[0])

            if not os.path.isdir(os.path.join(src_root, "pi-server")):
                raise ValueError("Archive does not contain a valid pi-server/ directory")

            return self._install_from_directory(src_root, source_label=f"upload:{filename}")

    def _install_from_directory(self, src_root: str, source_label: str) -> dict:
        root = Path(src_root)
        staged_app = root / "pi-server" / "app"
        for path in (root / "VERSION", root / "pi-server", root / "dvr-voice", staged_app):
            if path.is_symlink():
                raise ValueError("Update bundles must not contain symbolic links in staged code")
        if any(path.is_symlink() for path in staged_app.rglob("*")):
            raise ValueError("Update bundles must not contain symbolic links in staged code")

        old_version = self.get_current_version()
        new_version = old_version
        ver_src = os.path.join(src_root, "VERSION")
        if os.path.isfile(ver_src):
            with open(ver_src, "r", encoding="utf-8") as f:
                new_version = f.read().strip() or old_version
        if is_newer_version(old_version, new_version):
            raise ValueError("An update cannot install an older controller version")

        if self._dry_run:
            # In dry-run/test mode, only update the VERSION file inside tmp_path so tests verify OTA flow safely
            with open(self._version_file, "w", encoding="utf-8") as f:
                f.write(f"{new_version}\n")
            self._latest_version = new_version
            self._update_available = False
            self._last_status = "updated_dry_run"
            self._last_log = f"[DRY-RUN] Updated v{old_version} -> v{new_version} via {source_label}"
            self._db.add_event(
                category="system",
                action="remote_update",
                details=self._last_log,
            )
            return self.get_status()

        dst_pi = os.path.join(self._project_root, "pi-server")
        dst_dvr = os.path.join(self._project_root, "dvr-voice")
        for directory, destination in (("pi-server", dst_pi), ("dvr-voice", dst_dvr)):
            pip = Path(destination) / ".venv" / "bin" / "pip"
            requirements = root / directory / "requirements.txt"
            if requirements.is_symlink():
                raise ValueError("Update requirements must be a regular file")
            current_requirements = Path(destination) / "requirements.txt"
            if not (pip.is_file() and requirements.is_file()):
                continue
            if current_requirements.is_file() and current_requirements.read_bytes() == requirements.read_bytes():
                continue
            try:
                subprocess.run([str(pip), "install", "-q", "-r", str(requirements)], check=True, timeout=180)
            except (OSError, subprocess.SubprocessError) as exc:
                raise RuntimeError(f"Could not install dependencies for {directory}") from exc

        # Sync pi-server code while preserving credentials and data.
        src_pi_app = os.path.join(src_root, "pi-server", "app")
        if os.path.isdir(src_pi_app):
            shutil.copytree(src_pi_app, os.path.join(dst_pi, "app"), dirs_exist_ok=True)
        for fname in ("requirements.txt", "pyproject.toml"):
            s = os.path.join(src_root, "pi-server", fname)
            if os.path.isfile(s) and not os.path.islink(s):
                shutil.copy2(s, os.path.join(dst_pi, fname))

        # Sync DVR code while preserving the installed configuration and sounds.
        src_dvr = os.path.join(src_root, "dvr-voice")
        if os.path.isdir(src_dvr) and os.path.isdir(dst_dvr):
            for fname in ("main.py", "dvr_listener.py", "audio_player.py", "mock_dvr_server.py", "requirements.txt"):
                s = os.path.join(src_dvr, fname)
                if os.path.isfile(s) and not os.path.islink(s):
                    shutil.copy2(s, os.path.join(dst_dvr, fname))

        # Write updated VERSION
        with open(self._version_file, "w", encoding="utf-8") as f:
            f.write(f"{new_version}\n")

        self._latest_version = new_version
        self._update_available = False
        self._last_status = "updated_restarting"
        self._last_log = f"Updated v{old_version} -> v{new_version} via {source_label}; restarting services..."
        self._db.add_event(
            category="system",
            action="remote_update",
            details=self._last_log,
        )

        # Trigger delayed restart so HTTP response finishes returning 200 OK cleanly
        if self._is_linux and shutil.which("systemctl"):
            subprocess.Popen(
                [
                    "bash",
                    "-c",
                    "sleep 1.5 && sudo -n systemctl restart dvr-voice.service 2>/dev/null || true; sudo -n systemctl restart father-home.service 2>/dev/null || true",
                ],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )

        return self.get_status()
