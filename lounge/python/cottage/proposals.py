from . import core as c


class Proposals:
    def save_proposal(self, p):
        self.q("UPDATE graph_proposals SET data=? WHERE id=?", c.canonical(p), p["id"])

    def pending_proposals(self):
        with self.tx():
            result = []
            for item in self.data(
                "SELECT data FROM graph_proposals WHERE json_extract(data,'$.status')='pending'"
            ):
                if item["created_at"] <= c.stamp(days=-7):
                    item["status"] = "expired"
                    self.save_proposal(item)
                else:
                    result.append(item)
            return result

    def publish_morning(self):
        with self.tx():
            for p in self.pending_proposals():
                if p.pop("deferred", False):
                    self.notify_proposal(p)
                    self.save_proposal(p)

    def notify_proposal(self, p):
        self.enqueue_bridge(
            "proposal",
            dict(
                proposal_id=p["id"],
                flow_id=p["flow_id"],
                title=p["title"],
                rationale=p.get("rationale"),
                changed_count=len(p["simulation"]["changed"]),
                canvas_path="/canvas/proposals/" + p["id"],
            ),
        )
        self.enqueue_bridge("cat_state", dict(state="bring"))

    def create_proposal(self, item, *, defer=False):
        from lounge.graph.patch import apply_patch

        with self.tx():
            flow = item["flow_id"]
            base = self.active_graph(flow)
            after = apply_patch(base, item["patch"])
            pending = self.pending_proposals()
            c.require(
                len(pending) < 3 and not any(x["flow_id"] == flow for x in pending),
                "pending",
            )
            key = c.sha(c.canonical([flow, item["patch"]["ops"]]))
            c.require(
                not self.q(
                    "SELECT 1 FROM graph_proposals WHERE json_extract(data,'$.patch_hash')=? AND json_extract(data,'$.status')='rejected' AND json_extract(data,'$.decided_at')>?",
                    key,
                    c.stamp(days=-30),
                ),
                "rejected",
            )
            sim = item["simulation"]
            before = sim.get("quality_dev_before")
            better = sim["metrics_after"]["rejection"] < sim["metrics_before"][
                "rejection"
            ] and (before is None or before <= sim["quality_dev_after"])
            p = dict(
                item,
                id=c.uid(),
                patch_hash=key,
                created_at=c.stamp(),
                status="pending" if better else "discarded",
                deferred=better and defer,
                before=base["spec"],
                after=after,
                langsmith_compare_url=None,
            )
            self.q("INSERT INTO graph_proposals VALUES(?,?)", p["id"], c.canonical(p))
            if better and not defer:
                self.notify_proposal(p)
            return p

    def decide_proposal(self, id, decision, patch=None, reason=""):
        from lounge.graph.patch import apply_patch

        with self.tx():
            p = self.get("graph_proposals", id)
            c.require(
                p["status"] == "pending" and p["created_at"] > c.stamp(days=-7),
                "expired or settled",
            )
            c.require(decision in ("approve", "edit", "reject"))
            v = None
            flow = p["flow_id"]
            if decision != "reject":
                base = self.active_graph(flow)
                apply_patch(base, p["patch"])
                spec = apply_patch(base, patch) if decision == "edit" else p["after"]
                v = self.put_graph_version(
                    flow, spec, base["version"], "ai", id, reason
                )
            else:
                self.record_signal(
                    dict(
                        kind="rejection",
                        flow_id=flow,
                        ref_id=id,
                        detail=dict(hash=c.sha(reason)),
                    )
                )
            p.update(
                status={"approve": "approved", "edit": "edited", "reject": "rejected"}[
                    decision
                ],
                decided_at=c.stamp(),
            )
            self.save_proposal(p)
            self.q(
                "INSERT INTO graph_proposal_decisions VALUES(?,?)",
                id,
                c.canonical(
                    dict(
                        proposal_id=id,
                        decision=decision,
                        patch=patch,
                        version=v and v["version"],
                        at=p["decided_at"],
                        reason=c.scrub(reason)[0],
                    )
                ),
            )
            self.enqueue_bridge("decided", dict(proposal_id=id))
            return v
