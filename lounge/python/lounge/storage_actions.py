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

from cottage.core import canonical, storage_roots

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


def look(root, path):
    """The folder descriptor, the file name, its stat and its SHA-256, read under an allowed root."""
    if root not in storage_roots() or os.path.realpath(root) != root:
        raise Refused("the root is not allowed")
    parts = path.split("/")
    if parts[0] == SHELF or any(p in ("", ".", "..") for p in parts):
        raise Refused("not a listed file")
    fd = open_dir(root, parts[:-1])
    try:
        st, sha = read(fd, parts[-1])
    except BaseException:
        os.close(fd)
        raise
    return fd, parts[-1], st, sha


def check(args):
    """The folder descriptor, the file name and its stat once every check holds."""
    fd, name, st, sha = look(args["root"], args["path"])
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
    return dict(
        kind=args["kind"],
        path=args["path"],
        logical=st.st_size,
        allocated=st.st_blocks * 512,
        free_before=before,
        free_after=after,
        # What the volume shows, not what the file was: a move to the shelf frees nothing until the shelf is emptied.
        freed_measured=max(after - before, 0),
        **extra,
    )


def execute(c, req, receipt):
    args = req["args"]
    kind = args["kind"]
    if kind == "restore":
        return restore(c, args, receipt)
    fd, name, st = check(args)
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
            os.rename(name, name, src_dir_fd=fd, dst_dir_fd=sfd)
            moved = os.stat(name, dir_fd=sfd, follow_symlinks=False)
            if identity(moved) != args["identity"]:
                # Something else was moved: put it back if its place is still free, and keep it where it is if not.
                try:
                    os.link(
                        name, name, src_dir_fd=sfd, dst_dir_fd=fd, follow_symlinks=False
                    )
                    os.unlink(name, dir_fd=sfd)
                    raise Refused("another file took its place; put back")
                except FileExistsError:
                    raise Refused(
                        f"another file took its place; kept at {shelf}/{name}"
                    ) from None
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


def restore(c, args, receipt):
    if args["root"] not in storage_roots():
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
    shelf_has = shelf_is = place_has = False
    try:
        sfd = open_dir(args["root"], p["shelf"].split("/"))
        try:
            st = os.stat(p["name"], dir_fd=sfd, follow_symlinks=False)
            shelf_has, shelf_is = True, identity(st) == args["identity"]
        except FileNotFoundError:
            pass
        finally:
            os.close(sfd)
    except Refused:
        pass
    parts = args["path"].split("/")
    fd = open_dir(args["root"], parts[:-1])
    try:
        st = os.stat(parts[-1], dir_fd=fd, follow_symlinks=False)
        place_has = identity(st) == args["identity"]
    except FileNotFoundError:
        pass
    finally:
        os.close(fd)
    if p["kind"] == "restore" and place_has and shelf_is:
        # Stopped between the link back and removing the shelf entry: both names are the same file; finish it.
        sfd = open_dir(args["root"], p["shelf"].split("/"))
        try:
            os.unlink(p["name"], dir_fd=sfd)
        finally:
            os.close(sfd)
    if p["kind"] == "trash":
        if shelf_is and not place_has:
            return dict(
                kind="trash",
                path=args["path"],
                shelf=f"{p['shelf']}/{p['name']}",
                restorable=True,
                recovered=True,
            )
        if place_has and not shelf_has:
            return None
    if p["kind"] == "restore":
        if place_has:
            return dict(
                kind="restore", path=args["path"], restored=True, recovered=True
            )
        if shelf_is:
            return None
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

    def hold(reason, text):
        ev = c.add_evidence(
            dict(event_id=eid, source_ref="storage_listing", excerpt=text)
        )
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
        return hold("other", "파일은 한 번에 하나씩 제안합니다.")
    x = listed[0]
    want = x.get("want", "inspect")
    if want not in STORAGE_KINDS or want not in (x.get("kinds") or ["inspect"]):
        return hold("ineligible", "이 파일에 허락된 일이 아닙니다.")
    roots = storage_roots()
    if not roots:
        return hold("info_missing", "정리할 수 있는 폴더가 정해지지 않았습니다.")
    args = None
    for root in roots:
        if want == "restore":
            done = trashed(c, dict(root=root, path=str(x.get("path"))))
            if done:
                args = dict(done["args"], kind="restore")
                break
            continue
        try:
            fd, _, st, sha = look(root, str(x.get("path")))
        except Refused:
            continue
        os.close(fd)
        args = dict(
            root=root, path=x["path"], identity=identity(st), sha256=sha, kind=want
        )
        break
    if not args:
        return hold("info_missing", "목록의 파일을 지금 그대로 읽을 수 없습니다.")
    what = dict(
        inspect="크기만 확인",
        trash="선반으로 옮기기(되돌릴 수 있음)",
        restore="원래 자리로 되돌리기",
    )[want]
    ev = c.add_evidence(
        dict(
            event_id=eid, source_ref="storage_listing", excerpt=x["path"] + " · " + what
        )
    )
    c.record_verdict(
        dict(
            run,
            evidence_ids=[ev["id"]],
            decision="act",
            reason_code="user_pref",
            rationale="Mac이 목록에 올린 파일입니다. 승인 전에는 아무것도 바뀌지 않습니다.",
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
