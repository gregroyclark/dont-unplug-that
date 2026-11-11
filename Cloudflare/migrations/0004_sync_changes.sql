-- One durable marker per guide; updating it allocates a new monotonic cursor.
-- Tombstones remain visible to devices that have been offline indefinitely.
CREATE TABLE sync_changes (
  sequence INTEGER PRIMARY KEY AUTOINCREMENT,
  owner_id TEXT NOT NULL REFERENCES "user" ("id") ON DELETE CASCADE,
  guide_id TEXT NOT NULL,
  UNIQUE (owner_id, guide_id)
);
CREATE INDEX sync_changes_owner_sequence_idx ON sync_changes (owner_id, sequence);

INSERT INTO sync_changes (owner_id, guide_id)
SELECT owner_id, id FROM sync_guides WHERE state = 'active'
UNION SELECT owner_id, id FROM sync_tombstones;

CREATE TRIGGER sync_changes_created AFTER INSERT ON sync_guides
WHEN NEW.state = 'active'
BEGIN
  DELETE FROM sync_changes WHERE owner_id = NEW.owner_id AND guide_id = NEW.id;
  INSERT INTO sync_changes (owner_id, guide_id) VALUES (NEW.owner_id, NEW.id);
END;

CREATE TRIGGER sync_changes_updated AFTER UPDATE ON sync_guides
WHEN NEW.state = 'active'
BEGIN
  DELETE FROM sync_changes WHERE owner_id = NEW.owner_id AND guide_id = NEW.id;
  INSERT INTO sync_changes (owner_id, guide_id) VALUES (NEW.owner_id, NEW.id);
END;

CREATE TRIGGER sync_changes_deleted AFTER INSERT ON sync_tombstones
BEGIN
  DELETE FROM sync_changes WHERE owner_id = NEW.owner_id AND guide_id = NEW.id;
  INSERT INTO sync_changes (owner_id, guide_id) VALUES (NEW.owner_id, NEW.id);
END;
