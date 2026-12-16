"""Isolated jobs: work on untrusted input in a separate, unprivileged process that cannot reach the network, write
outside its own temporary folder, read the user's home, the ledger or credentials, or run other programs.

Only the named jobs below run there; no shell and no host command is exposed. Input is handed over as a read-only
file and the result comes back as JSON on stdout. When isolation cannot be set up or verified the job does not run
in the host instead: the caller holds the action. The temporary folder is removed when the job ends.

Backends:
- macOS: sandbox-exec, with a profile that denies the network, running other programs, writes outside the job
  folder and reads in the home folder other than the interpreter, the package and its data.
- Linux: Landlock and seccomp, set in the job process before the interpreter starts. The job may open only the
  system libraries, the interpreter, the package and its data (read) and its job folder (read and write), may run
  only the interpreter, and gets no socket at all. No privilege, namespace or host setting is needed or changed;
  where the kernel or a container's profile lacks either mechanism the job is held.
CPU time, memory, file size and open files are limited everywhere, and the environment is reduced to a temporary
HOME and TMPDIR with no keys or tokens.
"""

import functools
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import sysconfig
import tempfile
import threading
import time
from pathlib import Path

JOBS = ("attachment_text", "policy_preview", "probe")
LIMITS = dict(cpu_seconds=60, memory_mb=1536, file_mb=64, files=128, wall_seconds=120)


class Unavailable(RuntimeError):
    """Isolation could not be set up or confirmed; the action waits instead of running in the host."""


# Linux: Landlock limits which files the job may open or run, and a seccomp filter refuses every socket. Neither
# needs a privilege, a namespace or a change to the host's settings; where the kernel lacks them the job is held.
SYSCALL = dict(
    x86_64=(0xC000003E, 41), aarch64=(0xC00000B7, 198)
)  # (audit arch, socket)
RULESET, ADD_RULE, RESTRICT = 444, 445, 446  # the same on x86_64 and aarch64
FS = dict(
    execute=1 << 0,
    write=1 << 1,
    read=1 << 2,
    read_dir=1 << 3,
    remove_dir=1 << 4,
    remove_file=1 << 5,
    make_char=1 << 6,
    make_dir=1 << 7,
    make_reg=1 << 8,
    make_sock=1 << 9,
    make_fifo=1 << 10,
    make_block=1 << 11,
    make_sym=1 << 12,
)
LIBRARIES = (
    "/usr/lib",
    "/usr/lib64",
    "/lib",
    "/lib64",
    "/usr/share/zoneinfo",
    "/etc/ld.so.cache",
)


def libc():
    import ctypes

    lib = ctypes.CDLL(None, use_errno=True)
    lib.syscall.restype = ctypes.c_long
    return lib


def landlock_abi():
    import ctypes
    import platform

    if not sys.platform.startswith("linux") or platform.machine() not in SYSCALL:
        return 0
    found = libc().syscall(RULESET, None, ctypes.c_size_t(0), ctypes.c_uint32(1))
    return max(int(found), 0)


def handled(abi):
    rights = sum(FS.values())
    if abi >= 2:
        rights |= 1 << 13  # refer
    if abi >= 3:
        rights |= 1 << 14  # truncate
    if abi >= 5:
        rights |= 1 << 15  # ioctl on devices
    return rights


def confine(grants):
    """Applied in the job process before the interpreter starts: no new privileges, only the granted paths, and no
    sockets. grants maps a path to the rights it gets."""
    import ctypes
    import platform

    lib = libc()
    abi = landlock_abi()
    if abi < 1 or lib.prctl(38, 1, 0, 0, 0) != 0:  # PR_SET_NO_NEW_PRIVS
        os._exit(70)
    rights = handled(abi)
    attr = ctypes.c_uint64 * (2 if abi >= 4 else 1)
    values = (
        attr(rights, 3) if abi >= 4 else attr(rights)
    )  # with ABI 4 also TCP bind and connect
    ruleset = lib.syscall(
        RULESET,
        ctypes.byref(values),
        ctypes.c_size_t(ctypes.sizeof(values)),
        ctypes.c_uint32(0),
    )
    if ruleset < 0:
        os._exit(71)

    class Beneath(ctypes.Structure):
        _pack_ = 1
        _fields_ = [("allowed", ctypes.c_uint64), ("parent", ctypes.c_int32)]

    files = FS["execute"] | FS["write"] | FS["read"] | (1 << 14 if abi >= 3 else 0)
    for path, allowed in grants.items():
        try:
            fd = os.open(path, os.O_PATH | os.O_CLOEXEC)
        except OSError:
            continue
        if not os.path.isdir(path):
            allowed &= files
        rule = Beneath(allowed & rights, fd)
        if lib.syscall(ADD_RULE, ruleset, 1, ctypes.byref(rule), 0) != 0:
            os._exit(72)
        os.close(fd)
    if lib.syscall(RESTRICT, ruleset, 0) != 0:
        os._exit(73)
    arch, socket_nr = SYSCALL[platform.machine()]

    class Filter(ctypes.Structure):
        _fields_ = [
            ("code", ctypes.c_uint16),
            ("jt", ctypes.c_uint8),
            ("jf", ctypes.c_uint8),
            ("k", ctypes.c_uint32),
        ]

    class Program(ctypes.Structure):
        _fields_ = [("len", ctypes.c_uint16), ("filter", ctypes.POINTER(Filter))]

    allow, refuse, kill = (
        0x7FFF0000,
        0x00050000 | 1,
        0x80000000,
    )  # ALLOW, ERRNO(EPERM), KILL_PROCESS
    program = (Filter * 7)(
        Filter(0x20, 0, 0, 4),  # load arch
        Filter(0x15, 1, 0, arch),  # this machine's arch
        Filter(0x06, 0, 0, kill),
        Filter(0x20, 0, 0, 0),  # load syscall number
        Filter(0x15, 0, 1, socket_nr),
        Filter(0x06, 0, 0, refuse),
        Filter(0x06, 0, 0, allow),
    )
    prog = Program(len(program), program)
    if (
        lib.prctl(22, 2, ctypes.byref(prog), 0, 0) != 0
    ):  # PR_SET_SECCOMP, SECCOMP_MODE_FILTER
        os._exit(74)


def linux_grants(work, readable):
    read = FS["read"] | FS["read_dir"]
    grants = {p: read for p in (*LIBRARIES, *map(str, readable)) if os.path.exists(p)}
    run = interpreter()
    grants[run] = FS["read"] | FS["execute"]
    for loader in Path("/").glob("lib*/ld-linux*"):
        grants[str(loader.resolve())] = FS["read"] | FS["execute"]
    for loader in Path("/usr").glob("lib*/ld-linux*"):
        grants[str(loader.resolve())] = FS["read"] | FS["execute"]
    for dev in ("/dev/null", "/dev/urandom"):
        grants[dev] = FS["read"] | FS["write"]
    # Everything but running a file or making a device, renaming and truncating included (SQLite's journal).
    others = sum(
        v for k, v in FS.items() if k not in ("execute", "make_char", "make_block")
    )
    grants[str(work)] = others | (1 << 13) | (1 << 14)
    return grants


@functools.cache
def landlock_works():
    """A trial job: the kernel and, inside a container, its seccomp profile must allow both mechanisms."""
    if landlock_abi() < 1:
        return False
    try:
        with tempfile.TemporaryDirectory() as work:
            grants = linux_grants(work, readable_paths(work)[1])
            done = subprocess.run(
                [interpreter(), "-c", "open('/etc/hostname').read()"],
                capture_output=True,
                timeout=20,
                preexec_fn=lambda: confine(grants),
            )
        # The trial must fail, and fail on the denied read: then the rules are in force.
        return done.returncode == 1 and b"PermissionError" in done.stderr
    except (OSError, subprocess.SubprocessError):
        return False


def interpreter():
    """The real interpreter file. Under bubblewrap the job runs it directly, with the virtual environment's libraries
    on its path, so neither the environment's bin folder nor the system's is mounted."""
    return str(Path(sys.executable).resolve())


def backend():
    if sys.platform == "darwin" and shutil.which("sandbox-exec"):
        return "sandbox-exec"
    if sys.platform.startswith("linux") and landlock_works():
        return "landlock"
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


# What a job on macOS may read besides its own inputs: the system's libraries and data and the few devices Python
# opens. Everything else, inside the home folder or not, is denied; listing metadata stays allowed so paths resolve.
MAC_SYSTEM = (
    "/System",
    "/usr/lib",
    "/usr/share",
    "/Library/Apple",
    "/private/var/db/dyld",
    "/private/var/db/timezone",
    "/dev/null",
    "/dev/urandom",
    "/dev/random",
    "/dev/dtracehelper",
)


@functools.cache
def mac_libraries():
    """Folders of the shared libraries the interpreter and its compiled modules link to outside the system, such
    as Homebrew's. Only those folders are added; the rest of their prefix stays unreadable."""
    paths = sysconfig.get_paths()
    binaries = [str(Path(sys.executable).resolve())]
    for key in ("stdlib", "platstdlib", "platlib", "purelib"):
        root = Path(paths[key])
        binaries += [str(p) for p in root.rglob("*.so")] + [
            str(p) for p in root.rglob("*.dylib")
        ]
    found = set()
    for start in range(0, len(binaries), 200):
        listed = subprocess.run(
            ["/usr/bin/otool", "-L", *binaries[start : start + 200]],
            capture_output=True,
            text=True,
        ).stdout
        for line in listed.splitlines():
            name = line.strip().split(" (compatibility")[0]
            if (
                line.startswith(("\t", " "))
                and name.startswith("/")
                and not name.startswith(("/usr/lib/", "/System/"))
            ):
                found.add(str(Path(name).parent))
                found.add(str(Path(name).resolve().parent))
    return sorted(found)


def profile(work, readable, denied):
    def q(p):
        return json.dumps(str(Path(p).resolve()))

    allowed = [*MAC_SYSTEM, *mac_libraries(), *map(str, readable), str(work)]
    lines = [
        "(version 1)",
        "(allow default)",
        "(deny network*)",
        "(deny process-exec)",
        f"(allow process-exec (literal {q(sys.executable)}) (literal {q(Path(sys.executable).resolve())}))",
        "(deny file-write*)",
        f'(allow file-write* (subpath {q(work)}) (literal "/dev/null") (literal "/dev/dtracehelper"))',
        '(deny file-read* (subpath "/"))',
        "(allow file-read-metadata)",
        '(allow file-read* (literal "/") '
        + " ".join(f"(subpath {q(p)})" for p in allowed)
        + ")",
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


def resident_mb(pid):
    found = subprocess.run(
        ["/bin/ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True
    ).stdout.strip()
    return int(found) / 1024 if found.isdigit() else 0


def peak_mb(usage):
    """ru_maxrss is in bytes on macOS and in KiB on Linux."""
    return usage.ru_maxrss / (1024 * 1024 if sys.platform == "darwin" else 1024)


def watch(job_process, kind, started):
    """Wait for a job within the wall clock. macOS does not enforce an address space limit, so there the parent
    reads the job's resident memory every fifth of a second and stops it above the limit."""
    out, err = [], []
    readers = [
        threading.Thread(target=lambda s=s, b=b: b.append(s.read()), daemon=True)
        for s, b in ((job_process.stdout, out), (job_process.stderr, err))
    ]
    for t in readers:
        t.start()
    reason = None
    usage = None
    while True:
        # wait4 reports the job's own peak memory when it ends: a job too short for a sample is still measured.
        pid, status, usage = os.wait4(job_process.pid, os.WNOHANG)
        if pid:
            job_process.returncode = os.waitstatus_to_exitcode(status)
            break
        if time.monotonic() - started > LIMITS["wall_seconds"]:
            reason = "isolated job timed out"
        elif (
            kind == "sandbox-exec"
            and resident_mb(job_process.pid) > LIMITS["memory_mb"]
        ):
            reason = "isolated job used too much memory"
        if reason:
            try:
                os.killpg(job_process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            job_process.wait()
            break
        time.sleep(0.2)
    for t in readers:
        t.join(5)
    if reason:
        raise RuntimeError(reason)
    if usage is not None and peak_mb(usage) > LIMITS["memory_mb"]:
        # It ended between two samples, over its limit: what it returned is not used.
        raise RuntimeError(
            "isolated job went over its memory limit; its result is not used"
        )
    return subprocess.CompletedProcess(
        job_process.args,
        job_process.returncode,
        (out or [b""])[0],
        (err or [b""])[0],
    )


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
        grants = None
        if kind == "landlock":
            shown = [
                p
                for p in readable
                if not any(Path(p).is_relative_to(Path(d).resolve()) for d in deny)
            ]
            grants = linux_grants(work, shown)
            command = [interpreter(), *command[1:]]
        started = time.monotonic()
        job_process = subprocess.Popen(
            command,
            env=env,
            cwd=work,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            preexec_fn=lambda: (limit(), grants is not None and confine(grants)),
        )
        done = watch(job_process, kind, started)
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
