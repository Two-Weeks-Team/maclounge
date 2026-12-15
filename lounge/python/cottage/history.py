from . import core as c


class History:
    def list_graph_versions(self, flow):
        rows = self.data(
            "SELECT data FROM graph_versions WHERE flow_id=? ORDER BY version", flow
        )
        for r in rows:
            r["active"] = r == rows[-1]
        return rows

    def active_graph(self, flow):
        return self.list_graph_versions(flow)[-1]

    def graph_version(self, flow, version):
        rows = self.list_graph_versions(flow)
        c.require(1 <= version <= len(rows))
        return rows[version - 1]

    def put_graph_version(
        self, flow, spec, parent=None, author="user", proposal_id=None, reason=""
    ):
        from lounge.graph.spec import validate

        validate(spec)
        c.require(spec["id"] == flow)
        with self.tx():
            history = self.list_graph_versions(flow)
            c.require((parent or 0) == len(history), "stale")
            obj = dict(
                flow_id=flow,
                version=len(history) + 1,
                parent=parent,
                spec=spec,
                spec_hash=c.sha(c.canonical(spec)),
                author=author,
                proposal_id=proposal_id,
                reason=reason,
                created_at=c.stamp(),
            )
            self.q(
                "INSERT INTO graph_versions VALUES(?,?,?)",
                flow,
                obj["version"],
                c.canonical(obj),
            )
            self.enqueue_bridge("version", dict(flow_id=flow, version=obj["version"]))
            return dict(obj, active=True)

    def rollback(self, flow, to_version, reason="rollback"):
        return self.put_graph_version(
            flow,
            self.graph_version(flow, to_version)["spec"],
            self.active_graph(flow)["version"],
            reason=reason,
        )

    def record_signal(self, s):
        return self.add("signals", s.get("event_id"), dict(at=c.stamp(), **s))

    def signals_since(self, since):
        return self.data(
            "SELECT data FROM signals WHERE json_extract(data,'$.at')>=?", since
        )

    def record_node_run(self, r):
        self.enqueue_bridge("node_run", dict(r, phase="leave"), r["event_id"])
        return self.add("node_runs", r["event_id"], r)

    def node_heat(self, flow, version, since):
        result = {}
        for table, field in [("node_runs", "entered_at"), ("signals", "at")]:
            for r in self.data(
                f"SELECT data FROM {table} WHERE json_extract(data,'$.{field}')>=?",
                since,
            ):
                if (
                    r.get("flow_id") == flow
                    and r.get("version") == version
                    and r.get("node_id")
                ):
                    row = result.setdefault(
                        r["node_id"],
                        dict(runs=0, corrections=0, rejections=0, ignored=0),
                    )
                    key = {
                        "correction": "corrections",
                        "rejection": "rejections",
                        "ignored": "ignored",
                    }.get(r.get("kind"), "runs" if table == "node_runs" else None)
                    if key:
                        row[key] += 1
        return result

    def rhythm_due(self, now):
        from datetime import datetime
        from zoneinfo import ZoneInfo

        from croniter import croniter

        fired = []
        with self.tx():
            for name, cron, tz, policy, last in self.q("SELECT * FROM rhythms"):
                zone = ZoneInfo(tz)
                it = croniter(cron, datetime.fromisoformat(last).astimezone(zone))
                due = []
                while (at := c.stamp(it.get_next(datetime))) <= now:
                    due.append(at)
                if not due:
                    continue
                self.q("UPDATE rhythms SET last=? WHERE name=?", due[-1], name)
                if policy == "coalesce_latest":
                    due = due[-1:]
                if policy == "skip":
                    due = [x for x in due if x[:16] == now[:16]]
                fired.extend(dict(name=name, ts=x) for x in due)
        return fired
