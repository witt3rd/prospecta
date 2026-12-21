-- Existing and unkeyed observations remain independent. The key lives as
-- long as its event (0022 cascades document and bank deletion).
ALTER TABLE recall_feedback ADD COLUMN event_id uuid;
CREATE UNIQUE INDEX recall_feedback_bank_event_idx ON recall_feedback (bank_id, event_id)
    WHERE event_id IS NOT NULL;
