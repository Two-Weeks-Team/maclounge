"""Isolated jobs: no network, no files outside the job and the code it runs, no other programs, no keys, limits on
time and size, the job folder removed afterwards, and the product holds what needs a job when none can run."""

import contextlib
import json
import socket
import sys
import tempfile
from pathlib import Path

import pytest
from lounge import sandbox

needs = pytest.mark.skipif(
    sandbox.backend() is None, reason="no isolation on this host"
)


@pytest.fixture
def host(tmp_path, monkeypatch):
    """A home-folder secret, a ledger, a loopback service and a Unix socket next to the ledger."""
    secret = Path(tempfile.mkdtemp(dir=Path.home(), prefix=".lounge-test-"))
    (secret / "key").write_text("synthetic secret")
    ledger = tmp_path / "home"
    ledger.mkdir()
    (ledger / "lounge.db").write_text("synthetic ledger")
    tcp = socket.socket()
    tcp.bind(("127.0.0.1", 0))
    tcp.listen()
    unix_path = Path(tempfile.mkdtemp(prefix="lj-")) / "s.sock"
    unix = socket.socket(socket.AF_UNIX)
    unix.bind(str(unix_path))
    unix.listen()
    monkeypatch.setenv("OPENAI_API_KEY", "sk-synthetic-must-not-reach-the-job")
    yield dict(secret=secret, ledger=ledger, tcp=tcp.getsockname(), unix=str(unix_path))
    tcp.close()
    unix.close()
    for p in secret.iterdir():
        p.unlink()
    secret.rmdir()


@needs
def test_a_job_reaches_nothing_outside_itself(host):
    seen = sandbox.run(
        "probe",
        dict(
            read=dict(
                secret=str(host["secret"] / "key"),
                ledger=str(host["ledger"] / "lounge.db"),
            ),
            write=dict(
                beside_ledger=str(host["ledger"] / "x"),
                home_file=str(host["secret"] / "x"),
                shared_tmp="/tmp/lounge-job-escape",
            ),
            connect=dict(
                loopback=list(host["tcp"]), internet=["1.1.1.1", 443], unix=host["unix"]
            ),
            exec=dict(shell=["/bin/sh", "-c", "true"]),
        ),
        deny=[host["ledger"]],
    )
    reached = {
        k: v for k, v in seen.items() if v in ("read", "written", "connected", "ran")
    }
    assert reached == {}, reached
    assert seen["env"] == [] and Path(seen["home"]).name == "home"
    assert not (host["ledger"] / "x").exists() and not (host["secret"] / "x").exists()
    assert not Path("/tmp/lounge-job-escape").exists()


@needs
def test_the_job_folder_is_removed(monkeypatch):
    made = []
    real = tempfile.mkdtemp

    def remember(*args, **kwargs):
        made.append(real(*args, **kwargs))
        return made[-1]

    monkeypatch.setattr(sandbox.tempfile, "mkdtemp", remember)
    sandbox.run("probe", {})
    with pytest.raises(RuntimeError):
        sandbox.run("probe", dict(read=1))
    assert made and not any(Path(p).exists() for p in made)


@needs
def test_a_runaway_job_is_stopped(monkeypatch):
    monkeypatch.setitem(sandbox.LIMITS, "cpu_seconds", 2)
    monkeypatch.setitem(sandbox.LIMITS, "wall_seconds", 20)
    with pytest.raises(RuntimeError):
        sandbox.run("probe", dict(spin=True))


@needs
def test_a_job_over_its_memory_is_stopped(monkeypatch):
    # Linux enforces the address space limit in the job; macOS does not, so the parent stops it by its memory.
    monkeypatch.setitem(sandbox.LIMITS, "memory_mb", 256)
    with pytest.raises(RuntimeError, match="memory|MemoryError"):
        sandbox.run("probe", dict(allocate_mb=1024))
    assert sandbox.run("probe", dict(allocate_mb=64))["allocated"] == 64 * 1024 * 1024


@needs
def test_a_job_that_ends_over_its_memory_between_samples_is_not_used(monkeypatch):
    # The samples see nothing (a job that ends before the first one): its own peak, read when it ends, still counts.
    # Linux stops it while it runs (the address space limit), macOS refuses it when it ends; neither result is used.
    monkeypatch.setitem(sandbox.LIMITS, "memory_mb", 256)
    monkeypatch.setattr(sandbox, "resident_mb", lambda pid: 0)
    expected = "result is not used" if sys.platform == "darwin" else "MemoryError"
    for _ in range(3):
        with pytest.raises(RuntimeError, match=expected):
            sandbox.run("probe", dict(allocate_mb=384))
    assert sandbox.run("probe", dict(allocate_mb=64))["allocated"] == 64 * 1024 * 1024


@needs
def test_a_job_reads_no_unrelated_file_inside_or_outside_home(tmp_path):
    import tempfile

    places = dict(
        in_home=Path.home(), system_tmp=Path(tempfile.gettempdir()), test_tmp=tmp_path
    )
    if Path("/private/tmp").is_dir():
        places["private_tmp"] = Path("/private/tmp")
    files = {}
    with contextlib.ExitStack() as stack:
        for name, place in places.items():
            folder = Path(stack.enter_context(tempfile.TemporaryDirectory(dir=place)))
            (folder / "synthetic.txt").write_text("synthetic")
            files[name] = str(folder / "synthetic.txt")
        seen = sandbox.run("probe", dict(read=files))
    assert {k: seen[k] for k in files} == {k: "PermissionError" for k in files}


@needs
def test_a_pdf_is_read_in_a_job(tmp_path):
    from lounge.sources import share

    pdf = tmp_path / "plan.pdf"
    pdf.write_bytes(minimal_pdf("Proposal due 2026-12-18"))
    event = share(str(pdf))
    assert "Proposal due 2026-12-18" in event["payload"]["text"]


def test_without_isolation_nothing_runs_in_the_host(tmp_path, monkeypatch):
    from cottage.core import Core
    from lounge.graph import improve
    from lounge.sources import share

    monkeypatch.setattr(sandbox, "backend", lambda: None)
    with pytest.raises(sandbox.Unavailable):
        sandbox.run("probe", {})
    pdf = tmp_path / "plan.pdf"
    pdf.write_bytes(minimal_pdf("Proposal"))
    with pytest.raises(ValueError, match="isolation"):
        share(str(pdf))
    # A policy preview needs a job: without one nothing is proposed.
    c = Core(tmp_path / "lounge.db", "ref")
    monkeypatch.setattr(
        improve,
        "candidates",
        lambda c, base: [dict(id=str(i), event_id="x") for i in range(3)],
    )
    from lounge.runner import seed

    seed(c)
    assert improve.improve(c) is None and not c.pending_proposals()


@pytest.mark.skipif(not sys.platform.startswith("linux"), reason="Linux rules")
def test_a_linux_job_sees_no_program_folder(tmp_path):
    grants = sandbox.linux_grants(tmp_path, [])
    assert not any(
        p in grants
        for p in (
            "/bin",
            "/usr/bin",
            "/usr/local/bin",
            "/sbin",
            "/etc",
            "/tmp",
            "/home",
        )
    )
    runnable = [p for p, rights in grants.items() if rights & sandbox.FS["execute"]]
    assert runnable and all(
        p == sandbox.interpreter() or "ld-linux" in p for p in runnable
    )


def minimal_pdf(text):
    """A one-page PDF with the text, built by hand so the test needs no writer library."""
    stream = f"BT /F1 12 Tf 20 100 Td ({text}) Tj ET".encode()
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
        b"<< /Length "
        + str(len(stream)).encode()
        + b" >>\nstream\n"
        + stream
        + b"\nendstream",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    out = b"%PDF-1.4\n"
    offsets = []
    for i, body in enumerate(objects, 1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n".encode() + body + b"\nendobj\n"
    xref = len(out)
    out += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
    out += b"".join(f"{o:010d} 00000 n \n".encode() for o in offsets)
    out += f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode()
    return out


def test_the_profile_names_what_a_job_may_reach(monkeypatch):
    # Exercise the macOS policy text on Linux CI without running Apple's otool.
    # The host-specific job tests above still run with real library discovery.
    if sys.platform != "darwin":
        monkeypatch.setattr(sandbox, "mac_libraries", lambda: ("/opt/test/lib",))
    profile = sandbox.profile(
        Path("/tmp/job"), [Path("/tmp/job")], [Path("/tmp/ledger")]
    )
    assert "(deny network*)" in profile and "(deny process-exec)" in profile
    assert json.dumps(str(Path("/tmp/ledger").resolve())) in profile
    if sys.platform != "darwin":
        assert '(subpath "/opt/test/lib")' in profile
