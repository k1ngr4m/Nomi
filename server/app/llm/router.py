from __future__ import annotations

import json
import logging
from collections.abc import AsyncGenerator
from dataclasses import dataclass
from typing import Any

import httpx

logger = logging.getLogger(__name__)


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
        messages: list[dict[str, str]],
        temperature: float = 0.6,
    ) -> AsyncGenerator[str, None]:
        if provider is None or not provider.api_key.strip():
            yield (
                "我还没有配置可用的大模型 API Key。请打开「设置」→「模型供应商」，"
                "填入 OpenAI、DeepSeek、Claude 或 Gemini 的 API Key 后，我就能为你提供完整的流式对话与主动记忆服务了。"
            )
            return

        if provider.provider_type == "anthropic":
            async for chunk in self._stream_anthropic(provider, messages, temperature):
                yield chunk
        elif provider.provider_type == "gemini":
            async for chunk in self._stream_gemini(provider, messages, temperature):
                yield chunk
        else:
            async for chunk in self._stream_openai_compatible(provider, messages, temperature):
                yield chunk

    async def complete_chat(
        self,
        provider: ProviderSpec | None,
        messages: list[dict[str, str]],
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
            async with httpx.AsyncClient(timeout=30.0) as client:
                resp = await client.post(url, headers=headers, json=payload)
                resp.raise_for_status()
                data = resp.json()
                return data["data"][0]["embedding"]
        except Exception as exc:
            logger.warning("Embedding request failed, falling back to FTS5: %s", exc)
            return None

    async def list_models(self, provider: ProviderSpec) -> list[str]:
        """Fetch live model IDs from the provider's models endpoint."""
        if not provider.api_key.strip():
            return []

        async with httpx.AsyncClient(timeout=20.0) as client:
            if provider.provider_type == "anthropic":
                base = provider.base_url.rstrip("/") or "https://api.anthropic.com"
                url = f"{base}/v1/models" if not base.endswith("/v1") else f"{base}/models"
                resp = await client.get(
                    url,
                    headers={
                        "x-api-key": provider.api_key,
                        "anthropic-version": "2023-06-01",
                    },
                )
                resp.raise_for_status()
                data = resp.json()
                return sorted(
                    {str(item["id"]) for item in data.get("data", []) if isinstance(item, dict) and item.get("id")}
                )

            if provider.provider_type == "gemini":
                base = provider.base_url.rstrip("/") or "https://generativelanguage.googleapis.com/v1beta"
                url = f"{base}/models?key={provider.api_key}"
                resp = await client.get(url)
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
            )
            resp.raise_for_status()
            data = resp.json()
            return sorted(
                {str(item["id"]) for item in data.get("data", []) if isinstance(item, dict) and item.get("id")}
            )

    async def _stream_openai_compatible(
        self,
        provider: ProviderSpec,
        messages: list[dict[str, str]],
        temperature: float,
    ) -> AsyncGenerator[str, None]:
        url = f"{provider.base_url.rstrip('/')}/chat/completions"
        headers = {
            "Authorization": f"Bearer {provider.api_key}",
            "Content-Type": "application/json",
        }
        payload: dict[str, Any] = {
            "model": provider.chat_model,
            "messages": messages,
            "temperature": temperature,
            "stream": True,
        }
        async with httpx.AsyncClient(timeout=self.timeout) as client:
            async with client.stream("POST", url, headers=headers, json=payload) as resp:
                resp.raise_for_status()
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

    async def _stream_anthropic(
        self,
        provider: ProviderSpec,
        messages: list[dict[str, str]],
        temperature: float,
    ) -> AsyncGenerator[str, None]:
        base = provider.base_url.rstrip("/") or "https://api.anthropic.com"
        url = f"{base}/v1/messages" if not base.endswith("/v1") else f"{base}/messages"
        system_parts = [m["content"] for m in messages if m["role"] == "system"]
        chat_messages = [
            {"role": m["role"], "content": m["content"]}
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

        async with httpx.AsyncClient(timeout=self.timeout) as client:
            async with client.stream("POST", url, headers=headers, json=payload) as resp:
                resp.raise_for_status()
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

    async def _stream_gemini(
        self,
        provider: ProviderSpec,
        messages: list[dict[str, str]],
        temperature: float,
    ) -> AsyncGenerator[str, None]:
        base = provider.base_url.rstrip("/") or "https://generativelanguage.googleapis.com/v1beta"
        url = f"{base}/models/{provider.chat_model}:streamGenerateContent?alt=sse&key={provider.api_key}"
        system_parts = [m["content"] for m in messages if m["role"] == "system"]
        contents = []
        for m in messages:
            if m["role"] == "system":
                continue
            role = "model" if m["role"] == "assistant" else "user"
            contents.append({"role": role, "parts": [{"text": m["content"]}]})

        payload: dict[str, Any] = {
            "contents": contents,
            "generationConfig": {"temperature": temperature},
        }
        if system_parts:
            payload["systemInstruction"] = {"parts": [{"text": "\n\n".join(system_parts)}]}

        async with httpx.AsyncClient(timeout=self.timeout) as client:
            async with client.stream("POST", url, json=payload) as resp:
                resp.raise_for_status()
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
