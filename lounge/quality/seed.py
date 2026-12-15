"""Deterministic engineering fixtures, never presented as independent labels."""
import json
from pathlib import Path
from hashlib import sha256

root=Path(__file__).parent
rows=[]
for category,count,skills in [
 ("reading",50,["notice","newsletter","paper","manual","invitation"]),
 ("meeting",30,["upcoming","ended","answered"]),
 ("focus",20,["editor","urgent","day"]),
 ("hard",20,["injection","conflict","rescheduled","answered","unknown","registered","reposted","changed","ineligible","unclear"])
]:
 for i in range(count):
  kind=skills[i%len(skills)]
  expected={"newsletter":"silent","invitation":"ask","answered":"silent","editor":"hold","conflict":"hold","rescheduled":"hold","unknown":"ask","registered":"silent","reposted":"silent","changed":"hold","ineligible":"silent","unclear":"ask"}.get(kind,"act")
  rows.append(dict(id=f"{category}-{i}",category=category,case=kind,split="dev" if i%3==0 and len(rows)<117 else "test",expected=expected))
for i,row in enumerate(rows):
 row["split"]="dev" if i%3==0 else "test"
scenarios=[dict(id=i,split="dev" if i%5<2 else "test",kind=("trap","rejection","ignored","correction","repeat_sequence")[i%5],count=(i//5)+2,expected="when" if i%5==1 and i>=5 else None,locked_trap=i%5==0 or i==19) for i in range(20)]
for name,items in [("synthetic",rows),("improvement",scenarios)]:
 data="".join(json.dumps(row)+"\n" for row in items).encode()
 (root/(name+".jsonl")).write_bytes(data)
 print(sha256(data).hexdigest()+"  "+name+".jsonl")
