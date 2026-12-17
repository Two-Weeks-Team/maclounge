import React, { useEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import {
  ReactFlow,
  Controls,
  Background,
  MiniMap,
  Position,
  applyNodeChanges,
  applyEdgeChanges,
} from "@xyflow/react";
import "@xyflow/react/dist/style.css";
import "./style.css";

const key = location.hash.slice(1);
history.replaceState(null, "", location.pathname);
// Every answer is checked before it is used: a host error keeps its code, and a malformed answer is refused, so the
// screen keeps what it showed before.
const api = async (
  path,
  method = "GET",
  body?,
  schema: z.ZodType = z.unknown(),
) => {
  const response = await fetch(path, {
    method,
    headers: {
      "Content-Type": "application/json",
      ...(key ? { Authorization: "Bearer " + key } : {}),
    },
    body: JSON.stringify(body),
  });
  let data: unknown;
  try {
    data = await response.json();
  } catch {
    throw { code: "응답 형식 오류" };
  }
  if (!response.ok) {
    const e = check(C.ApiError, data);
    throw e.ok ? e.value : { code: "응답 형식 오류" };
  }
  const r = check(schema, data);
  if (!r.ok) throw { code: "응답 " + r.code };
  return r.value as any;
};
import { evaluate } from "./expression";
import { z } from "zod";
import * as C from "./contracts";
import { check, paramValue, parseText, stale } from "./contracts";
function Preview({ condition }) {
  const [result, setResult] = useState("");
  useEffect(() => {
    let ok = true;
    const timer = setTimeout(
      () =>
        api("/condition", "POST", { expr: condition })
          .then((tree) => {
            if (ok)
              setResult(
                evaluate(tree, {
                  event: { kind: "page_dwell", payload: { seconds: 120 } },
                  seconds: 120,
                })
                  ? "참"
                  : "거짓",
              );
          })
          .catch(() => {
            if (ok) setResult("식 오류");
          }),
      200,
    );
    return () => {
      ok = false;
      clearTimeout(timer);
    };
  }, [condition]);
  return <small>120초 문서 예시 · {result}</small>;
}
const labels = {
  trigger: "시작",
  attention: "관심",
  agent: "판단",
  branch: "분기",
  action: "실행",
  approval: "승인",
  card: "카드",
  draft: "초안",
  dedupe: "중복",
  rhythm: "시각",
  wait: "대기",
  filter: "조건",
  read: "조회",
  storage: "정리 제안",
};
const defaults = {
  card: { template: "summary" },
  attention: { min_dwell_s: 120 },
  filter: { if: "True" },
  dedupe: { key: "event.url", window: "24h" },
  agent: {
    mode: "reading",
    skill: "reading-triage",
    tools: ["read_source"],
    actions: [],
  },
  branch: { cases: [{ else: "t" }] },
  action: { tool: "send_email" },
  approval: {
    actions: ["send_email"],
    allowed_decisions: ["approve", "reject"],
  },
  read: { tool: "read_source" },
  draft: { template: "note" },
  storage: {},
  wait: { until: "next" },
  rhythm: { cron: "0 8 * * *", tz: "Asia/Seoul" },
};
const empty = {},
  noPath = [];
function Board({
  spec,
  other = null,
  side = "",
  onChange = null,
  select = null,
  heat = empty,
  active = empty,
  path = noPath,
  error = "",
}: any) {
  const [nodes, setNodes] = useState([]),
    [edges, setEdges] = useState([]);
  useEffect(() => {
    setNodes(
      spec.nodes.map((n) => {
        const peer = other?.nodes.find((o) => o.id === n.id);
        const count = heat[n.id];
        const status = active[n.id];
        let color =
          error === n.id
            ? "red"
            : path.includes(n.id) || status?.phase === "enter"
              ? "blue"
              : other && !peer
                ? side === "after"
                  ? "green"
                  : "red"
                : peer && JSON.stringify(n) !== JSON.stringify(peer)
                  ? "orange"
                  : count?.runs
                    ? "mint"
                    : "";
        return {
          id: n.id,
          position: { x: n.pos[0], y: n.pos[1] },
          sourcePosition: Position.Right,
          targetPosition: Position.Left,
          className: color,
          data: {
            label: (
              <>
                <small>
                  {labels[n.type]}{" "}
                  {spec.policy.locked_nodes.includes(n.id) ? " · 잠금" : ""}
                </small>
                <b>{n.id}</b>
                <small>
                  {count
                    ? count.runs +
                      "회 · 거절 " +
                      count.rejections +
                      " · 수정 " +
                      count.corrections
                    : ""}{" "}
                  {status?.outcome} {status?.ms != null && status.ms + " ms"}
                </small>
              </>
            ),
          },
        };
      }),
    );
    setEdges([
      ...spec.edges.map((e, i) => ({
        id: "e" + i,
        source: e.from,
        target: e.to,
        label: e.when,
      })),
      ...spec.nodes
        .filter((n) => n.type === "branch")
        .flatMap((n) =>
          n.params.cases.map((c, i) => ({
            source: n.id,
            target: c.to || c.else,
            id: n.id + i,
            label: c.if ? "조건 " + (i + 1) : "그 외",
            deletable: false,
          })),
        ),
    ]);
  }, [spec, other, heat, active, path, error]);
  return (
    <ReactFlow
      nodes={nodes}
      edges={edges}
      fitView
      minZoom={0.16}
      nodesDraggable={!!onChange}
      nodesConnectable={!!onChange}
      deleteKeyCode={onChange ? "Backspace" : null}
      onNodeClick={(_, n) => select?.(n.id)}
      onNodesChange={(changes) => {
        setNodes((ns) => applyNodeChanges(changes, ns));
        const ids = changes.filter((x) => x.type === "remove").map((x) => x.id);
        if (ids.length)
          onChange?.({
            ...spec,
            nodes: spec.nodes.filter((n) => !ids.includes(n.id)),
            edges: spec.edges.filter(
              (e) => !ids.includes(e.from) && !ids.includes(e.to),
            ),
          });
      }}
      onEdgesChange={(changes) => {
        setEdges((es) => applyEdgeChanges(changes, es));
        const ids = changes.filter((x) => x.type === "remove").map((x) => x.id);
        if (ids.length)
          onChange?.({
            ...spec,
            edges: spec.edges.filter((_, i) => !ids.includes("e" + i)),
          });
      }}
      onNodeDragStop={(_, node) =>
        onChange?.({
          ...spec,
          nodes: spec.nodes.map((n) =>
            n.id === node.id
              ? { ...n, pos: [node.position.x, node.position.y] }
              : n,
          ),
        })
      }
      onConnect={(e) =>
        onChange?.({
          ...spec,
          edges: [...spec.edges, { from: e.source, to: e.target }],
        })
      }
    >
      <Background gap={18} />
      {onChange && (
        <>
          <MiniMap pannable />
          <Controls />
        </>
      )}
    </ReactFlow>
  );
}

function App() {
  const [flows, setFlows] = useState([]),
    [proposals, setProposals] = useState([]),
    [versions, setVersions] = useState([]),
    [schema, setSchema] = useState({}),
    [spec, set] = useState<any>(),
    [selected, pick] = useState(""),
    [proposal, compare] = useState<any>(),
    [row, mark] = useState<any>(),
    [error, fail] = useState<any>({}),
    [heat, paint] = useState({}),
    [runs, live] = useState({}),
    [events, list] = useState([]),
    [patch, edit] = useState(""),
    [kind, choose] = useState("card"),
    [locked, lock] = useState(false);
  // What the socket handler needs to see now, not what was on screen when it was set up.
  const shown = useRef<any>({}),
    dropped = useRef(0),
    // Each opening or decision takes a turn; a read that comes back after a newer one does not undo it.
    turn = useRef(0);
  shown.current = { spec, proposal };
  async function refresh(id) {
    const ticket = ++turn.current;
    lock(true);
    try {
      const p = await api("/proposals/" + id, "GET", undefined, C.Proposal);
      if (turn.current !== ticket) return;
      await load(p.flow_id);
      // Decided while it was being read: the flow is shown as it now is, the closed proposal is not reopened.
      if (turn.current !== ticket || p.status !== "pending") return;
      compare(p);
      edit(JSON.stringify(p.patch, null, 2));
    } catch (e) {
      fail(e);
    }
  }
  async function load(flow) {
    const prefix = "/flows/" + flow;
    const [f, p, v, h, ev] = await Promise.all([
      api("/flows", "GET", undefined, z.array(C.Flow)),
      api("/proposals", "GET", undefined, z.array(C.Proposal)),
      api(prefix + "/versions", "GET", undefined, z.array(C.Version).min(1)),
      api(prefix + "/heat", "GET", undefined, C.Heat),
      api(prefix + "/events", "GET", undefined, z.array(C.EventItem)),
    ]);
    const s = await api(
      prefix + "/versions/" + v.at(-1).version,
      "GET",
      undefined,
      C.Spec,
    );
    if (!C.sameFlow(flow, v, s))
      throw { code: "다른 흐름의 판본이 섞여 있어 화면을 바꾸지 않았습니다" };
    setFlows(f);
    setProposals(p);
    setVersions(v.reverse());
    set(s);
    paint(h);
    list(ev);
    pick("");
    compare(null);
    fail({});
    mark(null);
    live({});
  }
  async function view(p) {
    ++turn.current;
    await load(p.flow_id);
    lock(false);
    compare(p);
    edit(JSON.stringify(p.patch, null, 2));
    mark(null);
  }
  useEffect(() => {
    let socket;
    api("/schemas", "GET", undefined, C.Schemas)
      .then(async (s) => {
        setSchema(s);
        await load("meeting");
        if (location.pathname.includes("/proposals/"))
          view(
            await api(
              "/proposals/" + location.pathname.split("/").pop(),
              "GET",
              undefined,
              C.Proposal,
            ),
          );
        socket = new WebSocket("ws://" + location.host + "/live");
        socket.onmessage = (e) => {
          // A frame that is not JSON, or not one of the kinds below, is dropped without touching the screen.
          const f = parseText(C.LiveFrame, String(e.data));
          if (!f.ok) {
            dropped.current += 1;
            document.body.dataset.dropped = String(dropped.current);
            return;
          }
          const { type, body } = f.value;
          const now = shown.current;
          if (type === "node_run")
            live((r) => ({
              ...r,
              [body.flow_id]: { ...r[body.flow_id], [body.node_id]: body },
            }));
          if (type === "proposal")
            api("/proposals", "GET", undefined, z.array(C.Proposal))
              .then(setProposals)
              .catch(fail);
          if (type === "decided") {
            api("/proposals", "GET", undefined, z.array(C.Proposal))
              .then(setProposals)
              .catch(fail);
            // Decided elsewhere while open here: it is read again and closes, so its buttons cannot be pressed.
            if (now.proposal?.id === body.proposal_id)
              refresh(body.proposal_id);
          }
          if (type === "version" && now.proposal?.flow_id === body.flow_id)
            // The flow changed under an open proposal: its buttons lock until it is read again.
            refresh(now.proposal.id);
          else if (type === "version" && now.spec?.id === body.flow_id)
            load(body.flow_id).catch(fail);
        };
      })
      .catch(fail);
    return () => socket?.close();
  }, []);
  if (!spec) return <h2>{error.code || "라운지 연결 중"}</h2>;
  const node = spec.nodes.find((n) => n.id === selected);
  const base = "/flows/" + spec.id;
  const update = async (path, method, body, flow = spec.id) => {
    try {
      await api(path, method, body);
      await load(flow);
    } catch (e) {
      fail(e);
    }
  };
  const active = flows.find((f) => f.id === proposal?.flow_id)?.active_version;
  const outdated = !!proposal && (locked || stale(proposal, active));
  const decide = async (choice) => {
    if (outdated)
      return fail({ code: "이전 판본 기준 제안이라 결정할 수 없습니다" });
    let edited = null;
    if (choice === "edit") {
      const p = parseText(C.Patch, patch);
      if (!p.ok) return fail({ code: "패치 " + p.code });
      if (
        p.value.flow_id !== proposal.flow_id ||
        p.value.base_version !== proposal.patch.base_version ||
        p.value.base_hash !== proposal.patch.base_hash
      )
        return fail({ code: "패치의 기준 판본이 제안과 다릅니다" });
      edited = p.value;
    }
    ++turn.current;
    try {
      await api(
        "/proposals/" + proposal.id + "/decision",
        "POST",
        { decision: choice, patch: edited },
        C.Decided,
      );
      await load(proposal.flow_id);
    } catch (e) {
      fail(e);
      // Decided elsewhere or made from an older version: read it again rather than act on what is shown.
      if (e?.code === "stale" || e?.code === "expired or settled")
        refresh(proposal.id);
    }
  };
  function add(k) {
    const id = k + "_" + (spec.nodes.length + 1);
    const pos = node ? [node.pos[0] + 230, node.pos[1]] : [0, 200];
    set({
      ...spec,
      policy: {
        ...spec.policy,
        locked_nodes: ["approval", "action"].includes(k)
          ? [...spec.policy.locked_nodes, id]
          : spec.policy.locked_nodes,
      },
      nodes: [...spec.nodes, { type: k, id, pos, params: defaults[k] || {} }],
      edges: node ? [...spec.edges, { from: node.id, to: id }] : spec.edges,
    });
    pick(id);
  }
  return (
    <div className="app">
      <aside>
        <h1>◒ 라운지</h1>
        <h4>내 흐름</h4>
        {flows.map((f) => (
          <button
            key={f.id}
            className={spec.id === f.id && !proposal ? "chosen" : ""}
            onClick={() => load(f.id).catch(fail)}
          >
            {f.name}
          </button>
        ))}
        <h4>변경 제안 · {proposals.length}</h4>
        {proposals.map((p) => (
          <button
            className="idea"
            key={p.id}
            onClick={() => view(p).catch(fail)}
          >
            {p.title}
          </button>
        ))}
        <h4>{spec.name} · 버전 기록</h4>
        {versions.map((v) => (
          <div data-hash={v.spec_hash} key={v.version}>
            <small>
              v{v.version} · {v.author} · {v.created_at.slice(0, 10)}
            </small>
            {v.active ? (
              <b>활성 v{v.version}</b>
            ) : (
              <button
                onClick={() =>
                  update(base + "/rollback", "POST", { to_version: v.version })
                }
              >
                v{v.version}로 되돌리기
              </button>
            )}
          </div>
        ))}
      </aside>
      <section>
        {error.code && (
          <p role="alert">
            {error.node_id} · {error.code}
          </p>
        )}
        {proposal ? (
          <>
            <header>
              <h2>{proposal.title}</h2>
              <button disabled={outdated} onClick={() => decide("reject")}>
                거절
              </button>
              <button
                className="primary"
                disabled={outdated}
                onClick={() => decide("approve")}
              >
                승인
              </button>
            </header>
            {outdated && (
              <p role="status" className="stale">
                이 제안은 지금 판본과 다르거나 이미 결정됐습니다. 새로 불러온
                내용을 확인하세요.
              </p>
            )}
            <p>{proposal.rationale}</p>
            <div className="pair">
              {["before", "after"].map((side, i) => (
                <div className="plot" key={side}>
                  <b>{i ? "변경 후" : "변경 전"}</b>
                  <Board
                    spec={proposal[side]}
                    other={proposal[i ? "before" : "after"]}
                    side={side}
                    path={row?.[i ? "new_path" : "old_path"]}
                  />
                </div>
              ))}
            </div>
            <h3>달라지는 회의 · {proposal.simulation.changed.length}건</h3>
            <table>
              <tbody>
                {proposal.simulation.changed.map((r, i) => (
                  <tr key={i} onClick={() => mark(r)}>
                    <td>회의 {i + 1}</td>
                    <td>{r.event_id.slice(-8)}</td>
                    <td>{r.before === "email" ? "메일 초안" : r.before}</td>
                    <td>→</td>
                    <td>{r.after === "note" ? "메모" : r.after}</td>
                  </tr>
                ))}
              </tbody>
            </table>
            <details>
              <summary>패치 편집</summary>
              <textarea
                rows={12}
                value={patch}
                onChange={(e) => edit(e.target.value)}
              />
              <button disabled={outdated} onClick={() => decide("edit")}>
                수정 후 승인
              </button>
            </details>
          </>
        ) : (
          <>
            <header>
              <h2>{spec.name}</h2>
              <select value={kind} onChange={(e) => choose(e.target.value)}>
                {Object.keys(schema).map((k) => (
                  <option key={k} value={k}>
                    {labels[k]}
                  </option>
                ))}
              </select>
              <button
                draggable
                onDragStart={(e) => e.dataTransfer.setData("text/plain", kind)}
                onClick={() => add(kind)}
              >
                {labels[kind]} 추가
              </button>
              <button
                className="primary"
                onClick={() => {
                  const s = check(C.Spec, spec);
                  if (!s.ok) return fail({ code: s.code });
                  update(base, "PUT", {
                    ...spec,
                    base_version: versions[0].version,
                  });
                }}
              >
                저장
              </button>
            </header>
            <div
              className="workspace"
              onDragOver={(e) => e.preventDefault()}
              onDrop={(e) => {
                if (e.dataTransfer.getData("text/plain") === kind) add(kind);
              }}
            >
              <Board
                key={spec.id + versions[0].version}
                spec={spec}
                onChange={set}
                select={pick}
                heat={heat}
                active={runs[spec.id]}
                error={error.node_id}
                path={row?.nodes}
              />
            </div>
            {node ? (
              <article key={node.id}>
                <h3>
                  {labels[node.type]} · {node.id}
                </h3>
                {Object.entries<any>(schema[node.type].properties || {}).map(
                  ([k, d]) => (
                    <label key={k}>
                      {k}
                      <input
                        defaultValue={
                          typeof node.params[k] === "string"
                            ? node.params[k]
                            : JSON.stringify(node.params[k])
                        }
                        onChange={(e) => {
                          const v = paramValue(d, e.target.value);
                          if (!v.ok)
                            return fail({ code: v.code, node_id: node.id });
                          set({
                            ...spec,
                            nodes: spec.nodes.map((n) =>
                              n.id === node.id
                                ? {
                                    ...n,
                                    params: { ...n.params, [k]: v.value },
                                  }
                                : n,
                            ),
                          });
                          fail({});
                        }}
                      />
                      {k === "if" && <Preview condition={node.params[k]} />}
                    </label>
                  ),
                )}
              </article>
            ) : (
              <p>
                노드를 선택하고 새 노드를 추가하면 두 노드가 연결됩니다.
                연결선을 끌어서 경로를 바꿀 수 있습니다.
              </p>
            )}
            <select
              aria-label="재생할 사례"
              onChange={(e) =>
                api(base + "/replay", "POST", { event_id: e.target.value })
                  .then(mark)
                  .catch(fail)
              }
            >
              <option>사례 재생</option>
              {events.map((e) => (
                <option value={e.id} key={e.id}>
                  {e.subject}
                </option>
              ))}
            </select>
            {row?.output && <b>{row.output}</b>}
          </>
        )}
      </section>
    </div>
  );
}
// Each person's notification rule: the current version, a preview on past events beside the current rule, and saves,
// proposals and restores that name the version they were made from. A preview changes nothing.
// The Mac's owner ("나") is the one whose cards the rule times; the others show how two rules differ.
const PEOPLE = ["민지", "도윤", "나"];
const MEASURES = [
  ["interventions", "개입 수"],
  ["per_day", "하루 평균"],
  ["fatigue", "피로 표시 / 평가한 알림"],
  ["missed_before_due", "기한 뒤 알림 / 알려야 했던 업무"],
  ["unnecessary", "불필요 / 판정된 개입"],
];
const STATUS = {
  pending: "결정 대기",
  approved: "승인됨",
  rejected: "거절됨",
  stale: "이전 판본 기준이라 적용 안 됨",
  blocked: "중요 약속이 밀려 막힘",
};
const shownValue = (v) =>
  v === null || v === undefined ? "미측정" : String(v);
function Notifications() {
  const [person, choose] = useState(PEOPLE[0]),
    [state, setState] = useState<any>(),
    [draft, setDraft] = useState<any>(),
    [view, setView] = useState<any>(),
    [items, setItems] = useState([]),
    [error, fail] = useState<any>({});
  const base = "/people/" + encodeURIComponent(person) + "/policy";
  // A person chosen while another's rule is still being read: the later answer for the earlier person is dropped.
  const latest = useRef(person);
  latest.current = person;
  async function load(who = person) {
    const at = "/people/" + encodeURIComponent(who) + "/policy";
    const [s, p] = await Promise.all([
      api(at, "GET", undefined, C.RuleState),
      api(at + "/proposals", "GET", undefined, z.array(C.RuleProposal)),
    ]);
    if (latest.current !== who) return;
    setState(s);
    setDraft(s.current.policy);
    setItems(p);
    setView(null);
  }
  useEffect(() => {
    setState(null);
    setDraft(null);
    load(person).catch(fail);
  }, [person]);
  const run = (f) => async () => {
    try {
      fail({});
      await f();
    } catch (e) {
      fail(
        e.code === "important_lost"
          ? { code: "중요 약속이 기한 뒤로 밀려 저장하지 않았습니다" }
          : e.code === "stale"
            ? { code: "다른 기기에서 먼저 바뀌었습니다. 다시 읽어 주세요" }
            : e,
      );
    }
  };
  if (!state || !draft) return <h2>{error.code || "규칙 읽는 중"}</h2>;
  const v = state.current.version;
  const field = (k, label, type = "text") => (
    <label>
      {label}
      <input
        aria-label={label}
        type={type}
        value={draft[k]}
        onChange={(e) =>
          setDraft({
            ...draft,
            [k]: type === "number" ? Number(e.target.value) : e.target.value,
          })
        }
      />
    </label>
  );
  return (
    <div className="notifications">
      <nav>
        {PEOPLE.map((p) => (
          <button key={p} aria-pressed={p === person} onClick={() => choose(p)}>
            {p}
          </button>
        ))}
      </nav>
      <h2>
        {state.current.person}의 알림 규칙 · v{v}
      </h2>
      {field("timezone", "시간대")}
      <label>
        조용한 시간 시작
        <input
          aria-label="조용한 시간 시작"
          value={draft.quiet[0]}
          onChange={(e) =>
            setDraft({ ...draft, quiet: [e.target.value, draft.quiet[1]] })
          }
        />
      </label>
      <label>
        조용한 시간 끝
        <input
          aria-label="조용한 시간 끝"
          value={draft.quiet[1]}
          onChange={(e) =>
            setDraft({ ...draft, quiet: [draft.quiet[0], e.target.value] })
          }
        />
      </label>
      {field("max_per_day", "하루 최대", "number")}
      {field("min_gap_minutes", "최소 간격(분)", "number")}
      {field("digest_at", "요약 시각")}
      <label>
        중요 약속은 바로
        <input
          aria-label="중요 약속은 바로"
          type="checkbox"
          checked={draft.important_override}
          onChange={(e) =>
            setDraft({ ...draft, important_override: e.target.checked })
          }
        />
      </label>
      <div>
        <button
          onClick={run(async () =>
            setView(
              await api(
                base + "/preview",
                "POST",
                { policy: draft },
                C.RulePreview,
              ),
            ),
          )}
        >
          미리보기
        </button>
        <button
          onClick={run(async () => {
            await api(base, "PUT", { policy: draft, base_version: v });
            await load();
          })}
        >
          저장
        </button>
        <button
          onClick={run(async () => {
            await api(base + "/proposals", "POST", { policy: draft });
            await load();
          })}
        >
          제안으로 남기기
        </button>
        <select
          aria-label="복원할 판본"
          value=""
          onInput={(e) => {
            const to = Number((e.target as HTMLSelectElement).value);
            run(async () => {
              await api(base + "/restore", "POST", {
                to_version: to,
                base_version: v,
              });
              await load();
            })();
          }}
        >
          <option value="">판본 복원</option>
          {state.versions.slice(0, -1).map((x) => (
            <option key={x.version} value={x.version}>
              v{x.version}
            </option>
          ))}
        </select>
      </div>
      {error.code && <p role="alert">{error.code}</p>}
      {view && (
        <section aria-label="미리보기">
          <p>
            과거 사례 {view.events}건 중 {view.changed.length}건이 바뀝니다
            (예상치, 실제 관측 아님)
          </p>
          {view.important_lost.length > 0 && (
            <p role="alert">
              중요 약속 {view.important_lost.length}건이 기한 뒤로 밀립니다
            </p>
          )}
          {view.rejected_before.length > 0 && (
            <p>앞서 거절한 제안 {view.rejected_before.length}건</p>
          )}
          <table>
            <thead>
              <tr>
                <th>측정</th>
                <th>지금</th>
                <th>바꾸면</th>
              </tr>
            </thead>
            <tbody>
              {MEASURES.map(([k, label]) => (
                <tr key={k} data-measure={k}>
                  <td>{label}</td>
                  <td>{shownValue(view.before[k])}</td>
                  <td>{shownValue(view.after[k])}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </section>
      )}
      <ul aria-label="제안">
        {items.map((p) => (
          <li key={p.id} data-status={p.status}>
            v{p.base_version} 기준 · {STATUS[p.status]}
            {p.status === "pending" && (
              <>
                <button
                  disabled={p.base_version !== v}
                  onClick={run(async () => {
                    await api(
                      "/policy-proposals/" + p.id + "/decision",
                      "POST",
                      { decision: "approve" },
                    );
                    await load();
                  })}
                >
                  승인
                </button>
                <button
                  onClick={run(async () => {
                    await api(
                      "/policy-proposals/" + p.id + "/decision",
                      "POST",
                      { decision: "reject" },
                    );
                    await load();
                  })}
                >
                  거절
                </button>
              </>
            )}
          </li>
        ))}
      </ul>
    </div>
  );
}
createRoot(document.getElementById("app")).render(
  location.pathname.includes("/notifications") ? <Notifications /> : <App />,
);
