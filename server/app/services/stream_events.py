from __future__ import annotations

import asyncio
import json
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any


def format_sse_event(event_type: str, data: dict[str, Any]) -> str:
    payload = json.dumps(data, ensure_ascii=False, default=str)
    return f"event: {event_type}\ndata: {payload}\n\n"


@dataclass
class ActiveTurnSnapshot:
    turn_id: str
    origin_client_id: str | None
    created_at: datetime
    content: str = ""
    used_skills: list[dict[str, Any]] = field(default_factory=list)
    artifacts: list[dict[str, Any]] = field(default_factory=list)
    music_tracks: list[dict[str, Any]] = field(default_factory=list)
    vod_items: list[dict[str, Any]] = field(default_factory=list)

    def to_payload(self) -> dict[str, Any]:
        return {
            "turn_id": self.turn_id,
            "content": self.content,
            "used_skills": self.used_skills,
            "artifacts": self.artifacts,
            "music_tracks": self.music_tracks,
            "vod_items": self.vod_items,
            "created_at": self.created_at.isoformat(),
        }


@dataclass
class _Subscriber:
    client_id: str | None
    queue: asyncio.Queue[str]


class StreamEventBus:
    """In-memory per-user pub/sub bus for real-time cross-device stream sync."""

    MAX_SUBSCRIBERS_PER_USER = 12

    def __init__(self) -> None:
        self._subscribers: dict[str, list[_Subscriber]] = {}
        self._active_turns: dict[str, dict[str, ActiveTurnSnapshot]] = {}

    def subscribe(self, user_id: str, client_id: str | None = None) -> asyncio.Queue[str]:
        queue: asyncio.Queue[str] = asyncio.Queue(maxsize=512)
        subs = self._subscribers.setdefault(user_id, [])
        # Evict any stale subscriber sharing the same client_id on reconnect
        if client_id:
            subs[:] = [s for s in subs if s.client_id != client_id]
        # Cap total concurrent subscribers per user by evicting oldest
        while len(subs) >= self.MAX_SUBSCRIBERS_PER_USER:
            subs.pop(0)
        subs.append(_Subscriber(client_id=client_id, queue=queue))
        return queue

    def unsubscribe(self, user_id: str, queue: asyncio.Queue[str]) -> None:
        subs = self._subscribers.get(user_id)
        if not subs:
            return
        remaining = [s for s in subs if s.queue is not queue]
        if remaining:
            self._subscribers[user_id] = remaining
        else:
            self._subscribers.pop(user_id, None)

    def publish(
        self,
        user_id: str,
        event_type: str,
        data: dict[str, Any],
        exclude_client_id: str | None = None,
    ) -> None:
        subs = self._subscribers.get(user_id)
        if not subs:
            return
        frame = format_sse_event(event_type, data)
        for sub in list(subs):
            if exclude_client_id and sub.client_id == exclude_client_id:
                continue
            try:
                sub.queue.put_nowait(frame)
            except asyncio.QueueFull:
                # Drain stale backlog and enqueue a resync signal rather than silently dropping mid-stream frames
                while not sub.queue.empty():
                    try:
                        sub.queue.get_nowait()
                    except Exception:
                        break
                try:
                    sub.queue.put_nowait(
                        format_sse_event("resync_required", {"reason": "slow_consumer"})
                    )
                except Exception:
                    pass

    def start_turn(
        self,
        user_id: str,
        turn_id: str,
        origin_client_id: str | None,
        created_at: datetime | None = None,
    ) -> ActiveTurnSnapshot:
        snap = ActiveTurnSnapshot(
            turn_id=turn_id,
            origin_client_id=origin_client_id,
            created_at=created_at or datetime.now(timezone.utc),
        )
        self._active_turns.setdefault(user_id, {})[turn_id] = snap
        return snap

    def append_turn_delta(self, user_id: str, turn_id: str, text: str) -> None:
        snap = self._active_turns.get(user_id, {}).get(turn_id)
        if snap is not None:
            snap.content += text

    def set_turn_skills(
        self, user_id: str, turn_id: str, skills: list[dict[str, Any]]
    ) -> None:
        snap = self._active_turns.get(user_id, {}).get(turn_id)
        if snap is not None:
            snap.used_skills = list(skills)

    def add_turn_artifact(
        self, user_id: str, turn_id: str, artifact: dict[str, Any]
    ) -> None:
        snap = self._active_turns.get(user_id, {}).get(turn_id)
        if snap is not None:
            snap.artifacts.append(artifact)

    def set_turn_music_tracks(
        self, user_id: str, turn_id: str, tracks: list[dict[str, Any]]
    ) -> None:
        snap = self._active_turns.get(user_id, {}).get(turn_id)
        if snap is not None:
            snap.music_tracks = list(tracks)

    def set_turn_vod_items(
        self, user_id: str, turn_id: str, items: list[dict[str, Any]]
    ) -> None:
        snap = self._active_turns.get(user_id, {}).get(turn_id)
        if snap is not None:
            snap.vod_items = list(items)

    def finish_turn(self, user_id: str, turn_id: str) -> None:
        turns = self._active_turns.get(user_id)
        if not turns:
            return
        turns.pop(turn_id, None)
        if not turns:
            self._active_turns.pop(user_id, None)

    def active_turns_for(
        self, user_id: str, exclude_client_id: str | None = None
    ) -> list[ActiveTurnSnapshot]:
        turns = self._active_turns.get(user_id, {})
        return [
            snap
            for snap in turns.values()
            if not (exclude_client_id and snap.origin_client_id == exclude_client_id)
        ]


stream_event_bus = StreamEventBus()
