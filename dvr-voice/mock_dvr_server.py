#!/usr/bin/env python3
"""
Mock AD-1A08 / Dahua XVR1A08 HTTP Digest EventManager Server.

Run this locally to test `dvr_listener.py` end-to-end (including HTTP Digest Auth,
multipart `Code=VideoMotion;action=Start;index=<0-7>` streaming, cooldowns, and
sequential voice alert playback) without needing physical camera motion!

Usage:
  python3 mock_dvr_server.py --port 8088 --interval 2.5
Then point `config.yaml` (or env DVR_IP=127.0.0.1 and port: 8088) at it.
"""
from __future__ import annotations

import argparse
import hashlib
import logging
import os
import re
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Optional

logger = logging.getLogger(__name__)


def _parse_digest_header(header: str) -> dict[str, str]:
    pairs: dict[str, str] = {}
    for match in re.finditer(r'(\w+)=(?:"([^"]*)"|([^\s,]+))', header):
        pairs[match.group(1)] = match.group(2) if match.group(2) is not None else match.group(3)
    return pairs


def make_handler(
    username: str,
    password: str,
    interval: float,
    channels: list[int],
    repeat_cycles: int,
):
    realm = "DahuaDVR"
    nonce = hashlib.md5(b"ad1a08-mock-nonce").hexdigest()

    class MockDahuaHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, format: str, *args: object) -> None:
            logger.info("%s - %s", self.address_string(), format % args)

        def _verify_digest(self) -> bool:
            auth = self.headers.get("Authorization", "")
            if not auth.startswith("Digest "):
                return False
            params = _parse_digest_header(auth[7:])
            if params.get("username") != username:
                return False
            ha1 = hashlib.md5(f"{username}:{realm}:{password}".encode()).hexdigest()
            uri = params.get("uri", self.path)
            ha2 = hashlib.md5(f"{self.command}:{uri}".encode()).hexdigest()

            if "qop" in params:
                raw = f"{ha1}:{params.get('nonce')}:{params.get('nc')}:{params.get('cnonce')}:{params.get('qop')}:{ha2}"
            else:
                raw = f"{ha1}:{params.get('nonce')}:{ha2}"
            expected = hashlib.md5(raw.encode()).hexdigest()
            return expected == params.get("response")

        def do_GET(self) -> None:
            if not self.path.startswith("/cgi-bin/eventManager.cgi"):
                self.send_response(404)
                self.send_header("Content-Length", "9")
                self.end_headers()
                self.wfile.write(b"Not Found")
                return

            if not self._verify_digest():
                self.send_response(401)
                self.send_header(
                    "WWW-Authenticate",
                    f'Digest realm="{realm}", qop="auth", nonce="{nonce}", opaque="{nonce}"',
                )
                self.send_header("Content-Length", "12")
                self.end_headers()
                self.wfile.write(b"Unauthorized")
                return

            boundary = "myboundary"
            self.send_response(200)
            self.send_header("Content-Type", f"multipart/x-mixed-replace; boundary={boundary}")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Connection", "close")
            self.end_headers()

            cycle = 0
            try:
                while repeat_cycles == 0 or cycle < repeat_cycles:
                    for ch in channels:
                        payload = (
                            f"--{boundary}\r\n"
                            f"Content-Type: text/plain\r\n"
                            f"\r\n"
                            f"Code=VideoMotion;action=Start;index={ch}\r\n"
                        ).encode("utf-8")
                        self.wfile.write(payload)
                        self.wfile.flush()
                        time.sleep(interval)

                        stop_payload = (
                            f"--{boundary}\r\n"
                            f"Content-Type: text/plain\r\n"
                            f"\r\n"
                            f"Code=VideoMotion;action=Stop;index={ch}\r\n"
                        ).encode("utf-8")
                        self.wfile.write(stop_payload)
                        self.wfile.flush()
                    cycle += 1
            except (BrokenPipeError, ConnectionResetError):
                logger.info("Client disconnected from mock DVR stream")

    return MockDahuaHandler


def start_mock_dvr_server(
    host: str = "127.0.0.1",
    port: int = 8088,
    username: str = "admin",
    password: str = "change-me",
    interval: float = 2.0,
    channels: Optional[list[int]] = None,
    repeat_cycles: int = 0,
) -> ThreadingHTTPServer:
    handler = make_handler(
        username=username,
        password=password,
        interval=interval,
        channels=channels if channels is not None else list(range(8)),
        repeat_cycles=repeat_cycles,
    )
    return ThreadingHTTPServer((host, port), handler)


def main() -> None:
    parser = argparse.ArgumentParser(description="Mock AD-1A08 / Dahua DVR EventManager Stream")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8088)
    parser.add_argument("--username", default=os.environ.get("DVR_USERNAME", "admin"))
    parser.add_argument("--password", default=os.environ.get("DVR_PASSWORD", "change-me"))
    parser.add_argument("--interval", type=float, default=2.5, help="Seconds between simulated camera triggers")
    parser.add_argument("--cycles", type=int, default=0, help="Number of 0..7 cycles (0 = infinite)")
    args = parser.parse_args()

    logging.basicConfig(level=logging.INFO, format="%(asctime)s [%(levelname)s] %(message)s")
    server = start_mock_dvr_server(
        host=args.host,
        port=args.port,
        username=args.username,
        password=args.password,
        interval=args.interval,
        repeat_cycles=args.cycles,
    )
    logger.info("Mock AD-1A08 DVR listening on http://%s:%d (user=%s)", args.host, args.port, args.username)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
