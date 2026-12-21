from __future__ import annotations

import asyncio
import ipaddress
import logging
import os
import socket
import ssl
import subprocess
import tempfile
from contextlib import contextmanager
from pathlib import Path

import uvicorn
from starlette.responses import Response
from starlette.types import ASGIApp, Receive, Scope, Send

from .pairing import PAIRING_TRANSPORT, PairingAddress
from .paired_access import paired_operation

logger = logging.getLogger(__name__)
_PRIVATE_NETWORKS = tuple(ipaddress.ip_network(value) for value in (
    "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16",
))
class PairingTransport:
    """Expose only mobile operations on the private TLS listener."""

    def __init__(self, app: ASGIApp) -> None:
        self._app = app

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        path = scope.get("path", "")
        if scope["type"] == "websocket":
            if path != "/ws":
                await send({"type": "websocket.close", "code": 1008})
                return
        elif scope["type"] == "http":
            if path not in ("/health", "/api/v1/pairing/redeem") and paired_operation(scope["method"], path) is None:
                await Response(status_code=404)(scope, receive, send)
                return
        else:
            return
        await self._app({**scope, PAIRING_TRANSPORT: True}, receive, send)


class _EmbeddedServer(uvicorn.Server):
    @contextmanager
    def capture_signals(self):
        # The primary server owns the process signal handlers.
        yield


class PairingListener:
    def __init__(self, app: ASGIApp, directory: Path) -> None:
        self._app = PairingTransport(app)
        self._directory = directory
        self._server: _EmbeddedServer | None = None
        self._task: asyncio.Task | None = None
        self._address: PairingAddress | None = None

    @property
    def address(self) -> PairingAddress | None:
        return self._address if self._task is not None and not self._task.done() else None

    async def start(self, host: str, port: int, *, allow_loopback: bool = False) -> None:
        try:
            ip = ipaddress.IPv4Address(host or self._lan_host())
            if not any(ip in network for network in _PRIVATE_NETWORKS) and not (
                allow_loopback and ip.is_loopback
            ):
                raise ValueError("Pairing requires a private LAN address")
        except (ValueError, OSError):
            await self.stop()
            raise
        host = str(ip)
        if self.address is not None and self.address.host != host:
            await self.stop()
        cert_file, key_file, renewed = await asyncio.to_thread(self._certificate, host)
        if self.address is not None and self.address.host == host and not renewed:
            return
        await self.stop()
        cert_der = ssl.PEM_cert_to_DER_cert((self._directory / "ca.pem").read_text())
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.bind((host, port))
            actual_port = sock.getsockname()[1]
            server = _EmbeddedServer(uvicorn.Config(
                self._app, lifespan="off", proxy_headers=False, log_config=None,
                ssl_certfile=str(cert_file), ssl_keyfile=str(key_file),
                timeout_graceful_shutdown=3,
            ))
            server.config.load()
        except BaseException:
            sock.close()
            raise

        self._server = server
        self._task = asyncio.create_task(server.serve(sockets=[sock]))
        try:
            for _ in range(100):
                if server.started:
                    self._address = PairingAddress(host, actual_port, cert_der)
                    return
                if self._task.done():
                    await self._task
                    break
                await asyncio.sleep(0.01)
            raise RuntimeError("Pairing listener did not start")
        except BaseException:
            sock.close()
            await self.stop()
            raise

    async def stop(self) -> None:
        self._address = None
        try:
            if self._server is not None and self._task is not None:
                self._server.should_exit = True
                await self._task
        except Exception:
            logger.exception("The local pairing listener stopped with an error")
        finally:
            self._server = None
            self._task = None

    @staticmethod
    def _lan_host() -> str:
        # A UDP connect selects the outgoing interface without transmitting data.
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.connect(("192.0.2.1", 1))
            return sock.getsockname()[0]

    def _certificate(self, host: str) -> tuple[Path, Path, bool]:
        directory = self._directory / host
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        cert, key = directory / "cert.pem", directory / "key.pem"
        ca, ca_key = self._directory / "ca.pem", self._directory / "ca-key.pem"
        if not self._certificate_valid(ca, ca_key):
            if ca.exists() or ca_key.exists():
                logger.warning("Replacing the local pairing authority; previously paired phones must pair again")
            # This private CA is trusted only by phones provisioned from the console.
            with tempfile.TemporaryDirectory(dir=self._directory) as temp:
                root = Path(temp)
                self._openssl(
                    "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
                    "-nodes", "-days", "3650", "-subj", "/CN=Father Home local authority",
                    "-addext", "basicConstraints=critical,CA:TRUE",
                    "-addext", "keyUsage=critical,keyCertSign,cRLSign",
                    "-keyout", str(root / "key.pem"), "-out", str(root / "cert.pem"),
                )
                (root / "key.pem").chmod(0o600)
                os.replace(root / "key.pem", ca_key)
                os.replace(root / "cert.pem", ca)
        if self._certificate_valid(cert, key) and self._openssl(
            "verify", "-CAfile", str(ca), str(cert), check=False,
        ) == 0:
            return cert, key, False

        with tempfile.TemporaryDirectory(dir=directory) as temp:
            root = Path(temp)
            staged_cert, staged_key, csr = root / "cert.pem", root / "key.pem", root / "request.pem"
            extensions = root / "extensions.conf"
            extensions.write_text(
                f"subjectAltName=IP:{host}\nextendedKeyUsage=serverAuth\n"
                "basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\n"
            )
            self._openssl(
                "req", "-new", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
                "-nodes", "-subj", "/CN=Father Home local connection",
                "-keyout", str(staged_key), "-out", str(csr),
            )
            self._openssl(
                "x509", "-req", "-in", str(csr), "-CA", str(ca), "-CAkey", str(ca_key),
                "-CAcreateserial", "-days", "365", "-extfile", str(extensions), "-out", str(staged_cert),
            )
            staged_key.chmod(0o600)
            os.replace(staged_key, key)
            os.replace(staged_cert, cert)
        return cert, key, True

    def _certificate_valid(self, cert: Path, key: Path) -> bool:
        if not cert.exists() or not key.exists():
            return False
        if self._openssl("x509", "-checkend", "604800", "-noout", "-in", str(cert), check=False) != 0:
            return False
        try:
            ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER).load_cert_chain(cert, key)
            return True
        except ssl.SSLError:
            return False

    @staticmethod
    def _openssl(*args: str, check: bool = True) -> int:
        return subprocess.run(
            ["openssl", *args], check=check, stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL, timeout=8,
        ).returncode
