# NOBAD Find

**Software with a point of view.** Private, offline search for everything on your PC.

Describe what you're looking for the way you remember it: *"rent pdf from last week"*, *"beach photos in
march"*, *"budget.xlsx"*. NOBAD Find looks at file names, the words inside files and, if you turn it on, what
they're about, and tells you why each result matched.

> **Download:** the installer is on the [NOBAD Find releases](https://github.com/nobad-studio/find/releases)
> (per-user, no admin; 0.8.5 and older are on the
> [earlier releases](https://github.com/nobad-studio/Nobad-VPN/releases?q=find-v)). It isn't code-signed yet, so Windows SmartScreen warns: **More info**, then **Run anyway**.

## What it does
- **Names, instantly.** Any part of a file or folder name, across your profile and every fixed drive.
- **The text inside.** Documents (Word, ODF, RTF), spreadsheets, slides, PDFs, EPUBs, code, notes and e-mail
  files (.eml, .mbox). Word forms match ("landlords" finds "landlord").
- **Meaning, optionally.** A small model on your PC lets "rent" find "lease agreement", and reads file and
  folder names for meaning too: "seaside pictures" finds `IMG_goa_beach_sunset.jpg`, "power bill" finds
  `electricity-bill-march.pdf`.
- **Photos by what's in them (optional).** "Dog on a beach" finds `IMG_0042.jpg` even with no words in it, with
  a local image model you download once (about 211 MB) and only if you want it.
- **Models suggested for your PC (1.2).** At first start, and in Settings → Models, NOBAD Find suggests the models
  that were measured to suit a PC like yours, with their size, memory and why; one consent downloads the ones you
  keep ticked. A model above the suggestion shows its measured cost first; Reset to suggested goes back. Only a
  mid-range PC has been measured so far, so on others many models say "Not measured" ([measurements](docs/measurements.md)).
- **Model storage (1.3).** Choose a local folder for new model and runtime downloads under Settings → Models & languages → Model storage. Existing downloads stay where they are. Turn on idle cleanup there to remove abandoned download files older than a week.
- **Talk about a photo (optional, 1.1).** Describe a photo, ask about it ("what's written here?") or compare
  two, with a small vision model that runs on your PC (SmolVLM2 500M, 520 MB; Qwen3-VL 2B, 1,481 MB, for deeper
  answers). One consent covers the model and the llama.cpp runtime it runs on. On the reference PC (i5-12500H,
  Iris Xe) SmolVLM2 answers in about 1-4 s on the graphics and 3-10 s on the processor (5-16 s while NOBAD Find
  runs very light), with about 1 GB of memory ([measurements](docs/measurements.md)).
- **Words in photos and scans.** Screenshots, photos of documents and scanned PDFs are read with the OCR built
  into Windows. Offline; it runs after everything else because it's slower.
- **Plain-language filters.** Kinds ("pdf", "photos", "spreadsheet", "code"), times ("yesterday",
  "last week", "in March", "3 weeks ago", "2024"), apps ("photoshop files", "blender") and places
  ("on my usb stick", "on d:", "on the network drive") and your folders ("in my downloads", "on the desktop")
  are understood and shown as chips.
- **Filters and folders.** A filter bar (kind, date, size, folder, order) next to the search box. Type a path
  ("pdf in D:\Work\Taxes") or say "here" for the File Explorer folder you opened NOBAD Find from:
  "list all pdf here".
- **Your browsers (optional, 1.2, off by default).** Turn on Settings → Privacy → Browsers → Search my browsers and
  your Chrome, Edge, Brave, Vivaldi, Opera and Firefox history, bookmarks and downloads (and, if you choose, the site
  and user name of saved logins, never passwords) show up as results, with a Browser filter (History with dates,
  Bookmarks, Saved logins, Downloads). Local files come first, followed by labeled browser matches.
  Try `invoice in Chrome`, `Edge history for github`, or `sites I visited in Firefox last week`.
  Use `in my browser` to search across the browsers you have opted to index. Phrases like `the page I was reading about bicycles in Edge browsing history` also work.
  A **Settings & apps** filter shows only settings pages and apps.
- **Photo descriptions for search.** Right-click a photo and choose **Describe for search** to add people, objects,
  or places in your own words. A weak visual match can ask the same question in its details. A description such
  as `Only me with a red bicycle` can be found with `photos of only me with a red bicycle`. Descriptions stay in the
  local search index and can be replaced or removed.
- **Close spellings.** Both search windows can surface similar filenames and installed apps when you mistype a name.
  Filename matches respect the active file filters and typed extension.
- **USB, external and network drives** (optional). Indexed while plugged in; when you unplug one, its files
  stay findable and are marked "not connected".
- **Always current.** Folder-change notifications put new, changed and deleted files in the index within seconds.
- **Stays out of your way, and says why.** Every two seconds it checks how much of the PC is free and works at
  full speed, gently, lightly (one worker) or not at all, always with a one-line reason. A game alone doesn't
  stop it: it only pauses when the PC is really busy, an app stops responding or memory runs low. It remembers
  apps that lagged (by program name only) and gives them room next time. It pauses on battery, during
  presentations and during calls. Its worker processes run at low CPU, memory and disk priority inside one Windows job, so
  quitting or a crash ends every one of them; a watchdog ends its own stuck or oversized workers.
  Settings → Performance has a goal (1.2): Quiet, Balanced or Fast.
  Manual and sustained automatic pauses release idle models and recycle indexing workers. Search stays available.
- **Full transparency.** The Indexing page shows each phase with progress and time left, NOBAD Find's own CPU,
  memory, disk and graphics use per process, every model (size, licence, in memory or not, CPU or GPU) and
  every decision it made.
- **Optional: turn off Windows Search indexing**, with one-click undo (see below).
- Hotkey **Win+Shift+Space** from anywhere. ↑ ↓ to move, Enter to open, Ctrl+Enter to show in its folder, Ctrl+C
  to copy the path, Shift+Delete to forget a result. A click previews a result, a double-click opens it. The main window and shortcut show photos, PDF covers and video stills when Windows has a thumbnail. Supported documents, spreadsheets and code show an excerpt when their text is indexed; nothing is sent online. The window stays up after Enter (Settings → Launch → Hide after
  opening a file hides it, like a launcher).
  Closing the window (or Esc) stops indexing and every worker; one small idle process stays so the hotkey works.
  **Settings → Performance → Keep indexing in the background** keeps indexing after closing; **Settings → About →
  Quit** stops it completely.
- **Early matches (1.4).** The shortcut can show exact local filename matches before the full results arrive. It keeps the item you picked selected as more results come in.
- **Quick find bar** on **Ctrl+Shift+Space** by default. The floating bar expands from a pill into a smooth, rounded results panel. The search field stays in view while query chips, suggestions, actions and matches scroll together. Click a file to preview it without opening it; double-click or press Enter to open it. The preview fits the whole photo and can show indexed text for documents. With **See-through window** and Windows Transparency effects enabled, the shortcut uses a translucent tint.
  If the search engine stops, the main window offers **Restart engine**.
  **Alt+F** opens the same filters as the main window. Enter opens a result, Ctrl+Enter shows it in its folder,
  and Alt+Enter sends the query and filters to the full window. Esc dismisses the bar after closing suggestions or filters.
- **Three looks (1.2):** Classic, Minimal ice and Nocturne (Settings → General → Theme style), all see-through over
  Windows 11's Acrylic glass when Windows' Transparency effects are on.

## Privacy and security
- **Nothing leaves your PC.** No account, no cloud, no telemetry.
- **Encrypted index.** The index is a SQLCipher database. Its random key is protected with Windows DPAPI, so only
  your Windows account on this PC can open it.
- **Runs as you, not as admin.** It refuses to start elevated. Only the Windows Search switch asks for
  permission, through a one-shot helper that accepts four fixed words.
- **Never indexed:** other people's profiles, Windows itself, `AppData`, and secret material such as `.ssh`,
  `.gnupg`, cloud credential folders, password-manager folders and key files (`.pem`, `.key`, `.pfx`, `.kdbx`, ...).
  Add your own folders to *Never search*; *Forget* removes a result and keeps it out.
- **Browsers only if you say so (1.2).** Search my browsers is off by default and asks before it reads anything. It
  reads a copy of the browser's files (it never closes your browser), keeps what it read in the encrypted index and
  never reads passwords, page contents, cookies or open tabs. Turning it off removes everything it read.
- **Files are untrusted.** Office files are checked for zip bombs, XML is parsed without external entities,
  files are size-limited and read in separate low-priority processes, images are decoded only by Windows' own
  decoders, and nothing is ever run.
- **Updates (0.9.0):** once a day (Settings > About, switchable off) NOBAD Find asks GitHub for the newest
  release of nobad-studio/find. Only when you choose Install does it download that installer, check its exact
  size and its SHA-256 against the release's .sha256 file and GitHub's own digest, and run it; it installs over
  the old version and starts NOBAD Find again. Nothing about your PC or files is sent. The installer isn't
  code-signed yet, so that checksum (and HTTPS) is the check.
- **Its only other connections:** optional one-time model downloads from Hugging Face, each only when you say Download
  in Settings → Models, pinned to one revision and checked against its SHA-256 before use. The meaning-search
  models are all-MiniLM-L6-v2 (23 MB), GTE small (33 MB), BGE base (106 MB) and multilingual-e5 small and base
  (129 / 282 MB); all MIT or Apache-2.0. The photo models are SigLIP base (211 MB) and SigLIP 2 base (481 MB), by
  Google, Apache-2.0. The photo talk models (1.1) are SmolVLM2 500M (520 MB) and Qwen3-VL 2B (1,481 MB), both
  Apache-2.0, from Hugging Face. Talking about a photo also needs the llama.cpp runtime (MIT, about 24 MB for the
  CPU or 37 MB for the graphics card), downloaded once from llama.cpp's GitHub release only when you say
  Download, pinned to release b12602 and checked against its SHA-256; only the DLLs NOBAD Find loads are
  unpacked (29 MB for the CPU, 71 MB for the graphics card; never llama.cpp's programs), each checked again, and
  the downloaded zip is deleted. (Network drives, if you turn them on, are read over your
  own network like any other program opening files there.)

## Windows Search switch
Turning Windows Search indexing off frees CPU and disk, but the Start menu, Explorer and Outlook stop finding
files by their content. It's off by default. When you turn it off, NOBAD Find saves the start type Windows had
and puts it back when you turn it on again, or when you uninstall NOBAD Find.

## How it's built
Two programs: the engine, `NobadFind.exe` (Python 3.11: the encrypted index, the indexer, the hotkeys, the
notification-area icon), and the window, `nobad_find.exe` (Flutter, in [`ui_flutter/`](ui_flutter)). The engine
starts the window; they talk only over a private named pipe that only your Windows account can open
([`contract/`](contract)). Closing the window ends its process; the engine stays, idle, for the hotkey.

## Run from source
```
python -m pip install --require-hashes -r requirements-lock.txt
cd ui_flutter && flutter build windows --release && cd ..   # the window, once (needs the Flutter SDK)
python -m nobadfind              # the engine + the window; --page settings|index, --bar, --background, --engine
```
Windows 10 (1809+) or 11, Python 3.11. From source the engine starts the window from
`ui_flutter\build\windows\x64\runner\Release\nobad_find.exe` (or `NOBAD_FIND_UI_EXE`). Data lives in
`%LOCALAPPDATA%\NOBAD\Find`.

## Develop
```
python -m pytest -q tests
python -m pyflakes nobadfind tests
cd ui_flutter && flutter analyze && flutter test
```

## Build the installer
`powershell -ExecutionPolicy Bypass -File packaging\build.ps1` builds a per-user installer
that needs no admin rights; see [`packaging/README.md`](packaging/README.md).

MIT License.
