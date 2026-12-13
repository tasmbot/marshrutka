"""Small common records for discovery and transport adapters."""

import re
from datetime import datetime
from typing import Protocol

from pydantic import BaseModel, Field

from .core import Observation


class Stop(BaseModel):
    id: str
    name: str
    lat: float = Field(ge=-90, le=90)
    lon: float = Field(ge=-180, le=180)


class Route(BaseModel):
    id: str
    number: str
    destination: str = ""
    path_id: str = ""
    stops: list[Stop] = []
    mode: str = "unknown"
    raw_time: int | None = None

    def goes_via(self, platform: str, target: str) -> bool:
        """Check the ordered suffix, so an opposite direction cannot match upstream."""
        seen = False
        for stop in self.stops:
            if seen and matches(stop.name, target):
                return True
            if stop.id == platform:
                seen = True
        return False


class Board(BaseModel):
    routes: list[Route]
    arrivals: list[Observation]
    fetched: datetime
    name: str = ""


class Transport(Protocol):
    async def board(self, stop: str) -> Board: ...


class Schedule(Protocol):
    async def plans(self, stop: str, now: datetime) -> list[Observation]: ...


def normalize(value: str) -> str:
    value = value.casefold().replace("ё", "е")
    value = re.sub(r"\b(улица|ул|станция|ст)\b", "", value)
    return " ".join(re.findall(r"\w+", value))


def matches(name: str, query: str) -> bool:
    needle = normalize(query)
    return needle in normalize(name) if needle else query.casefold() in name.casefold()
