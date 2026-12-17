from cottage.core import Core
from fastapi.testclient import TestClient
from lounge.runner import seed


def test_api(tmp_path):
    from lounge.server import app_for

    c = Core(tmp_path / "db")
    seed(c)
    api = TestClient(app_for(c))
    assert api.get("/flows").status_code == 401
    api.headers["Authorization"] = "Bearer " + (tmp_path / "token").read_text()
    assert len(api.get("/flows").json()) == 4
    spec = api.get("/flows/reading/versions/1").json()
    update = dict(spec, base_version=1)
    assert api.put("/flows/reading", json=update).json()["version"] == 2
    assert api.put("/flows/reading", json=update).status_code == 409
    update["nodes"][0]["type"] = "exec"
    r = api.put("/flows/reading", json=dict(update, base_version=2))
    assert r.status_code == 422 and r.json()["node_id"] == "t"
    assert (
        api.get("/flows", headers={"Origin": "https://example.invalid"}).status_code
        == 403
    )
    assert (
        api.post("/flows/reading/rollback", json={"to_version": 1}).json()["version"]
        == 3
    )
