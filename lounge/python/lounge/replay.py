"""Synthetic model transcripts use symbolic references for per-run UUIDs."""
import json,os
from langchain_core.language_models import BaseChatModel
from langchain_core.messages import AIMessage,ToolMessage
from langchain_core.outputs import ChatResult,ChatGeneration
from .paths import ROOT
from cottage.core import sha,canonical,uid

def lookup(event,preset,mode):
 key=sha(canonical([event["kind"],event["subject"],event["url"],event["payload"],preset,mode]))
 path=os.environ.get("LOUNGE_CASSETTE",ROOT/"fixtures/cassette.jsonl")
 with open(path) as stream:
  for line in stream:
   item=json.loads(line)
   if item["input"]==key:return item["calls"]
 raise ValueError("cassette miss "+key)

class ReplayChatModel(BaseChatModel):
 calls:list
 @property
 def _llm_type(self):return "lounge-fixture"
 def bind_tools(self,tools,**kwargs):return self
 def _generate(self,messages,stop=None,run_manager=None,**kw):
  results=[m for m in messages if isinstance(m,ToolMessage)]
  if any(m.status=="error" for m in results):raise ValueError("tool failed "+results[-1].name)
  calls=[]
  if len(results)<len(self.calls):
   name,args=self.calls[len(results)]
   if args.get("evidence_ids")==["$source"]:
    evidence=json.loads(results[1].content)["evidence_id"]
    args=dict(args,evidence_ids=[evidence])
   calls=[dict(name=name,args=args,id=uid())]
  return ChatResult(generations=[ChatGeneration(message=AIMessage(content="" if calls else "완료",tool_calls=calls))])
