"""Lifecycle manager for the Telegram client and its 4 background tasks."""
from __future__ import annotations

import asyncio
import logging

from app import config
from app.telegram import TelegramClient, set_active_client
from app.tg.service import (
    mt5_heartbeat_watchdog_listener,
    pinned_editor,
    telegram_poller,
    trade_alert_listener,
)

log = logging.getLogger("uvicorn.error")


class TelegramBotService:
    """Single owner of the Telegram client and its background asyncio tasks."""

    TASK_ATTRS = (
        "telegram_task",
        "pinned_task",
        "trade_alert_task",
        "mt5_watchdog_task",
    )

    @staticmethod
    def effective_credentials(app) -> tuple[str, str]:
        """Profile credentials when non-empty, else settings (.env) values."""
        profile = app.state.db.get_profile() or {}
        token = str(profile.get("telegram_bot_token") or "").strip()
        chat_id = str(profile.get("telegram_chat_id") or "").strip()
        if not token or not chat_id:
            token = str(config.settings.telegram_bot_token or "").strip()
            chat_id = str(config.settings.telegram_chat_id or "").strip()
        return token, chat_id

    @classmethod
    async def stop_tasks(cls, app, timeout: float = 3.0) -> None:
        """Cancel and await all running Telegram background tasks."""
        for attr in cls.TASK_ATTRS:
            task = getattr(app.state, attr, None)
            if task is not None:
                task.cancel()
                try:
                    await asyncio.wait_for(task, timeout=timeout)
                except (asyncio.TimeoutError, asyncio.CancelledError):
                    pass

    @classmethod
    async def rebuild(cls, app) -> None:
        """Serialized rebuild of the Telegram client and all 4 listener tasks."""
        async with app.state.telegram_lock:
            try:
                await cls.stop_tasks(app)
                token, chat_id = cls.effective_credentials(app)
                app.state.telegram = (
                    TelegramClient(token, chat_id) if token and chat_id else None
                )
                set_active_client(app.state.telegram)
                if app.state.telegram and config.settings.miniapp_public_url:
                    try:
                        await asyncio.to_thread(
                            app.state.telegram.set_chat_menu_button,
                            config.settings.miniapp_public_url,
                        )
                    except Exception:
                        pass
                has_tg = app.state.telegram is not None
                app.state.telegram_task = (
                    asyncio.create_task(telegram_poller(app)) if has_tg else None
                )
                app.state.pinned_task = (
                    asyncio.create_task(pinned_editor(app)) if has_tg else None
                )
                app.state.trade_alert_task = (
                    asyncio.create_task(trade_alert_listener(app)) if has_tg else None
                )
                app.state.mt5_watchdog_task = (
                    asyncio.create_task(mt5_heartbeat_watchdog_listener(app)) if has_tg else None
                )
            except Exception:
                log.exception("rebuilding the Telegram client/tasks failed")
