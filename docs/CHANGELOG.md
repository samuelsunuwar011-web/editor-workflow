# What changed, by version

Kept for reference. The README describes the app as it is now.

## Transfers (0.10)
- **Compare with destination** (Options menu on the Copy page): *Copy everything*, *Continue — skip files already copied*, or *Only files missing at the destination*. The review screen then shows how many files already exist with the same size, how many differ, and how many bytes will actually move.
- **Continue** on an interrupted or failed job resumes where it stopped; finished files are never recopied.
- **Several transfers run at once** (default 4, Settings → "Transfers at once", up to 6), including jobs writing to the same destination drive — only jobs whose output folders overlap are refused. Inside each job, **up to 4 files copy in parallel** (each with its own read-ahead, hash and write stream), so one big folder no longer trickles file by file. The menu bar shows `2× 45%` while several run; the queue badge counts them.
- The panel closes when you click outside it even mid-copy — the copy keeps going (Finder-like).
- Big-file hardening: per-file autorelease pools, throttled UI updates, content hashing skipped when file sizes already differ, `F_FULLFSYNC` only for files ≥128 MB (plain `fsync` otherwise, several seconds faster per small file on external drives).
- **Video preview in the browser**: play button on the selected row, right-click → Preview, or Enter — inline player for video/audio, image viewer for photos.
- The expand button in the popover opens the panel as a centered window instead of a half-clipped popover.
- **Keyboard cleaning mode** (⋯ menu): one event tap swallows keyboard, scroll and gestures; mouse still works. Unlock with the button or Esc ×5. Requires Accessibility permission (the app asks and links to Settings).
- **Scratchpad**: multiple named notes with a dropdown, rename/close/clear/save-as-`.txt`, autosaved; files and photos dragged in show up as a thumbnail shelf.
- **Background activity monitor**: running processes with memory and CPU, sortable, with force quit (⚠ asks first).

## Panel tabs (0.11)
- **Shelf** is photos-only: dropping images (Finder, Photos app, screenshots — file or raw image data) stores them as thumbnails on the shelf. Double-click a photo to reveal it in Finder; right-click for Open / Reveal / Start Project / Remove. Dropping a `.drp` still routes to Add Template, footage still routes to New Project.
- **Activity** tab: the process monitor inside the panel, grouped by app — one row per app with its icon, aggregated CPU and memory, and a "Using most:" line naming the top CPU consumers. Expand a row to see its individual processes; tick rows (or all) and use **Quit Selected** or **Quit All** (both ask first; this app and system processes are skipped by Quit All). Built for smooth live refresh: icons are cached for the app's lifetime, the filtered/sorted list is computed once per refresh instead of per frame, and the toolbar is a single compact row (RAM pressure moved into the summary line).
- **Clean** tab: Keyboard Cleaning Mode from inside the panel — start/stop, live Esc ×5 unlock progress, and the permission notes. While active the full-screen shield still covers every display.
- Panel widened to 800 (960 expanded) so the new tabs have room.

## Bug fixes (0.12.2)
- Drops that are not photos, `.drp` or footage (a `.txt`, `.zip`, …) are refused with an explanation instead of being opened as a bogus "New Project".
- Image drags now work everywhere: the full-panel drop screen accepts image data (Photos, browser, screenshots), the drag toward the menu bar opens the drop screen for image-only drags, and a photo dropped straight on the menu bar icon is saved into the shelf folder first.
- Shelf file names from providers are sanitized (`:` and `/` can no longer break the path).
- The live transfer row counts files truthfully ("Copying — 12 of 40 files done") and shows "4 files at once" instead of flickering between file names while parallel streams run.
- Activity: app-group names strip the `.app` suffix once (bundles like `App.app.app` keep their name).
- New regression test: two jobs copying into the same drive at the same time, both verified, both outputs intact.

## 0.13
Notes became tabs with search; shelf pictures gained a mark-up editor (pen, highlighter, box, arrow,
text) that always saves a copy; a Tools page collected Keep Awake, Timer, Copy Text from Screen, Screen
Recording, Scratchpad, Activity, AI Usage and Clean Keyboard; tools can be pinned to the top bar and
dragged into order; Downloads lists the newest downloads from wherever the browser saved them.

## 0.14
Copies between two Macs could never start. A share from another Mac has no volume UUID and the app
refused any volume without one; shares report 0 bytes free, which read as "full"; and SMB has no
exclusive rename, so finishing a file failed. Copying also got faster: files inside one APFS volume are
cloned, fast mode uses the same copy engine as Finder, and "copy everything" no longer forces a
checksum on an ordinary folder (a real camera card still always gets one).

## 0.15
One visual system: three surfaces instead of ten greys, quiet file glyphs, the accent reserved for what
is chosen. Pinned tools became icons so none can be pushed off the bar. The AI Usage page no longer
re-reads every transcript each minute. The checking choice is remembered between copies.
