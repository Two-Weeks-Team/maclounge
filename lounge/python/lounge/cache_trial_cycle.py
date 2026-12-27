"""Single-case C7 callbacks for the paired Mac's existing CacheHost.poll.

The installed owner must supply authenticated, purpose-specific local inputs.
There is no registration, scheduler, consent, work execution or settings write
here. Trial on the host's Core is the only C7 state. None means hold.
"""

from copy import deepcopy
from dataclasses import asdict, dataclass

from cottage.core import canonical
from . import cache_followup as followup
from . import cache_trial_feed as feed
from . import cache_trial_host as api
from . import cache_trial_parent as parent
from .cache_parent import _hold
from .cache_trial import Trial, require


@dataclass(frozen=True, repr=False)
class Basis:
    """Independent Mac receipt and observation checked against this AC plan.

    project is the enrolled opaque ReadableProject.id. The provider must pin
    its mapping to the same case on restart. Never manufacture this from AC.
    """

    scope: api.Scope
    project: str
    plan: dict
    observation: dict
    approved: bool
    independent: bool
    checked_at: int
    expires: int


@dataclass(frozen=True, repr=False)
class History:
    """Entire approved historical input, independently reread from this project."""

    project: str
    approved: bool
    checked_at: int
    expires: int
    feed: api.Feed


def _fresh(item, now):
    return (
        item.approved is True
        and parent._number(item.checked_at)
        and parent._number(item.expires)
        and item.checked_at == now < item.expires
    )


def _verified_inputs(origin, scope, gate, basis, clock, project, action):
    frozen = None

    def verified(purpose):
        nonlocal frozen
        live = gate(purpose)
        if purpose == "inspect" and action != "receive":
            # A pending request can be cancelled while the child is running.
            # Recheck its purpose before each fresh owner inspection.
            purpose_grant = gate(action)
            require((purpose_grant.now, purpose_grant.utc) == (live.now, live.utc))
        fact = deepcopy(basis())
        now = clock()
        require(
            type(live) is parent.Current
            and parent._number(now)
            and live.utc == now
            and type(fact) is Basis
            and _fresh(fact, now)
            and fact.independent is True
            and fact.project == project
            and type(fact.scope) is api.Scope
            and canonical(asdict(fact.scope)) == canonical(asdict(scope))
            and canonical(fact.plan) == canonical(origin.context["project"])
            and canonical(fact.observation) == canonical(origin.body)
        )
        stamp = (canonical(asdict(fact)), live.now)
        require(frozen is None or frozen == stamp)
        frozen = stamp
        return live

    return verified


def _apply(owner, action, check, scope, project, original, history, manifest, read):
    statements, events = original
    now = check(action).utc
    previous_history = previous_members = None

    def prior():
        nonlocal previous_history
        value = deepcopy(history())
        require(
            type(value) is History
            and _fresh(value, now)
            and value.project == project
            and type(value.feed) is api.Feed
            and value.feed.complete is True
            and type(value.feed.scope) is api.Scope
            and canonical(asdict(value.feed.scope)) == canonical(asdict(scope))
        )
        encoded = canonical(asdict(value))
        require(previous_history is None or previous_history == encoded)
        previous_history = encoded
        return value.feed

    def source(offer):
        fact, raw = read(offer)
        require(fact.project == project)
        return fact, raw

    def committed_members(live, state):
        # Projection must not publish a saved decision from withdrawn receipts.
        # New members or extended coverage must go through observe first.
        nonlocal previous_members
        snapshot = deepcopy(manifest())
        value, facts = feed._read(snapshot, live, state, now, source)
        rows = api._records(scope, value)
        require(
            {row.offer: asdict(followup._member(row, now)) for row in rows}
            == state["members"]
        )
        pinned = (snapshot, facts)
        require(previous_members is None or previous_members == pinned)
        previous_members = pinned

    def access(purpose):
        require(purpose == action and owner.book.depth == 1)
        parent._authorized(check)
        live = check(action).access
        state = Trial(owner.book, scope.device).read()
        require(
            statements[1].value is True
            and state["review"]["agree"] is True
            and state["authority"]["proposal_source"] == statements[0].source
            and state["review"]["source"] == statements[1].source
            and canonical(state["events"][:2]) == canonical(events)
        )
        # On a confirmed different service revision the existing host retires
        # an active trial even when its former move records are unavailable.
        retiring = action == "observe" and live.current != 2 and "verdict" not in state
        if action in ("project", "observe") and "preview" in state and not retiring:
            _, proof = api._history(scope, prior(), state["events"][2]["at"])
            require(proof == state["history_proof"])
        if action == "project":
            require(not state["conflict"])
            if state["members"]:
                committed_members(live, state)
        # A local proof read can itself signal a changed choice. The last
        # permission check must follow those reads inside the transaction.
        parent._authorized(check)
        require(check(action).access == live)
        return live

    if action == "observe":
        result = feed.observe(
            owner, now=now, current=access, manifest=manifest, read=source
        )
        if result is not None:
            summary, _ = result
            # Historical verdicts never become a second rollback. Only a
            # separate committed project call supplies the C4 survey.
            return dict(report=summary["report"], rolled_back=summary["rolled_back"])
        return None
    return owner.cache_rule(action, now=now, current=access, read=prior)


@_hold
def advance(
    owner,
    action,
    *,
    origin,
    request,
    current,
    guard,
    program,
    workspace,
    sha256,
    clock,
    project,
    basis,
    history=None,
    manifest=None,
    read=None,
):
    """Run one explicit request inside the installed owner's existing callback.

    current returns parent.Current for each purpose and must deny a retired
    generation even after restart. clock reads the independently checked ML
    second. project is the original registered Mac project for this case,
    independent of the live basis and history. All three are trusted local
    inputs and must be reacquired from their original authorities. Hold on any
    missing fact. Never call under guard or a transaction. AC runs outside
    both. The caller must reauthorize the same selection before consuming the
    committed project response in CacheTrialLink.
    """
    parent._service(owner)
    require(action in ("receive", "simulate", "activate", "observe", "project"))
    require(api._alias(request))
    o = deepcopy(origin)
    scope, expected = parent._expected(o)
    require(feed._alias(project))
    with guard:
        revision = 1
        if action != "receive":
            active = deepcopy(current(action))
            require(
                type(active) is parent.Current and type(active.access) is api.Access
            )
            revision = active.access.current
        gate = parent._live_checks(owner, o, scope, request, current, revision=revision)
        if action != "receive":
            require(canonical(asdict(gate(action))) == canonical(asdict(active)))
        parent._authorized(gate)
    check = _verified_inputs(o, scope, gate, basis, clock, project, action)
    if action == "receive":
        return parent.receive(
            owner,
            origin=o,
            request=request,
            current=check,
            guard=guard,
            program=program,
            workspace=workspace,
            sha256=sha256,
        )
    pair = parent._inspect(owner, o, expected, check, guard, program, workspace, sha256)
    original = parent._statements(o, scope, pair)
    with guard:
        parent._authorized(check)
        return _apply(
            owner, action, check, scope, project, original, history, manifest, read
        )
