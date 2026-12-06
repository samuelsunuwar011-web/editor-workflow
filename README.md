# Editor Workflow

A macOS menu bar app for getting footage off a card safely and into DaVinci Resolve.
It copies, checks every file, keeps reusable Resolve `.drp` templates, and sets projects up.

Requires macOS 15 (Sequoia) or later on Apple Silicon.

## Install

Double-click the `.pkg`. Quit the app from the menu bar first if it is already running.

Run this once so macOS stops forgetting the app's permissions after each update:

```bash
scripts/make-signing-identity.sh
```

Without it every build is signed differently, so macOS treats an update as a different app and the
Accessibility permission (keyboard cleaning) has to be granted again. Settings → This app shows which
way the running copy is signed.

## Copying footage

Pick the source on the left, the destination on the right, then press Copy. The button says exactly
what it will do, for example "Copy 163 files, 696 MB".

- **Checking** (Options → Checking): *Checksum every file* reads both sides and proves the copy.
  *Fast, like Finder* uses the same copy engine Finder does and checks only the size. The choice is
  remembered. A real camera card is always checksummed, whatever is chosen, because the card gets wiped.
- **Also copy to**: a second drive, written in the same pass. The card is read once; the backup is made
  from the first copy, so the card can come out as soon as the first copy is checked.
- **Setups** (Options → Setups): the drives, checking and folder name you use for a client, saved under
  a name and picked again in one go.
- Several files copy at once (4 per job), and several copies can run at once (Settings → Transfers at once).
- Inside one APFS volume files are cloned, so no data is written at all.

When a copy finishes you get the folder name, how many files were checked, where the backup went, and
buttons to open the folder, check it again, eject the card, make proxies or save the report.

### Proof that travels with the footage

Every copy leaves two files in the copied folder:

| File | For |
|---|---|
| `Copy report.csv` | Every file with its size, state and SHA-256 |
| `<folder>.mhl` | Media Hash List v1.1 with MD5, which other post tools read |

The app's own history keeps the same report in `~/Library/Application Support/EditorWorkflow/`.

## Templates and projects

A template is a `.drp` you keep and reuse. The original is copied, checksummed and stored read-only;
it is never written to again. Each project gets its own copy.

New Project asks for a name, the footage and where to save, then lists every footage folder so you can
choose which bin it lands in, rename the bin, or leave it out. Unassigned folders go to the Master bin.

With Resolve Studio and **Preferences → System → General → External scripting: Local**, the app creates
the project, makes the bins, imports the clips and opens it. Resolve Free gets an honest checklist
instead, because Blackmagic does not allow scripting there.

## Tools

In the panel's Tools tab; right-click one to pin it to the top bar.

Downloads · Keep Awake · Timer · Copy Text from Screen · Screen Recording · Scratchpad · Activity ·
AI Usage · Clean Keyboard

## Rules the code keeps

- **Copy only.** Nothing is moved or deleted. Sources are opened read-only.
- **"Verified" means checked.** It is only claimed when the source and the destination were both read
  and their SHA-256 matched. A mismatch is a failure and the file is never put in place. A fast copy
  reports itself as copied, not verified.
- **A drive is matched by its UUID,** so a different card with the same name is refused. A share from
  another Mac has no UUID, so there it is matched by where it is mounted.
- **Nothing is overwritten** unless Replace was chosen; otherwise a clashing name gets a new one.
- **Project state comes from real receipts**, never from assuming a step worked.

## Building

```bash
scripts/test.sh     # self-tests (EW_BIG=1 adds the >4 GiB case)
scripts/build.sh    # -> build/Editor Workflow.app
scripts/package.sh  # -> Editor Workflow <version>.pkg
```

Xcode is not needed, only the Command Line Tools. The build is plain `swiftc`: no SwiftPM (it needs a
nested sandbox some environments block), and no `@State` (currently a macro whose plugin ships only
with Xcode, so `Sources/App/Local.swift` provides `@Local`).

`"build/Editor Workflow.app/Contents/MacOS/EditorWorkflow" --snapshot <dir>` renders every screen to PNG.

### Layout

| Path | What it does |
|---|---|
| `Sources/Core/TransferEngine.swift` | Planning, preflight, copying, checking, resume, manifests, MHL |
| `Sources/Core/UsageLog.swift` | Reads Claude Code transcripts incrementally |
| `Sources/Core/Templates.swift` | Immutable `.drp` masters, versions, metadata, export |
| `Sources/Core/Projects.swift` | Project folders, bin mapping, checklist, truthful state |
| `Sources/Core/Resolve.swift` + `Resources/resolve_bridge.py` | Edition detection and proven Studio steps |
| `Sources/Core/Database.swift` | SQLite document store |
| `Sources/App/*` | The SwiftUI app: menu bar panel, main window, tools |

### Documentation

| File | What it holds |
|---|---|
| `docs/capability-matrix.md` | Which Resolve calls were tested live |
| `docs/acceptance.md` | Spec acceptance cases and how each is checked |
| `docs/spec-traceability.md` | Every spec requirement and where it is met |
| `docs/menubar-traceability.md` | The same for the menu bar spec |
| `docs/CHANGELOG.md` | What changed, by version |

## Uninstall

Double-click `Uninstall Editor Workflow.command`. Answer `y` to remove the app, login item, preferences
and caches, and `y` again to delete the library. `--yes --purge` does it all without asking.

By hand: quit the app, delete `Editor Workflow.app` and
`~/Library/LaunchAgents/app.editorworkflow.mac.plist`, then `~/Library/Application Support/EditorWorkflow/`.

Footage, project folders, your original `.drp` files and Resolve projects are never kept there, so
uninstalling leaves them untouched.

## Templates shipped in the package

`scripts/seed.sh` exports this Mac's library into `Resources/templates/`, and the build puts it in the
app. On first launch each seed is imported once and remembered, so nothing is imported twice and a
template you delete stays deleted.
