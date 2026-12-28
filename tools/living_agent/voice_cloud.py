"""Select one realtime adapter per session. There is no auto-switch or replay."""

from voice_budget import Meter
from voice_config import DEFAULT, Credential
from voice_doubao import Doubao
from voice_qwen import Qwen
from voice_stream import _status

# 'duplex' preserves Doubao's existing monthly ledger and error code namespace.
_PROVIDERS = {"qwen": (Qwen, "qwen"), "doubao": (Doubao, "duplex")}


async def run_voice(
    *,
    credential: Credential,
    data_dir,
    receive,
    emit,
    tools,
    on_tool,
    instructions,
    provider=DEFAULT,
    budget_yuan=30,
):
    if provider not in _PROVIDERS:
        return await emit(dict(type="error", code="unknown-provider"))
    if (
        not credential
        or credential.provider != provider
        or not credential.api_key
        or (provider == "qwen" and not credential.workspace)
    ):
        return await emit(dict(type="error", code="missing-key"))
    adapter, mode = _PROVIDERS[provider]
    try:
        meter = Meter(data_dir, mode, budget_yuan)
        if meter.exhausted:
            return await emit(dict(type="error", code=mode + "-budget"))
        try:
            session = adapter(meter, receive, emit, tools, on_tool)
            await session.run(credential, instructions)
        finally:
            meter.save()
    except Exception as exc:
        await emit(dict(type="error", code=mode + "-" + _status(exc)))
