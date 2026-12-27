"""Read one committed C7 rule for a local C4 survey. No trial tick or writes."""

from dataclasses import asdict, dataclass

from .cache_trial import text


@dataclass(frozen=True)
class Binding:
    device: str
    registration: str  # opaque active registration alias
    grant: str  # changes even on off/on with the same folder selection
    selection: int  # C4 selection revision
    proposal: str
    evidence: str
    current: int  # current C7 rule, not necessarily the effective survey version
    sequence: int  # latest C7 event on this device


def project(trial, now, inspect):
    """inspect(core, device) reauthorizes locally and returns (active Binding,
    original registration alias for this proposal/evidence), or None. Never
    derive the original registration from the current one. Use only after commit.
    """
    if type(now) is not int:
        return None
    with trial.db.tx():
        live = inspect(trial.db, trial.device)
        if live is None:
            return None
        b, original = live
        if not (
            isinstance(b, Binding)
            and all(
                map(text, (b.device, b.registration, b.grant, b.proposal, b.evidence))
            )
            and b.device == trial.device
            and b.registration == original
            and type(b.selection) is int
            and b.selection >= 0
            and type(b.sequence) is int
            and b.sequence > 0
        ):
            return None
        state = trial.read()
        if not state or not state["events"]:
            return None
        last = state["events"][-1]
        if (
            b.proposal != state["proposal"]
            or b.evidence != state["evidence"]
            or b.sequence != last["seq"]
            or now < last["at"]
            or any(
                (m.get("origin") or {}).get("registration") != original
                for m in state["members"].values()
            )
        ):
            return None
        survey = trial.survey(now, current=b.current)
        if survey is None or (state["conflict"] and survey["version"] == 2):
            return None
        return dict(
            binding=asdict(b),
            survey=survey,
            end=state.get("end"),
            decision=state.get("verdict", {}).get("decision"),
        )
