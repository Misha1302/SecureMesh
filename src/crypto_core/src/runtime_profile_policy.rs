//! The mode is live persisted policy, not an unlock-time hint. Check under the
//! command transaction so another handle cannot change it between check/use.
//! No mode here negotiates a suite; suite_policy independently rejects every
//! non-v1 group. In particular repairing metadata cannot migrate a PQ group.
use super::*;

pub(super) fn check(db: &Connection, req: &Value) -> Result<()> {
    // Preserve local inspection and the existing explicit metadata repair API.
    // Everything else (including future operations) fails closed when the mode
    // is not understood. These reads neither create MLS material nor authorize
    // network dispatch; the handoff has its own live owner/profile check.
    if req["op"] == "outbox" && req["dispatch"].as_bool() != Some(true) {
        return Ok(());
    }
    if matches!(
        req["op"].as_str(),
        Some(
            "profile"
                | "profile_put"
                | "profile_label"
                | "identity"
                | "outbox_pending"
                | "history"
                | "timeline"
                | "history_page"
                | "search_history"
                | "conversation_previews"
                | "conversation_media"
                | "favorites_list"
                | "draft_get"
                | "history_transfer_list"
                | "peer_key_status"
        )
    ) {
        return Ok(());
    }
    check_stored_mode(db)
}
