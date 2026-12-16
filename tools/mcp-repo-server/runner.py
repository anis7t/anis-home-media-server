"""Safe subprocess runner (shell=False, bounded timeouts, output capping)."""

from __future__ import annotations

import asyncio
import os
from pathlib import Path
from typing import Any

from security import redact_text

MAX_OUTPUT_CHARS = 32000


async def run_command_args(
    args: list[str],
    *,
    cwd: Path,
    timeout: int = 120,
    stdin_data: str | None = None,
    redact_secrets: list[str] | None = None,
) -> dict[str, Any]:
    """Execute a command using an argument array (never shell=True) with bounded timeout."""
    proc = await asyncio.create_subprocess_exec(
        *args,
        cwd=str(cwd),
        stdin=asyncio.subprocess.PIPE if stdin_data is not None else asyncio.subprocess.DEVNULL,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.PIPE,
    )
    try:
        stdout_b, stderr_b = await asyncio.wait_for(
            proc.communicate(input=stdin_data.encode("utf-8") if stdin_data is not None else None),
            timeout=timeout,
        )
        timed_out = False
    except asyncio.TimeoutError:
        if os.name == "nt":
            try:
                tk = await asyncio.create_subprocess_exec(
                    "taskkill",
                    "/F",
                    "/T",
                    "/PID",
                    str(proc.pid),
                    stdout=asyncio.subprocess.DEVNULL,
                    stderr=asyncio.subprocess.DEVNULL,
                )
                await asyncio.wait_for(tk.wait(), timeout=10)
            except Exception:
                proc.kill()
        else:
            proc.kill()
        stdout_b, stderr_b = await proc.communicate()
        timed_out = True

    stdout = redact_text(stdout_b.decode("utf-8", errors="replace"), redact_secrets)
    stderr = redact_text(stderr_b.decode("utf-8", errors="replace"), redact_secrets)

    if len(stdout) > MAX_OUTPUT_CHARS:
        stdout = stdout[:MAX_OUTPUT_CHARS] + "\n... [stdout truncated]"
    if len(stderr) > MAX_OUTPUT_CHARS:
        stderr = stderr[:MAX_OUTPUT_CHARS] + "\n... [stderr truncated]"

    return {
        "returncode": -1 if timed_out else proc.returncode,
        "timed_out": timed_out,
        "stdout": stdout,
        "stderr": stderr,
    }
