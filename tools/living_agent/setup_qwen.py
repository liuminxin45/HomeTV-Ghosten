"""Interactive local setup. Check the exact model and tools without sending audio."""

import asyncio
import getpass
import re
import sys

from pairing import DEFAULT_ROOT
from voice_config import Credential, workspace_id, write_key, preferences


async def check(credential, root):
    from voice_channel import INSTRUCTIONS, TOOLS
    from voice_cloud import run_voice

    status = "unavailable"

    async def emit(event):
        nonlocal status
        if event["type"] == "ready" and event.get("provider") == "qwen":
            status = "ready"
        elif event["type"] == "error":
            status = event["code"]

    async def close():
        return None

    async def deny(*args):
        return {"status": "denied"}

    async with asyncio.timeout(12):
        await run_voice(
            credential=credential,
            provider="qwen",
            data_dir=root,
            receive=close,
            emit=emit,
            tools=TOOLS,
            on_tool=deny,
            instructions=INSTRUCTIONS,
            budget_yuan=preferences(root)["budget_yuan"],
        )
    return status


def main(root=DEFAULT_ROOT):
    if not sys.stdin.isatty():
        sys.exit("请在家庭电脑本机终端运行。")
    print("配置千问实时语音。只验证北京业务空间与会话配置，不录音，不播放。")
    workspace = workspace_id(
        input("北京业务空间 ID（使用北京公共接口请填 dashscope-beijing）> ").strip()
    )
    token = getpass.getpass("对应的 API Key（输入时不显示）> ").strip()
    if not re.fullmatch(r"[\x21-\x7e]{16,512}", token):
        sys.exit("密钥格式无效，未保存。")
    status = asyncio.run(check(Credential("qwen", token, workspace), root))
    if status != "ready":
        sys.exit(f"会话验证失败（{status}），未覆盖现有凭据。")
    write_key(token, root, provider="qwen", workspace=workspace)
    print("千问会话配置通过，凭据已由当前 Windows 账户加密保存。尚未测试语音。")
    if preferences(root)["provider"] != "qwen":
        print("当前仍选用豆包。需要切回千问时请明确告诉 Codex。")


if __name__ == "__main__":
    try:
        main()
    except (Exception, KeyboardInterrupt):
        sys.exit("验证未完成。请检查北京业务空间 ID、API Key 与网络连接。")
