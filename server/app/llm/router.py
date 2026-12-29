from __future__ import annotations

import asyncio
import json
import logging
import re
from collections.abc import AsyncGenerator
from dataclasses import dataclass
from typing import Any

import httpx

logger = logging.getLogger(__name__)

_FIXED_TEMPERATURE_MODEL_RE = re.compile(r"^(gpt-5|gpt-6|o1|o3|o4)($|[-.])")
_TRANSIENT_CONNECT_ERRORS = (
    httpx.ConnectError,
    httpx.ConnectTimeout,
    httpx.ProxyError,
    httpx.RemoteProtocolError,
)


def format_llm_error(exc: Exception) -> str:
    """Return a clear, non-empty error summary even when httpx exceptions have empty str(exc)."""
    exc_name = type(exc).__name__
    detail = str(exc).strip()
    if isinstance(exc, (httpx.ConnectError, httpx.ProxyError)):
        if detail:
            return f"连接模型服务失败（{exc_name}: {detail}），请稍后重试"
        return f"连接模型服务失败（{exc_name}，网络或代理 TLS 握手中断），请稍后重试"
    if isinstance(exc, httpx.TimeoutException):
        if detail:
            return f"请求模型服务超时（{exc_name}: {detail}），请稍后重试"
        return f"请求模型服务超时（{exc_name}），请稍后重试"
    if isinstance(exc, httpx.RemoteProtocolError):
        if detail:
            return f"模型服务连接异常中断（{exc_name}: {detail}），请稍后重试"
        return f"模型服务连接异常中断（{exc_name}），请稍后重试"
    if detail:
        return detail
    return f"{exc_name}（未知错误，请稍后重试）"


def _supports_custom_temperature(model: str) -> bool:
    normalized = model.strip().lower().rsplit("/", 1)[-1]
    return not bool(_FIXED_TEMPERATURE_MODEL_RE.match(normalized))


def _extract_error_detail(raw_body: bytes) -> str:
    text = raw_body.decode("utf-8", errors="replace").strip()
    if not text:
        return ""
    try:
        parsed = json.loads(text)
    except json.JSONDecodeError:
        return text[:500]

    if isinstance(parsed, dict):
        err = parsed.get("error")
        if isinstance(err, dict):
            msg = err.get("message")
            if isinstance(msg, str) and msg.strip():
                return msg.strip()
        elif isinstance(err, str) and err.strip():
            return err.strip()
        for key in ("message", "detail"):
            val = parsed.get(key)
            if isinstance(val, str) and val.strip():
                return val.strip()
    return text[:500]


def _is_unsupported_temperature_error(status_code: int, raw_body: bytes) -> bool:
    if status_code != 400:
        return False
    text = raw_body.decode("utf-8", errors="replace")
    try:
        parsed = json.loads(text)
    except json.JSONDecodeError:
        parsed = None

    if isinstance(parsed, dict) and isinstance(parsed.get("error"), dict):
        err = parsed["error"]
        if err.get("param") == "temperature":
            return True
        msg = str(err.get("message", "")).lower()
        if "temperature" in msg and ("unsupported" in msg or "not support" in msg or "default" in msg):
            return True

    lowered = text.lower()
    return "temperature" in lowered and ("unsupported" in lowered or "not support" in lowered)


from app.services.http_client import get_http_client, redact_secrets


def _build_http_status_error(resp: httpx.Response, raw_body: bytes) -> httpx.HTTPStatusError:
    detail = redact_secrets(_extract_error_detail(raw_body))
    safe_url = redact_secrets(str(resp.request.url))
    if detail:
        message = f"HTTP {resp.status_code} ({safe_url}): {detail}"
    else:
        message = f"HTTP {resp.status_code} ({safe_url})"
    return httpx.HTTPStatusError(message, request=resp.request, response=resp)


@dataclass
class ProviderSpec:
    provider_type: str  # openai_compatible, anthropic, gemini
    base_url: str
    api_key: str
    chat_model: str
    embedding_model: str = ""


class LLMRouter:
    """Unified async router supporting OpenAI-compatible, Anthropic, and Gemini APIs."""

    def __init__(self, timeout: float = 90.0) -> None:
        self.timeout = timeout

    async def stream_chat(
        self,
        provider: ProviderSpec | None,
        messages: list[dict[str, Any]],
        temperature: float = 0.6,
    ) -> AsyncGenerator[str, None]:
        if provider is None or not provider.api_key.strip():
            yield (
                "我还没有配置可用的大模型 API Key。请打开「设置」→「模型供应商」，"
                "填入 OpenAI、DeepSeek、Claude 或 Gemini 的 API Key 后，我就能为你提供完整的流式对话与主动记忆服务了。"
            )
            return

        for attempt in range(2):
            yielded_any = False
            try:
                if provider.provider_type == "anthropic":
                    stream = self._stream_anthropic(provider, messages, temperature)
                elif provider.provider_type == "gemini":
                    stream = self._stream_gemini(provider, messages, temperature)
                else:
                    stream = self._stream_openai_compatible(provider, messages, temperature)

                async for chunk in stream:
                    yielded_any = True
                    yield chunk
                return
            except _TRANSIENT_CONNECT_ERRORS as exc:
                if attempt == 0 and not yielded_any:
                    logger.warning(
                        "Transient LLM connection error (%s: %s) for %s; retrying once",
                        type(exc).__name__,
                        str(exc) or "empty",
                        provider.chat_model,
                    )
                    await asyncio.sleep(0.4)
                    continue
                raise

    async def complete_chat(
        self,
        provider: ProviderSpec | None,
        messages: list[dict[str, Any]],
        temperature: float = 0.3,
    ) -> str:
        chunks: list[str] = []
        async for token in self.stream_chat(provider, messages, temperature=temperature):
            chunks.append(token)
        return "".join(chunks)

    async def embed_text(
        self,
        provider: ProviderSpec | None,
        text: str,
    ) -> list[float] | None:
        if (
            provider is None
            or not provider.api_key.strip()
            or not provider.embedding_model.strip()
            or provider.provider_type != "openai_compatible"
        ):
            return None

        url = f"{provider.base_url.rstrip('/')}/embeddings"
        headers = {
            "Authorization": f"Bearer {provider.api_key}",
            "Content-Type": "application/json",
        }
        payload = {
            "model": provider.embedding_model,
            "input": text[:4000],
        }
        try:
            resp = await get_http_client().post(url, headers=headers, json=payload, timeout=30.0)
            resp.raise_for_status()
            data = resp.json()
            return data["data"][0]["embedding"]
        except Exception as exc:
            logger.warning("Embedding request failed, falling back to FTS5: %s", redact_secrets(str(exc)))
            return None

    async def list_models(self, provider: ProviderSpec) -> list[str]:
        """Fetch live model IDs from the provider's models endpoint."""
        if not provider.api_key.strip():
            return []

        client = get_http_client()
        if provider.provider_type == "anthropic":
            base = provider.base_url.rstrip("/") or "https://api.anthropic.com"
            url = f"{base}/v1/models" if not base.endswith("/v1") else f"{base}/models"
            resp = await client.get(
                url,
                headers={
                    "x-api-key": provider.api_key,
                    "anthropic-version": "2023-06-01",
                },
                timeout=20.0,
            )
            resp.raise_for_status()
            data = resp.json()
            return sorted(
                {str(item["id"]) for item in data.get("data", []) if isinstance(item, dict) and item.get("id")}
            )

        if provider.provider_type == "gemini":
            base = provider.base_url.rstrip("/") or "https://generativelanguage.googleapis.com/v1beta"
            url = f"{base}/models"
            resp = await client.get(
                url,
                headers={"x-goog-api-key": provider.api_key},
                timeout=20.0,
            )
            resp.raise_for_status()
            data = resp.json()
            models: list[str] = []
            for item in data.get("models", []):
                name = str(item.get("name", ""))
                methods = item.get("supportedGenerationMethods", [])
                if "generateContent" in methods and name:
                    models.append(name.removeprefix("models/"))
            return sorted(set(models))

        # openai_compatible
        base = provider.base_url.rstrip("/") or "https://api.openai.com/v1"
        url = f"{base}/models"
        resp = await client.get(
            url,
            headers={"Authorization": f"Bearer {provider.api_key}"},
            timeout=20.0,
        )
        resp.raise_for_status()
        data = resp.json()
        return sorted(
            {str(item["id"]) for item in data.get("data", []) if isinstance(item, dict) and item.get("id")}
        )

    @staticmethod
    def _format_openai_messages(messages: list[dict[str, Any]]) -> list[dict[str, Any]]:
        formatted: list[dict[str, Any]] = []
        for msg in messages:
            content = msg.get("content")
            if isinstance(content, list):
                parts: list[dict[str, Any]] = []
                for item in content:
                    if not isinstance(item, dict):
                        continue
                    kind = item.get("type")
                    if kind == "text":
                        parts.append({"type": "text", "text": str(item.get("text", ""))})
                    elif kind == "image" and item.get("data_base64"):
                        mime = item.get("mime_type") or "image/jpeg"
                        parts.append(
                            {
                                "type": "image_url",
                                "image_url": {"url": f"data:{mime};base64,{item['data_base64']}"},
                            }
                        )
                formatted.append({"role": msg["role"], "content": parts})
            else:
                formatted.append({"role": msg["role"], "content": content})
        return formatted

    async def _stream_openai_compatible(
        self,
        provider: ProviderSpec,
        messages: list[dict[str, Any]],
        temperature: float,
    ) -> AsyncGenerator[str, None]:
        url = f"{provider.base_url.rstrip('/')}/chat/completions"
        headers = {
            "Authorization": f"Bearer {provider.api_key}",
            "Content-Type": "application/json",
        }
        payload: dict[str, Any] = {
            "model": provider.chat_model,
            "messages": self._format_openai_messages(messages),
            "stream": True,
        }
        if _supports_custom_temperature(provider.chat_model):
            payload["temperature"] = temperature

        client = get_http_client()
        for attempt in range(2):
            async with client.stream(
                "POST", url, headers=headers, json=payload, timeout=self.timeout
            ) as resp:
                    if resp.is_error:
                        raw_body = await resp.aread()
                        if (
                            attempt == 0
                            and "temperature" in payload
                            and _is_unsupported_temperature_error(resp.status_code, raw_body)
                        ):
                            logger.info(
                                "Model %s rejected custom temperature; retrying without temperature",
                                provider.chat_model,
                            )
                            payload.pop("temperature", None)
                            continue
                        raise _build_http_status_error(resp, raw_body)

                    async for line in resp.aiter_lines():
                        if not line or not line.startswith("data:"):
                            continue
                        raw = line[5:].strip()
                        if raw == "[DONE]":
                            break
                        try:
                            event = json.loads(raw)
                            delta = event["choices"][0].get("delta", {})
                            content = delta.get("content")
                            if content:
                                yield content
                        except (json.JSONDecodeError, KeyError, IndexError):
                            continue
                    return

    @staticmethod
    def _format_anthropic_content(content: Any) -> Any:
        if not isinstance(content, list):
            return content
        blocks: list[dict[str, Any]] = []
        for item in content:
            if not isinstance(item, dict):
                continue
            kind = item.get("type")
            if kind == "text":
                blocks.append({"type": "text", "text": str(item.get("text", ""))})
            elif kind == "image" and item.get("data_base64"):
                blocks.append(
                    {
                        "type": "image",
                        "source": {
                            "type": "base64",
                            "media_type": item.get("mime_type") or "image/jpeg",
                            "data": item["data_base64"],
                        },
                    }
                )
            elif kind == "document" and item.get("data_base64"):
                blocks.append(
                    {
                        "type": "document",
                        "source": {
                            "type": "base64",
                            "media_type": item.get("mime_type") or "application/pdf",
                            "data": item["data_base64"],
                        },
                    }
                )
        return blocks

    async def _stream_anthropic(
        self,
        provider: ProviderSpec,
        messages: list[dict[str, Any]],
        temperature: float,
    ) -> AsyncGenerator[str, None]:
        base = provider.base_url.rstrip("/") or "https://api.anthropic.com"
        url = f"{base}/v1/messages" if not base.endswith("/v1") else f"{base}/messages"
        system_parts = [str(m["content"]) for m in messages if m["role"] == "system"]
        chat_messages = [
            {"role": m["role"], "content": self._format_anthropic_content(m["content"])}
            for m in messages
            if m["role"] in ("user", "assistant")
        ]
        headers = {
            "x-api-key": provider.api_key,
            "anthropic-version": "2023-06-01",
            "Content-Type": "application/json",
        }
        payload: dict[str, Any] = {
            "model": provider.chat_model,
            "max_tokens": 4096,
            "temperature": temperature,
            "stream": True,
            "messages": chat_messages,
        }
        if system_parts:
            payload["system"] = "\n\n".join(system_parts)

        client = get_http_client()
        async with client.stream(
            "POST", url, headers=headers, json=payload, timeout=self.timeout
        ) as resp:
                if resp.is_error:
                    raise _build_http_status_error(resp, await resp.aread())
                async for line in resp.aiter_lines():
                    if not line or not line.startswith("data:"):
                        continue
                    raw = line[5:].strip()
                    try:
                        event = json.loads(raw)
                        if event.get("type") == "content_block_delta":
                            text = event.get("delta", {}).get("text")
                            if text:
                                yield text
                    except json.JSONDecodeError:
                        continue

    @staticmethod
    def _format_gemini_parts(content: Any) -> list[dict[str, Any]]:
        if not isinstance(content, list):
            return [{"text": str(content)}]
        parts: list[dict[str, Any]] = []
        for item in content:
            if not isinstance(item, dict):
                continue
            kind = item.get("type")
            if kind == "text":
                parts.append({"text": str(item.get("text", ""))})
            elif kind in ("image", "document") and item.get("data_base64"):
                parts.append(
                    {
                        "inlineData": {
                            "mimeType": item.get("mime_type") or "image/jpeg",
                            "data": item["data_base64"],
                        }
                    }
                )
        return parts or [{"text": ""}]

    async def _stream_gemini(
        self,
        provider: ProviderSpec,
        messages: list[dict[str, Any]],
        temperature: float,
    ) -> AsyncGenerator[str, None]:
        base = provider.base_url.rstrip("/") or "https://generativelanguage.googleapis.com/v1beta"
        url = f"{base}/models/{provider.chat_model}:streamGenerateContent?alt=sse"
        system_parts = [str(m["content"]) for m in messages if m["role"] == "system"]
        contents = []
        for m in messages:
            if m["role"] == "system":
                continue
            role = "model" if m["role"] == "assistant" else "user"
            contents.append({"role": role, "parts": self._format_gemini_parts(m["content"])})

        payload: dict[str, Any] = {
            "contents": contents,
            "generationConfig": {"temperature": temperature},
        }
        if system_parts:
            payload["systemInstruction"] = {"parts": [{"text": "\n\n".join(system_parts)}]}

        client = get_http_client()
        async with client.stream(
            "POST",
            url,
            headers={"x-goog-api-key": provider.api_key, "Content-Type": "application/json"},
            json=payload,
            timeout=self.timeout,
        ) as resp:
                if resp.is_error:
                    raise _build_http_status_error(resp, await resp.aread())
                async for line in resp.aiter_lines():
                    if not line or not line.startswith("data:"):
                        continue
                    raw = line[5:].strip()
                    try:
                        event = json.loads(raw)
                        parts = event["candidates"][0]["content"]["parts"]
                        for part in parts:
                            text = part.get("text")
                            if text:
                                yield text
                    except (json.JSONDecodeError, KeyError, IndexError):
                        continue


llm_router = LLMRouter()
