from . import core as c


def edit_preview(c, base, patch):
    """The preview of an edited change, over the same window and signals as an original proposal, or None when it
    cannot be made."""
    from lounge.graph.improve import candidates, simulate

    try:
        return simulate(c, base, patch, candidates(c, base))
    except Exception:
        return None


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

    def rejected_recently(self, flow, patch):
        """The same change was rejected in the last 30 days: it is not asked again."""
        key = c.sha(c.canonical([flow, patch["ops"]]))
        return bool(
            self.q(
                "SELECT 1 FROM graph_proposals WHERE json_extract(data,'$.patch_hash')=? AND json_extract(data,'$.status')='rejected' AND json_extract(data,'$.decided_at')>?",
                key,
                c.stamp(days=-30),
            )
        )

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
            c.require(not self.rejected_recently(flow, item["patch"]), "rejected")
            sim = item["simulation"]
            before = sim.get("quality_dev_before")
            better = sim["metrics_after"]["rejection"] < sim["metrics_before"][
                "rejection"
            ] and (before is None or before <= sim["quality_dev_after"])
            p = dict(
                item,
                id=c.uid(),
                patch_hash=key,
                # The version the preview was made on: a decision on any other one needs a new preview.
                base_version=base["version"],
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
        """Approve, edit or reject a proposal. Nothing changes before a decision, and a rejection changes nothing.
        A proposal whose preview drops a promise is never applied. One made on another version of the flow (another
        device decided first, or the flow was restored) is closed as stale and nothing is applied: a new preview is
        needed. Two devices deciding at once: the first wins, the second is refused as settled."""
        from lounge.graph.patch import apply_patch

        stale = False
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
                stale = p.get("base_version", base["version"]) != base["version"]
            if stale:
                p.update(status="stale", decided_at=c.stamp())
                self.save_proposal(p)
                self.enqueue_bridge("decided", dict(proposal_id=id))
            else:
                if decision != "reject":
                    c.require(
                        not p["simulation"].get("commitments_lost"), "commitment lost"
                    )
                    apply_patch(base, p["patch"])
                    if decision == "edit":
                        # An edit is a different change: its own preview decides, not the original's. One that
                        # cannot be previewed is not applied.
                        c.require(patch is not None, "edit needs a patch")
                        edited = edit_preview(self, base, patch)
                        c.require(edited is not None, "unverified")
                        c.require(not edited["commitments_lost"], "commitment lost")
                    spec = (
                        apply_patch(base, patch) if decision == "edit" else p["after"]
                    )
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
                    status={
                        "approve": "approved",
                        "edit": "edited",
                        "reject": "rejected",
                    }[decision],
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
        # Raised after the transaction, so the proposal stays closed as stale.
        c.require(not stale, "stale")
        return v
