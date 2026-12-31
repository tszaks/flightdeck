"""Observer only. No gateway, tool, or transport overrides."""
from .photon_typing import accepted_typing


def on_platform_event(platform, event_type, payload, **kwargs):
    if platform == "photon" and event_type == "home_typing" and isinstance(payload, dict):
        accepted_typing(payload.get("state"))


def register(ctx):
    ctx.register_hook("gateway_platform_event", on_platform_event)
