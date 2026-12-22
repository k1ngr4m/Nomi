import json
from typing import Any

import httpx
import pytest

from app.llm.router import LLMRouter, ProviderSpec, _supports_custom_temperature, format_llm_error


def _make_sse_response(chunks: list[str]) -> httpx.Response:
    lines = [
        f"data: {json.dumps({'choices': [{'delta': {'content': text}}]})}\n\n"
        for text in chunks
    ]
    lines.append("data: [DONE]\n\n")
    return httpx.Response(
        200,
        headers={"Content-Type": "text/event-stream"},
        content="".join(lines).encode("utf-8"),
    )


def test_supports_custom_temperature_classification() -> None:
    assert not _supports_custom_temperature("gpt-5")
    assert not _supports_custom_temperature("gpt-5.6-luna")
    assert not _supports_custom_temperature("openai/gpt-5-mini")
    assert not _supports_custom_temperature("gpt-6")
    assert not _supports_custom_temperature("gpt-6-astra")
    assert not _supports_custom_temperature("openai/gpt-6.1")
    assert not _supports_custom_temperature("o1-mini")
    assert not _supports_custom_temperature("o3")
    assert not _supports_custom_temperature("o4-mini")

    assert _supports_custom_temperature("gpt-4o")
    assert _supports_custom_temperature("gpt-4.1-mini")
    assert _supports_custom_temperature("deepseek-chat")


@pytest.mark.asyncio
async def test_gpt5_omits_temperature_parameter(monkeypatch: pytest.MonkeyPatch) -> None:
    captured_payloads: list[dict[str, Any]] = []

    def handler(request: httpx.Request) -> httpx.Response:
        captured_payloads.append(json.loads(request.content.decode("utf-8")))
        return _make_sse_response(["Hello", "!"])

    transport = httpx.MockTransport(handler)
    real_async_client = httpx.AsyncClient
    monkeypatch.setattr(
        httpx,
        "AsyncClient",
        lambda *args, **kwargs: real_async_client(*args, transport=transport, **kwargs),
    )

    provider = ProviderSpec(
        provider_type="openai_compatible",
        base_url="https://api.openai.com/v1",
        api_key="sk-test",
        chat_model="gpt-5.6-luna",
    )
    router = LLMRouter()
    result = await router.complete_chat(
        provider, [{"role": "user", "content": "hi"}], temperature=0.6
    )

    assert result == "Hello!"
    assert len(captured_payloads) == 1
    assert "temperature" not in captured_payloads[0]


@pytest.mark.asyncio
async def test_unknown_model_retries_without_temperature_on_400(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    captured_payloads: list[dict[str, Any]] = []

    def handler(request: httpx.Request) -> httpx.Response:
        body = json.loads(request.content.decode("utf-8"))
        captured_payloads.append(body)
        if "temperature" in body:
            return httpx.Response(
                400,
                json={
                    "error": {
                        "message": "Unsupported value: 'temperature' does not support 0.6 with this model.",
                        "type": "invalid_request_error",
                        "param": "temperature",
                        "code": "unsupported_value",
                    }
                },
            )
        return _make_sse_response(["Recovered"])

    transport = httpx.MockTransport(handler)
    real_async_client = httpx.AsyncClient
    monkeypatch.setattr(
        httpx,
        "AsyncClient",
        lambda *args, **kwargs: real_async_client(*args, transport=transport, **kwargs),
    )

    provider = ProviderSpec(
        provider_type="openai_compatible",
        base_url="https://api.openai.com/v1",
        api_key="sk-test",
        chat_model="custom-reasoning-model",
    )
    router = LLMRouter()
    result = await router.complete_chat(
        provider, [{"role": "user", "content": "hi"}], temperature=0.6
    )

    assert result == "Recovered"
    assert len(captured_payloads) == 2
    assert captured_payloads[0]["temperature"] == 0.6
    assert "temperature" not in captured_payloads[1]


@pytest.mark.asyncio
async def test_stream_error_includes_upstream_detail(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            400,
            json={
                "error": {
                    "message": "Invalid model name specified",
                    "type": "invalid_request_error",
                }
            },
        )

    transport = httpx.MockTransport(handler)
    real_async_client = httpx.AsyncClient
    monkeypatch.setattr(
        httpx,
        "AsyncClient",
        lambda *args, **kwargs: real_async_client(*args, transport=transport, **kwargs),
    )

    provider = ProviderSpec(
        provider_type="openai_compatible",
        base_url="https://api.openai.com/v1",
        api_key="sk-test",
        chat_model="gpt-4o",
    )
    router = LLMRouter()
    with pytest.raises(httpx.HTTPStatusError) as exc_info:
        await router.complete_chat(
            provider, [{"role": "user", "content": "hi"}], temperature=0.6
        )

    assert "HTTP 400" in str(exc_info.value)
    assert "Invalid model name specified" in str(exc_info.value)


@pytest.mark.asyncio
async def test_transient_connect_error_retries_once_and_recovers(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    attempts = 0

    def handler(request: httpx.Request) -> httpx.Response:
        nonlocal attempts
        attempts += 1
        if attempts == 1:
            raise httpx.ConnectError("")
        return _make_sse_response(["连接恢复"])

    transport = httpx.MockTransport(handler)
    real_async_client = httpx.AsyncClient
    monkeypatch.setattr(
        httpx,
        "AsyncClient",
        lambda *args, **kwargs: real_async_client(*args, transport=transport, **kwargs),
    )

    provider = ProviderSpec(
        provider_type="openai_compatible",
        base_url="https://api.openai.com/v1",
        api_key="sk-test",
        chat_model="gpt-6-astra",
    )
    router = LLMRouter()
    result = await router.complete_chat(
        provider, [{"role": "user", "content": "hi"}], temperature=0.6
    )

    assert result == "连接恢复"
    assert attempts == 2


def test_format_llm_error_handles_empty_exception_messages() -> None:
    msg = format_llm_error(httpx.ConnectError(""))
    assert "ConnectError" in msg
    assert "TLS" in msg

    timeout_msg = format_llm_error(httpx.ReadTimeout(""))
    assert "ReadTimeout" in timeout_msg
    assert "超时" in timeout_msg

    proto_msg = format_llm_error(httpx.RemoteProtocolError(""))
    assert "RemoteProtocolError" in proto_msg

    plain_msg = format_llm_error(RuntimeError(""))
    assert "RuntimeError" in plain_msg

    detailed_msg = format_llm_error(RuntimeError("rate limit exceeded"))
    assert detailed_msg == "rate limit exceeded"
