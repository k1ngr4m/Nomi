from collections.abc import AsyncGenerator
from datetime import datetime, timedelta
import json
from typing import Any

import pytest
from httpx import AsyncClient

from app.llm.router import ProviderSpec, llm_router
from app.services import weather_service


def _make_mock_qw_fetcher(
    calls: list[str],
    fail_v1: bool = False,
    historical_error_status: int | None = None,
):
    async def fake_qw_fetch(
        config: weather_service.QWeatherStoredConfig,
        path_with_query: str,
        timeout: float = 10.0,
    ) -> dict[str, Any]:
        calls.append(path_with_query)
        if path_with_query.startswith("/geo/v2/city/lookup"):
            if "116.41" in path_with_query or "北京" in path_with_query or "%E5%8C%97%E4%BA%AC" in path_with_query:
                return {
                    "code": "200",
                    "location": [
                        {
                            "name": "北京",
                            "id": "101010100",
                            "lat": "39.90499",
                            "lon": "116.40529",
                            "adm2": "北京",
                            "adm1": "北京市",
                            "country": "中国",
                            "tz": "Asia/Shanghai",
                        }
                    ],
                }
            return {
                "code": "200",
                "location": [
                    {
                        "name": "上海",
                        "id": "101020100",
                        "lat": "31.23171",
                        "lon": "121.47264",
                        "adm2": "上海",
                        "adm1": "上海市",
                        "country": "中国",
                        "tz": "Asia/Shanghai",
                    }
                ],
            }

        if path_with_query.startswith("/weather/v1/current/"):
            if fail_v1:
                raise weather_service.QWeatherError("v1 unavailable", 404, "404")
            return {
                "validTime": "2026-12-22T14:00+08:00",
                "condition": {"text": "多云", "code": "101"},
                "temperature": {"value": 12.5},
                "feelsLike": {"value": 10.2},
                "humidity": 0.62,
                "wind": {
                    "direction": {"degree": 45, "compass": "ne"},
                    "speed": {"value": 14, "unit": "km/h"},
                    "scale": 3,
                },
                "precipitation": {"amount": {"value": 0.0}},
                "pressure": {"value": 1020},
                "visibility": {"value": 15000, "unit": "m"},
                "uvIndex": 3,
            }

        if path_with_query.startswith("/v7/weather/now"):
            return {
                "code": "200",
                "now": {
                    "obsTime": "2026-12-22T14:00+08:00",
                    "temp": "11",
                    "feelsLike": "9",
                    "text": "小雨",
                    "icon": "305",
                    "wind360": "90",
                    "windDir": "东风",
                    "windScale": "3",
                    "windSpeed": "12",
                    "humidity": "78",
                    "precip": "0.8",
                    "pressure": "1016",
                    "vis": "10",
                },
            }

        if path_with_query.startswith("/weather/v1/hourly/"):
            return {
                "hours": [
                    {
                        "forecastTime": "2026-12-22T15:00+08:00",
                        "condition": {"text": "小雨", "code": "305"},
                        "temperature": {"value": 11.8},
                        "humidity": 0.72,
                        "wind": {"direction": {"compass": "e"}, "scale": 3},
                        "precipitation": {"amount": {"value": 0.5}, "probability": 0.7},
                    }
                ]
            }

        if path_with_query.startswith("/weather/v1/daily/"):
            return {
                "days": [
                    {
                        "forecastStartTime": "2026-12-22T00:00+08:00",
                        "temperatureMax": {"value": 14.0},
                        "temperatureMin": {"value": 6.0},
                        "uvIndexMax": 3,
                        "daytime": {
                            "condition": {"text": "多云转小雨", "code": "305"},
                            "wind": {"direction": {"compass": "ne"}, "scale": 3},
                            "precipitation": {"amount": {"value": 2.4}, "probability": 0.65},
                            "humidity": 0.68,
                        },
                        "nighttime": {"condition": {"text": "小雨", "code": "305"}},
                    }
                ]
            }

        if path_with_query.startswith("/v7/minutely/5m"):
            return {
                "code": "200",
                "updateTime": "2026-12-22T14:00+08:00",
                "summary": "未来两小时内预计 35 分钟后开始下小雨",
                "minutely": [
                    {"fxTime": "2026-12-22T14:35+08:00", "precip": "0.15", "type": "rain"}
                ],
            }

        if path_with_query.startswith("/weatheralert/v1/current/"):
            return {
                "metadata": {"zeroResult": False},
                "alerts": [
                    {
                        "id": "alert-1",
                        "headline": "上海市发布大风蓝色预警",
                        "description": "预计未来24小时将出现6-7级阵风。",
                    }
                ],
            }

        if path_with_query.startswith("/v7/indices/"):
            return {
                "code": "200",
                "daily": [
                    {
                        "date": "2026-12-22",
                        "type": "3",
                        "name": "穿衣指数",
                        "level": "3",
                        "category": "较冷",
                        "text": "建议着厚外套加毛衣等服装。",
                    }
                ],
            }

        if path_with_query.startswith("/airquality/v1/current/"):
            return {
                "indexes": [
                    {
                        "code": "cn-mee",
                        "name": "中国AQI",
                        "aqi": 48,
                        "aqiDisplay": "48",
                        "category": "优",
                        "health": {"advice": {"generalPopulation": "空气很好，适宜外出"}},
                    }
                ],
                "pollutants": [
                    {"code": "pm2p5", "name": "PM2.5", "concentration": {"value": 18, "unit": "μg/m³"}}
                ],
            }

        if path_with_query.startswith("/v7/astronomy/sun"):
            return {"code": "200", "sunrise": "2026-12-22T06:51+08:00", "sunset": "2026-12-22T16:58+08:00"}

        if path_with_query.startswith("/v7/astronomy/moon"):
            return {
                "code": "200",
                "moonrise": "2026-12-22T15:10+08:00",
                "moonset": "2026-12-23T05:22+08:00",
                "moonPhase": [{"name": "盈凸月"}],
            }

        if path_with_query.startswith("/v7/historical/weather"):
            if historical_error_status is not None:
                code = str(historical_error_status)
                raise weather_service.QWeatherError(
                    "historical unavailable", historical_error_status, code
                )
            return {
                "code": "200",
                "weatherDaily": {
                    "tempMax": "15",
                    "tempMin": "7",
                    "humidity": "60",
                    "precip": "0.0",
                },
                "weatherHourly": [],
            }

        return {"code": "200"}

    return fake_qw_fetch


@pytest.mark.asyncio
async def test_weather_config_crud_and_connection_test(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    weather_service.clear_qweather_cache()
    calls: list[str] = []
    monkeypatch.setattr(weather_service, "_qw_fetch_json", _make_mock_qw_fetcher(calls))

    # Default unconfigured state
    res0 = await client.get("/api/weather/config")
    assert res0.status_code == 200
    data0 = res0.json()
    assert data0["is_enabled"] is False
    assert data0["is_configured"] is False
    assert data0["auth_mode"] == "none"

    # Save config with API Host + API Key + default city
    res1 = await client.put(
        "/api/weather/config",
        json={
            "is_enabled": True,
            "api_host": "abc123.re.qweatherapi.com/",
            "api_key": "qw-secret-key-987654",
            "default_city": "上海",
        },
    )
    assert res1.status_code == 200
    data1 = res1.json()
    assert data1["is_enabled"] is True
    assert data1["api_host"] == "abc123.re.qweatherapi.com"
    assert data1["has_api_key"] is True
    assert data1["auth_mode"] == "api_key"
    assert data1["is_configured"] is True
    assert data1["default_city"] == "上海"
    assert "987654" not in data1["api_key_masked"]

    # Toggle off without overwriting existing key
    res2 = await client.put("/api/weather/config", json={"is_enabled": False, "api_key": ""})
    assert res2.status_code == 200
    assert res2.json()["is_enabled"] is False
    assert res2.json()["has_api_key"] is True

    # Test connection reusing stored credentials
    test_res = await client.post("/api/weather/test", json={})
    assert test_res.status_code == 200
    t_body = test_res.json()
    assert t_body["ok"] is True
    assert t_body["auth_mode"] == "api_key"
    assert "北京" in t_body["sample_city"]

    # JWT detection
    jwt_res = await client.put(
        "/api/weather/config",
        json={"api_key": "eyJhbGciOiJFZERTQSJ9.eyJzdWIiOiJ0ZXN0In0.sig1234567890"},
    )
    assert jwt_res.status_code == 200
    assert jwt_res.json()["auth_mode"] == "jwt"

    # Delete config resets everything
    del_res = await client.delete("/api/weather/config")
    assert del_res.status_code == 204
    after_del = await client.get("/api/weather/config")
    assert after_del.json()["is_configured"] is False
    assert after_del.json()["has_api_key"] is False


@pytest.mark.asyncio
async def test_stream_queries_weather_on_demand_and_skips_non_weather(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    weather_service.clear_qweather_cache()
    qw_calls: list[str] = []
    captured_prompts: list[str] = []

    monkeypatch.setattr(weather_service, "_qw_fetch_json", _make_mock_qw_fetcher(qw_calls))

    await client.post(
        "/api/settings/providers",
        json={
            "name": "MockLLM",
            "provider_type": "openai_compatible",
            "base_url": "https://mock.local/v1",
            "api_key": "sk-mock-key",
            "chat_model": "gpt-4o-mini",
            "is_default": True,
        },
    )
    await client.put(
        "/api/weather/config",
        json={
            "is_enabled": True,
            "api_host": "demo.re.qweatherapi.com",
            "api_key": "qw-key-123456789",
            "default_city": "上海",
        },
    )

    async def fake_stream_chat(
        self, provider: ProviderSpec | None, messages: list[dict], temperature: float = 0.6
    ) -> AsyncGenerator[str, None]:
        captured_prompts.append(str(messages[0]["content"]))
        yield "上海今天多云 12.5°C，建议带伞并穿厚外套。"

    async def fake_complete_chat(
        self, provider: ProviderSpec | None, messages: list[dict], temperature: float = 0.3
    ) -> str:
        prompt_text = str(messages[0]["content"])
        if "判断用户的最新消息是否需要查询真实天气数据" in prompt_text:
            return json.dumps(
                {
                    "needs_weather": True,
                    "locations": ["上海"],
                    "modules": ["now", "daily", "minutely", "alerts", "indices", "air_quality"],
                    "historical_dates": [],
                }
            )
        return "[]"

    monkeypatch.setattr(type(llm_router), "stream_chat", fake_stream_chat)
    monkeypatch.setattr(type(llm_router), "complete_chat", fake_complete_chat)

    # 1. Non-weather turn must NOT call QWeather at all
    res_plain = await client.post("/api/stream/send", json={"content": "帮我写一段项目周报总结"})
    assert res_plain.status_code == 200
    assert qw_calls == []
    assert "实时天气与气象数据" not in captured_prompts[-1]

    # 2. Weather turn fetches requested QWeather modules and injects into system prompt
    res_weather = await client.post(
        "/api/stream/send",
        json={"content": "上海今天天气怎么样，要带伞穿什么，空气好不好？"},
    )
    assert res_weather.status_code == 200
    assert len(qw_calls) > 0
    weather_sys_prompt = captured_prompts[-1]
    assert "实时天气与气象数据（和风天气）" in weather_sys_prompt
    assert "12.5°C" in weather_sys_prompt
    assert "大风蓝色预警" in weather_sys_prompt
    assert "35 分钟后开始下小雨" in weather_sys_prompt
    assert "穿衣指数" in weather_sys_prompt
    assert "中国AQI 48" in weather_sys_prompt

    # Verify assistant message recorded weather_queried metadata
    hist = await client.get("/api/stream/messages")
    assistant_msgs = [m for m in hist.json() if m["role"] == "assistant"]
    assert assistant_msgs[-1]["metadata"]["weather_queried"][0]["location"].endswith("上海")

    # 3. Disable weather toggle -> weather turn should NOT call QWeather
    qw_calls.clear()
    await client.put("/api/weather/config", json={"is_enabled": False})
    res_disabled = await client.post("/api/stream/send", json={"content": "明天北京下雨吗？"})
    assert res_disabled.status_code == 200
    assert qw_calls == []
    assert "实时天气与气象数据" not in captured_prompts[-1]


@pytest.mark.asyncio
async def test_briefing_integrates_weather_and_v7_fallback(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    weather_service.clear_qweather_cache()
    qw_calls: list[str] = []
    # Force v1 failure to verify automatic v7 fallback
    monkeypatch.setattr(
        weather_service, "_qw_fetch_json", _make_mock_qw_fetcher(qw_calls, fail_v1=True)
    )

    await client.put(
        "/api/weather/config",
        json={
            "is_enabled": True,
            "api_host": "demo.re.qweatherapi.com",
            "api_key": "qw-key-123456789",
            "default_city": "上海",
        },
    )

    gen = await client.post("/api/briefings/generate")
    assert gen.status_code == 200
    summary = gen.json()["summary_markdown"]
    assert "今日天气" in summary
    assert "小雨" in summary
    assert any(p.startswith("/v7/weather/now") for p in qw_calls)


@pytest.mark.asyncio
async def test_stream_injects_lightweight_weather_for_planning_turns(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    weather_service.clear_qweather_cache()
    qw_calls: list[str] = []
    captured_prompts: list[str] = []
    planner_called = False

    monkeypatch.setattr(weather_service, "_qw_fetch_json", _make_mock_qw_fetcher(qw_calls))

    await client.post(
        "/api/settings/providers",
        json={
            "name": "MockLLM",
            "provider_type": "openai_compatible",
            "base_url": "https://mock.local/v1",
            "api_key": "sk-mock-key",
            "chat_model": "gpt-4o-mini",
            "is_default": True,
        },
    )
    await client.put(
        "/api/weather/config",
        json={
            "is_enabled": True,
            "api_host": "demo.re.qweatherapi.com",
            "api_key": "qw-key-123456789",
            "default_city": "上海",
        },
    )

    async def fake_stream_chat(
        self, provider: ProviderSpec | None, messages: list[dict], temperature: float = 0.6
    ) -> AsyncGenerator[str, None]:
        captured_prompts.append(str(messages[0]["content"]))
        yield "结合当前多云 12.5°C 和未来降水预报，接下来两小时建议先吃饭再散步。"

    async def fake_complete_chat(
        self, provider: ProviderSpec | None, messages: list[dict], temperature: float = 0.3
    ) -> str:
        nonlocal planner_called
        prompt_text = str(messages[0]["content"])
        if "判断用户的最新消息是否需要查询真实天气数据" in prompt_text:
            planner_called = True
        return "[]"

    monkeypatch.setattr(type(llm_router), "stream_chat", fake_stream_chat)
    monkeypatch.setattr(type(llm_router), "complete_chat", fake_complete_chat)

    res = await client.post(
        "/api/stream/send",
        json={"content": "结合我现在的位置和今天的安排，帮我规划接下来两小时。"},
    )
    assert res.status_code == 200
    assert planner_called is False
    assert len(qw_calls) > 0
    sys_prompt = captured_prompts[-1]
    assert "实时天气与气象数据（和风天气）" in sys_prompt
    assert "12.5°C" in sys_prompt
    assert "35 分钟后开始下小雨" in sys_prompt
    assert "大风蓝色预警" in sys_prompt


@pytest.mark.asyncio
@pytest.mark.parametrize(
    "deprecated_host",
    [
        "api.qweather.com",
        "https://devapi.qweather.com/",
        "http://GEOAPI.QWEATHER.COM/v2",
    ],
)
async def test_weather_rejects_deprecated_public_hosts(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
    deprecated_host: str,
) -> None:
    weather_service.clear_qweather_cache()
    calls: list[str] = []
    monkeypatch.setattr(weather_service, "_qw_fetch_json", _make_mock_qw_fetcher(calls))

    test_res = await client.post(
        "/api/weather/test",
        json={"api_host": deprecated_host, "api_key": "qw-key-123456"},
    )
    assert test_res.status_code == 200
    t_body = test_res.json()
    assert t_body["ok"] is False
    assert "2027 年 3 月 31 日停服" in t_body["message"]
    assert "专属 API Host" in t_body["message"]
    assert calls == []

    put_res = await client.put(
        "/api/weather/config",
        json={
            "is_enabled": True,
            "api_host": deprecated_host,
            "api_key": "qw-key-123456",
        },
    )
    assert put_res.status_code == 400
    assert "2027 年 3 月 31 日停服" in put_res.json()["detail"]


@pytest.mark.asyncio
@pytest.mark.parametrize("error_status", [403, 404])
async def test_stream_historical_weather_403_404_graceful_notice(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
    error_status: int,
) -> None:
    weather_service.clear_qweather_cache()
    qw_calls: list[str] = []
    captured_prompts: list[str] = []

    monkeypatch.setattr(
        weather_service,
        "_qw_fetch_json",
        _make_mock_qw_fetcher(qw_calls, historical_error_status=error_status),
    )

    await client.post(
        "/api/settings/providers",
        json={
            "name": "MockLLM",
            "provider_type": "openai_compatible",
            "base_url": "https://mock.local/v1",
            "api_key": "sk-mock-key",
            "chat_model": "gpt-4o-mini",
            "is_default": True,
        },
    )
    await client.put(
        "/api/weather/config",
        json={
            "is_enabled": True,
            "api_host": "demo.re.qweatherapi.com",
            "api_key": "qw-key-123456789",
            "default_city": "上海",
        },
    )

    async def fake_stream_chat(
        self, provider: ProviderSpec | None, messages: list[dict], temperature: float = 0.6
    ) -> AsyncGenerator[str, None]:
        captured_prompts.append(str(messages[0]["content"]))
        yield "上海昨天的历史天气暂不可用，因为和风已停止向新用户开放时光机 v7 接口。"

    async def fake_complete_chat(
        self, provider: ProviderSpec | None, messages: list[dict], temperature: float = 0.3
    ) -> str:
        prompt_text = str(messages[0]["content"])
        if "判断用户的最新消息是否需要查询真实天气数据" in prompt_text:
            return json.dumps(
                {
                    "needs_weather": True,
                    "locations": ["上海"],
                    "modules": ["now", "historical"],
                    "historical_dates": [(datetime.now() - timedelta(days=1)).strftime("%Y%m%d")],
                }
            )
        return "[]"

    monkeypatch.setattr(type(llm_router), "stream_chat", fake_stream_chat)
    monkeypatch.setattr(type(llm_router), "complete_chat", fake_complete_chat)

    res = await client.post(
        "/api/stream/send",
        json={"content": "上海昨天天气怎么样？"},
    )
    assert res.status_code == 200
    assert any(p.startswith("/v7/historical/weather") for p in qw_calls)
    sys_prompt = captured_prompts[-1]
    assert "12.5°C" in sys_prompt
    assert "停止向新用户开放时光机 v7 接口" in sys_prompt
    assert "2027 年 6 月 30 日停服" in sys_prompt
