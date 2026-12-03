//! The storage pool (ADR 0035, `docs/plan-federation.md`): locked copies of the whole server
//! backup on storage nodes that others run, and getting them back. Off unless `WAYPOINT_POOL=on`.
//!
//! The pure logic: a locked part of a backup (`part`), checking a node still has it (`audit`),
//! choosing who holds it (`place`). The core: its records (`store`), admin commands (`admin`),
//! the protocol with nodes (`protocol`, `wire`), the rounds that keep a copy placed (`work`, and
//! `steady` for when they may give up on a node) and recovery from the nodes (`recover`). The node:
//! `waypoint-server storage` (`node`).

pub mod admin;
pub mod audit;
pub mod node;
pub mod part;
pub mod place;
pub mod protocol;
pub mod recover;
pub mod steady;
pub mod store;
pub mod wire;
pub mod work;
