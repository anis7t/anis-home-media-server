"""Safe subprocess runner and non-blocking background job manager (shell=False, bounded timeouts)."""

from __future__ import annotations

import asyncio
import codecs
import contextlib
import logging
import os
import time
import uuid
from collections.abc import Awaitable, Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from security import redact_text

logger = logging.getLogger(__name__)

MAX_OUTPUT_CHARS = 32000
HEAD_OUTPUT_CHARS = 8000
LIVE_TAIL_CHARS = 4000
MAX_RETAINED_JOBS = 50
MAX_SYNC_WAIT_SECS = 25


def truncate_output(text: str, max_chars: int = MAX_OUTPUT_CHARS) -> str:
    """Preserve both head and tail when output exceeds max_chars so test summaries stay intact."""
    if len(text) <= max_chars:
        return text
    head_len = min(HEAD_OUTPUT_CHARS, max_chars // 3)
    tail_len = max_chars - head_len
    omitted = len(text) - head_len - tail_len
    return f"{text[:head_len]}\n... [{omitted} chars omitted] ...\n{text[-tail_len:]}"


async def kill_process_tree(proc: asyncio.subprocess.Process | None) -> None:
    """Terminate a subprocess and all of its children safely on Windows and POSIX."""
    if proc is None or proc.returncode is not None:
        return
    if os.name == "nt":
        with contextlib.suppress(OSError, TimeoutError):
            tk = await asyncio.create_subprocess_exec(
                "taskkill",
                "/F",
                "/T",
                "/PID",
                str(proc.pid),
                stdin=asyncio.subprocess.DEVNULL,
                stdout=asyncio.subprocess.DEVNULL,
                stderr=asyncio.subprocess.DEVNULL,
            )
            await asyncio.wait_for(tk.wait(), timeout=10)
            return
    with contextlib.suppress(ProcessLookupError):
        proc.kill()


async def _drain_stream(
    stream: asyncio.StreamReader | None,
    chunks: list[str],
    *,
    redact_secrets: list[str] | None = None,
) -> None:
    """Read stream incrementally in 4 KiB blocks (avoids readline 64 KiB LimitOverrunError)."""
    if stream is None:
        return
    decoder = codecs.getincrementaldecoder("utf-8")(errors="replace")
    while True:
        data = await stream.read(4096)
        if not data:
            break
        text = decoder.decode(data, final=False)
        if text:
            chunks.append(redact_text(text, redact_secrets))
    tail = decoder.decode(b"", final=True)
    if tail:
        chunks.append(redact_text(tail, redact_secrets))


async def run_command_args(
    args: list[str],
    *,
    cwd: Path,
    timeout: int = 120,
    stdin_data: str | None = None,
    redact_secrets: list[str] | None = None,
    env: dict[str, str] | None = None,
    on_proc: Callable[[asyncio.subprocess.Process | None], None] | None = None,
    stdout_chunks: list[str] | None = None,
    stderr_chunks: list[str] | None = None,
) -> dict[str, Any]:
    """Execute a command using an argument array (never shell=True) with bounded timeout & cancel cleanup."""
    proc_env: dict[str, str] | None = None
    if env is not None:
        proc_env = os.environ.copy()
        proc_env.update(env)

    proc = await asyncio.create_subprocess_exec(
        *args,
        cwd=str(cwd),
        env=proc_env,
        stdin=asyncio.subprocess.PIPE if stdin_data is not None else asyncio.subprocess.DEVNULL,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.PIPE,
    )
    if on_proc is not None:
        on_proc(proc)

    out_buf = stdout_chunks if stdout_chunks is not None else []
    err_buf = stderr_chunks if stderr_chunks is not None else []
    timed_out = False

    async def _feed_and_wait() -> None:
        if stdin_data is not None and proc.stdin is not None:
            try:
                proc.stdin.write(stdin_data.encode("utf-8"))
                await proc.stdin.drain()
            except (BrokenPipeError, ConnectionResetError):
                pass
            finally:
                proc.stdin.close()
        await asyncio.gather(
            _drain_stream(proc.stdout, out_buf, redact_secrets=redact_secrets),
            _drain_stream(proc.stderr, err_buf, redact_secrets=redact_secrets),
            proc.wait(),
        )

    try:
        await asyncio.wait_for(_feed_and_wait(), timeout=timeout)
    except TimeoutError:
        timed_out = True
        await kill_process_tree(proc)
        with contextlib.suppress(OSError, TimeoutError):
            await asyncio.wait_for(proc.wait(), timeout=5)
    except asyncio.CancelledError:
        await kill_process_tree(proc)
        raise
    finally:
        if on_proc is not None:
            on_proc(None)

    stdout = truncate_output(redact_text("".join(out_buf), redact_secrets))
    stderr = truncate_output(redact_text("".join(err_buf), redact_secrets))

    return {
        "returncode": -1 if timed_out else (proc.returncode if proc.returncode is not None else -1),
        "timed_out": timed_out,
        "stdout": stdout,
        "stderr": stderr,
    }


@dataclass
class JobRecord:
    """Tracks a detached long-running build, test, or deploy job."""

    job_id: str
    tool: str
    lock_key: str
    status: str = "queued"  # queued | running | completed | failed | timed_out | cancelled
    created_at: float = field(default_factory=time.monotonic)
    started_at: float | None = None
    finished_at: float | None = None
    returncode: int | None = None
    timed_out: bool = False
    result_text: str = ""
    error: str | None = None
    stdout_chunks: list[str] = field(default_factory=list)
    stderr_chunks: list[str] = field(default_factory=list)
    progress_lines: list[str] = field(default_factory=list)
    done_event: asyncio.Event = field(default_factory=asyncio.Event)
    cancel_requested: bool = False
    active_proc: asyncio.subprocess.Process | None = None
    task: asyncio.Task[None] | None = None

    def elapsed_seconds(self) -> float:
        end = self.finished_at if self.finished_at is not None else time.monotonic()
        start = self.started_at if self.started_at is not None else self.created_at
        return round(max(0.0, end - start), 2)

    def live_tail(self) -> str:
        parts: list[str] = []
        if self.progress_lines:
            parts.append("progress:\n" + "\n".join(self.progress_lines[-15:]))
        out_text = "".join(self.stdout_chunks)
        if out_text.strip():
            tail = out_text[-LIVE_TAIL_CHARS:]
            if len(out_text) > LIVE_TAIL_CHARS:
                tail = "... " + tail
            parts.append("stdout_tail:\n" + tail.rstrip())
        err_text = "".join(self.stderr_chunks)
        if err_text.strip():
            tail = err_text[-LIVE_TAIL_CHARS:]
            if len(err_text) > LIVE_TAIL_CHARS:
                tail = "... " + tail
            parts.append("stderr_tail:\n" + tail.rstrip())
        return "\n".join(parts)

    def format_status(self) -> str:
        header = [
            f"job_id: {self.job_id}",
            f"tool: {self.tool}",
            f"status: {self.status}",
            f"elapsed_s: {self.elapsed_seconds()}",
        ]
        if self.done_event.is_set():
            if self.result_text:
                header.append(self.result_text)
            elif self.error:
                header.append(f"error: {self.error}")
            return "\n".join(header)

        header.append(
            f'note: Job is still {self.status}. Call get_job_status(job_id="{self.job_id}") to wait for completion.'
        )
        tail = self.live_tail()
        if tail:
            header.append(tail)
        return "\n".join(header)


class BackgroundJobManager:
    """Runs long-lived commands in detached asyncio tasks so MCP HTTP requests never time out."""

    def __init__(self, on_complete: Callable[[JobRecord], None] | None = None) -> None:
        self._jobs: dict[str, JobRecord] = {}
        self._locks: dict[tuple[int, str], asyncio.Semaphore] = {}
        self._on_complete = on_complete

    def _get_lock(self, lock_key: str) -> asyncio.Semaphore:
        loop_id = id(asyncio.get_running_loop())
        key = (loop_id, lock_key)
        sem = self._locks.get(key)
        if sem is None:
            sem = asyncio.Semaphore(1)
            self._locks[key] = sem
        return sem

    def _prune_old_jobs(self) -> None:
        if len(self._jobs) <= MAX_RETAINED_JOBS:
            return
        finished = [j for j in self._jobs.values() if j.done_event.is_set()]
        finished.sort(key=lambda j: j.created_at)
        for job in finished[: max(0, len(self._jobs) - MAX_RETAINED_JOBS)]:
            self._jobs.pop(job.job_id, None)

    def start_job(
        self,
        *,
        tool: str,
        lock_key: str,
        runner_coro: Callable[[JobRecord], Awaitable[tuple[str, int | None, bool]]],
    ) -> JobRecord:
        self._prune_old_jobs()
        job = JobRecord(job_id=uuid.uuid4().hex[:12], tool=tool, lock_key=lock_key)
        self._jobs[job.job_id] = job

        async def _driver() -> None:
            sem = self._get_lock(lock_key)
            try:
                async with sem:
                    if job.cancel_requested:
                        job.status = "cancelled"
                        job.error = "Cancelled by caller."
                        return
                    job.status = "running"
                    job.started_at = time.monotonic()
                    result_text, rc, timed_out = await runner_coro(job)
                    job.result_text = result_text
                    job.returncode = rc
                    job.timed_out = timed_out
                    if job.cancel_requested:
                        job.status = "cancelled"
                        job.error = "Cancelled by caller."
                    elif timed_out:
                        job.status = "timed_out"
                    elif rc is None or rc == 0:
                        job.status = "completed"
                    else:
                        job.status = "failed"
            except asyncio.CancelledError:
                job.status = "cancelled"
                job.error = "Cancelled by caller."
                await kill_process_tree(job.active_proc)
            except Exception as exc:
                if job.cancel_requested:
                    job.status = "cancelled"
                    job.error = "Cancelled by caller."
                else:
                    logger.exception("Background job %s (%s) failed", job.job_id, job.tool)
                    job.status = "failed"
                    job.error = str(exc)
            finally:
                job.finished_at = time.monotonic()
                job.done_event.set()
                if self._on_complete is not None:
                    try:
                        self._on_complete(job)
                    except Exception:
                        logger.exception("Job completion callback failed for %s", job.job_id)

        job.task = asyncio.create_task(_driver(), name=f"mcp-job-{tool}-{job.job_id}")
        return job

    def get_job(self, job_id: str) -> JobRecord | None:
        return self._jobs.get(job_id.strip())

    def list_jobs(self) -> list[JobRecord]:
        return sorted(self._jobs.values(), key=lambda j: j.created_at, reverse=True)

    async def wait_and_format(self, job: JobRecord, wait_seconds: int = 15) -> str:
        clamped = max(0, min(int(wait_seconds), MAX_SYNC_WAIT_SECS))
        if clamped > 0 and not job.done_event.is_set():
            with contextlib.suppress(TimeoutError):
                await asyncio.wait_for(job.done_event.wait(), timeout=clamped)
        return job.format_status()

    async def cancel_job(self, job_id: str) -> str:
        job = self.get_job(job_id)
        if job is None:
            raise KeyError(f"Unknown job_id: {job_id}")
        if job.done_event.is_set():
            return f"Job {job.job_id} already finished with status: {job.status}"
        job.cancel_requested = True
        if job.task is not None and not job.task.done():
            job.task.cancel()
        await kill_process_tree(job.active_proc)
        if not job.done_event.is_set():
            with contextlib.suppress(TimeoutError):
                await asyncio.wait_for(job.done_event.wait(), timeout=5)
        return job.format_status()
