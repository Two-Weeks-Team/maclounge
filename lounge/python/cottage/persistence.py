import asyncio
import base64
import json
from datetime import datetime

from langgraph.checkpoint.base import (
    WRITES_IDX_MAP,
    BaseCheckpointSaver,
    CheckpointTuple,
    get_checkpoint_metadata,
)
from langgraph.store.base import BaseStore, GetOp, Item, PutOp, SearchItem, SearchOp


def key(cfg):
    c = (cfg or {}).get("configurable", {})
    return c.get("thread_id"), c.get("checkpoint_ns", ""), c.get("checkpoint_id")


def config(t, n, i):
    return {"configurable": dict(thread_id=t, checkpoint_ns=n, checkpoint_id=i)}


class Persistence:
    def cp_put(self, cfg, id, data):
        t, n, _ = key(cfg)
        self.q(
            "INSERT OR REPLACE INTO checkpoints VALUES(?,?,?,?)",
            t,
            n,
            id,
            json.dumps(data),
        )
        return config(t, n, id)

    def cp_put_writes(self, cfg, writes, task_id):
        with self.tx():
            for i, (chan, value) in enumerate(writes):
                idx = WRITES_IDX_MAP.get(chan, i)
                mode = "REPLACE" if idx < 0 else "IGNORE"
                self.q(
                    f"INSERT OR {mode} INTO checkpoint_writes VALUES(?,?,?,?,?,?)",
                    *key(cfg),
                    task_id,
                    idx,
                    json.dumps([chan, value]),
                )

    def cp_list(self, cfg=None, before=None):
        t, n, i = key(cfg)
        where = []
        args = []
        for col, v in (
            ("thread", t),
            ("ns", n if cfg and "checkpoint_ns" in cfg["configurable"] else None),
            ("id", i),
        ):
            if v is not None:
                where.append(col + "=?")
                args.append(v)
        if before:
            where.append("id<?")
            args.append(key(before)[2])
        for thread, ns, id, data in self.q(
            "SELECT * FROM checkpoints WHERE "
            + (" AND ".join(where) or "1")
            + " ORDER BY id DESC",
            *args,
        ):
            writes = self.q(
                "SELECT task,data FROM checkpoint_writes WHERE thread=? AND ns=? AND id=? ORDER BY task,idx",
                thread,
                ns,
                id,
            )
            yield (
                config(thread, ns, id),
                json.loads(data),
                [(task, *json.loads(row)) for task, row in writes],
            )

    def cp_get(self, cfg):
        return next(self.cp_list(cfg), None)

    def cp_delete_thread(self, t):
        with self.tx():
            for table in ["checkpoints", "checkpoint_writes"]:
                self.q(f"DELETE FROM {table} WHERE thread=?", t)

    def store_batch(self, ops):
        from .core import stamp

        out = []
        with self.tx():
            for op in ops:
                if isinstance(op, (PutOp, GetOp)):
                    ns = json.dumps(op.namespace)
                    items = self.data(
                        "SELECT data FROM store_items WHERE ns=? AND key=?", ns, op.key
                    )
                    if isinstance(op, GetOp):
                        out.append(item(items[0]) if items else None)
                        continue
                    if op.value is None:
                        self.q(
                            "DELETE FROM store_items WHERE ns=? AND key=?", ns, op.key
                        )
                    else:
                        self.q(
                            "INSERT OR REPLACE INTO store_items VALUES(?,?,?)",
                            ns,
                            op.key,
                            json.dumps(
                                dict(
                                    namespace=op.namespace,
                                    key=op.key,
                                    value=op.value,
                                    created_at=items[0]["created_at"]
                                    if items
                                    else stamp(),
                                    updated_at=stamp(),
                                )
                            ),
                        )
                    out.append(None)
                else:
                    # Only PutOp's JSON tuple namespaces contain LangGraph items.
                    # Other features share this table with private record shapes.
                    rows = self.data(
                        "SELECT data FROM store_items WHERE CASE WHEN json_valid(ns) "
                        "THEN json_type(ns)='array' ELSE 0 END ORDER BY rowid DESC"
                    )
                    if isinstance(op, SearchOp):
                        found = [
                            item(r, SearchItem)
                            for r in rows
                            if tuple(r["namespace"][: len(op.namespace_prefix)])
                            == op.namespace_prefix
                            and all(
                                r["value"].get(k) == v
                                for k, v in (op.filter or {}).items()
                            )
                        ]
                    else:

                        def match(ns, c):
                            part = (
                                ns[: len(c.path)]
                                if c.match_type == "prefix"
                                else ns[-len(c.path) :]
                            )
                            return len(part) == len(c.path) and all(
                                a == "*" or a == b for a, b in zip(c.path, part)
                            )

                        found = sorted(
                            {
                                tuple(r["namespace"][: op.max_depth])
                                for r in rows
                                if all(
                                    match(r["namespace"], c)
                                    for c in op.match_conditions or ()
                                )
                            }
                        )
                    out.append(found[op.offset : op.offset + op.limit])
        return out


def item(d, cls=Item):
    return cls(
        **{
            **d,
            "namespace": tuple(d["namespace"]),
            "created_at": datetime.fromisoformat(d["created_at"]),
            "updated_at": datetime.fromisoformat(d["updated_at"]),
        }
    )


class CottageStore(BaseStore):
    def __init__(self, core):
        self.core = core

    def batch(self, ops):
        return self.core.store_batch(ops)

    async def abatch(self, ops):
        return await asyncio.to_thread(self.batch, list(ops))


class CottageCheckpointSaver(BaseCheckpointSaver):
    def __init__(self, core):
        super().__init__()
        self.core = core

    def dump(self, v):
        k, data = self.serde.dumps_typed(v)
        return k, base64.b64encode(data).decode()

    def load(self, v):
        return self.serde.loads_typed((v[0], base64.b64decode(v[1])))

    def put(self, config, checkpoint, metadata, new_versions):
        return self.core.cp_put(
            config,
            checkpoint["id"],
            [
                self.dump(checkpoint),
                self.dump(get_checkpoint_metadata(config, metadata)),
                key(config)[2],
            ],
        )

    def put_writes(self, config, writes, task_id, task_path=""):
        self.core.cp_put_writes(config, [(c, self.dump(v)) for c, v in writes], task_id)

    def list(self, cfg=None, *, filter=None, before=None, limit=None, **kwargs):
        for c, (cp, md, parent), writes in self.core.cp_list(
            cfg or kwargs.get("config"), before
        ):
            if limit == 0:
                break
            metadata = self.load(md)
            if not all(metadata.get(k) == v for k, v in (filter or {}).items()):
                continue
            yield CheckpointTuple(
                c,
                self.load(cp),
                metadata,
                config(*key(c)[:2], parent) if parent else None,
                [(t, ch, self.load(v)) for t, ch, v in writes],
            )
            if limit:
                limit -= 1

    def get_tuple(self, config):
        cfg = dict(config, configurable={"checkpoint_ns": "", **config["configurable"]})
        return next(self.list(cfg, limit=1), None)

    def delete_thread(self, thread_id):
        self.core.cp_delete_thread(thread_id)

    async def aput(self, *a, **kw):
        return await asyncio.to_thread(self.put, *a, **kw)

    async def aput_writes(self, *a, **kw):
        return await asyncio.to_thread(self.put_writes, *a, **kw)

    async def aget_tuple(self, *a, **kw):
        return await asyncio.to_thread(self.get_tuple, *a, **kw)

    async def adelete_thread(self, *a, **kw):
        return await asyncio.to_thread(self.delete_thread, *a, **kw)

    async def alist(self, *a, **kw):
        for row in await asyncio.to_thread(lambda: list(self.list(*a, **kw))):
            yield row
