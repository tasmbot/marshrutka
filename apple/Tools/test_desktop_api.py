"""Public desktop build: no dependencies on user data or network providers."""

import asyncio
import json
from datetime import UTC, datetime, timedelta
from pathlib import Path

import httpx

from apple.Tools.desktop_api import Index, create_app


def test_private_loopback(tmp_path: Path) -> None:
    fixture = {
        "nodes": {"a": {"name": "Улица Примерная"}, "b": {"name": "Вокзал"}},
        "routes": [
            {
                "id": "test",
                "number": "7к",
                "from": "Примерная",
                "to": "Вокзал",
                "operatorName": "Test",
                "mode": "bus",
                "points": [
                    {"id": "a", "board": True, "exit": False},
                    {"id": "b", "board": False, "exit": True},
                ],
            }
        ],
    }
    file = tmp_path / "test.json"
    file.write_text(json.dumps(fixture))
    asyncio.run(verify(file))


async def verify(file: Path) -> None:
    index = Index(file)
    client = httpx.AsyncClient(
        transport=httpx.ASGITransport(app=create_app(index, "test-only")),
        base_url="http://127.0.0.1",
    )
    assert (await client.get("/health")).status_code == 403
    client.headers["authorization"] = "Bearer test-only"
    assert (await client.get("/ready")).json() == {"status": "ready"}
    assert (
        await client.get("/ready", headers={"Origin": "https://example.invalid"})
    ).status_code == 403
    assert (await client.get("/ready", headers={"Host": "not-local.invalid"})).status_code == 400
    assert (await client.get("/docs")).status_code == 404
    assert (await client.get("/api/v1/routes/search", params={"q": "№ 7K"})).json()["items"][0][
        "number"
    ] == "7к"
    assert (await client.get("/api/v1/stops/search", params={"q": "ул. Примерная"})).json()["items"]
    now = datetime.now(UTC)
    side = {
        "platform_id": "a",
        "walk_minutes": 5,
        "lines": {"test": "7к"},
        "variants": {"test": "Вокзал"},
    }

    async def rows() -> list[dict[str, str]]:
        result = await client.post(
            "/api/v1/boards/arrivals", json={"platforms": [side], "limit": 4}
        )
        assert result.status_code == 200
        return list(result.json()["arrivals"])

    assert not await rows()
    side["local_plan"] = {
        "route": "test",
        "entered": now.isoformat(),
        "times": [(now + timedelta(minutes=m)).isoformat() for m in (-1, 2, 20, 20)],
    }
    result = await rows()
    assert len(result) == 1
    assert result[0]["provider_id"] == "personal" and result[0]["origin"] == "plan"
    assert result[0]["source_type"] == "cached_schedule"
    side["destination_stop_id"] = "a"
    assert not await rows()
    side["destination_stop_id"] = "b"
    assert await rows()
    side["platform_id"] = "b"
    assert not await rows()
    await client.aclose()
    index.db.close()
