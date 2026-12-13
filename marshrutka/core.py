"""All IDs must already be mapped to one board's platform/route namespace."""

from collections import defaultdict
from collections.abc import Iterable, Mapping
from datetime import datetime, timedelta
from enum import StrEnum

from pydantic import AwareDatetime, BaseModel, ConfigDict


class Source(StrEnum):
    REALTIME = "realtime"
    SCHEDULE = "schedule"
    CACHED = "cached_schedule"
    UNAVAILABLE = "unavailable"


class Identity(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")
    provider_id: str
    stop_id: str
    route_id: str
    trip_id: str | None = None
    number: str = ""
    destination: str = ""
    path_id: str = ""
    fetched_at: AwareDatetime
    source_updated_at: AwareDatetime | None = None


class Observation(Identity):
    scheduled_arrival_at: AwareDatetime | None = None
    estimated_arrival_at: AwareDatetime | None = None
    # Date of HTTP response is a freshness bound, not a sensor timestamp.
    response_at: AwareDatetime | None = None
    valid_until: AwareDatetime | None = None
    service_date: str | None = None
    cached: bool = False
    cancelled: bool = False


class Arrival(Identity):
    valid_until: AwareDatetime | None = None
    scheduled_arrival_at: AwareDatetime | None
    estimated_arrival_at: AwareDatetime | None
    effective_arrival_at: AwareDatetime | None
    source_type: Source
    is_stale: bool
    cancelled: bool = False


type Key = tuple[str, str, str | None]


def key(row: Observation) -> Key:
    return row.stop_id, row.route_id, row.trip_id


def fresh(row: Observation, now: datetime, thresholds: Mapping[str, int]) -> bool:
    limit = thresholds.get(row.provider_id, 0)
    return limit > 0 and all(
        -5 <= (now - timestamp).total_seconds() <= limit
        for timestamp in (row.fetched_at, row.response_at, row.source_updated_at)
        if timestamp is not None
    )


def resolve(
    rows: Iterable[Observation], now: datetime, thresholds: Mapping[str, int]
) -> list[Arrival]:
    """Resolve each service instance separately, including partial responses."""
    groups: dict[Key, list[Observation]] = defaultdict(list)
    for row in rows:
        groups[key(row)].append(row)
    result: list[Arrival] = []
    for group in groups.values():
        group.sort(key=lambda r: r.fetched_at, reverse=True)
        cancel = next(
            (r for r in group if r.cancelled and (r.valid_until is None or now < r.valid_until)),
            None,
        )
        live = next(
            (
                r
                for r in group
                if r.estimated_arrival_at is not None and not r.cached and fresh(r, now, thresholds)
            ),
            None,
        )
        if live and live.estimated_arrival_at and live.estimated_arrival_at < now and not cancel:
            continue
        stale = not live and any(r.estimated_arrival_at is not None for r in group)
        plans = [
            r
            for r in group
            if r.scheduled_arrival_at is not None
            and (r.valid_until is None or now < r.valid_until)
            and (not r.cached or r.valid_until is not None)
        ]
        plan = min(plans, key=lambda r: r.cached, default=None)
        if not (live or cancel) and plan and plan.scheduled_arrival_at:
            if plan.scheduled_arrival_at < now:
                continue
        if not (plan or cancel or live) and all(
            r.scheduled_arrival_at is not None and r.scheduled_arrival_at < now for r in group
        ):
            continue
        if not plan and not live and any(r.scheduled_arrival_at for r in group):
            stale = True
        chosen = cancel or live or plan or group[0]
        if cancel and not cancel.number:
            description = next((r for r in group if r.number), None)
            if description:
                chosen = cancel.model_copy(
                    update={
                        "number": description.number,
                        "destination": description.destination,
                        "path_id": description.path_id,
                    }
                )
        source = Source.UNAVAILABLE
        if not cancel:
            if live:
                source = Source.REALTIME
            elif plan:
                source = Source.CACHED if plan.cached else Source.SCHEDULE
        eta = live.estimated_arrival_at if live and not cancel else None
        scheduled = plan.scheduled_arrival_at if plan and not cancel else None
        result.append(
            Arrival(
                **{name: getattr(chosen, name) for name in Identity.model_fields},
                valid_until=min(
                    t
                    for t in (live.fetched_at, live.response_at, live.source_updated_at)
                    if t is not None
                )
                + timedelta(seconds=thresholds[live.provider_id])
                if live and not cancel
                else chosen.valid_until,
                scheduled_arrival_at=scheduled,
                estimated_arrival_at=eta,
                effective_arrival_at=eta or scheduled,
                source_type=source,
                is_stale=stale and not cancel,
                cancelled=bool(cancel),
            )
        )
    # A missing route is a placeholder, not a second trip beside the recovered ones.
    covered = {(a.stop_id, a.route_id) for a in result if a.trip_id is not None}
    return sorted(
        (a for a in result if a.trip_id is not None or (a.stop_id, a.route_id) not in covered),
        key=lambda a: (a.effective_arrival_at is None, a.effective_arrival_at or now, a.number),
    )
