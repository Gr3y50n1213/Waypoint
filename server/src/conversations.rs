//! Messages (PLAN.md 18.6): direct and small group conversations, end to end encrypted with the
//! same key-epoch scheme as clubs (scope `conversation/<id>`). The server keeps the member list,
//! the order of messages, and ciphertext; it cannot read a message.
//!
//! Who can start a conversation with whom: each other member must follow the starter or be
//! followed by them, and nobody may have blocked anybody. Read markers are shared only by
//! members who leave them on.

use crate::db::Db;
use crate::groups::envelope_bytes;
use crate::interactions::notify;
use crate::posts::valid_id;
use crate::routes::{authenticate, decode, ApiError, ApiResult, Caller, Shared};
use crate::social::Relation;
use crate::{lock, now_ms};
use axum::extract::{Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use waypoint_core::account::normalize_username as normalize;

const MAX_MEMBERS: usize = 50;
const MAX_MESSAGE: usize = 64 * 1024;
const PAGE: i64 = 100;
/// Most conversations one account may have started and still have standing.
const MOST_CONVERSATIONS: i64 = 2_000;

pub fn conversation_scope(id: &str) -> String {
    format!("conversation/{id}")
}

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/v1/conversations", get(list).post(start))
        .route("/v1/conversations/{id}", get(view))
        .route("/v1/conversations/{id}/messages", get(messages))
        .route("/v1/conversations/{id}/messages/{message}", put(send))
        .route("/v1/conversations/{id}/read", post(read))
        .route("/v1/conversations/{id}/clear", post(clear))
        .route("/v1/conversations/{id}/settings", put(settings))
        .route("/v1/conversations/{id}/leave", post(leave))
        .route("/v1/conversations/{id}/accept", post(accept))
        .route("/v1/conversations/{id}/members", post(add_member))
        .route(
            "/v1/conversations/{id}/members/{username}",
            axum::routing::delete(remove_member),
        )
        .route(
            "/v1/conversations/{id}/keys",
            get(my_keys).post(start_epoch),
        )
        .route("/v1/conversations/{id}/keys/status", get(key_status))
        .route("/v1/conversations/{id}/keys/{epoch}", put(add_keys))
}

struct Member {
    role: String,
}

impl Db {
    fn conv_member(&self, conv: &str, account: &str) -> rusqlite::Result<Option<Member>> {
        self.0
            .query_row(
                "SELECT role FROM conv_members WHERE conv_id = ?1 AND account_id = ?2",
                params![conv, account],
                |r| Ok(Member { role: r.get(0)? }),
            )
            .optional()
    }

    fn conv_member_ids(&self, conv: &str) -> rusqlite::Result<Vec<String>> {
        let mut stmt = self
            .0
            .prepare("SELECT account_id FROM conv_members WHERE conv_id = ?1")?;
        let rows = stmt.query_map([conv], |r| r.get(0))?;
        rows.collect()
    }

    /// Whether `b` joins a chat from `a` at once (`Some(true)`), as a request their phone decides
    /// on (`Some(false)`: the server's follow list says nothing, as with follows it cannot see),
    /// or not at all (`None`: one blocked the other).
    fn joins(&self, a: &str, b: &str) -> rusqlite::Result<Option<bool>> {
        if self.is_blocked_either_way(a, b)? || self.messages_stopped(a, b)? {
            return Ok(None);
        }
        Ok(Some(self.may_talk(a, b)?))
    }

    /// Whether a report of a message stopped `a` and `b` messaging each other, either way
    /// (moderation.rs `stop_messages`).
    pub(crate) fn messages_stopped(&self, a: &str, b: &str) -> rusqlite::Result<bool> {
        self.0.query_row(
            "SELECT EXISTS(SELECT 1 FROM message_stops WHERE (reporter_id = ?1 AND sender_id = ?2) OR (reporter_id = ?2 AND sender_id = ?1))",
            params![a, b],
            |r| r.get::<_, i64>(0).map(|n| n != 0),
        )
    }

    /// Whether `a` and `b` are connected (either follows the other) and neither blocked the other.
    fn may_talk(&self, a: &str, b: &str) -> rusqlite::Result<bool> {
        if self.is_blocked_either_way(a, b)? {
            return Ok(false);
        }
        Ok(self.relation(a, b)? == Relation::Following
            || self.relation(b, a)? == Relation::Following)
    }
}

fn not_found() -> ApiError {
    ApiError::new(StatusCode::NOT_FOUND, "no such conversation")
}

fn bad(m: &'static str) -> ApiError {
    ApiError::new(StatusCode::BAD_REQUEST, m)
}

fn member_of(s: &Shared, c: &Caller, id: &str) -> Result<Member, ApiError> {
    if !valid_id(id) {
        return Err(not_found());
    }
    lock(&s.db)
        .conv_member(id, &c.account_id)?
        .ok_or_else(not_found)
}

#[derive(Deserialize)]
struct EnvelopeIn {
    username: String,
    envelope: String,
}

/// Names to account ids, refusing anyone who is not a member, and malformed envelopes.
fn recipients(
    db: &Db,
    conv: &str,
    list: &[EnvelopeIn],
) -> Result<Vec<(String, Vec<u8>)>, ApiError> {
    if list.len() > MAX_MEMBERS {
        return Err(bad("too many envelopes"));
    }
    let mut out = Vec::new();
    for e in list {
        let name = normalize(&e.username).ok_or_else(|| bad("bad username"))?;
        let p = db
            .person_by_name(&name)?
            .ok_or_else(|| bad("not a member"))?;
        if db.conv_member(conv, &p.account_id)?.is_none() {
            return Err(bad("not a member"));
        }
        let bytes = decode(&e.envelope)?;
        if !waypoint_core::envelope::well_formed(&bytes) {
            return Err(bad("bad envelope"));
        }
        out.push((p.account_id, bytes));
    }
    Ok(out)
}

#[derive(Deserialize)]
struct Start {
    /// A random 32-hex id made on the phone.
    id: String,
    /// The others (not you).
    members: Vec<String>,
    /// Epoch 1's key, sealed to every member including you.
    envelopes: Vec<EnvelopeIn>,
}

#[derive(Serialize)]
struct Started {
    id: String,
    kind: String,
}

/// Chat requests one address may start in an hour (each wakes someone's phone).
const REQUESTS_PER_HOUR: u32 = 30;

async fn start(
    State(s): State<Shared>,
    headers: HeaderMap,
    addr: Option<axum::Extension<crate::ratelimit::ClientAddr>>,
    Json(req): Json<Start>,
) -> ApiResult<Started> {
    let c = authenticate(&s, &headers)?;
    if !valid_id(&req.id) {
        return Err(bad("bad conversation id"));
    }
    if req.members.is_empty() || req.members.len() >= MAX_MEMBERS {
        return Err(bad("a conversation needs between 1 and 49 others"));
    }
    let kind = if req.members.len() == 1 {
        "direct"
    } else {
        "group"
    };
    let now = now_ms() as i64;
    let others = {
        let db = lock(&s.db);
        if db.0.query_row(
            "SELECT EXISTS(SELECT 1 FROM conversations WHERE conv_id = ?1)",
            [&req.id],
            |r| r.get::<_, i64>(0),
        )? != 0
        {
            return Err(ApiError::new(StatusCode::CONFLICT, "that id is taken"));
        }
        let mut others = Vec::new();
        for m in &req.members {
            let name = normalize(m).ok_or_else(|| bad("bad username"))?;
            let p = db
                .person_by_name(&name)?
                .ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "no such person"))?;
            if p.account_id == c.account_id
                || others
                    .iter()
                    .any(|(o, _): &(String, bool)| *o == p.account_id)
            {
                continue;
            }
            match db.joins(&c.account_id, &p.account_id)? {
                None => {
                    return Err(ApiError::new(
                        StatusCode::FORBIDDEN,
                        "you can message only people you follow or who follow you",
                    ))
                }
                Some(now_in) => others.push((p.account_id, now_in)),
            }
        }
        if others.iter().any(|(_, now_in)| !now_in) {
            crate::ratelimit::costly(
                &s,
                addr.as_ref().map(|a| &a.0),
                "chat-requests",
                REQUESTS_PER_HOUR,
            )?;
        }
        crate::young::check(
            &s,
            &db,
            &c.account_id,
            crate::young::Kind::Conversation,
            now_ms() as i64,
        )?;
        crate::room::check_count(
            &db,
            "SELECT COUNT(*) FROM conversations WHERE created_by = ?1",
            [&c.account_id],
            MOST_CONVERSATIONS,
        )?;
        let tx = db.0.unchecked_transaction()?;
        tx.execute(
            "INSERT INTO conversations (conv_id, kind, created_by, created_ms) VALUES (?1, ?2, ?3, ?4)",
            params![req.id, kind, c.account_id, now],
        )?;
        tx.execute(
            "INSERT INTO conv_members (conv_id, account_id, role, joined_ms) VALUES (?1, ?2, 'admin', ?3)",
            params![req.id, c.account_id, now],
        )?;
        for (o, now_in) in &others {
            tx.execute(
                "INSERT INTO conv_members (conv_id, account_id, role, joined_ms, accepted, invited_by) VALUES (?1, ?2, 'member', ?3, ?4, ?5)",
                params![req.id, o, now, *now_in as i64, c.account_id],
            )?;
        }
        // Checked before anything is kept: refusing here drops the transaction, so no chat
        // without keys is left behind.
        let list = recipients(&db, &req.id, &req.envelopes)?;
        let everyone: Vec<&String> = std::iter::once(&c.account_id)
            .chain(others.iter().map(|(o, _)| o))
            .collect();
        if everyone.iter().any(|m| !list.iter().any(|(a, _)| a == *m)) {
            return Err(bad("include an envelope for every member, you too"));
        }
        crate::routes::check_room(&s, &db, &c.account_id, envelope_bytes(&list))?;
        tx.commit()?;
        db.start_epoch(
            &conversation_scope(&req.id),
            &c.account_id,
            &c.account_id,
            1,
            &list,
            now,
        )?;
        others
    };
    // A request wakes the phone (which decides on it) but leaves no notice naming the sender.
    for (o, now_in) in others {
        if now_in {
            notify(&s, &o, "conversation", Some(&c.account_id), &req.id)?;
        } else {
            crate::push::wake(&s, &o);
        }
    }
    Ok(Json(Started {
        id: req.id,
        kind: kind.into(),
    }))
}

#[derive(Serialize)]
struct Summary {
    id: String,
    kind: String,
    members: Vec<String>,
    last_seq: i64,
    last_ms: i64,
    unread: i64,
    muted: bool,
    /// You deleted the chat up to here: earlier messages are not served to you. While nothing
    /// newer has come, the app leaves the chat out of your list.
    cleared_seq: i64,
    /// Who brought you into this chat (empty for the one who started it, or a chat from before
    /// this was kept).
    invited_by: String,
}

fn summary(db: &Db, me: &str, id: &str) -> Result<Summary, ApiError> {
    let (kind, next_seq): (String, i64) = db.0.query_row(
        "SELECT kind, next_seq FROM conversations WHERE conv_id = ?1",
        [id],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    let (read_seq, muted, cleared_seq, invited_by): (i64, i64, i64, String) = db.0.query_row(
        "SELECT m.read_seq, m.muted, m.cleared_seq, COALESCE(a.username, '')
         FROM conv_members m LEFT JOIN accounts a ON a.account_id = m.invited_by
         WHERE m.conv_id = ?1 AND m.account_id = ?2",
        params![id, me],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
    )?;
    let mut stmt = db.0.prepare(
        "SELECT a.username FROM conv_members m JOIN accounts a ON a.account_id = m.account_id WHERE m.conv_id = ?1 ORDER BY m.joined_ms",
    )?;
    let members = stmt
        .query_map([id], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    let last_ms: i64 = db.0.query_row(
        "SELECT COALESCE(MAX(created_ms), 0) FROM messages WHERE conv_id = ?1 AND seq > ?2",
        params![id, cleared_seq],
        |r| r.get(0),
    )?;
    let last_seq = next_seq - 1;
    Ok(Summary {
        id: id.into(),
        kind,
        members,
        last_seq,
        last_ms,
        unread: (last_seq - read_seq.max(cleared_seq)).max(0),
        muted: muted != 0,
        cleared_seq,
        invited_by,
    })
}

#[derive(Serialize)]
struct ConversationList {
    conversations: Vec<Summary>,
}

#[derive(Deserialize)]
struct ListQ {
    /// Chat requests you have not accepted yet, instead of your chats.
    #[serde(default)]
    requests: bool,
}

async fn list(
    State(s): State<Shared>,
    headers: HeaderMap,
    Query(q): Query<ListQ>,
) -> ApiResult<ConversationList> {
    let c = authenticate(&s, &headers)?;
    let db = lock(&s.db);
    let mut stmt =
        db.0.prepare("SELECT conv_id FROM conv_members WHERE account_id = ?1 AND accepted = ?2")?;
    let ids: Vec<String> = stmt
        .query_map(params![c.account_id, if q.requests { 0 } else { 1 }], |r| {
            r.get(0)
        })?
        .collect::<Result<_, _>>()?;
    let mut conversations = ids
        .iter()
        .map(|id| summary(&db, &c.account_id, id))
        .collect::<Result<Vec<_>, _>>()?;
    conversations.sort_by_key(|c| std::cmp::Reverse(c.last_ms));
    Ok(Json(ConversationList { conversations }))
}

#[derive(Serialize)]
struct Detail {
    #[serde(flatten)]
    summary: Summary,
    /// Read markers of members who share them: username and the last message they read.
    read: Vec<(String, i64)>,
}

async fn view(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<Detail> {
    let c = authenticate(&s, &headers)?;
    member_of(&s, &c, &id)?;
    let db = lock(&s.db);
    let mut stmt = db.0.prepare(
        "SELECT a.username, m.read_seq FROM conv_members m JOIN accounts a ON a.account_id = m.account_id
         WHERE m.conv_id = ?1 AND m.receipts = 1 AND m.account_id != ?2",
    )?;
    let read = stmt
        .query_map(params![id, c.account_id], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_, _>>()?;
    Ok(Json(Detail {
        summary: summary(&db, &c.account_id, &id)?,
        read,
    }))
}

#[derive(Deserialize)]
struct After {
    #[serde(default)]
    after: i64,
}

#[derive(Serialize)]
struct MessageOut {
    seq: i64,
    id: String,
    sender: String,
    sender_account_id: String,
    epoch: i64,
    body: String,
    signature: String,
    created_ms: i64,
}

#[derive(Serialize)]
struct MessageList {
    messages: Vec<MessageOut>,
    more: bool,
}

async fn messages(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Query(q): Query<After>,
) -> ApiResult<MessageList> {
    let c = authenticate(&s, &headers)?;
    member_of(&s, &c, &id)?;
    let db = lock(&s.db);
    let mut stmt = db.0.prepare(
        "SELECT m.seq, m.message_id, a.username, m.sender_id, m.epoch, m.body, m.signature, m.created_ms
         FROM messages m JOIN accounts a ON a.account_id = m.sender_id
         WHERE m.conv_id = ?1 AND m.seq > ?2 ORDER BY m.seq LIMIT ?3",
    )?;
    // Nothing from before you deleted the chat.
    let cleared: i64 = db.0.query_row(
        "SELECT cleared_seq FROM conv_members WHERE conv_id = ?1 AND account_id = ?2",
        params![id, c.account_id],
        |r| r.get(0),
    )?;
    let mut messages: Vec<MessageOut> = stmt
        .query_map(params![id, q.after.max(cleared), PAGE + 1], |r| {
            Ok(MessageOut {
                seq: r.get(0)?,
                id: r.get(1)?,
                sender: r.get(2)?,
                sender_account_id: r.get(3)?,
                epoch: r.get(4)?,
                body: B64.encode(r.get::<_, Vec<u8>>(5)?),
                signature: B64.encode(r.get::<_, Vec<u8>>(6)?),
                created_ms: r.get(7)?,
            })
        })?
        .collect::<Result<_, _>>()?;
    let more = messages.len() as i64 > PAGE;
    messages.truncate(PAGE as usize);
    Ok(Json(MessageList { messages, more }))
}

#[derive(Deserialize)]
struct Send {
    epoch: i64,
    body: String,
    signature: String,
}

#[derive(Serialize)]
struct Sent {
    seq: i64,
}

async fn send(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path((id, message_id)): Path<(String, String)>,
    Json(req): Json<Send>,
) -> ApiResult<Sent> {
    let c = authenticate(&s, &headers)?;
    member_of(&s, &c, &id)?;
    if !valid_id(&message_id) {
        return Err(bad("bad message id"));
    }
    let body = decode(&req.body)?;
    let signature = crate::routes::decode_signature(&req.signature)?;
    if body.is_empty() || body.len() > MAX_MESSAGE {
        return Err(bad("message empty or too long"));
    }
    let (seq, others) = {
        let db = lock(&s.db);
        crate::routes::check_room(&s, &db, &c.account_id, body.len())?;
        // In a one-to-one conversation a block, or a report of a message, ends the talking, both
        // ways.
        let kind: String = db.0.query_row(
            "SELECT kind FROM conversations WHERE conv_id = ?1",
            [&id],
            |r| r.get(0),
        )?;
        if kind == "direct" {
            for m in db.conv_member_ids(&id)? {
                if m != c.account_id
                    && (db.is_blocked_either_way(&c.account_id, &m)?
                        || db.messages_stopped(&c.account_id, &m)?)
                {
                    return Err(ApiError::new(
                        StatusCode::FORBIDDEN,
                        "you cannot message this person",
                    ));
                }
            }
        }
        let current = db
            .scope_state(&conversation_scope(&id))?
            .map(|x| x.epoch)
            .unwrap_or(0);
        if req.epoch != current {
            return Err(ApiError::new(
                StatusCode::CONFLICT,
                "use the conversation's current key",
            ));
        }
        let keys = db
            .identity_keys(&c.account_id)?
            .ok_or_else(|| ApiError::new(StatusCode::CONFLICT, "publish identity keys first"))?;
        let m = waypoint_core::signed::chat_message(&message_id, &id, req.epoch as u64, &body);
        keys.verify(waypoint_core::signed::MESSAGE_LABEL, &m, &signature)
            .map_err(|_| bad("the signature does not match"))?;
        // Sent again after a lost answer: the sender's own message keeps its place. An id used
        // by anyone else, or in another chat, is refused: nothing of this one would be kept.
        if let Some((seq, same)) =
            db.0.query_row(
                "SELECT seq, conv_id = ?2 AND sender_id = ?3 FROM messages WHERE message_id = ?1",
                params![message_id, id, c.account_id],
                |r| Ok((r.get::<_, i64>(0)?, r.get::<_, bool>(1)?)),
            )
            .optional()?
        {
            if !same {
                return Err(ApiError::new(StatusCode::CONFLICT, "that id is taken"));
            }
            return Ok(Json(Sent { seq }));
        }
        crate::young::check(
            &s,
            &db,
            &c.account_id,
            crate::young::Kind::Message,
            now_ms() as i64,
        )?;
        let tx = db.0.unchecked_transaction()?;
        let seq: i64 = tx.query_row(
            "SELECT next_seq FROM conversations WHERE conv_id = ?1",
            [&id],
            |r| r.get(0),
        )?;
        tx.execute(
            "INSERT INTO messages (conv_id, seq, message_id, sender_id, epoch, body, signature, created_ms) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            params![id, seq, message_id, c.account_id, req.epoch, body, signature, now_ms() as i64],
        )?;
        tx.execute(
            "UPDATE conversations SET next_seq = ?2 WHERE conv_id = ?1",
            params![id, seq + 1],
        )?;
        tx.execute(
            "UPDATE conv_members SET read_seq = ?3 WHERE conv_id = ?1 AND account_id = ?2",
            params![id, c.account_id, seq],
        )?;
        tx.commit()?;
        let mut stmt = db.0.prepare("SELECT account_id FROM conv_members WHERE conv_id = ?1 AND account_id != ?2 AND muted = 0 AND accepted = 1")?;
        let others: Vec<String> = stmt
            .query_map(params![id, c.account_id], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        (seq, others)
    };
    // A message is not kept in the notification inbox (the conversation list shows it); it only
    // wakes the phones.
    for o in others {
        crate::push::wake(&s, &o);
    }
    Ok(Json(Sent { seq }))
}

#[derive(Deserialize)]
struct Read {
    seq: i64,
}

async fn read(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(req): Json<Read>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    member_of(&s, &c, &id)?;
    lock(&s.db).0.execute(
        "UPDATE conv_members SET read_seq = MAX(read_seq, ?3) WHERE conv_id = ?1 AND account_id = ?2",
        params![id, c.account_id, req.seq],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct Clear {
    /// The newest message you saw when you deleted the chat.
    up_to: i64,
}

/// Deletes the chat for you: messages up to `up_to` are never served to you again (on any of
/// your devices), and the chat leaves your list until someone writes. You stay a member, so a
/// new message still reaches you. Messages every member has deleted are removed for good.
async fn clear(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(req): Json<Clear>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    member_of(&s, &c, &id)?;
    let db = lock(&s.db);
    let last: i64 = db.0.query_row(
        "SELECT next_seq - 1 FROM conversations WHERE conv_id = ?1",
        [&id],
        |r| r.get(0),
    )?;
    let up_to = req.up_to.clamp(0, last);
    db.0.execute(
        "UPDATE conv_members SET cleared_seq = MAX(cleared_seq, ?3), read_seq = MAX(read_seq, ?3) WHERE conv_id = ?1 AND account_id = ?2",
        params![id, c.account_id, up_to],
    )?;
    db.0.execute(
        "DELETE FROM messages WHERE conv_id = ?1 AND seq <= (SELECT MIN(cleared_seq) FROM conv_members WHERE conv_id = ?1)",
        [&id],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct Settings {
    muted: bool,
    /// Whether others see how far you have read.
    receipts: bool,
}

async fn settings(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(req): Json<Settings>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    member_of(&s, &c, &id)?;
    lock(&s.db).0.execute(
        "UPDATE conv_members SET muted = ?3, receipts = ?4 WHERE conv_id = ?1 AND account_id = ?2",
        params![id, c.account_id, req.muted as i64, req.receipts as i64],
    )?;
    Ok(StatusCode::NO_CONTENT)
}

/// Leaving: your envelopes go and the others are told to make a new key. When the last member
/// leaves, the conversation is deleted.
async fn leave(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    member_of(&s, &c, &id)?;
    let db = lock(&s.db);
    db.0.execute(
        "DELETE FROM conv_members WHERE conv_id = ?1 AND account_id = ?2",
        params![id, c.account_id],
    )?;
    db.leave_scope(&conversation_scope(&id), &c.account_id, now_ms() as i64)?;
    if db.conv_member_ids(&id)?.is_empty() {
        db.0.execute(
            "DELETE FROM group_scopes WHERE scope = ?1",
            [conversation_scope(&id)],
        )?;
        db.0.execute("DELETE FROM conversations WHERE conv_id = ?1", [&id])?;
    } else if db.0.query_row(
        "SELECT kind FROM conversations WHERE conv_id = ?1",
        [&id],
        |r| r.get::<_, String>(0),
    )? == "group"
    {
        // Someone must still be able to manage the group.
        let admins: i64 = db.0.query_row(
            "SELECT COUNT(*) FROM conv_members WHERE conv_id = ?1 AND role = 'admin'",
            [&id],
            |r| r.get(0),
        )?;
        if admins == 0 {
            db.0.execute(
                "UPDATE conv_members SET role = 'admin' WHERE conv_id = ?1 AND account_id = (SELECT account_id FROM conv_members WHERE conv_id = ?1 ORDER BY joined_ms LIMIT 1)",
                [&id],
            )?;
        }
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Accepts a chat request (your phone does, for someone you follow or who follows you).
/// Declining is leaving.
async fn accept(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let n = lock(&s.db).0.execute(
        "UPDATE conv_members SET accepted = 1 WHERE conv_id = ?1 AND account_id = ?2",
        params![id, c.account_id],
    )?;
    if n == 0 {
        return Err(not_found());
    }
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct AddMember {
    username: String,
}

/// Group admins add people they may talk with; the new member gets envelopes for the current
/// epoch from then on (earlier messages stay unreadable to them).
async fn add_member(
    State(s): State<Shared>,
    headers: HeaderMap,
    addr: Option<axum::Extension<crate::ratelimit::ClientAddr>>,
    Path(id): Path<String>,
    Json(req): Json<AddMember>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let me = member_of(&s, &c, &id)?;
    let target = {
        let db = lock(&s.db);
        let kind: String = db.0.query_row(
            "SELECT kind FROM conversations WHERE conv_id = ?1",
            [&id],
            |r| r.get(0),
        )?;
        if kind != "group" || me.role != "admin" {
            return Err(ApiError::new(
                StatusCode::FORBIDDEN,
                "only a group's admins can add people",
            ));
        }
        if db.conv_member_ids(&id)?.len() >= MAX_MEMBERS {
            return Err(bad("the group is full"));
        }
        let name = normalize(&req.username).ok_or_else(|| bad("bad username"))?;
        let p = db
            .person_by_name(&name)?
            .ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "no such person"))?;
        let Some(now_in) = db.joins(&c.account_id, &p.account_id)? else {
            return Err(ApiError::new(
                StatusCode::FORBIDDEN,
                "you can add only people you follow or who follow you",
            ));
        };
        if !now_in {
            crate::ratelimit::costly(
                &s,
                addr.as_ref().map(|a| &a.0),
                "chat-requests",
                REQUESTS_PER_HOUR,
            )?;
        }
        db.0.execute(
            "INSERT OR IGNORE INTO conv_members (conv_id, account_id, role, joined_ms, accepted, invited_by) VALUES (?1, ?2, 'member', ?3, ?4, ?5)",
            params![id, p.account_id, now_ms() as i64, now_in as i64, c.account_id],
        )?;
        p.account_id
    };
    notify(&s, &target, "conversation", Some(&c.account_id), &id)?;
    Ok(StatusCode::NO_CONTENT)
}

async fn remove_member(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path((id, username)): Path<(String, String)>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    let me = member_of(&s, &c, &id)?;
    if me.role != "admin" {
        return Err(ApiError::new(
            StatusCode::FORBIDDEN,
            "only a group's admins can remove people",
        ));
    }
    let db = lock(&s.db);
    let name = normalize(&username).ok_or_else(|| bad("bad username"))?;
    let p = db
        .person_by_name(&name)?
        .ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "no such person"))?;
    let n = db.0.execute(
        "DELETE FROM conv_members WHERE conv_id = ?1 AND account_id = ?2",
        params![id, p.account_id],
    )?;
    if n == 0 {
        return Err(ApiError::new(
            StatusCode::NOT_FOUND,
            "not in this conversation",
        ));
    }
    db.leave_scope(&conversation_scope(&id), &p.account_id, now_ms() as i64)?;
    Ok(StatusCode::NO_CONTENT)
}

// ---- keys ----

#[derive(Deserialize)]
struct StartEpoch {
    epoch: i64,
    envelopes: Vec<EnvelopeIn>,
}

#[derive(Deserialize)]
struct AddKeys {
    envelopes: Vec<EnvelopeIn>,
}

/// Any member may make the next epoch (after someone leaves, whoever's phone notices first).
async fn start_epoch(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(req): Json<StartEpoch>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    member_of(&s, &c, &id)?;
    let db = lock(&s.db);
    let list = recipients(&db, &id, &req.envelopes)?;
    for m in db.conv_member_ids(&id)? {
        if !list.iter().any(|(a, _)| *a == m) {
            return Err(bad("include an envelope for every member"));
        }
    }
    crate::routes::check_room(&s, &db, &c.account_id, envelope_bytes(&list))?;
    if db.start_epoch(
        &conversation_scope(&id),
        &c.account_id,
        &c.account_id,
        req.epoch,
        &list,
        now_ms() as i64,
    )? {
        Ok(StatusCode::CREATED)
    } else {
        Err(ApiError::new(
            StatusCode::CONFLICT,
            "that is not the next epoch",
        ))
    }
}

async fn add_keys(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path((id, epoch)): Path<(String, i64)>,
    Json(req): Json<AddKeys>,
) -> Result<StatusCode, ApiError> {
    let c = authenticate(&s, &headers)?;
    member_of(&s, &c, &id)?;
    let db = lock(&s.db);
    let current = db
        .scope_state(&conversation_scope(&id))?
        .map(|x| x.epoch)
        .unwrap_or(0);
    if epoch != current {
        return Err(ApiError::new(
            StatusCode::CONFLICT,
            "keys go to the current epoch only",
        ));
    }
    let list = recipients(&db, &id, &req.envelopes)?;
    crate::routes::check_room(&s, &db, &c.account_id, envelope_bytes(&list))?;
    db.add_envelopes(
        &conversation_scope(&id),
        &c.account_id,
        epoch,
        &list,
        now_ms() as i64,
    )?;
    Ok(StatusCode::NO_CONTENT)
}

async fn my_keys(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<crate::clubs::KeyList> {
    let c = authenticate(&s, &headers)?;
    member_of(&s, &c, &id)?;
    let db = lock(&s.db);
    Ok(Json(crate::clubs::keys_for(
        &db,
        &conversation_scope(&id),
        &c.account_id,
    )?))
}

async fn key_status(
    State(s): State<Shared>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> ApiResult<crate::clubs::KeyStatus> {
    let c = authenticate(&s, &headers)?;
    member_of(&s, &c, &id)?;
    let db = lock(&s.db);
    let scope = conversation_scope(&id);
    let st = db.scope_state(&scope)?;
    let epoch = st.as_ref().map(|x| x.epoch).unwrap_or(0);
    let have = db.members_with_keys(&scope, epoch)?;
    let mut stmt = db.0.prepare(
        "SELECT a.account_id, a.username FROM conv_members m JOIN accounts a ON a.account_id = m.account_id WHERE m.conv_id = ?1",
    )?;
    let all: Vec<(String, String)> = stmt
        .query_map([&id], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_, _>>()?;
    Ok(Json(crate::clubs::KeyStatus {
        epoch,
        needs_rotation: st.map(|x| x.needs_rotation).unwrap_or(false),
        missing: all
            .into_iter()
            .filter(|(a, _)| !have.contains(a))
            .map(|(_, n)| n)
            .collect(),
    }))
}
