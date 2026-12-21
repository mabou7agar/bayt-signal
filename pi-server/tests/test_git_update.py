from __future__ import annotations

import asyncio
import subprocess

import pytest

from app.database import Database
from app.services.update_service import UpdateService, is_newer_version


def make_update_repo(path, version, content):
    path.mkdir()
    app = path / "pi-server" / "app"
    app.mkdir(parents=True)
    (app / "release.txt").write_text(content, encoding="utf-8")
    (path / "VERSION").write_text(version + "\n", encoding="utf-8")
    subprocess.run(["git", "init", "-q", "-b", "main", path], check=True)
    subprocess.run(["git", "-C", path, "add", "."], check=True)
    subprocess.run(
        ["git", "-C", path, "-c", "user.name=Test", "-c", "user.email=test@example.com",
         "commit", "-qm", "Release"],
        check=True,
    )
    return path.as_uri()


def test_git_update_follows_saved_source_and_rejects_failed_checkout(tmp_path, monkeypatch):
    first = make_update_repo(tmp_path / "first", "1.0.1", "first")
    second = make_update_repo(tmp_path / "second", "1.0.2", "second")
    installed = tmp_path / "installed"
    app = installed / "pi-server" / "app"
    app.mkdir(parents=True)
    version = installed / "VERSION"
    version.write_text("1.0.0\n", encoding="utf-8")
    config = app.parent / ".env"
    config.write_text("test configuration", encoding="utf-8")
    service = UpdateService(Database(":memory:"), str(version), repo_url=first)
    monkeypatch.setattr(service, "_is_linux", False)

    assert asyncio.run(service.check_for_updates())["latest_version"] == "1.0.1"

    service.set_repo_config(second, "missing-branch")
    status = asyncio.run(service.check_for_updates())
    assert status["last_update_status"] == "error"
    assert status["latest_version"] is None
    assert not status["update_available"]
    with pytest.raises(RuntimeError):
        asyncio.run(service.apply_git_update())
    assert version.read_text(encoding="utf-8") == "1.0.0\n"

    service.set_repo_config(second, "main")
    assert asyncio.run(service.check_for_updates())["latest_version"] == "1.0.2"
    assert asyncio.run(service.apply_git_update())["current_version"] == "1.0.2"
    assert (app / "release.txt").read_text(encoding="utf-8") == "second"
    assert config.read_text(encoding="utf-8") == "test configuration"

    service.set_repo_config(first, "main")
    assert not asyncio.run(service.check_for_updates())["update_available"]
    with pytest.raises(RuntimeError):
        asyncio.run(service.apply_git_update())
    assert version.read_text(encoding="utf-8") == "1.0.2\n"
    assert (app / "release.txt").read_text(encoding="utf-8") == "second"


def test_git_update_status_hides_repository_credentials(tmp_path):
    db = Database(str(tmp_path / "test.db"))
    service = UpdateService(db, str(tmp_path / "VERSION"))
    try:
        status = service.set_repo_config(
            "https://account:fixture-secret@example.com/controller.git?token=fixture-query",
            "main",
        )
        assert status["repo_url"] == "https://example.com/controller.git"
        service.set_repo_config(status["repo_url"], "release")
        assert service.get_repo_url() == "https://account:fixture-secret@example.com/controller.git?token=fixture-query"
        assert service.get_branch() == "release"
        assert "fixture-secret" not in repr(db.list_events())
        assert "fixture-query" not in repr(db.list_events())
    finally:
        db.close()


def test_release_versions_sort_after_their_prereleases():
    assert is_newer_version("1.0.1", "1.0.1-rc1")
    assert not is_newer_version("1.0.1-rc1", "1.0.2")
    assert not is_newer_version("1.0.1+build.99", "1.0.1")
