# NOBAD Find work journal

## 2026-12-05 — Search recall, background work and defensive review

Base revision `69221037b10bad1d50ec17ccba183f188979106f` (1.2.0). This pass covered filename and content candidate selection, exact-token searches, index status refreshes and update verification.

- **Search.** Apply file filters before ranking and capping eligible text chunks. Keep explicit Modified filters for exact filenames. Treat a year embedded in a single identifier as part of that identifier. Exact-token searches keep their cached results and cancellation callback within the request, with cached results keyed by the effective filter scope.
- **Windows background work.** Skip the six index totals queries when SQLite reports that the database has not changed. Keep the existing refresh throttle during indexing. There is no database migration.
- **Update verification.** Require GitHub’s SHA-256 asset digest as well as the published checksum file. Tie a cached checksum to the asset’s current metadata before trusting a previously downloaded installer.

The built-in 39-query keyword evaluation produced the same recall@1 and recall@5 before and after (28 of 39, or 71.8%) on Linux without model downloads. Targeted tests cover the crowded candidate list, identifier dates, explicit date filters, request isolation, an unchanged index, database writes on both connections, and updater metadata. The Windows installer, DPAPI, named pipes, power behavior, and optional model quality require Windows validation.

### Open scope

| Priority | Work | Validation |
| --- | --- | --- |
| P1 | Profile the Windows tray and caught-up indexer before changing governor timing. Reduce periodic sensor work when idle, with immediate checks when indexing starts or power state changes. | Compare Windows Performance Recorder traces on AC and battery. Measure CPU time, disk reads, wakeups, private memory, and how soon a new file appears in search. |
| P1 | Add independent publisher verification for in-app updates using a trusted publisher signature or pinned release provenance. | Verify the CI-produced installer on Windows. A missing or mismatched identity must stop installation. |
| P2 | Measure document ranking with many matching chunks from the same long file. Compare a per-file candidate cap and a bounded reranker using English, Hindi, and mixed queries. | Track recall@5, nDCG@10, and p95 time to results on a whole-PC index. Include filename, content, model and photo queries. |

Use [private vulnerability reporting](https://github.com/nobad-studio/find/security/advisories/new) for security findings. The current work is a source-based review.
