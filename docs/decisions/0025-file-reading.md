# 0025 · orb reads the person's files, read-only, through the app

Date: 2026-11-30 · Status: accepted

## Decision
- **Three read-only tools:** Gemini Live gets `find_files`, `list_folder` and `read_file` (design:
  `docs/design/file-reading.md`).
- **The Mac app does the reading:** the tools are an RPC (`orb.files`) to the app, as the screen tools are; the worker
  only relays. The agent service still never reads the disk (decision 0020).
- **The whole Mac is in scope:** the default roots are the home folder and `/Volumes`, not one chosen folder. The app
  enforces a built-in deny list in code: private messages (WhatsApp, Messages, Mail and other chat apps), keychains,
  SSH, cloud keys, browser profiles and secrets by name. The person can add to the list, never remove from it.
- **Any text file is read:** text is found by its bytes, not its extension. PDF and Word go through the existing
  `Extractor`.
- **Paged answers:** a long file is read in pages of at most 12 000 bytes (LiveKit's 15 KB RPC limit), with a page
  budget per call.
- **The person always knows:** a one-time consent, the notch line "Reading …", and the Inspector's list.

## Why
- The person wants orb to answer about their work: code, notes and documents in any folder.
- The app is the only part always on this Mac, and macOS asks permission per app. The question should name orb.
- A deny list in the app holds whatever the model is told, including by text inside a file.

## Rejected
- **The worker reads with Python:** macOS would ask for permission as `python3`, it breaks when the worker runs
  elsewhere, and the gate would be far from the person.
- **One allowed folder:** the person asked for the whole Mac.
- **An extension allow-list:** it misses `.mjs`, `.d.ts`, dotfiles and files with no extension. Bytes decide.
- **Full Disk Access:** not needed for the person's own files, and it would open the private stores.
- **LiveKit data streams for whole files:** paging keeps Gemini's context small and fits the RPC path used today.
  Streams stay an option if pages prove too slow.
