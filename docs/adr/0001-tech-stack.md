# ADR 0001: Tech stack

- Status: accepted
- Date: 2026-11-02

## Context
Solo developer plus Claude Code; Android-first, iOS via cloud CI; one implementation of security-critical code.

## Decision
Rust core (`waypoint-core`) shared by clients and server; Rust server (axum + tokio, SQLite default, Postgres optional); Flutter UI via flutter_rust_bridge; AGPL-3.0 for core and server. See PLAN.md sections 3.1 and 14.

## Consequences
Swapping any of these requires a new ADR. Flutter and Docker are not yet installed on the dev machine; needed before Phase 1 and for server packaging.
