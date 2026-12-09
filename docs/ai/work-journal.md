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

## 2026-12-06 — Distinct content results and Windows quick bar

- Content search ranks each eligible file by its best matching chunk before applying the result limit. Repeated matches in a long document previously consumed candidate slots and hid other documents. A regression fixture covers that case. The common-prefix filename path now uses the same indexed word-prefix test as the rare-prefix path.
- While a search is pending, repeated Enter presses open the selected result once. Escape, changing the query, or reopening the bar invalidates the pending activation. The bar reserves space for a file row when actions compete with results, moves surplus actions to the menu, exposes the folder on hover, and shows the matching excerpt before file details in a scrollable preview.
- The 15 quick-bar widget tests passed on Linux. The search-scale suite passed its 14 portable tests. Its two encrypted-index tests require Windows. Keyword recall@1 and recall@5 on the existing 39-query Linux fixture were both 28/39, below the suite targets. Large-index query latency and Windows idle power still need measurements on representative hardware.
- Android feasibility remains open. A first milestone would share the Flutter result and preview widgets, use the system folder picker to let users select accessible files, and test incremental indexing under Android background execution limits.

## 2026-12-06 — Smaller filename index and lighter quick bar

- Filename searches use the filename column of the trigram index. Folder filters use stored paths. Stop generating trigram postings for the directory column while retaining the existing filename tokenizer, positions and write triggers. The indexer rebuilds the old trigram table in a single transaction. SQLite can reuse freed pages in existing databases. The smaller file size for newly built indexes does not imply immediate file shrinkage after an upgrade.
- Keep the quick-bar file list virtualized and calculate the optional “Less sure” separator once per answer. Arrow-key navigation no longer creates a list of row numbers for the whole answer. The scroll position follows the selected result when a new answer arrives.
- The portable search-scale tests and all quick-bar widget tests passed. Windows SQLCipher behavior and installer checks run in CI. Whole-PC cold-search latency still needs measuring on Windows.
- A paired Linux test with 100,000 synthetic file rows and 16 queries returned identical ordered results. For fresh databases after a WAL checkpoint, the filename trigram table went from 45.3 MB to 8.0 MB and the entire database went from 100.4 MB to 63.1 MB. Across 20 warm repetitions, median search latency was 20.28 ms before and 20.15 ms after. The 95th percentile was 1,793 ms before and 1,764 ms after.

## 2026-12-06 — Opt-in model cache cleanup

Settings → Models & languages → Model storage now offers **Clean up unfinished model downloads**, off by default. The engine checks in the background when Windows is idle and runs a cleanup at most daily per engine session. It removes only known model and runtime download artifacts older than seven days. The download lock prevents cleanup from overlapping a model download. Installed weights, installed runtimes, runtime rollback copies, and unrelated files are preserved.

## 2026-12-06 — Model download location and 1.3.0 release preparation

- Model details expose the folder only after installation. The storage setting chooses a local destination for future downloads. The engine records a custom location after the pinned downloads verify, so changing the destination leaves installed search models and runtimes available where they were installed.
- Refreshed the RPC schema and fixtures for the storage settings and prepared 1.3.0 notes. Release publication still requires the Windows build and the protected main-branch review and merge.

## 2026-12-06 — Shortcut bar filters and responsiveness

- The shortcut bar uses the main window's search filters and progress ring. Open Filters with Alt+F. Filter-only searches work in the bar, and Alt+Enter carries the query and filters into the main window, including when it starts cold.
- The field follows the theme's rounded controls. Search progress has the same delay and reduced-motion behavior as the main window. Enter reuses an outstanding search for the same input, obsolete replies are ignored as soon as the input changes, and a brief pause before thumbnails avoids requesting them for rows passed in quick succession.
- A synthetic 120,000-file Linux test preserved the ordered filename candidates. Building a common prefix's matching file IDs once reduced median candidate selection from 929 ms to 14 ms for `re`, from 1,462 ms to 9 ms for `bu`, and from 16.7 s to 15 ms for `re bu`. These timings isolate filename candidate selection on a corpus deliberately rich in those prefixes.

## 2026-12-06 — Local-first search and compact previews

- The shortcut popup clips its native acrylic surface at the current DPI. The five-row preview requests thumbnails for supported files even when an excerpt is available. Both search windows display results immediately after the answer arrives.
- Local files precede matches from opted-in browser data. Browser matches carry a source explanation. A bounded filename spelling fallback uses the existing indexes and honors file filters and typed extensions. A close installed-app name can appear without a launch verb.
- On Linux with 300 synthetic installed apps, 17 warm repetitions of launcher matching reduced median times from 11.53 to 4.07 ms for “quarterly”, 9.57 to 6.18 ms for “report”, and 10.93 to 3.86 ms for “bluetooth”. These measurements cover one stage used by both search windows. The shared typing delay is now 40 ms.

## 2026-12-07 — Browser phrases and shortcut response

- Recognize browser scopes from the existing importer catalog. A query can name Chrome, Edge, Brave, Firefox, Opera, or Vivaldi, with full names and common spelling variants. Broad phrases such as “in my browser” and “sites I visited” work over opted-in browser data. Named scopes apply to indexed profiles and retain explicit dates. Ordinary searches still rank local files first.
- The shortcut bar appears without an opening fade. Reopening cancels the scheduled Windows working-set trim and restores the graphics cache if its reset was still pending. The bar logs keystroke-to-paint, RPC, and engine timings when the existing UI timing option is enabled. Measure on Windows with cold and warm starts, after rapid reopen, and with image previews before claiming a latency improvement.

### Further scope

| Priority | Work | Validation |
| --- | --- | --- |
| P1 | Compare shortcut and main-window latency with the same index and query. Include hotkey-to-focus, resize-to-paint, thumbnail requests, and searches while indexing. | Compare p50 and p95 on Windows with the UI timing option and Windows Performance Recorder. |
| P1 | Replace timing assumptions in the flaky slow-status and failed-refresh tests with explicit synchronization. | Repeat on busy Windows CI runners and verify that a genuinely blocked search or stale snapshot still fails. |
| P2 | Add browser and profile filters with counts sourced from the existing index. Distinguish a browser that has no indexed rows from one that has no matches. | Test consent off, a removed profile, multiple profiles, and an incomplete import. |
| P2 | Measure browser-history ranking on large profiles and deduplicate repeated URLs within the same profile where it improves navigation. | Measure top-result quality and p95 latency with history, bookmarks, and downloads enabled. |
| P2 | Extend the alias evaluation with ordinary filenames, mixed-language queries, and ambiguous words such as Edge and Opera. | Keep separate measures for intended browser scopes and false scope matches. |

## 2026-12-07 — Photo search feedback and browser history phrasing

- The details pane offers an optional description when the selected photo is a weak visual match. The result menu lets the user describe any selected photo. Saving and removing use the existing kept-description RPC and encrypted index. User corrections become searchable immediately by text and can be embedded by the existing indexing worker.
- “Photos of me” and “photos of only me” use saved descriptions as the source of identity and apply the active file filters. OCR, filenames and visual similarity do not assign personal identity. The feature does not retrain model weights or create face profiles.
- Browser-scoped queries recognize phrases such as “the page I was reading,” “I had open,” and “Edge browsing history.” They search the same opt-in index.

## Shortcut query priority and popup shape

- Search calls run on a dedicated RPC pool, separate from autocomplete, preview and general requests. Both windows still use the same query parsing, filters, search channels and ranking. A Windows named-pipe regression test holds all four general workers on thumbnails and verifies that a shortcut search answers before those workers are released.
- The shortcut uses one rounded surface for the search field, results and preview. Its Flutter clip follows the radius of the native popup. The input shares the outer surface, with no inset fill or border.

## Windows popup, manual pause and engine recovery

- Captured the installed 1.3.3 popup on Windows and inspected it in Codex Desktop. The expanded popup used a rounded native region, but the radius was only 26 logical pixels. The expanded popup now uses a 44 px radius in Dart and Win32. The compact field remains a pill.
- Manual Pause releases idle model sessions, trims the engine working set once and gives indexing workers a short grace period before recycling them. The on-disk index and searchable vectors stay available. Opening a window during manual Pause skips proactive model loading.
- A connected UI that loses the engine shows a restart banner. The restart button starts the installed sibling engine and the authenticated pipe reconnects the open app.

- A native screen capture showed that the DWM Acrylic surface still filled the rectangle outside the custom shortcut corners even with an active rounded window region. The shortcut now uses an opaque theme surface and disables DWM Acrylic and Mica for its window.
- Sustained automatic pauses also release idle models and trim the engine working set once. Automatic pauses give in-flight indexing work ten seconds before recycling workers, and the search window skips proactive model warm-up while either type of pause is active.

## 2026-12-09 — Windows shortcut appearance and result space

- The 1.3.4 screenshot showed the Windows frame outside the Flutter curve and a binary edge from the native region. The popup now uses one physical-pixel silhouette. A mouse-transparent owned surface blends its boundary with the desktop, and the interactive region covers the opaque interior. The edge is regenerated only for geometry or theme changes and is disposed of when the popup hides.
- The existing Glass setting and Windows Transparency effects control the shortcut's uniform translucency. The shortcut and main window use different Windows composition paths. The shortcut surface gives up Acrylic blur to avoid the rectangular backdrop.
- The input stays pinned while query chips, suggestions, actions and results scroll together. The shortcut legend no longer takes space in the field. The selected photo uses the available preview width and keeps its aspect ratio. The optional thumbnail request asks Windows for 384 px, with a 96 px fallback and separate, bounded caches. The shortcut’s decoded image cache is capped at 8 MiB. Search ranking is unchanged.

The Windows QA run captured the compact pill and expanded photo results against a light desktop gradient at 100% display scaling. The native transparency and shaped input region both passed the Windows check. The corner geometry was also checked at 125%, 150% and 200% scaling. [Windows QA capture](https://github.com/nobad-studio/find/actions/runs/48232512622)
