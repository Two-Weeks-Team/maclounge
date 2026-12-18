"""Synthetic model transcripts use symbolic references for per-run UUIDs."""

import json
import os

from cottage.core import canonical, sha, uid
from langchain_core.language_models import BaseChatModel
from langchain_core.messages import AIMessage, ToolMessage
from langchain_core.outputs import ChatGeneration, ChatResult

from .paths import ROOT


class MissingRecording(ValueError):
    """No recorded model response matches this exact input."""


def lookup(event, preset, mode):
    key = sha(
        canonical(
            [
                event["kind"],
                event["subject"],
                event["url"],
                event["payload"],
                preset,
                mode,
            ]
        )
    )
    path = os.environ.get("LOUNGE_CASSETTE", ROOT / "fixtures/cassette.jsonl")
    with open(path) as stream:
        for line in stream:
            item = json.loads(line)
            if item["input"] == key:
                return item["calls"]
    raise MissingRecording("cassette miss " + key)


class ReplayChatModel(BaseChatModel):
    calls: list

    @property
    def _llm_type(self):
        return "lounge-fixture"

    def bind_tools(self, tools, **kwargs):
        return self

    def _generate(self, messages, stop=None, run_manager=None, **kw):
        results = [m for m in messages if isinstance(m, ToolMessage)]
        if any(
            m.status == "error"
            # A refused action, draft or verdict is part of the recorded path: the model is told why and the run goes on.
            and m.name
            not in (
                "send_email",
                "create_event",
                "run_mac_action",
                "write_draft",
                "submit_verdict",
            )
            for m in results
        ):
            raise ValueError("tool failed " + str(results[-1].content))
        calls = []
        if len(results) < len(self.calls):
            name, args = self.calls[len(results)]
            if args.get("evidence_ids") == ["$source"]:
                args = dict(
                    args,
                    evidence_ids=[
                        json.loads(m.content)["evidence_id"]
                        for m in results
                        if (m.name or "").startswith("read_") and m.name != "read_file"
                    ],
                )
            calls = [dict(name=name, args=args, id=uid())]
        return ChatResult(
            generations=[
                ChatGeneration(
                    message=AIMessage(content="" if calls else "완료", tool_calls=calls)
                )
            ]
        )
