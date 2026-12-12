from pathlib import PurePosixPath


def _number(facts: dict[str, object], key: str) -> int | None:
    value = facts.get(key)
    return value if type(value) is int and value >= 0 else None


def _ids(value: object) -> set[str] | None:
    if not isinstance(value, list) or not all(
        isinstance(x, str) and x.strip() and x == x.strip() for x in value
    ):
        return None
    unique = set(value)
    return unique if len(unique) == len(value) else None


def evaluate(area: str, facts: dict[str, object]) -> dict[str, object]:
    """Classify evidence without modifying files. A select decision allows review only."""
    def yes(key: str) -> bool:
        return facts.get(key) is True

    def no(key: str) -> bool:
        return facts.get(key) is False

    def result(decision: str, **details: object) -> dict[str, object]:
        return {"decision": decision, **details}

    protected = (
        "permissionDenied", "inUse", "launcherReference", "indirectReference",
        "activeReference", "rollbackReference", "originalFormatRequired",
        "locked", "activeRunner", "jobCanStart", "protected",
    )
    if any(yes(key) for key in protected):
        return result("protect")
    if yes("cloudPlaceholder"):
        return result("protect", contentReads=0)
    if yes("resultsTruncated") or yes("queryUnavailable"):
        return result("protect")
    if yes("conflictingEvidence") or no("evidenceComplete"):
        return result("inspect")
    boolean_fields = {
        *protected, "cloudPlaceholder", "resultsTruncated", "queryUnavailable",
        "conflictingEvidence", "evidenceComplete", "frequentReuse", "rebuildVerified",
        "lockModified", "inactive", "ignored", "reinstallVerified", "registered",
        "exists", "detachedHead", "otherWorkerUsing", "shared", "local",
        "equalContent", "metadataEqual", "independent", "symlink", "alias",
        "package", "syncPath", "partialDownload", "mountedImage",
        "meaningfulMetadataDifference", "privateSizeSupported", "receiptWritable",
        "fileIdChanged", "ancestorBecameSymlink", "alreadyConsumed", "activeJobStarted",
        "keeperMissing", "overlappingRoots", "destinationExists", "expired",
        "snapshotChanged", "interrupted", "originalChangedAfterVerification",
        "unsupportedMetadata", "duplicateEntries", "extractionLimitExceeded",
        "entryIsLink", "hashMatches", "metadataRestored", "replaceApproved",
        "sampleOnly", "restorable", "restoreVerified", "cold",
        "archiveCostAlreadyPaid", "originalRetained",
    }
    numeric_fields = {
        "trackedFiles", "untrackedFiles", "unpublishedCommits", "uniqueIgnoredFiles",
        "keepCount", "linkCount", "selectedLinks", "privateBytes", "allocatedBytes",
        "unexpectedChildren", "freeBefore", "freeAfter", "pendingReviews", "available",
        "peakRequired", "archiveAllocated", "overhead", "free", "removeNet",
        "archiveNet", "selectedNet", "remainingReturn",
    }
    if any(key in facts and type(facts[key]) is not bool for key in boolean_fields):
        return result("inspect")
    if any(key in facts and _number(facts, key) is None for key in numeric_fields):
        return result("inspect")

    if area == "cache":
        if yes("frequentReuse"):
            return result("inspect", included=False)
        if yes("rebuildVerified") and no("inUse") and no("indirectReference"):
            return result("select")
    elif area == "dependency":
        if yes("lockModified"):
            return result("inspect")
        if (yes("inactive") and yes("ignored")
                and _number(facts, "trackedFiles") == 0
                and yes("reinstallVerified")):
            return result("select")
    elif area == "worktree":
        if facts.get("orcaSession") in ("active", "waiting", "sleeping", "resumable"):
            return result("protect")
        if any((_number(facts, key) or 0) > 0 for key in (
            "untrackedFiles", "unpublishedCommits", "uniqueIgnoredFiles",
        )) or yes("detachedHead") or yes("otherWorkerUsing"):
            return result("protect")
        if yes("registered") and no("exists"):
            return result("inspect", estimateBytes=0)
    elif area in ("orca", "backup", "release"):
        return result("protect")
    elif area == "docker":
        if "approvedIds" in facts or "observedIds" in facts:
            approved = _ids(facts.get("approvedIds"))
            observed = _ids(facts.get("observedIds"))
            if approved is None or observed is None or approved != observed:
                return result("reject")
        if yes("shared"):
            return result("inspect", hostEstimateBytes=None)
    elif area == "download":
        keep = _number(facts, "keepCount")
        if keep == 0:
            return result("protect")
        if any(yes(key) for key in (
            "symlink", "alias", "package", "syncPath", "partialDownload",
            "mountedImage", "meaningfulMetadataDifference",
        )):
            return result("inspect")
        if (yes("local") and yes("equalContent") and yes("metadataEqual")
                and yes("independent") and keep is not None and keep > 0):
            return result("select", action="trash")
    elif area == "file":
        links, selected = _number(facts, "linkCount"), _number(facts, "selectedLinks")
        if links is not None and selected is not None and selected < links:
            return result("inspect", estimateBytes=0)
        if no("privateSizeSupported"):
            return result("inspect", estimateBytes=None)
        if yes("shared"):
            return result("inspect", estimateBytes=0)
    elif area in ("apply", "restore"):
        invalid = (
            "fileIdChanged", "ancestorBecameSymlink", "alreadyConsumed",
            "activeJobStarted", "keeperMissing", "overlappingRoots",
            "destinationExists", "expired", "snapshotChanged",
        )
        if any(yes(key) for key in invalid) or no("receiptWritable"):
            return result("reject")
        children = _number(facts, "unexpectedChildren")
        if children is not None and children > 0:
            return result("reject")
    elif area == "result":
        before, after = _number(facts, "freeBefore"), _number(facts, "freeAfter")
        if before is not None and after is not None:
            receipt = result("receipt", netBytes=after - before)
            pending = _number(facts, "pendingReviews")
            if pending is not None:
                receipt["pendingReviews"] = pending
            return receipt
    elif area == "projection":
        return _projection(facts)
    elif area == "archive":
        invalid_archive = (
            "interrupted", "originalChangedAfterVerification", "unsupportedMetadata",
            "duplicateEntries", "extractionLimitExceeded", "entryIsLink",
        )
        entry = facts.get("entry")
        unsafe_entry = isinstance(entry, str) and (
            not entry or PurePosixPath(entry).is_absolute()
            or ".." in PurePosixPath(entry).parts
        )
        available, peak = _number(facts, "available"), _number(facts, "peakRequired")
        if (any(yes(key) for key in invalid_archive) or unsafe_entry
                or no("hashMatches") or no("metadataRestored") or no("restoreVerified")
                or no("replaceApproved")
                or (available is not None and peak is not None and available < peak)):
            return result("reject", keepOriginal=True)
        if (available is None) != (peak is None):
            return result("inspect", included=False)
        if yes("sampleOnly"):
            return result("inspect", included=False)
        private = _number(facts, "privateBytes")
        allocated, overhead = _number(facts, "archiveAllocated"), _number(facts, "overhead")
        if private is not None and allocated is not None and overhead is not None:
            net = private - allocated - overhead
            if net > 0 and yes("restorable") and yes("cold"):
                return result("select", archiveNet=net)
            return result("inspect", archiveNet=net)
    return result("inspect")


def _projection(facts: dict[str, object]) -> dict[str, object]:
    result: dict[str, object] = {"decision": "inspect"}
    removal, archive_net = _number(facts, "removeNet"), _number(facts, "archiveNet")
    if facts.get("archiveCostAlreadyPaid") is True and facts.get("originalRetained") is True:
        return {"decision": "reject"}
    if "removeIds" in facts or "archiveIds" in facts:
        remove, archive = _ids(facts.get("removeIds")), _ids(facts.get("archiveIds"))
        if remove is None or archive is None or remove & archive:
            return {"decision": "reject"}
        if (not remove and removal) or (not archive and archive_net):
            return {"decision": "reject"}
    free = _number(facts, "free")
    if free is None:
        return result
    if facts.get("archiveCostAlreadyPaid") is True:
        remaining = _number(facts, "remainingReturn")
        if remaining is not None:
            result["projectedFree"] = free + remaining
        return result
    if facts.get("originalRetained") is True:
        allocated, overhead = _number(facts, "archiveAllocated"), _number(facts, "overhead")
        if allocated is not None and overhead is not None:
            result["selectedFree"] = free - allocated - overhead
        return result
    if removal is None or archive_net is None:
        return result
    result["projectedFree"] = free + removal + archive_net
    selected = _number(facts, "selectedNet")
    if selected is not None:
        if selected > removal + archive_net:
            return {"decision": "reject"}
        result["selectedFree"] = free + selected
    return result
