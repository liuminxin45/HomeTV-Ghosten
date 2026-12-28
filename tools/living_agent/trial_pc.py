"""Keep the shared recorder outside the agent's import path after boot."""

from pathlib import Path
import sys

__all__ = ["classify", "log"]

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
try:
    import trial_log as log
finally:
    sys.path.pop(0)


def classify(path, local):
    if local:
        return "agent", "admin"
    # Do not copy any part of the path into an event.
    path = path.partition("?")[0]
    for prefix, module, event in (
        ("/v1/capabilities", "agent", "capabilities"),
        ("/v1/cache/profile", "agent", "profile"),
        ("/v1/commands", "agent", "commands"),
        ("/v1/visuals/", "agent", "visual"),
        ("/v1/video/", "video", "tunnel"),
        ("/v1/voice", "voice", "connect"),
        ("/v1/research/", "ai", "research_api"),
        ("/v1/search", "ai", "search_api"),
        ("/v1/follow", "follow", "exchange"),
        ("/v1/jobs/", "index", "result"),
        ("/v1/jobs", "index", "batch"),
    ):
        if path.startswith(prefix):
            return module, event
    for action in ("start", "cancel", "ack", "poll", "warm"):
        if path == "/v1/rescue/" + action:
            return "rescue", action
    return "agent", "request"
