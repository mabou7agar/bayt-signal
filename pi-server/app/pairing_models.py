from __future__ import annotations

from enum import Enum
from typing import Annotated

from pydantic import BaseModel, Field, StringConstraints, model_validator


class DeviceRole(str, Enum):
    VIEW_ONLY = "view_only"
    SELECTED = "selected"
    SETTINGS = "settings"
    FULL = "full"


MAX_RELAY_ID = 28
RelayId = Annotated[int, Field(strict=True, ge=1, le=MAX_RELAY_ID)]
SensorId = Annotated[str, StringConstraints(pattern=r"^[a-zA-Z0-9_-]{1,80}$")]
DeviceLabel = Annotated[str, StringConstraints(strip_whitespace=True, max_length=60)]


class DeviceAccess(BaseModel):
    role: DeviceRole = DeviceRole.VIEW_ONLY
    relay_ids: list[RelayId] = Field(default_factory=list, max_length=MAX_RELAY_ID)
    sensor_ids: list[SensorId] = Field(default_factory=list, max_length=28)

    @model_validator(mode="after")
    def validate_assignments(self) -> DeviceAccess:
        if self.role != DeviceRole.SELECTED and (self.relay_ids or self.sensor_ids):
            raise ValueError("Device assignments require the selected devices role")
        if len(set(self.relay_ids)) != len(self.relay_ids) or len(set(self.sensor_ids)) != len(self.sensor_ids):
            raise ValueError("Device assignments must be unique")
        return self


class PairingGrant(BaseModel):
    label: DeviceLabel = ""
    access: DeviceAccess = Field(default_factory=DeviceAccess)

class PhoneInvitationRequest(BaseModel):
    label: DeviceLabel


class PairedDevice(PairingGrant):
    id: str
    created_at: str
    registered_name: str | None = None
