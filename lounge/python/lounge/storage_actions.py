"""Storage actions the Mac listed and the person approved: look at a file, move it to a shelf under the same root, or
put it back.

Nothing here takes a command, a pattern or a path outside the roots named in LOUNGE_STORAGE_ROOTS. Each action names
one file by root, path, identity (device, inode, size, change time of its content) and SHA-256. Right before anything
moves, the folders from the root down are opened one by one without following a link, and the file is read again; a
file that changed, a folder swapped for a link, or a folder that can no longer be written leaves everything as it was.
Looking writes nothing. A move to the shelf frees nothing until the shelf is emptied, and the receipt says so with the
free space measured before and after.
"""

import hashlib
import os
import stat

from cottage.core import canonical, kept_by_lounge, storage_roots

SHELF = ".maclounge-shelf"


class Refused(Exception):
    """Nothing was written: a check right before the action did not hold."""


def identity(st):
    return f"{st.st_dev}:{st.st_ino}:{st.st_size}:{st.st_mtime_ns}"


def open_dir(root, parts):
    """The folder holding the file, opened from the root down one part at a time without following a link."""
    fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        for part in parts:
            nxt = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            os.close(fd)
            fd = nxt
    except OSError as exc:
        os.close(fd)
        raise Refused("a folder on the way is a link or cannot be opened") from exc
    return fd


def read(fd, name):
    """The file's identity and SHA-256, read through a descriptor that never follows a link."""
    try:
        st = os.stat(name, dir_fd=fd, follow_symlinks=False)
    except FileNotFoundError:
        raise Refused("the file is gone") from None
    if not stat.S_ISREG(st.st_mode):
        raise Refused("not a regular file")
    try:
        f = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=fd)
    except OSError as exc:
        raise Refused("the file cannot be read") from exc
    h = hashlib.sha256()
    try:
        before = os.fstat(f)
        while chunk := os.read(f, 1 << 20):
            h.update(chunk)
        after = os.fstat(f)
    finally:
        os.close(f)
    if identity(before) != identity(after) or identity(before) != identity(st):
        raise Refused("the file changed while it was read")
    return st, h.hexdigest()


def free(root):
    s = os.statvfs(root)
    return s.f_bavail * s.f_frsize


def look(root, path, home=None):
    """The folder descriptor, the file name, its stat and its SHA-256, read under an allowed root."""
    if root not in storage_roots(home) or os.path.realpath(root) != root:
        raise Refused("the root is not allowed")
    parts = path.split("/")
    if parts[0] == SHELF or any(p in ("", ".", "..") for p in parts):
        raise Refused("not a listed file")
    if kept_by_lounge(home, os.path.join(root, path)):
        raise Refused("the lounge's own file")
    fd = open_dir(root, parts[:-1])
    try:
        st, sha = read(fd, parts[-1])
    except BaseException:
        os.close(fd)
        raise
    return fd, parts[-1], st, sha


def check(args, home=None):
    """The folder descriptor, the file name and its stat once every check holds."""
    fd, name, st, sha = look(args["root"], args["path"], home)
    if identity(st) != args["identity"] or sha != args["sha256"]:
        os.close(fd)
        raise Refused("the file is not the one approved")
    return fd, name, st


def plan(c, receipt, value):
    """Stored in the receipt before anything moves, so a run that stops is settled by looking, not guessed."""
    c.q(
        "UPDATE receipts SET data=json_set(data,'$.plan',json(?)) WHERE id=? AND json_extract(data,'$.state')='executing'",
        canonical(value),
        receipt["id"],
    )


def measured(args, st, before, after, **extra):
    """What a run did, kept apart: the file's size, its blocks, and the volume's free space read before and after.

    The volume changes for reasons of its own (other apps, a build, a cache), so its change is reported as observed and
    never as what this run freed. Looking, moving to the shelf and putting back all free nothing: the file stays on the
    same volume. Only emptying the shelf would, and nothing here empties it."""
    return dict(
        kind=args["kind"],
        path=args["path"],
        logical=st.st_size,
        allocated=st.st_blocks * 512,
        free_before=before,
        free_after=after,
        volume_change=after - before,
        # What this run freed: nothing (freed_measured keeps the earlier name for the same figure).
        reclaimed=0,
        freed_measured=0,
        **extra,
    )


def execute(c, req, receipt):
    args = req["args"]
    kind = args["kind"]
    if kind == "restore":
        return restore(c, args, receipt)
    fd, name, st = check(args, c.home)
    try:
        before = free(args["root"])
        if kind == "inspect":
            return measured(args, st, before, free(args["root"]), writes=0)
        root_dev = os.stat(args["root"]).st_dev
        if st.st_dev != root_dev:
            raise Refused("on another volume than its root")
        if not os.access(".", os.W_OK, dir_fd=fd):
            raise Refused("the folder can no longer be written")
        shelf = f"{SHELF}/{receipt['id']}"
        plan(c, receipt, dict(kind="trash", shelf=shelf, name=name))
        rfd = os.open(args["root"], os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            for part in (SHELF, receipt["id"]):
                try:
                    os.mkdir(part, 0o700, dir_fd=rfd)
                except FileExistsError:
                    pass
                nxt = os.open(
                    part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=rfd
                )
                os.close(rfd)
                rfd = nxt
        except OSError as exc:
            os.close(rfd)
            raise Refused("the shelf cannot be made") from exc
        sfd = rfd
        try:
            # Read once more at the last moment; then the move itself, within one volume.
            st2, sha2 = read(fd, name)
            if identity(st2) != args["identity"] or sha2 != args["sha256"]:
                raise Refused("the file changed right before the move")
            move(fd, sfd, name, args["identity"])
        finally:
            os.close(sfd)
        return measured(
            args,
            st,
            before,
            free(args["root"]),
            shelf=f"{shelf}/{name}",
            restorable=True,
        )
    finally:
        os.close(fd)


def move(fd, sfd, name, ident):
    """Move one file from folder fd into the shelf folder sfd, never over anything already there.

    A second name is made first and fails if the shelf already holds one (nothing changes then); the old name is
    removed only while it is still the same file. A run that stops between the two leaves both names on one file,
    which lookup finishes."""
    try:
        os.link(name, name, src_dir_fd=fd, dst_dir_fd=sfd, follow_symlinks=False)
    except FileExistsError:
        raise Refused(
            "the shelf already holds a file of that name; both kept"
        ) from None
    except OSError as exc:
        raise Refused("the file cannot be moved to the shelf") from exc
    shelved = os.stat(name, dir_fd=sfd, follow_symlinks=False)
    here = os.stat(name, dir_fd=fd, follow_symlinks=False)
    if identity(shelved) != ident or (here.st_dev, here.st_ino) != (
        shelved.st_dev,
        shelved.st_ino,
    ):
        # Not the approved file after all: take the new name away again and leave everything as it was.
        os.unlink(name, dir_fd=sfd)
        raise Refused("another file took its place; left as it was")
    os.unlink(name, dir_fd=fd)


def trashed(c, args):
    """The latest finished move of this file to the shelf, not yet put back: its receipt, or None."""
    import json

    rows = c.q(
        "SELECT x.data, a.data FROM receipts x JOIN approval_requests a ON a.id=x.request_id"
        " WHERE json_extract(a.data,'$.tool')='storage_action' AND json_extract(a.data,'$.args.kind') IN ('trash','restore')"
        " AND json_extract(a.data,'$.args.root')=? AND json_extract(a.data,'$.args.path')=?"
        " AND json_extract(x.data,'$.state')='done' ORDER BY x.rowid",
        args["root"],
        args["path"],
    )
    last = None
    for x, a in rows:
        r, req = json.loads(x), json.loads(a)
        if args.get("identity") not in (None, req["args"]["identity"]):
            continue
        last = (r, req) if req["args"]["kind"] == "trash" and r.get("plan") else None
    if last is None:
        return None
    r, req = last
    return dict(r, args=req["args"])


def shelved(c):
    """What the lounge can put back now, as the ledger holds it: for each file, its last finished move to the shelf
    not since put back, in a folder still allowed. Asking, refusing, cancelling or failing adds nothing here."""
    import json

    roots = storage_roots(c.home)
    last = {}
    for x, a in c.q(
        "SELECT x.data, a.data FROM receipts x JOIN approval_requests a ON a.id=x.request_id"
        " WHERE json_extract(a.data,'$.tool')='storage_action' AND json_extract(a.data,'$.args.kind') IN ('trash','restore')"
        " AND json_extract(x.data,'$.state')='done' ORDER BY x.rowid"
    ):
        r, req = json.loads(x), json.loads(a)
        key = (req["args"]["root"], req["args"]["path"])
        last[key] = (
            r["id"] if req["args"]["kind"] == "trash" and r.get("plan") else None
        )
    return [
        dict(root=root, path=path, receipt_id=rid)
        for (root, path), rid in last.items()
        if rid and root in roots
    ]


def publish(c, applied=None):
    """Tell the Mac what the lounge now holds: the folders it applies (and the frame that set them, when one did) and
    what it can put back. The Mac shows only this, never what it asked for."""
    c.enqueue_bridge(
        "storage_state",
        dict(roots=storage_roots(c.home), shelved=shelved(c), applied=applied),
    )


def restore(c, args, receipt):
    if args["root"] not in storage_roots(c.home):
        raise Refused("the root is not allowed")
    done = trashed(c, args)
    if not done:
        raise Refused("no finished move of this file")
    shelf = done["plan"]["shelf"]
    name = done["plan"]["name"]
    parts = args["path"].split("/")
    sfd = open_dir(args["root"], shelf.split("/"))
    try:
        st, sha = read(sfd, name)
        if identity(st) != args["identity"] or sha != args["sha256"]:
            raise Refused("the shelved file is not the one moved")
        fd = open_dir(args["root"], parts[:-1])
        try:
            plan(c, receipt, dict(kind="restore", shelf=shelf, name=name))
            before = free(args["root"])
            try:
                # Never over another file: a link fails if the name is taken, and only then is the shelf entry removed.
                os.link(
                    name,
                    parts[-1],
                    src_dir_fd=sfd,
                    dst_dir_fd=fd,
                    follow_symlinks=False,
                )
            except FileExistsError:
                raise Refused("another file now has its name; both are kept") from None
            os.unlink(name, dir_fd=sfd)
            return measured(args, st, before, free(args["root"]), restored=True)
        finally:
            os.close(fd)
    finally:
        os.close(sfd)


def lookup(c, key):
    """Settle a storage run that stopped while executing: a dict when the move happened, None when it surely did not,
    an exception when it cannot tell."""
    import json

    (rec,) = [
        json.loads(d)
        for (d,) in c.q(
            "SELECT data FROM receipts WHERE json_extract(data,'$.idempotency_key')=?",
            key,
        )
    ]
    req = c.get("approval_requests", rec["request_id"])
    args = req["args"]
    p = rec.get("plan")
    if not p:
        return None  # The plan is stored before anything moves.

    def at(parts):
        try:
            fd = open_dir(args["root"], parts[:-1])
        except Refused:
            return None, None
        try:
            return fd, os.stat(parts[-1], dir_fd=fd, follow_symlinks=False)
        except FileNotFoundError:
            return fd, None

    if args["root"] not in storage_roots(c.home):
        # The folder is no longer allowed: nothing is changed, whatever state the run stopped in. Both names (if both
        # are there) stay, and the run is left for the person to look at.
        raise PermissionError("the folder is no longer allowed; nothing changed")
    sfd, shelf = at(p["shelf"].split("/") + [p["name"]])
    fd, place = at(args["path"].split("/"))
    try:

        def ok(st):
            return st is not None and identity(st) == args["identity"]

        both = (
            ok(shelf)
            and place is not None
            and (place.st_dev, place.st_ino) == (shelf.st_dev, shelf.st_ino)
        )
        if both:
            # Stopped between making the second name and removing the first: one file under two names. Finish it.
            if p["kind"] == "trash":
                os.unlink(args["path"].split("/")[-1], dir_fd=fd)
                place = None
            else:
                os.unlink(p["name"], dir_fd=sfd)
                shelf = None
        if p["kind"] == "trash":
            if ok(shelf) and place is None:
                return dict(
                    kind="trash",
                    path=args["path"],
                    shelf=f"{p['shelf']}/{p['name']}",
                    restorable=True,
                    recovered=True,
                    reclaimed=0,
                )
            if ok(place):
                return None  # Never moved; whatever the shelf holds was there before and stays.
        if p["kind"] == "restore":
            if ok(place) and shelf is None:
                return dict(
                    kind="restore",
                    path=args["path"],
                    restored=True,
                    recovered=True,
                    reclaimed=0,
                )
            if ok(shelf):
                return None
    finally:
        for d in (fd, sfd):
            if d is not None:
                os.close(d)
    raise RuntimeError("the file is in neither place as approved")


def propose(c, n, s, mode):
    """The graph step for a file the Mac listed: read it now, then ask to look at it, move it to the shelf or put it
    back. Held, with nothing asked, when no root is allowed, more than one file is listed, the kind is not listed for
    it, or the file cannot be read as it is now. The approval card comes from the flow's interrupt, like any action."""
    from cottage.core import STORAGE_KINDS, stamp
    from langgraph.types import interrupt

    e = s["event"]
    eid = e["id"]
    mine = [
        v
        for v in c.trace(eid)["verdicts"]
        if v.get("run_id") == s["run_id"] and v.get("node_id") == n["id"]
    ]
    if mine:
        # Resumed after the decision: the proposal was made once and is not made again.
        v = mine[-1]
        return dict(s, verdict=v, decision=v["decision"], stop=v["decision"] != "act")
    run = dict(
        event_id=eid,
        run_id=s["run_id"],
        flow_id=s["flow"],
        version=s["version"],
        node_id=n["id"],
        mode=mode,
    )

    read = []

    def looked(ev):
        # The file was read from the allowed folders: one local call in the run's record, answered by its evidence.
        from . import trajectory

        trajectory.local(
            c,
            eid,
            s["run_id"],
            n["id"],
            "read_storage_file",
            {},
            dict(evidence_id=ev["id"]),
        )

    def hold(reason, text):
        ev = c.add_evidence(
            dict(event_id=eid, source_ref="storage_listing", excerpt=text)
        )
        if read:
            looked(ev)
        v = c.record_verdict(
            dict(
                run,
                evidence_ids=[ev["id"]],
                decision="hold",
                reason_code=reason,
                rationale=text,
                recheck_at=stamp(hours=1),
            )
        )
        c.enqueue_bridge("cat_state", dict(state="sleep"), eid)
        return dict(s, verdict=v, decision="hold", stop=True)

    listed = [x for x in (e["payload"].get("candidates") or []) if isinstance(x, dict)]
    if len(listed) != 1:
        return hold("other", "Suggest one file at a time.")
    x = listed[0]
    want = x.get("want", "inspect")
    if want not in STORAGE_KINDS or want not in (x.get("kinds") or ["inspect"]):
        return hold("ineligible", "You have not allowed this action for this file.")
    roots = storage_roots(c.home)
    if not roots:
        return hold("info_missing", "No folder is approved for cleanup.")
    found = []
    read.append(True)
    for root in roots:
        if want == "restore":
            done = trashed(c, dict(root=root, path=str(x.get("path"))))
            if done:
                found.append(dict(done["args"], kind="restore"))
            continue
        try:
            fd, _, st, sha = look(root, str(x.get("path")), c.home)
        except Refused:
            continue
        os.close(fd)
        found.append(
            dict(
                root=root, path=x["path"], identity=identity(st), sha256=sha, kind=want
            )
        )
    if len(found) > 1:
        # The same name under two allowed folders: which file is meant is not settled, so nothing is asked.
        return hold(
            "conflict",
            "Multiple approved folders contain a file with this name: "
            + ", ".join(os.path.basename(a["root"]) + "/" + a["path"] for a in found),
        )
    if not found:
        return hold(
            "info_missing", "The listed file is no longer available as recorded."
        )
    (args,) = found
    what = dict(
        inspect="Check size only",
        trash="Move to shelf (reversible)",
        restore="Restore to original location",
    )[want]
    # Which folder and which file, as the approval card shows them: the folder by name, the file under it.
    ev = c.add_evidence(
        dict(
            event_id=eid,
            source_ref="storage_listing",
            excerpt=os.path.basename(args["root"]) + "/" + x["path"] + " · " + what,
        )
    )
    looked(ev)
    c.record_verdict(
        dict(
            run,
            evidence_ids=[ev["id"]],
            decision="act",
            reason_code="user_pref",
            rationale="This file is on the Mac inventory. Nothing changes before approval.",
        )
    )
    interrupt(
        dict(
            action_requests=[
                dict(name="storage_action", args=dict(args, evidence_ids=[ev["id"]]))
            ]
        )
    )
    return s
