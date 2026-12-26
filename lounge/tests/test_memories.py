"""A run reads the lines the user confirmed and cannot change them."""

import json
import os
from pathlib import Path

from deepagents import FilesystemPermission, create_deep_agent
from deepagents.backends import CompositeBackend, StateBackend
from langchain_core.language_models.fake_chat_models import GenericFakeChatModel
from langchain_core.messages import AIMessage, ToolMessage

from lounge import memories

LINE = dict(
    kind="project_activity",
    target="p-0123456789abcdef",
    text="There was activity in Atlas in the last 14 days (people 0, agents 3, unknown 0).",
    evidence_count=3,
    sources=["git"],
)


class Scripted(GenericFakeChatModel):
    def bind_tools(self, tools, **kwargs):
        return self


def call(n, name, **args):
    return AIMessage(content="", tool_calls=[dict(name=name, args=args, id=f"{name}-{n}")])


def run(routes, script):
    model = Scripted(messages=iter(script + [AIMessage(content="done")]))
    agent = create_deep_agent(
        model=model,
        tools=[],
        backend=CompositeBackend(default=StateBackend(), routes=routes),
        permissions=[FilesystemPermission(operations=["write"], paths=["/**"], mode="deny")],
        memory=[memories.PATH] if routes else None,
    )
    out = agent.invoke({"messages": [("user", "check")]})
    return {m.tool_call_id: m.content for m in out["messages"] if isinstance(m, ToolMessage)}


def test_the_run_reads_the_confirmed_lines_and_cannot_write_them():
    with memories.route([LINE]) as routes:
        folder = routes["/memories/"].cwd
        before = (folder / "user.md").read_bytes()
        seen = run(
            routes,
            [
                call(1, "read_file", file_path=memories.PATH),
                call(2, "write_file", file_path=memories.PATH, content="changed"),
                call(3, "edit_file", file_path=memories.PATH, old_string="Atlas", new_string="Other"),
                call(4, "write_file", file_path="/memories/new.md", content="x"),
            ],
        )
        assert LINE["text"] in seen["read_file-1"]
        for key in ("write_file-2", "edit_file-3", "write_file-4"):
            assert "denied" in seen[key].lower() or "permission" in seen[key].lower(), seen[key]
        assert (folder / "user.md").read_bytes() == before
        assert sorted(p.name for p in folder.iterdir()) == ["user.md"]
        assert oct(os.stat(folder).st_mode & 0o777) == "0o700"
    assert not folder.exists(), "nothing is kept after the run"


def test_the_rule_is_the_one_every_lounge_run_has():
    source = (Path(memories.__file__).parent / "agent.py").read_text(encoding="utf-8")
    assert 'FilesystemPermission(operations=["write"], paths=["/**"], mode="deny")' in source


def test_nothing_is_handed_over_without_confirmed_lines():
    for lines in ([], [dict(LINE, text=" ")], [dict(LINE, extra=1)], ["x"]):
        with memories.route(lines) as routes:
            assert routes == {}
    assert memories.parse(b"not json") == []
    assert memories.parse(json.dumps({"lines": [LINE]})) == [LINE]
    assert memories.text([LINE]).count("- ") == 1
