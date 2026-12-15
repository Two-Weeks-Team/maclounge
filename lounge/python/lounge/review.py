"""Local-only, independent rating forms. No model or synthetic answer key."""

import argparse
import json
import os
import re
from collections import Counter
from pathlib import Path

from cottage.core import canonical, require, scrub, sha

from .collection import check
from .quality import kappa, personas

COUNTS = {"reading": 50, "meeting": 30, "focus": 20, "hard": 20}
CHOICES = {"act", "hold", "ask", "silent"}


def extra(path):
    cases = []
    for line in path.read_text().splitlines():
        row = json.loads(line)
        require(
            set(row) == {"id", "category", "title", "text"}, "unexpected private fields"
        )
        require(
            row["category"] in ("meeting", "focus", "hard")
            and re.fullmatch(row["category"] + "-[0-9]+", row["id"]),
            "private case identifier",
        )
        for name in ("title", "text"):
            value = row[name]
            require(
                isinstance(value, str) and value.strip() and value == scrub(value)[0],
                "check de-identification",
            )
        cases.append(row)
    return cases


def public_cases(folder):
    return [
        dict(
            id=r["id"],
            category="reading",
            title=scrub(r["title"])[0],
            source=r["url"],
            text=scrub((folder / (r["id"] + ".txt")).read_text())[0],
        )
        for r in check(folder)
    ]


def keys(cases):
    return [(r["id"], i) for i in range(1, 5) for r in cases]


def prepare(root, cases):
    counts = Counter(c["category"] for c in cases)
    require(
        cases
        and len({r["id"] for r in cases}) == len(cases)
        and all(n <= COUNTS[k] for k, n in counts.items()),
        "case count",
    )
    root.mkdir(mode=0o700, parents=True, exist_ok=False)
    corpus = "".join(canonical(row) + "\n" for row in cases)
    profiles = personas()
    (root / "cases.jsonl").write_text(corpus)
    (root / "profiles.json").write_text(canonical(profiles))
    batch = sha(corpus + canonical(profiles))
    for who in ("A", "B"):
        sheet = {
            "batch": batch,
            "reviewer": who,
            "ratings": [dict(id=id, profile=i, decision=None) for id, i in keys(cases)],
        }
        (root / (who + ".template.json")).write_text(canonical(sheet))
        payload = canonical(dict(sheet=sheet, cases=cases, profiles=profiles)).replace(
            "<", "\\u003c"
        )
        page = (
            Path(__file__)
            .with_name("review.html")
            .read_text()
            .replace("%%DATA%%", payload)
        )
        (root / (who + ".html")).write_text(page)
    return dict(batch=batch, counts=counts, ratings_per_person=len(cases) * 4)


def compare(root):
    corpus = (root / "cases.jsonl").read_text()
    batch = sha(corpus + (root / "profiles.json").read_text())
    cases = [json.loads(line) for line in corpus.splitlines()]

    def read(who):
        path = root / (who + ".json")
        require(path.exists(), "missing review " + who)
        sheet = json.loads(path.read_text())
        require(
            sheet["reviewer"] == who and sheet["batch"] == batch,
            "wrong reviewer slot or source version",
        )
        values = sheet["ratings"]
        require(
            [(v["id"], v["profile"]) for v in values] == keys(cases),
            "incomplete or reordered sheet",
        )
        require(all(v["decision"] in CHOICES for v in values), "unfinished ratings")
        return [r["decision"] for r in values]

    a, b = read("A"), read("B")
    disputes = [
        dict(key=f"{id}/{profile}", a=x, b=y)
        for (id, profile), x, y in zip(keys(cases), a, b)
        if x != y
    ]

    def agreement(i):
        sample = slice(i * len(cases), (i + 1) * len(cases))
        x, y = a[sample], b[sample]
        return kappa(x, y) if len(set(x + y)) > 1 else None

    return dict(
        batch=batch,
        rated=len(a),
        disputes=disputes,
        by_profile={str(i + 1): agreement(i) for i in range(4)},
    )


def seal(root, consensus):
    report = compare(root)
    require(
        set(consensus) == {r["key"] for r in report["disputes"]}
        and all(x in CHOICES for x in consensus.values()),
        "all and only disputes require consensus",
    )
    cases = [json.loads(x) for x in (root / "cases.jsonl").read_text().splitlines()]
    rows = json.loads((root / "A.json").read_text())["ratings"]
    for row in rows:
        key = f"{row['id']}/{row['profile']}"
        if key in consensus:
            row["decision"] = consensus[key]
    content = canonical(dict(batch=report["batch"], ratings=rows)) + "\n"
    with (root / "consensus.json").open("x") as out:
        out.write(content)
    with (root / "SHA256SUMS").open("x") as out:
        for name in (
            "cases.jsonl",
            "profiles.json",
            "A.json",
            "B.json",
            "consensus.json",
        ):
            print(sha((root / name).read_text()), " " + name, file=out)
    return dict(
        count=len(rows),
        complete_set=Counter(c["category"] for c in cases) == COUNTS,
        sha256=sha(content),
    )


if __name__ == "__main__":
    os.umask(0o077)
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("op", choices=("prepare", "compare", "seal"))
    p.add_argument("root", type=Path)
    p.add_argument("--public", type=Path)
    p.add_argument("--extra", type=Path)
    p.add_argument("--consensus", type=Path)
    args = p.parse_args()
    if args.op == "prepare":
        require(args.public, "--public required")
        result = prepare(
            args.root,
            public_cases(args.public) + (extra(args.extra) if args.extra else []),
        )
    elif args.op == "compare":
        result = compare(args.root)
    else:
        require(args.consensus, "--consensus required")
        result = seal(args.root, json.loads(args.consensus.read_text()))
    print(canonical(result))
