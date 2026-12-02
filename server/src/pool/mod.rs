//! The storage pool (ADR 0035, `docs/plan-federation.md`): extra encrypted copies of people's
//! backups on storage nodes that others run. Package P1, the pure part with no network or
//! database: the core's own lock on an item before it leaves (`lock`), checking that a node still
//! has a copy (`audit`) and choosing who holds the copies (`place`). Nothing here runs by itself.

pub mod audit;
pub mod lock;
pub mod place;
