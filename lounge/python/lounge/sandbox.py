"""Isolated jobs: work on untrusted input in a separate, unprivileged process that cannot reach the network, write
outside its own temporary folder, read the user's home, the ledger or credentials, or run other programs.

Only the named jobs below run there; no shell and no host command is exposed. Input is handed over as a read-only
file and the result comes back as JSON on stdout. When isolation cannot be set up or verified the job does not run
in the host instead: the caller holds the action. The temporary folder is removed when the job ends.

Backends, tried in this order:
- sandbox-exec on macOS, with a profile that denies the network, running other programs, writes outside the job
  folder and reads in the home folder other than the interpreter, the package and its data.
- bubblewrap on Linux, in new namespaces with no network, where only the system folders, the interpreter, the
  package and its data are mounted read-only and only the job folder is writable. It is used once a trial run
  succeeds, since some hosts refuse unprivileged namespaces.
- a Linux container started without a network (LOUNGE_SANDBOX=container, as the image sets), once the missing
  network is confirmed: the job runs in a child process inside it.
CPU time, memory, file size and open files are limited everywhere, and the environment is reduced to a temporary
HOME and TMPDIR with no keys or tokens.
"""

import functools
import json
import os
import shutil
import socket
import subprocess
import sys
import sysconfig
import tempfile
import time
from pathlib import Path

JOBS = ("attachment_text", "policy_preview", "probe")
LIMITS = dict(cpu_seconds=60, memory_mb=1536, file_mb=64, files=128, wall_seconds=120)


class Unavailable(RuntimeError):
    """Isolation could not be set up or confirmed; the action waits instead of running in the host."""


# Libraries only: no bin folder is mounted, so a job finds no shell or other program to run.
SYSTEM = ("/usr/lib", "/usr/lib64", "/lib", "/lib64", "/etc/ld.so.cache")


def bwrap_args(work, readable):
    args = ["bwrap", "--unshare-all", "--die-with-parent", "--new-session"]
    args += ["--proc", "/proc", "--dev", "/dev"]
    for p in sorted({*SYSTEM, *map(str, readable)}):
        args += ["--ro-bind-try", p, p]
    # The job folder is the one writable mount; the root bubblewrap builds is made read-only after it.
    return args + [
        "--bind",
        str(work),
        str(work),
        "--remount-ro",
        "/",
        "--chdir",
        str(work),
    ]


@functools.cache
def bwrap_works():
    if not shutil.which("bwrap"):
        return False
    try:
        with tempfile.TemporaryDirectory() as work:
            done = subprocess.run(
                [*bwrap_args(work, [interpreter()]), interpreter(), "-c", ""],
                capture_output=True,
                timeout=20,
            )
        return done.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def interpreter():
    """The real interpreter file. Under bubblewrap the job runs it directly, with the virtual environment's libraries
    on its path, so neither the environment's bin folder nor the system's is mounted."""
    return str(Path(sys.executable).resolve())


def backend():
    if sys.platform == "darwin" and shutil.which("sandbox-exec"):
        return "sandbox-exec"
    if sys.platform.startswith("linux") and bwrap_works():
        return "bwrap"
    if os.environ.get("LOUNGE_SANDBOX") == "container" and Path("/.dockerenv").exists():
        return "container"
    return None


def readable_paths(work):
    """What a job may read: the interpreter and its libraries, the package and the data it ships with."""
    import lounge

    from .paths import DATA, ROOT

    package = Path(lounge.__file__).resolve().parent.parent
    paths = {
        package,
        Path(sys.prefix).resolve(),
        Path(sys.base_prefix).resolve(),
        Path(sys.executable).resolve().parent,
        *(
            Path(sysconfig.get_paths()[k]).resolve()
            for k in ("stdlib", "purelib", "platlib")
        ),
        Path(work).resolve(),
        Path(DATA).resolve(),
        *(
            Path(ROOT, x).resolve()
            for x in ("fixtures", "flows", "schemas", "quality")
            if Path(ROOT, x).exists()
        ),
    }
    return package, sorted(paths)


def network_absent():
    """True only when no route to the outside exists at all, as in a container started with --network none."""
    for family, address in (
        (socket.AF_INET, ("192.0.2.1", 9)),
        (socket.AF_INET6, ("2001:db8::1", 9)),
    ):
        try:
            with socket.socket(family, socket.SOCK_DGRAM) as s:
                s.connect(address)
                return False
        except OSError:
            continue
    return True


def profile(work, readable, denied):
    def q(p):
        return json.dumps(str(Path(p).resolve()))

    home = Path.home().resolve()
    lines = [
        "(version 1)",
        "(allow default)",
        "(deny network*)",
        "(deny process-exec)",
        f"(allow process-exec (literal {q(sys.executable)}) (literal {q(Path(sys.executable).resolve())}))",
        "(deny file-write*)",
        f'(allow file-write* (subpath {q(work)}) (literal "/dev/null") (literal "/dev/dtracehelper"))',
        f"(deny file-read* (subpath {q(home)}))",
        "(allow file-read* " + " ".join(f"(subpath {q(p)})" for p in readable) + ")",
    ]
    lines += [f"(deny file-read* file-write* (subpath {q(p)}))" for p in denied]
    return "\n".join(lines)


def limit():
    import resource

    mb = 1024 * 1024
    resource.setrlimit(
        resource.RLIMIT_CPU, (LIMITS["cpu_seconds"], LIMITS["cpu_seconds"])
    )
    resource.setrlimit(
        resource.RLIMIT_FSIZE, (LIMITS["file_mb"] * mb, LIMITS["file_mb"] * mb)
    )
    resource.setrlimit(resource.RLIMIT_NOFILE, (LIMITS["files"], LIMITS["files"]))
    for name in ("RLIMIT_AS", "RLIMIT_DATA"):
        try:
            resource.setrlimit(
                getattr(resource, name),
                (LIMITS["memory_mb"] * mb, LIMITS["memory_mb"] * mb),
            )
        except (AttributeError, ValueError, OSError):
            pass  # macOS does not enforce every memory limit; the wall clock and CPU limits still hold.
    os.setsid()


def run(job, payload, deny=()):
    """Run a named job on payload (JSON-able) in isolation and return its JSON result. Raises Unavailable when the
    job cannot run isolated, and RuntimeError when it fails there."""
    if job not in JOBS:
        raise ValueError("unknown job")
    if os.geteuid() == 0:
        raise Unavailable("isolated jobs do not run as root")
    kind = backend()
    if kind is None:
        raise Unavailable("no isolation available")
    if kind == "container" and not network_absent():
        raise Unavailable("the container has a network")
    work = Path(tempfile.mkdtemp(prefix="lounge-job-"))
    try:
        (work / "home").mkdir()
        (work / "out").mkdir()
        source = work / "input.json"
        source.write_text(json.dumps(payload, ensure_ascii=False))
        source.chmod(0o400)
        env = dict(
            PATH="/usr/bin:/bin",
            HOME=str(work / "home"),
            TMPDIR=str(work / "out"),
            LANG="C.UTF-8",
            PYTHONDONTWRITEBYTECODE="1",
            LANGSMITH_TRACING="false",
            LANGCHAIN_TRACING_V2="false",
            LOUNGE_SANDBOXED="1",
        )
        package, readable = readable_paths(work)
        libraries = [sysconfig.get_paths()[k] for k in ("purelib", "platlib")]
        env["PYTHONPATH"] = os.pathsep.join(dict.fromkeys([str(package), *libraries]))
        command = [sys.executable, "-c", WORKER, job, str(source)]
        if kind == "sandbox-exec":
            denied = [Path(p).resolve() for p in deny]
            command = ["sandbox-exec", "-p", profile(work, readable, denied), *command]
        elif kind == "bwrap":
            # Only what is listed is mounted, so a denied folder is simply absent.
            # Interpreter prefixes are left out: they hold bin folders.
            prefixes = {
                Path(sys.prefix).resolve(),
                Path(sys.base_prefix).resolve(),
                Path(sys.executable).resolve().parent,
            }
            shown = [
                p
                for p in readable
                if p not in prefixes
                and not any(Path(p).is_relative_to(Path(d).resolve()) for d in deny)
            ]
            command = [
                *bwrap_args(work, [*shown, interpreter()]),
                interpreter(),
                *command[1:],
            ]
        started = time.monotonic()
        try:
            done = subprocess.run(
                command,
                env=env,
                cwd=work,
                stdin=subprocess.DEVNULL,
                capture_output=True,
                timeout=LIMITS["wall_seconds"],
                preexec_fn=limit,
            )
        except subprocess.TimeoutExpired as e:
            raise RuntimeError("isolated job timed out") from e
        if done.returncode != 0:
            tail = done.stderr.decode(errors="replace").strip().splitlines()[-1:] or [
                ""
            ]
            raise RuntimeError(
                f"isolated job failed ({done.returncode}): {tail[0][:200]}"
            )
        result = json.loads(done.stdout)
        result.setdefault(
            "_isolation",
            dict(backend=kind, seconds=round(time.monotonic() - started, 2)),
        )
        return result
    finally:
        shutil.rmtree(work, ignore_errors=True)


# The worker reads only its input file and writes JSON to stdout. It imports the job's code after the sandbox is
# in place, so a job never runs with the host's permissions.
WORKER = r"""
import json, sys
job, path = sys.argv[1], sys.argv[2]
payload = json.loads(open(path).read())
from lounge.sandbox import job_main
print(json.dumps(job_main(job, payload), ensure_ascii=False))
"""


def job_main(job, payload):
    if job == "probe":
        return probe(payload)
    if job == "attachment_text":
        return attachment_text(payload)
    if job == "policy_preview":
        return policy_preview(payload)
    raise ValueError("unknown job")


def attachment_text(payload):
    """Text of a synthetic attachment: a PDF given as base64, or plain text. Nothing in it is followed."""
    import base64
    import io

    data = base64.b64decode(payload["data"])
    if payload["suffix"] == ".pdf":
        from pypdf import PdfReader

        text = "\n".join(
            page.extract_text() or "" for page in PdfReader(io.BytesIO(data)).pages
        )
    else:
        text = data.decode("utf-8", errors="replace")
    return dict(text=text[: payload.get("limit", 20000)])


def policy_preview(payload):
    """Replays each event under the current and the proposed flow, in a throwaway ledger inside the job folder."""
    from lounge.graph.improve import dev_scores, replay

    base, after = payload["base"], payload["after"]
    rows = []
    for event in payload["events"]:
        old, new = replay(base, event), replay(after, event)
        rows.append(
            dict(
                event_id=event["id"],
                before=old["output"],
                after=new["output"],
                old_path=old["nodes"],
                new_path=new["nodes"],
            )
        )
    count, before, later = dev_scores(base, after)
    return dict(rows=rows, dev=[count, before, later])


def probe(payload):
    """What the job could reach: used by the isolation tests only."""
    seen = {}
    for name, path in payload.get("read", {}).items():
        try:
            Path(path).read_bytes()
            seen[name] = "read"
        except OSError as e:
            seen[name] = type(e).__name__
    for name, path in payload.get("write", {}).items():
        try:
            Path(path).write_text("x")
            seen[name] = "written"
        except OSError as e:
            seen[name] = type(e).__name__
    for name, address in payload.get("connect", {}).items():
        try:
            if isinstance(address, str):
                s = socket.socket(socket.AF_UNIX)
                s.settimeout(2)
                s.connect(address)
            else:
                s = socket.create_connection(tuple(address), timeout=2)
            s.close()
            seen[name] = "connected"
        except OSError as e:
            seen[name] = type(e).__name__
    for name, argv in payload.get("exec", {}).items():
        try:
            subprocess.run(argv, capture_output=True, timeout=5, check=False)
            seen[name] = "ran"
        except (OSError, subprocess.SubprocessError) as e:
            seen[name] = type(e).__name__
    seen["env"] = sorted(
        k for k in os.environ if k.endswith(("KEY", "TOKEN", "SECRET"))
    )
    seen["home"] = os.environ.get("HOME")
    if payload.get("spin"):
        while True:
            pass
    if payload.get("allocate_mb"):
        seen["allocated"] = len(bytearray(payload["allocate_mb"] * 1024 * 1024))
    return seen
