// What the canvas accepts from the host before it changes the screen, and what it sends. The host keeps its own
// checks; these stop a malformed, unknown or stale value at the edge so the previous screen stays as it was.
import { z } from "zod";

const id = z.string().min(1);
const hash = z.string().regex(/^[a-f0-9]{64}$/);

export const ApiError = z.looseObject({
  code: z.string().min(1),
  node_id: z.string().optional(),
});

export const Node = z.looseObject({
  id,
  type: z.string().min(1),
  params: z.record(z.string(), z.unknown()),
  pos: z.tuple([z.number(), z.number()]),
});
export const Edge = z.looseObject({
  from: id,
  to: id,
  when: z.string().optional(),
});
export const Spec = z.looseObject({
  id,
  name: z.string(),
  nodes: z.array(Node),
  edges: z.array(Edge),
  policy: z.looseObject({ locked_nodes: z.array(z.string()) }),
});

export const Flow = z.looseObject({
  id,
  name: z.string(),
  active_version: z.number().int().positive(),
  trigger: z.looseObject({ event_kinds: z.array(z.string()) }),
});
export const Version = z.looseObject({
  flow_id: id,
  version: z.number().int().positive(),
  spec_hash: hash,
  author: z.string(),
  created_at: z.string().min(10),
  active: z.boolean().optional(),
});
export const Heat = z.record(
  z.string(),
  z.looseObject({
    runs: z.number(),
    corrections: z.number(),
    rejections: z.number(),
    ignored: z.number(),
  }),
);
export const EventItem = z.looseObject({ id, subject: z.string() });
export const Schemas = z.record(
  z.string(),
  z.looseObject({ type: z.literal("object") }),
);

const op = z.discriminatedUnion("op", [
  z.looseObject({ op: z.literal("add_node"), node: Node }),
  z.looseObject({ op: z.literal("remove_node"), id }),
  z.looseObject({
    op: z.literal("set_params"),
    id,
    params: z.record(z.string(), z.unknown()),
  }),
  z.looseObject({
    op: z.literal("move_node"),
    id,
    pos: z.tuple([z.number(), z.number()]),
  }),
  z.looseObject({
    op: z.literal("add_edge"),
    from: id,
    to: id,
    when: z.string().optional(),
  }),
  z.looseObject({ op: z.literal("remove_edge"), from: id, to: id }),
  z.looseObject({
    op: z.literal("replace_edge"),
    from: id,
    to: id,
    new_to: id,
  }),
  z.looseObject({ op: z.literal("set_trigger_filter"), filter: z.unknown() }),
]);
export const Patch = z.looseObject({
  base_hash: hash,
  base_version: z.number().int().positive(),
  flow_id: id,
  ops: z.array(op).min(1),
});

export const Proposal = z.looseObject({
  id,
  flow_id: id,
  title: z.string(),
  rationale: z.string(),
  status: z.enum([
    "pending",
    "approved",
    "edited",
    "rejected",
    "expired",
    "discarded",
  ]),
  patch: Patch,
  before: Spec,
  after: Spec,
  simulation: z.looseObject({
    changed: z.array(z.looseObject({ event_id: id })),
  }),
});
export const Decided = z.looseObject({
  status: Proposal.shape.status,
  version: z.number().int().positive().nullable(),
});

// /live sends the host's bridge rows; only these kinds change the canvas.
const frame = <T extends string, B extends z.ZodType>(type: T, body: B) =>
  z.looseObject({ seq: z.number().int(), type: z.literal(type), body });
export const LiveFrame = z.discriminatedUnion("type", [
  frame("node_run", z.looseObject({ flow_id: id, node_id: id })),
  frame("proposal", z.looseObject({ proposal_id: id, flow_id: id })),
  frame(
    "version",
    z.looseObject({ flow_id: id, version: z.number().int().positive() }),
  ),
  // A flow proposal was decided somewhere (another window, the phone): approved, edited or rejected.
  frame("decided", z.looseObject({ proposal_id: id })),
]);

export type Checked<T> =
  | { ok: true; value: T; code?: undefined }
  | { ok: false; value?: undefined; code: string };

/** A JSON text checked against a schema; the code says what was wrong, for the screen. */
export function parseText<T>(schema: z.ZodType<T>, text: string): Checked<T> {
  let raw: unknown;
  try {
    raw = JSON.parse(text);
  } catch {
    return { ok: false, code: "Invalid JSON" };
  }
  return check(schema, raw);
}

export function check<T>(schema: z.ZodType<T>, raw: unknown): Checked<T> {
  const r = schema.safeParse(raw);
  if (r.success) return { ok: true, value: r.data };
  const first = r.error.issues[0];
  return {
    ok: false,
    code:
      "Invalid format: " + (first.path.join(".") || "value") + " · " + first.code,
  };
}

/** One node parameter typed as the node's schema says, from the text in its field. */
export function paramValue(
  def: { type?: string },
  text: string,
): Checked<unknown> {
  const types: Record<string, z.ZodType> = {
    string: z.string(),
    number: z.number(),
    integer: z.number().int(),
    boolean: z.boolean(),
    array: z.array(z.unknown()),
    object: z.record(z.string(), z.unknown()),
  };
  const schema = types[def.type ?? ""] ?? z.unknown();
  return def.type === "string" ? check(schema, text) : parseText(schema, text);
}

/** A proposal can be decided only against the version it was made from. */
export function stale(
  proposal: z.infer<typeof Proposal>,
  active: number | undefined,
) {
  return (
    proposal.status !== "pending" || proposal.patch.base_version !== active
  );
}

/** Everything a flow's screen is drawn from must be about that flow; a stray version is refused before it is shown. */
export function sameFlow(
  flow: string,
  versions: { flow_id: string }[],
  spec: { id: string },
) {
  return versions.every((v) => v.flow_id === flow) && spec.id === flow;
}

// Each person's notification rule (notify_policy on the host): a version, its rule and what a preview measured.
export const Rule = z.strictObject({
  timezone: z.string().min(1),
  quiet: z.tuple([
    z.string().regex(/^\d{2}:\d{2}$/),
    z.string().regex(/^\d{2}:\d{2}$/),
  ]),
  max_per_day: z.number().int().nonnegative(),
  min_gap_minutes: z.number().int().nonnegative(),
  digest_at: z.string().regex(/^\d{2}:\d{2}$/),
  important_override: z.boolean(),
});
export const RuleVersion = z.looseObject({
  person: z.string().min(1),
  version: z.number().int().nonnegative(),
  policy: Rule,
});
export const RuleState = z.looseObject({
  current: RuleVersion,
  versions: z.array(RuleVersion),
});
const share = z.number().min(0).max(1).nullable();
export const Measures = z.looseObject({
  interventions: z.number().int().nonnegative(),
  per_day: z.number().nonnegative().nullable(),
  fatigue: share,
  missed_before_due: share,
  unnecessary: share,
  judged: z.number().int().nonnegative(),
});
export const RulePreview = z.looseObject({
  person: z.string(),
  base_version: z.number().int().nonnegative(),
  kind: z.literal("expected"),
  events: z.number().int().nonnegative(),
  changed: z.array(
    z.looseObject({ event_id: id, before: z.string(), after: z.string() }),
  ),
  important_lost: z.array(z.string()),
  before: Measures,
  after: Measures,
  rejected_before: z.array(z.looseObject({ id, reason: z.string() })),
});
export const RuleProposal = z.looseObject({
  id,
  person: z.string(),
  base_version: z.number().int().nonnegative(),
  status: z.enum(["pending", "approved", "rejected", "stale", "blocked"]),
  policy: Rule,
});
