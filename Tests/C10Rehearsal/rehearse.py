"""Build isolated readers for synthetic records. Never open an installed ledger."""

import argparse
import base64
import json
import os
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
ORIGINAL = "2f92e634214b723296e2af42b361e61d56e3b300"
EXTENDED = "689be65ddde423f861d615d8ef7978e22158d011"
OFFER = "11111111-2222-4333-8444-5555555555AB"


def encode(value):
    return json.dumps(value, sort_keys=True, indent=2, separators=(",", " : ")).encode()


def receipt(outcome):
    # Opaque to the format reader. The product sample tests check typed C7/C8 projections.
    value = dict(id=OFFER, target="sample", approve="kept" not in outcome, outcome=outcome,
                 root=dict(path="sample", device=1, inode=2),
                 scope=dict(root="sample/", revision=9, registration="sample-pair"))
    return {OFFER: base64.b64encode(encode(value)).decode()}


def protect(record):
    names = ("phoneResults", "phoneReturns", "hostSequence", "hostStamps")
    return {**record, "version": 3, "protectedFields": [k for k in names if k in record]}


def samples():
    plain = dict(version=1, cleaned=[dict(folder="synthetic-old", allocated=150, at="2030-01-15T00:00:00Z")])
    refusal = dict(plain, hostSequence=1, phoneResults=receipt({"kept": {}}))
    paths = ["sample/A", "sample/B"]
    rows = [dict(original=p, trashed="shelf/" + p, fingerprint="sample") for p in paths]
    times = dict(proposed=dict(at="1970-01-01T00:01:50Z", sequence=9),
                 moved=dict(at="1970-01-01T00:02:04Z", sequence=10))
    move = dict(cache="sample", at=-978307076, allocated=800, freeBefore=90, freeAfter=91,
                planned=paths, regenerated=False, moved=rows)
    book = dict(version=1, cleaned=[], hostSequence=12, hostStamps={OFFER: times},
                phoneResults=receipt({"moved": {"_0": move}}))
    returned = dict(book, cleaned=[dict(plain["cleaned"][0], folder="sample-A")], phoneReturns={
        OFFER: dict(generation=2, inFlight=[], finished=[0, 1])}, hostStamps={OFFER: dict(
            times, restored={str(i): dict(at="1970-01-01T00:03:00Z", sequence=11+i) for i in range(2)})})
    pending = dict(returned, phoneReturns={OFFER: dict(generation=2, inFlight=[1], finished=[0])},
                   hostStamps={OFFER: dict(times, restored={"0": returned["hostStamps"][OFFER]["restored"]["0"]})})
    guarded = protect(book)
    return {
        "plain": plain, "plain-roundtrip": plain, "refusal": refusal, "refusal-stripped": plain,
        "returned": returned, "returned-stripped": dict(version=1, cleaned=returned["cleaned"]),
        "in-progress": pending, "protected-progress": protect(pending),
        "protected-refusal": protect(refusal), "protected-after-attempt": protect(refusal),
        "proposal-only": protect(dict(version=1, cleaned=[], hostSequence=1)),
        "move": book, "protected-move": guarded,
        "partial-move": dict(guarded, phoneResults=receipt({"moved": {"_0": dict(move, moved=rows[:1])}})),
        "no-completion": dict(guarded, hostStamps={OFFER: dict(proposed=times["proposed"])}),
        "v1-future": dict(book, notAField=True), "v3-future": dict(guarded, notAField=True),
        "v2": dict(guarded, version=2), "v4": dict(guarded, version=4),
        "v3-partial": dict(guarded, protectedFields=["phoneResults"]),
        "v3-missing": {k: v for k, v in guarded.items() if k != "hostSequence"},
        "v3-empty": dict(guarded, phoneResults={}), "damaged": b"{",
    }


def build(folder, role, revision=None):
    package = folder / role
    sources = package / "Sources/Read"
    sources.mkdir(parents=True)
    dependency = package / "Library"
    if revision:
        # Local commits only. Never check out, run or edit a historical app.
        dependency.mkdir()
        archive = folder / (role + ".tar")
        subprocess.run(["git", "archive", "--format=tar", "-o", archive, revision,
                        "Package.swift", "Sources", "Tests"], cwd=ROOT, check=True)
        subprocess.run(["tar", "-xf", archive, "-C", dependency], check=True)
    else:
        dependency.symlink_to(ROOT, target_is_directory=True)
    (sources / "CacheRetentionRead.swift").write_bytes((HERE / "CacheRetentionRead.swift").read_bytes())
    (package / "Package.swift").write_text(f"""// swift-tools-version: 5.10
import PackageDescription
let package = Package(name: "Read", platforms: [.macOS(.v14)],
  dependencies: [.package(path: "Library")],
  targets: [.executableTarget(name: "Read",
    dependencies: [.product(name: "MacFreeSpace", package: "Library")],
    swiftSettings: [.define("{role}")])])
""")
    args = ["swift", "build", "--package-path", package, "-j", "1"]
    subprocess.run(args + ["--product", "Read"], check=True)
    path = subprocess.check_output(args + ["--show-bin-path"], text=True).strip()
    return Path(path) / "Read"


def run(folder, history):
    inputs = folder / "SyntheticRetentionInputs"
    inputs.mkdir()
    for name, value in samples().items():
        (inputs / (name + ".sample")).write_bytes(value if isinstance(value, bytes) else encode(value))
    if history:
        old = build(folder, "ORIGINAL_V1", ORIGINAL)
        extended = build(folder, "EXTENDED_V1", EXTENDED)
    candidate = build(folder, "RETAINED_V3")
    stages = [("candidate", candidate)]
    if history:
        stages = [("original", old), ("extended", extended), *stages,
                  ("rollback check", old), ("candidate resume", candidate)]
    results = {}
    for stage, reader in stages:
        print("STAGE", stage, flush=True)
        probe = subprocess.run([reader, inputs], stdout=subprocess.PIPE, text=True)
        result = probe.stdout
        print(result, end="", flush=True)
        if probe.returncode:
            raise SystemExit(probe.returncode)
        if result != results.setdefault(reader, result):
            raise SystemExit("HOLD: different values after reopening")
    # A missing copy must never be interpreted as a fresh, empty ledger.
    incomplete = folder / "incomplete" / inputs.name
    incomplete.mkdir(parents=True)
    missing = subprocess.run([candidate, incomplete], stdout=subprocess.PIPE, text=True)
    if missing.returncode != 4 or not missing.stdout.startswith("HOLD "):
        raise SystemExit("Unexpected acceptance of incomplete evidence")
    print("PASS missing input refused")
    print("HOLD: format checks cannot certify a paired rollback or authorize a retry.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--history", action="store_true", help="also build the two pinned local Git revisions")
    args = parser.parse_args()
    os.environ["GIT_NO_LAZY_FETCH"] = "1"
    if args.history:
        for revision in (ORIGINAL, EXTENDED):
            check = subprocess.run(["git", "cat-file", "-e", revision + "^{commit}"],
                                   cwd=ROOT, stderr=subprocess.DEVNULL)
            if check.returncode:
                raise SystemExit(f"HOLD: missing local reader commit {revision}")
    with tempfile.TemporaryDirectory(prefix="c10-") as scratch:
        folder = Path(scratch).resolve()
        os.environ["TMPDIR"] = str(folder)
        os.environ["CLANG_MODULE_CACHE_PATH"] = str(folder / "modules")
        run(folder, args.history)
