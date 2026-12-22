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
    throw { code: "Invalid response" };
  }
  if (!response.ok) {
    const e = check(C.ApiError, data);
    throw e.ok ? e.value : { code: "Invalid response" };
  }
  const r = check(schema, data);
  if (!r.ok) throw { code: "Response: " + r.code };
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
                  ? "true"
                  : "false",
              );
          })
          .catch(() => {
            if (ok) setResult("Expression error");
          }),
      200,
    );
    return () => {
      ok = false;
      clearTimeout(timer);
    };
  }, [condition]);
  return <small>Example: a page read for 120 s · {result}</small>;
}
const labels = {
  trigger: "Trigger",
  attention: "Attention",
  agent: "Agent",
  branch: "Branch",
  action: "Action",
  approval: "Approval",
  card: "Card",
  draft: "Draft",
  dedupe: "Dedupe",
  rhythm: "Schedule",
  wait: "Wait",
  filter: "Filter",
  read: "Lookup",
  storage: "Cleanup suggestion",
};
// Display names for the built-in flows. The stored id and name stay as they are; another flow shows its own name.
const FLOW_NAMES = {
  focus: "Focus & daily report",
  meeting: "Meeting prep & follow-up",
  reading: "Reading",
  storage: "Storage check",
  "storage-cleanup": "Storage cleanup suggestions",
};
const flowName = (f) => FLOW_NAMES[f?.id] ?? f?.name;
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
                  {spec.policy.locked_nodes.includes(n.id) ? " · locked" : ""}
                </small>
                <b>{n.id}</b>
                <small>
                  {count
                    ? count.runs +
                      " runs · rejected " +
                      count.rejections +
                      " · edited " +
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
            label: c.if ? "Case " + (i + 1) : "Otherwise",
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
      throw {
        code: "A version from another flow came back, so the screen was not changed",
      };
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
  if (!spec) return <h2>{error.code || "Connecting to Lounge…"}</h2>;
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
      return fail({
        code: "This proposal is based on an earlier version and cannot be decided",
      });
    let edited = null;
    if (choice === "edit") {
      const p = parseText(C.Patch, patch);
      if (!p.ok) return fail({ code: "Patch: " + p.code });
      if (
        p.value.flow_id !== proposal.flow_id ||
        p.value.base_version !== proposal.patch.base_version ||
        p.value.base_hash !== proposal.patch.base_hash
      )
        return fail({
          code: "The patch is based on a different version than the proposal",
        });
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
        <h1>◒ Lounge</h1>
        <h4>My flows</h4>
        {flows.map((f) => (
          <button
            key={f.id}
            className={spec.id === f.id && !proposal ? "chosen" : ""}
            onClick={() => load(f.id).catch(fail)}
          >
            {flowName(f)}
          </button>
        ))}
        <h4>Proposed changes · {proposals.length}</h4>
        {proposals.map((p) => (
          <button
            className="idea"
            key={p.id}
            onClick={() => view(p).catch(fail)}
          >
            {p.title}
          </button>
        ))}
        <h4>{flowName(spec)} · Version history</h4>
        {versions.map((v) => (
          <div data-hash={v.spec_hash} key={v.version}>
            <small>
              v{v.version} · {v.author} · {v.created_at.slice(0, 10)}
            </small>
            {v.active ? (
              <b>Active v{v.version}</b>
            ) : (
              <button
                onClick={() =>
                  update(base + "/rollback", "POST", { to_version: v.version })
                }
              >
                Roll back to v{v.version}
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
                Reject
              </button>
              <button
                className="primary"
                disabled={outdated}
                onClick={() => decide("approve")}
              >
                Approve
              </button>
            </header>
            {outdated && (
              <p role="status" className="stale">
                This proposal differs from the current version or has already
                been decided. Check what was just loaded.
              </p>
            )}
            <p>{proposal.rationale}</p>
            <div className="pair">
              {["before", "after"].map((side, i) => (
                <div className="plot" key={side}>
                  <b>{i ? "After" : "Before"}</b>
                  <Board
                    spec={proposal[side]}
                    other={proposal[i ? "before" : "after"]}
                    side={side}
                    path={row?.[i ? "new_path" : "old_path"]}
                  />
                </div>
              ))}
            </div>
            <h3>Meetings that change · {proposal.simulation.changed.length}</h3>
            <table>
              <tbody>
                {proposal.simulation.changed.map((r, i) => (
                  <tr key={i} onClick={() => mark(r)}>
                    <td>Meeting {i + 1}</td>
                    <td>{r.event_id.slice(-8)}</td>
                    <td>{r.before === "email" ? "Email draft" : r.before}</td>
                    <td>→</td>
                    <td>{r.after === "note" ? "Note" : r.after}</td>
                  </tr>
                ))}
              </tbody>
            </table>
            <details>
              <summary>Edit patch</summary>
              <textarea
                rows={12}
                value={patch}
                onChange={(e) => edit(e.target.value)}
              />
              <button disabled={outdated} onClick={() => decide("edit")}>
                Approve with edits
              </button>
            </details>
          </>
        ) : (
          <>
            <header>
              <h2>{flowName(spec)}</h2>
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
                Add {labels[kind].toLowerCase()} node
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
                Save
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
                Select a node, then add a new one to connect the two. Drag an
                edge to change the path.
              </p>
            )}
            <select
              aria-label="Case to replay"
              onChange={(e) =>
                api(base + "/replay", "POST", { event_id: e.target.value })
                  .then(mark)
                  .catch(fail)
              }
            >
              <option>Replay a case</option>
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
// The ids above are stored keys and stay as they are; only the names shown change.
const NAMES = { 민지: "Minji", 도윤: "Doyun", 나: "Me" };
const personName = (p) => NAMES[p] ?? p;
const ruleTitle = (p) =>
  p === "나" ? "My notification rules" : personName(p) + "'s notification rules";
const MEASURES = [
  ["interventions", "Interventions"],
  ["per_day", "Daily average"],
  ["fatigue", "Fatigue signs / rated alerts"],
  ["missed_before_due", "Alerts after the deadline / tasks that needed one"],
  ["unnecessary", "Unnecessary / judged interventions"],
];
const STATUS = {
  pending: "Awaiting decision",
  approved: "Approved",
  rejected: "Rejected",
  stale: "Not applied: based on an earlier version",
  blocked: "Blocked: an important commitment would slip",
};
const shownValue = (v) =>
  v === null || v === undefined ? "Not measured" : String(v);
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
          ? {
              code: "Not saved: an important commitment would slip past its deadline",
            }
          : e.code === "stale"
            ? { code: "Changed on another device first. Reload and try again." }
            : e,
      );
    }
  };
  // The selection changes before the effect clears the previous draft.
  if (!state || state.current.person !== person || !draft)
    return <h2>{error.code || "Loading rules…"}</h2>;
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
            {personName(p)}
          </button>
        ))}
      </nav>
      <h2>
        {ruleTitle(state.current.person)} · v{v}
      </h2>
      {field("timezone", "Time zone")}
      <label>
        Quiet hours start
        <input
          aria-label="Quiet hours start"
          value={draft.quiet[0]}
          onChange={(e) =>
            setDraft({ ...draft, quiet: [e.target.value, draft.quiet[1]] })
          }
        />
      </label>
      <label>
        Quiet hours end
        <input
          aria-label="Quiet hours end"
          value={draft.quiet[1]}
          onChange={(e) =>
            setDraft({ ...draft, quiet: [draft.quiet[0], e.target.value] })
          }
        />
      </label>
      {field("max_per_day", "Max per day", "number")}
      {field("min_gap_minutes", "Minimum gap (min)", "number")}
      {field("digest_at", "Digest time")}
      <label>
        Important commitments right away
        <input
          aria-label="Important commitments right away"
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
          Preview
        </button>
        <button
          onClick={run(async () => {
            await api(base, "PUT", { policy: draft, base_version: v });
            await load();
          })}
        >
          Save
        </button>
        <button
          onClick={run(async () => {
            await api(base + "/proposals", "POST", { policy: draft });
            await load();
          })}
        >
          Save as proposal
        </button>
        <select
          aria-label="Version to restore"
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
          <option value="">Restore a version</option>
          {state.versions.slice(0, -1).map((x) => (
            <option key={x.version} value={x.version}>
              v{x.version}
            </option>
          ))}
        </select>
      </div>
      {error.code && <p role="alert">{error.code}</p>}
      {view && (
        <section aria-label="Preview">
          <p>
            {view.changed.length} of {view.events} past cases would change
            (estimate, not observed)
          </p>
          {view.important_lost.length > 0 && (
            <p role="alert">
              {view.important_lost.length} important commitments would slip
              past their deadline
            </p>
          )}
          {view.rejected_before.length > 0 && (
            <p>Previously rejected proposals: {view.rejected_before.length}</p>
          )}
          <table>
            <thead>
              <tr>
                <th>Measure</th>
                <th>Now</th>
                <th>If changed</th>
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
      <ul aria-label="Proposals">
        {items.map((p) => (
          <li key={p.id} data-status={p.status}>
            Based on v{p.base_version} · {STATUS[p.status]}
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
                  Approve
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
                  Reject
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
