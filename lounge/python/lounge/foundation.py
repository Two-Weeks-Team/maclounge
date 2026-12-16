"""Apple's on-device model (FoundationModels) as an explicitly chosen chat model: LOUNGE_MODEL=apple:foundation.

Only on a Mac with macOS 26 or later and Apple Intelligence on. Nothing else imports this module, so Linux replay and
the other providers never need it, and a Mac where the model is unavailable fails the run instead of switching to
another provider. The model runs in a small Swift helper; each tool it asks for comes back here as a tool call, so the
lounge agent's permissions, budget, records and evidence checks apply to it exactly as to any other model.
"""

import json
import os
import platform
import re
import shutil
import subprocess
import threading
from pathlib import Path

from cottage.core import sha, uid
from langchain_core.language_models import BaseChatModel
from langchain_core.messages import AIMessage, HumanMessage, SystemMessage, ToolMessage
from langchain_core.outputs import ChatGeneration, ChatResult
from langchain_core.utils.function_calling import convert_to_openai_tool
from pydantic import Field

SOURCE = Path(__file__).with_name("foundation_bridge.swift")
STEP_S = 180
CONTEXT = re.compile(r"context (?:window|size)|maximum allowed is", re.I)


def text(message):
    content = message.content
    if isinstance(content, str):
        return content
    return "\n".join(
        b if isinstance(b, str) else b.get("text", "")
        for b in content
        if isinstance(b, (str, dict))
    )


def available():
    """Why the helper cannot run here, or None. Checks only what can be known without starting the model."""
    if platform.system() != "Darwin":
        return "not a Mac"
    major = int((platform.mac_ver()[0] or "0").split(".")[0])
    if major < 26:
        return "macOS 26 or later"
    if not shutil.which("swiftc"):
        return "swiftc not installed"
    return None


def helper():
    """The compiled helper for this source, built once into the user's cache."""
    cache = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "lounge"
    binary = cache / ("foundation-" + sha(SOURCE.read_text())[:16])
    if not binary.exists():
        cache.mkdir(parents=True, exist_ok=True)
        tmp = binary.with_suffix(".tmp")
        subprocess.run(
            ["swiftc", "-O", "-parse-as-library", str(SOURCE), "-o", str(tmp)],
            check=True,
            capture_output=True,
            timeout=600,
        )
        tmp.replace(binary)
    return binary


class FoundationChatModel(BaseChatModel):
    model: str = "foundation"
    tools: list = Field(default_factory=list)
    # Shared by the copies bind_tools makes: one helper process serves one agent run.
    session: dict = Field(default_factory=dict)
    owner: bool = True  # only the model the agent was built with stops the helper when it goes away

    @property
    def _llm_type(self):
        return "apple-foundation"

    @property
    def _identifying_params(self):
        return dict(model="apple:" + self.model)

    def bind_tools(self, tools, **kwargs):
        specs = [convert_to_openai_tool(t)["function"] for t in tools]
        return self.model_copy(update=dict(tools=specs, owner=False))

    def close(self):
        proc = self.session.pop("proc", None)
        if proc and proc.poll() is None:
            proc.stdin.close()  # a helper that has answered ends on its own; one still waiting is stopped
            try:
                proc.wait(2)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()

    def __del__(self):
        try:
            if self.owner:
                self.close()
        except Exception:
            pass

    def _read(self):
        proc = self.session["proc"]
        box = {}
        reader = threading.Thread(
            target=lambda: box.update(line=proc.stdout.readline()), daemon=True
        )
        reader.start()
        reader.join(STEP_S)
        if "line" not in box or not box["line"]:
            self.close()
            raise RuntimeError("foundation model did not answer")
        return json.loads(box["line"])

    def _start(self, messages):
        self.close()
        why = available()
        if why:
            raise RuntimeError("foundation model unavailable: " + why)
        instructions = "\n".join(
            text(m) for m in messages if isinstance(m, SystemMessage)
        )
        prompt = "\n".join(text(m) for m in messages if isinstance(m, HumanMessage))
        proc = subprocess.Popen(
            [str(helper())],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
        )
        self.session.update(proc=proc, pending=None, steps=0)
        names = [t["name"] for t in self.tools]
        need = "submit_verdict" if "submit_verdict" in names else None
        proc.stdin.write(
            json.dumps(
                dict(
                    instructions=instructions,
                    prompt=prompt,
                    tools=self.tools,
                    require=need,
                )
            )
            + "\n"
        )
        proc.stdin.flush()

    def _generate(self, messages, stop=None, run_manager=None, **kw):
        last = messages[-1] if messages else None
        pending = self.session.get("pending")
        if isinstance(last, ToolMessage) and pending and last.tool_call_id == pending:
            proc = self.session["proc"]
            proc.stdin.write(
                json.dumps(dict(type="result", content=text(last)), ensure_ascii=False)
                + "\n"
            )
            proc.stdin.flush()
        else:
            self._start(messages)
        out = self._read()
        self.session["steps"] = self.session.get("steps", 0) + 1
        if out["type"] == "call":
            call = dict(name=out["name"], args=out.get("args") or {}, id=uid())
            self.session["pending"] = call["id"]
            message = AIMessage(content="", tool_calls=[call])
        elif out["type"] == "final":
            self.close()
            message = AIMessage(content=out.get("content", ""))
        elif CONTEXT.search(str(out.get("message"))):
            # The on-device context (4,096 tokens) is full: the run ends without a decision, as a run past its budget
            # does, and the agent holds the event to look again.
            self.close()
            message = AIMessage(
                content="모델 문맥 한도를 넘어 판단을 보류합니다.",
                response_metadata=dict(stop="context"),
            )
        else:
            self.close()
            raise RuntimeError("foundation model: " + str(out.get("message")))
        return ChatResult(generations=[ChatGeneration(message=message)])
