from __future__ import annotations

import base64
import hashlib
import hmac
import io
import secrets
import time
from dataclasses import dataclass
from urllib.parse import urlencode

from pydantic import BaseModel, Field
from qrcode import QRCode
from qrcode.image.svg import SvgPathImage

from ..database import Database, PairedRoleRequired
from ..pairing_models import DeviceRole, PairedDevice, PairingGrant

PAIRING_TRANSPORT = "father_home_pairing_transport"
PAIRED_DEVICE = "father_home_paired_device"


class PairingQr(BaseModel):
    svg_data_url: str
    valid_for_seconds: int


class PhoneInvitation(BaseModel):
    setup_link: str
    modules: list[str]
    valid_for_seconds: int


class PairingRedemption(BaseModel):
    code: str = Field(pattern=r"^[A-Za-z0-9_-]{32}$")
    include_remote: bool = False


class PairedRemoteConnection(BaseModel):
    origin: str
    cf_access_client_id: str
    cf_access_client_secret: str


class PairedCredential(BaseModel):
    token: str
    remote: PairedRemoteConnection | None = None


@dataclass(frozen=True)
class PairingAddress:
    host: str
    port: int
    certificate_der: bytes


@dataclass(frozen=True)
class PendingPairing:
    code: str
    deadline: float
    grant: PairingGrant


class PairingService:
    code_lifetime_seconds = 120

    def __init__(self, db: Database) -> None:
        self._db = db
        self._pending: dict[str | None, PendingPairing] = {}

    def issue(self, address: PairingAddress, grant: PairingGrant) -> PairingQr:
        code, link = self._setup_link(address)
        qr = QRCode(border=4, box_size=10)
        qr.add_data(link)
        image = io.BytesIO()
        qr.make_image(image_factory=SvgPathImage).save(image)
        encoded = base64.b64encode(image.getvalue()).decode("ascii")
        self._remember(code, grant, issuer=None)
        return PairingQr(
            svg_data_url=f"data:image/svg+xml;base64,{encoded}",
            valid_for_seconds=self.code_lifetime_seconds,
        )

    def issue_invitation(self, address: PairingAddress, label: str, issuer: str) -> PhoneInvitation:
        self._db.require_paired_role(issuer, DeviceRole.FULL)
        code, link = self._setup_link(address)
        qr = QRCode(border=4)
        qr.add_data(link)
        modules = ["".join("1" if cell else "0" for cell in row) for row in qr.get_matrix()]
        self._remember(code, PairingGrant(label=label), issuer=issuer)
        return PhoneInvitation(setup_link=link, modules=modules, valid_for_seconds=self.code_lifetime_seconds)

    @staticmethod
    def _setup_link(address: PairingAddress) -> tuple[str, str]:
        code = secrets.token_urlsafe(24)
        certificate = base64.urlsafe_b64encode(address.certificate_der).decode("ascii").rstrip("=")
        query = urlencode({
            "v": 1, "host": address.host, "port": address.port,
            "cert": certificate, "code": code,
        })
        return code, f"fatherhome://pair?{query}"

    def _remember(self, code: str, grant: PairingGrant, *, issuer: str | None) -> None:
        now = time.monotonic()
        self._drop_expired(now)
        self._pending[issuer] = PendingPairing(code, now + self.code_lifetime_seconds, grant)

    def _drop_expired(self, now: float) -> None:
        for issuer, pending in tuple(self._pending.items()):
            if now >= pending.deadline:
                self.cancel(issuer)

    def redeem(self, code: str) -> PairedCredential | None:
        self._drop_expired(time.monotonic())
        for issuer, pending in tuple(self._pending.items()):
            if not hmac.compare_digest(pending.code, code):
                continue
            token = secrets.token_urlsafe(32)
            try:
                actor = (issuer, DeviceRole.FULL) if issuer is not None else None
                self._db.add_paired_device(
                    self.token_digest(token), secrets.token_hex(16), pending.grant, actor=actor,
                )
            except PairedRoleRequired:
                return None
            finally:
                self.cancel(issuer)
            return PairedCredential(token=token)
        return None

    def authorize(self, token: str) -> PairedDevice | None:
        if len(token) != 43 or not token.isascii():
            return None
        return self._db.paired_device_for_token(self.token_digest(token))

    def list_devices(self) -> list[PairedDevice]:
        return self._db.list_paired_devices()

    def update_device(
        self, device_id: str, grant: PairingGrant, *, actor: PairedDevice | None = None,
    ) -> PairedDevice | None:
        device = self._db.update_paired_device(device_id, grant, actor=(actor.id, DeviceRole.FULL) if actor else None)
        if device is not None and device.access.role != DeviceRole.FULL:
            self.cancel(device_id)
        return device

    def revoke_device(self, device_id: str, *, actor: PairedDevice | None = None) -> bool:
        revoked = self._db.revoke_paired_device(device_id, actor=(actor.id, DeviceRole.FULL) if actor else None)
        if revoked:
            self.cancel(device_id)
        return revoked

    def revoke_all(self) -> None:
        self._db.revoke_paired_devices()
        self._pending.clear()

    def cancel(self, issuer: str | None = None) -> None:
        self._pending.pop(issuer, None)

    @staticmethod
    def token_digest(token: str) -> str:
        return hashlib.sha256(token.encode("ascii")).hexdigest()
