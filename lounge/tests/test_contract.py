import json

from jsonschema import Draft202012Validator, FormatChecker
from lounge.paths import ROOT


def test_golden():
    files = list((ROOT / "fixtures/golden").glob("*.json"))
    assert len(files) >= 16
    for p in files:
        schema = json.loads((ROOT / "schemas" / p.name).read_text())
        Draft202012Validator.check_schema(schema)
        v = Draft202012Validator(schema, format_checker=FormatChecker())
        row = json.loads(p.read_text())
        v.validate(row)
        assert not v.is_valid({}) and json.loads(json.dumps(row)) == row
