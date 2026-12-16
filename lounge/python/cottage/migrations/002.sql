-- v1 to v2. The caller runs this inside one BEGIN IMMEDIATE transaction that also sets user_version.

-- One current revision per commitment and the history of revisions behind it.
CREATE TABLE object_heads(
  owner TEXT NOT NULL,
  object_key TEXT NOT NULL,
  revision INTEGER NOT NULL CHECK(revision>0),
  event_id TEXT NOT NULL REFERENCES events ON DELETE CASCADE,
  status TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  PRIMARY KEY(owner,object_key));
CREATE TABLE revisions(
  owner TEXT NOT NULL,
  object_key TEXT NOT NULL,
  revision INTEGER NOT NULL CHECK(revision>0),
  event_id TEXT NOT NULL UNIQUE REFERENCES events ON DELETE CASCADE,
  source_version TEXT,
  semantic_hash TEXT NOT NULL,
  verdict TEXT NOT NULL,
  seq INTEGER NOT NULL,
  recorded_at TEXT NOT NULL,
  PRIMARY KEY(owner,object_key,revision),
  FOREIGN KEY(owner,object_key) REFERENCES object_heads(owner,object_key) ON DELETE CASCADE);

-- A message linked to a commitment only on explicit evidence. Subject matches never link.
CREATE TABLE commitment_links(
  owner TEXT NOT NULL,
  source_account TEXT NOT NULL CHECK(instr(source_account,':')>1),
  thread_id TEXT,
  message_id TEXT NOT NULL,
  object_key TEXT NOT NULL,
  evidence_id TEXT NOT NULL REFERENCES evidence ON DELETE CASCADE,
  link_basis TEXT NOT NULL CHECK(link_basis IN ('calendar_uid','reply_ref','user')),
  created_at TEXT NOT NULL,
  PRIMARY KEY(owner,source_account,message_id,object_key),
  FOREIGN KEY(owner,object_key) REFERENCES object_heads(owner,object_key) ON DELETE CASCADE);
CREATE INDEX commitment_links_thread ON commitment_links(owner,source_account,thread_id);
CREATE INDEX commitment_links_object ON commitment_links(owner,object_key);
CREATE TRIGGER commitment_links_owner BEFORE INSERT ON commitment_links
WHEN NOT EXISTS(
  SELECT 1 FROM evidence ev JOIN revisions r ON r.event_id=ev.event
  WHERE ev.id=NEW.evidence_id AND r.owner=NEW.owner)
BEGIN SELECT RAISE(ABORT,'link evidence belongs to another owner'); END;

-- v1 approvals carry no revision. None of them may run after the upgrade, and the host does not resume
-- their v1 graph checkpoints or wake v1 waits. The rows stay for history.
UPDATE approval_requests SET data=json_set(data,'$.legacy_v1',json('true'));
UPDATE timers SET data=json_set(data,'$.legacy_v1',json('true'));
INSERT INTO approval_decisions(id,event,data)
SELECT a.id,a.event,json_object(
  'request_id',a.id,'digest',json_extract(a.data,'$.digest'),'type','needs_review',
  'at',strftime('%Y-%m-%dT%H:%M:%fZ','now'),'device','host','message','upgrade')
FROM approval_requests a LEFT JOIN approval_decisions d ON d.id=a.id WHERE d.id IS NULL;
INSERT INTO bridge_queue(kind,body_json,created_at,event)
SELECT 'decided',json_object('request_id',id),strftime('%Y-%m-%dT%H:%M:%fZ','now'),event
FROM approval_decisions WHERE json_extract(data,'$.type')='needs_review';
UPDATE receipts SET data=json_set(data,'$.state','blocked','$.result',json_object('reason','upgrade'))
WHERE json_extract(data,'$.state')='pending_undo';
UPDATE receipts SET data=json_set(data,'$.state','unknown','$.result',json_object('reason','upgrade'))
WHERE json_extract(data,'$.state')='executing';
INSERT INTO bridge_queue(kind,body_json,created_at,event)
SELECT 'receipt',data,strftime('%Y-%m-%dT%H:%M:%fZ','now'),event
FROM receipts WHERE json_extract(data,'$.result.reason')='upgrade';
