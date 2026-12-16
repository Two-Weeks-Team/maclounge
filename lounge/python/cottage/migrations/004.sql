-- v3 to v4: calls to the apps in a room, and where each answer came from.
-- One call per assignment. A lost reply is looked up, never sent again.
CREATE TABLE calls(
  id TEXT PRIMARY KEY,
  assignment_id TEXT NOT NULL UNIQUE REFERENCES assignments ON DELETE CASCADE,
  room_id TEXT NOT NULL,
  goal_id TEXT NOT NULL,
  adapter TEXT NOT NULL,
  status TEXT NOT NULL CHECK(status IN ('reserved','sent','waiting','answered','failed','cancelled','unknown')),
  remote_ref TEXT,
  reason TEXT,
  retry_after TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL);
CREATE INDEX calls_goal ON calls(room_id,goal_id,status);
-- What a message asked for: the apps it named and whether it was a team task. A resend must ask for the same.
ALTER TABLE messages ADD COLUMN route TEXT NOT NULL DEFAULT '';
-- Each message gives each app at most one task.
ALTER TABLE assignments ADD COLUMN message_seq INTEGER;
CREATE UNIQUE INDEX assignments_once ON assignments(room_id,message_seq,recipient_id) WHERE message_seq IS NOT NULL;
-- An answer the user carried over by hand is shown as theirs to pass on, never as the app's own reply.
ALTER TABLE results ADD COLUMN via TEXT NOT NULL DEFAULT 'app' CHECK(via IN ('app','user_relay'));
