"""MacLounge interface copy stays English even on a Korean host. Do not scan customer content."""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[1]
errors = []
for path in [*(root / "Apps").rglob("*.swift"), root / "lounge/canvas/src.tsx", root / "lounge/canvas/index.html", root / "lounge/python/lounge/review.html"]:
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if line.strip().startswith("//"):
            continue
        # These keys select existing policies in the local database. Display names are English.
        if path.name == "src.tsx":
            line = re.sub(r"^(const PEOPLE|const NAMES) = .*?;", "", line)
            line = line.replace('p === "나"', 'p === owner')
        if re.search("[가-힣]", line) or "Locale.current.language" in line or 'lang="ko"' in line:
            errors.append(f"{path.relative_to(root)}:{number}")
if errors:
    print("Check interface copy in", *errors, sep="\n")
    sys.exit(1)
print("English app and canvas copy check passed")
