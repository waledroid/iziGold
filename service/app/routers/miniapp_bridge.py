"""Internal endpoints the public mini-app process forwards to (2026-11-11).

Not meant for browsers: every call must carry the shared `X-Feed-Key`
(FEED_KEY, the same secret the MT5 bridge already uses), compared in constant
time and fail-closed when unconfigured. The mini-app authenticates the
Telegram owner BEFORE forwarding an action; this layer only proves the caller
is our own mini-app process. All writes go through `app.miniapp_actions`,
i.e. the existing proposal rails — nothing here places an order.
"""
import hmac

from fastapi import APIRouter, HTTPException, Request

from app import miniapp_actions

router = APIRouter()


def _check_feed_key(request: Request) -> None:
    from app.config import settings
    expected = str(settings.feed_key or "")
    provided = request.headers.get("X-Feed-Key", "")
    if not expected or not hmac.compare_digest(provided.encode("utf-8"),
                                               expected.encode("utf-8")):
        raise HTTPException(status_code=403, detail="bad feed key")


@router.get("/api/miniapp/live")
def miniapp_live(symbol: str = "XAUUSD", request: Request = None):
    _check_feed_key(request)
    return miniapp_actions.live_snapshot(request.app, symbol)


@router.post("/api/miniapp/action")
def miniapp_action(body: dict, request: Request = None):
    _check_feed_key(request)
    return miniapp_actions.perform_action(
        request.app,
        str(body.get("action", "")),
        str(body.get("symbol", "")),
        mode=str(body.get("mode", "price")),
        sl_price=float(body.get("sl_price", 0.0) or 0.0),
        paused=(body.get("paused") if "paused" in body else None),
    )


@router.get("/api/miniapp/profile")
def miniapp_profile_get(request: Request = None):
    _check_feed_key(request)
    from app.routers.ui import ui_profile
    return ui_profile(None)


@router.post("/api/miniapp/profile")
async def miniapp_profile_save(body: dict, request: Request = None):
    _check_feed_key(request)
    from app.routers.ui import ui_profile_save
    return await ui_profile_save(body, None)
