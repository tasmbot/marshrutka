"""FastAPI desktop profile. No remote adapters, credentials, downloaded trips or private seed."""

import asyncio
import json
import os
import secrets
import socket
import sqlite3
import sys
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Annotated, Any

import uvicorn
from fastapi import FastAPI, Query, Request, Response
from pydantic import AwareDatetime, BaseModel, Field
from starlette.middleware.trustedhost import TrustedHostMiddleware

from marshrutka.core import Observation, resolve
from marshrutka.providers import normalize


class Plan(BaseModel):
    route: str
    times: list[AwareDatetime] = Field(max_length=500)
    entered: AwareDatetime


class Panel(BaseModel):
    platform_id: str
    lines: dict[str, str] = Field(max_length=32)
    variants: dict[str, str] = Field(max_length=32)
    local_plan: Plan | None = None
    destination_stop_id: str | None = None
    walk_minutes: int = Field(ge=0, le=180)


class Board(BaseModel):
    platforms: list[Panel] = Field(min_length=1, max_length=8)
    limit: int = Field(ge=1, le=100)


def canonical(term: str) -> str:
    value = "".join(term.casefold().replace("ё", "е").replace("№", "").split())
    if value.endswith("k") and value[-2:-1].isdigit():
        return value[:-1] + "к"
    return value


class Index:
    """Only public OSM records live in SQLite. No files written or board history."""

    def __init__(self, path: Path):
        source = json.loads(path.read_bytes())
        self.nodes = source["nodes"]
        self.routes = {r["id"]: r for r in source["routes"]}
        self.db = sqlite3.connect(":memory:")
        self.db.execute("CREATE TABLE places(id TEXT PRIMARY KEY, label TEXT, needle TEXT)")
        self.db.executemany(
            "INSERT INTO places VALUES(?,?,?)",
            [(key, p["name"], normalize(p["name"])) for key, p in self.nodes.items()],
        )
        self.db.execute("CREATE TABLE lines(id TEXT PRIMARY KEY, code TEXT, endpoints TEXT)")
        self.db.executemany(
            "INSERT INTO lines VALUES(?,?,?)",
            [
                (k, canonical(r["number"]), canonical(r["from"] + r["to"]))
                for k, r in self.routes.items()
            ],
        )
        self.db.execute("CREATE INDEX route_number ON lines(code)")
        self.db.execute("PRAGMA query_only=ON")

    def calls(self, side: Panel, now: datetime) -> list[dict[str, Any]]:
        plan = side.local_plan
        if not plan or set(side.variants) != {plan.route} or plan.route not in side.lines:
            return []
        r = self.routes.get(plan.route)
        if not r or r["number"] != side.lines[plan.route]:
            return []
        key = side.platform_id
        after = []
        for i, point in enumerate(r["points"]):
            if point["id"] == key and point["board"]:
                after = r["points"][i + 1 :]
                break
        if not after or (
            side.destination_stop_id
            and not any(x["exit"] and x["id"] == side.destination_stop_id for x in after)
        ):
            return []
        observations = [
            Observation(
                provider_id="personal",
                stop_id=key,
                route_id=plan.route,
                trip_id=stamp.isoformat(),
                number=r["number"],
                destination=r["to"],
                path_id=plan.route,
                scheduled_arrival_at=stamp,
                valid_until=stamp,
                fetched_at=plan.entered,
                cached=True,
            )
            for stamp in plan.times
        ]
        rows = []
        for call in resolve(observations, now, {}):
            at = call.effective_arrival_at
            if at is None or at <= now:
                continue
            leave = at - timedelta(minutes=side.walk_minutes)
            if leave < now:
                continue
            rows.append(
                dict(
                    **call.model_dump(),
                    stop_name=self.nodes[key]["name"],
                    platform_id=key,
                    variant_id=plan.route,
                    direction_id=plan.route,
                    direction=r["to"],
                    next_stop=self.nodes[after[0]["id"]]["name"],
                    transport_type=r["mode"],
                    leave_at=leave,
                    origin="plan",
                    status="available",
                )
            )
        return rows


def create_app(index: Index, token: str) -> FastAPI:
    app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
    app.add_middleware(TrustedHostMiddleware, allowed_hosts=["127.0.0.1"])

    @app.middleware("http")
    async def authorize(request: Request, call_next: Any) -> Response:
        auth = request.headers.get("authorization", "").encode()
        if "origin" in request.headers or not secrets.compare_digest(
            auth, f"Bearer {token}".encode()
        ):
            return Response(status_code=403)
        if request.method == "POST":
            size = request.headers.get("content-length", "")
            if not size.isdecimal() or len(size) > 7 or int(size) > 500_000:
                return Response(status_code=413)
        response: Response = await call_next(request)
        response.headers["Cache-Control"] = "no-store"
        return response

    @app.get("/health")
    async def health() -> dict[str, str]:
        return {"status": "ok"}

    @app.get("/ready")
    async def ready() -> dict[str, str]:
        index.db.execute("SELECT id FROM lines LIMIT 1").fetchone()
        return {"status": "ready"}

    @app.get("/api/v1/providers")
    async def providers() -> list[dict[str, Any]]:
        return [
            dict(provider_id="OpenStreetMap", state="ok", capabilities=["routes", "stops"]),
            dict(provider_id="personal", state="configured", capabilities=["local_schedule"]),
        ]

    @app.get("/api/v1/stops/search")
    async def stops(q: Annotated[str, Query(min_length=1, max_length=150)]) -> dict[str, Any]:
        needle = normalize(q) or q.strip().casefold()
        rows = index.db.execute(
            "SELECT id, label FROM places WHERE instr(needle, ?) OR instr(label, ?) "
            "ORDER BY length(label), label, id LIMIT 100",
            (needle, q),
        )
        return dict(
            items=[dict(stop_id=k, name=name, reviewed=False) for k, name in rows],
            coverage="partial",
            issues=["catalog_only"],
        )

    @app.get("/api/v1/routes/search")
    async def lines(q: Annotated[str, Query(min_length=1, max_length=150)]) -> dict[str, Any]:
        needle = canonical(q)
        if not needle:
            return dict(items=[], coverage="partial", issues=["catalog_only"])
        clause = "code=?" if any(c.isdigit() for c in needle) else "code=?1 OR instr(endpoints, ?1)"
        rows = index.db.execute("SELECT id FROM lines WHERE " + clause + " LIMIT 100", (needle,))
        items = []
        for (key,) in rows:
            r = index.routes[key]
            items.append(
                dict(
                    route_id=key,
                    number=r["number"],
                    name=r["from"] + " → " + r["to"],
                    transport_type=r["mode"],
                    carrier=r["operatorName"],
                )
            )
        return dict(items=items, coverage="partial", issues=["catalog_only"])

    @app.post("/api/v1/boards/arrivals")
    async def combined(body: Board) -> dict[str, Any]:
        now = datetime.now(UTC)
        rows = []
        reports = []
        for side in body.platforms:
            calls = index.calls(side, now)
            rows.extend(calls)
            status = (
                "available" if calls else "plan_finished" if side.local_plan else "catalog_only"
            )
            reports.append(
                dict(platform_id=side.platform_id, status=status, issues=["osm_metadata"])
            )
        rows.sort(key=lambda r: r["effective_arrival_at"])
        return dict(
            as_of=now,
            partial=any(r["status"] != "available" for r in reports),
            platforms=reports,
            arrivals=rows[: body.limit],
        )

    return app


async def run(catalog: Path) -> None:
    # Parent must explicitly initialize the process via an inherited pipe. EOF = quit.
    if not os.isatty(0) and sys.stdin.buffer.readline(32) == b"Marshrutka/1\n":
        index = Index(catalog)
        token = secrets.token_urlsafe(32)
        server = uvicorn.Server(
            uvicorn.Config(
                create_app(index, token),
                host="127.0.0.1",
                port=0,
                loop="asyncio",
                http="h11",
                ws="none",
                proxy_headers=False,
                access_log=False,
                log_level="error",
                timeout_keep_alive=2,
                timeout_graceful_shutdown=1,
                limit_concurrency=20,
                server_header=False,
            )
        )
        loop = asyncio.get_running_loop()

        def stop() -> None:
            loop.remove_reader(0)
            server.should_exit = True

        loop.add_reader(0, stop)
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
            listener.bind(("127.0.0.1", 0))
            listener.setblocking(False)
            port = listener.getsockname()[1]
            task = asyncio.create_task(server.serve(sockets=[listener]))
            while not server.started and not task.done():  # noqa: ASYNC110 - uvicorn startup
                await asyncio.sleep(0.02)
            if server.started and not server.should_exit:
                print(json.dumps({"port": port, "token": token}), flush=True)
            await task
        index.db.close()


if __name__ == "__main__":
    asyncio.run(run(Path(sys.executable).resolve().parents[1] / "Resources" / "Moscow.json"))
