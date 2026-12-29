from functools import lru_cache
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_prefix="NOMI_",
        env_file=".env",
        env_file_encoding="utf-8",
        extra="ignore",
    )

    access_token: str = "nomi-dev-token"
    encryption_key: str = ""
    cors_origins: str = ""
    database_url: str = "sqlite+aiosqlite:///./data/nomi.db"
    timezone: str = "Asia/Shanghai"
    briefing_hour: int = 8
    briefing_minute: int = 0
    evening_briefing_hour: int = 21
    evening_briefing_minute: int = 0

    default_provider_type: str = "openai_compatible"
    default_base_url: str = "https://api.openai.com/v1"
    default_api_key: str = ""
    default_chat_model: str = "gpt-4o-mini"
    default_embedding_model: str = ""

    push_webhook_url: str = ""
    enable_scheduler: bool = True

    apple_bundle_id: str = "com.kingram.nomi.assistant"
    session_ttl_days: int = 180


@lru_cache
def get_settings() -> Settings:
    return Settings()
