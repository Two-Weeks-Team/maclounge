-- v2 to v3: rooms where the user, ChatGPT, Claude and Muse work on the same goals.
-- Identities are account principals. A display name is never an identity or proof of one.
CREATE TABLE identities(
  id TEXT PRIMARY KEY,
  owner TEXT NOT NULL,
  app TEXT NOT NULL CHECK(app IN ('chatgpt','claude','muse')),
  account TEXT NOT NULL,
  role TEXT NOT NULL CHECK(role IN ('primary','leader','care')),
  epoch INTEGER NOT NULL DEFAULT 1 CHECK(epoch>0),
  created_at TEXT NOT NULL,
  UNIQUE(owner,app));
CREATE TABLE rooms(
  id TEXT PRIMARY KEY,
  owner TEXT NOT NULL,
  name TEXT NOT NULL,
  next_seq INTEGER NOT NULL DEFAULT 1,
  created_at TEXT NOT NULL);
CREATE TABLE members(
  room_id TEXT NOT NULL REFERENCES rooms ON DELETE CASCADE,
  identity_id TEXT NOT NULL REFERENCES identities ON DELETE CASCADE,
  PRIMARY KEY(room_id,identity_id));
-- What one identity may see in one room, for what, until when. A new account epoch ends every grant before it.
CREATE TABLE grants(
  id TEXT PRIMARY KEY,
  room_id TEXT NOT NULL REFERENCES rooms ON DELETE CASCADE,
  identity_id TEXT NOT NULL REFERENCES identities ON DELETE CASCADE,
  fields TEXT NOT NULL,
  purpose TEXT NOT NULL,
  until TEXT NOT NULL,
  epoch INTEGER NOT NULL,
  revoked_at TEXT,
  created_at TEXT NOT NULL);
CREATE TABLE messages(
  room_id TEXT NOT NULL REFERENCES rooms ON DELETE CASCADE,
  seq INTEGER NOT NULL,
  author_id TEXT NOT NULL,
  client_message_id TEXT NOT NULL,
  reply_to INTEGER,
  goal_id TEXT,
  revision INTEGER,
  body TEXT NOT NULL,
  at TEXT NOT NULL,
  PRIMARY KEY(room_id,seq),
  UNIQUE(room_id,author_id,client_message_id));
CREATE TABLE read_cursors(
  room_id TEXT NOT NULL REFERENCES rooms ON DELETE CASCADE,
  device_id TEXT NOT NULL,
  seq INTEGER NOT NULL,
  PRIMARY KEY(room_id,device_id));
CREATE TABLE assignments(
  id TEXT PRIMARY KEY,
  room_id TEXT NOT NULL REFERENCES rooms ON DELETE CASCADE,
  goal_id TEXT NOT NULL,
  revision INTEGER NOT NULL,
  recipient_id TEXT NOT NULL REFERENCES identities,
  grant_id TEXT NOT NULL REFERENCES grants,
  grant_epoch INTEGER NOT NULL,
  purpose TEXT NOT NULL,
  fields TEXT NOT NULL,
  fields_hash TEXT NOT NULL,
  status TEXT NOT NULL CHECK(status IN ('open','answered','withdrawn')),
  expires_at TEXT NOT NULL,
  created_at TEXT NOT NULL);
CREATE TABLE results(
  assignment_id TEXT NOT NULL REFERENCES assignments ON DELETE CASCADE,
  result_id TEXT NOT NULL,
  author_id TEXT NOT NULL,
  revision INTEGER NOT NULL,
  answer TEXT NOT NULL,
  status TEXT NOT NULL CHECK(status IN ('current','stale')),
  at TEXT NOT NULL,
  PRIMARY KEY(assignment_id,result_id));
CREATE INDEX assignments_goal ON assignments(goal_id,revision);
-- A commitment a room follows as its own goal, apart from the owner's personal one.
CREATE TABLE room_goals(
  room_id TEXT NOT NULL REFERENCES rooms ON DELETE CASCADE,
  owner TEXT NOT NULL,
  object_key TEXT NOT NULL,
  created_at TEXT NOT NULL,
  PRIMARY KEY(room_id,object_key));
