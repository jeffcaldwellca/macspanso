# Changelog

## [1.6.0] - 2026-12-09

### Added
- **Secret matches** — mark a match as Secret in the editor to keep its replacement (a passphrase, a token) out of your match files. The value is stored in your login Keychain and the YAML holds only a reference that macspanso resolves when espanso expands the trigger. Secrets are always typed, never pasted, never appear in the match list, search or previews, and aren't included in backups or new snapshots (converting an existing match offers to delete older snapshots that may still hold its text).
- **Optional Touch ID for secrets** — under Secret Matches in the menu, require Touch ID (or your password) before a secret expands, with a grace period of none, 1, 2, 5 or 15 minutes. Each match can use the app setting or be marked Protected or Not protected. Weakening protection, revealing a protected value and turning Secret off all ask first, and the settings can't be switched off by editing preferences or Keychain items from Terminal.
- **Orphaned secrets** — a deleted secret's Keychain item is kept for 30 days so restoring a snapshot brings it back; Diagnostics lists them with a Delete button.

## [1.5.0] - 2026-10-10

### Fixed
- **Files using `choice` variables, form variables, or list fields failed to load** — a single `type: choice` variable, a form variable with `fields:`, or a `form_fields` entry with `type: list` made the whole file show as a parse error and hid every match in it. These now load, and are written back unchanged.
- **A file that couldn't be read could be overwritten** — when the only match file failed to parse, the app showed "No matches yet" with starter buttons, and using one (or New Match, or the New Match From Clipboard shortcut) replaced the file's contents. macspanso now never writes to a file it couldn't read, and shows which files failed and why instead of the empty state.
- **Saving rewrote the whole file** — comments were deleted, multi-line replacements were collapsed into one escaped line, and emoji and accented characters were turned into escape codes. Saves now edit the file in place: everything you didn't change is kept exactly as written, including comments, blank lines and top-level sections. Comments directly above a match stay with it. (Comments inside the one match you edit are still lost, and files with Windows line endings or an inline `matches: [...]` list are still rewritten in full.)
- **Variable options were dropped on save** — `depends_on`, `inject_vars` and other variable-level keys are now preserved.
- **External edits could be silently overwritten** — saving in the app after a file changed on disk wrote the app's older copy over it. Saves to a changed file are now refused until you choose Reload or Keep Mine, every changed file gets its own prompt (previously only the last one did), and a file deleted outside the app is removed from the list instead of being reported as changed.
- **Snooze never turned espanso back on, and the Enabled toggle could only disable** — `espanso status` doesn't report whether expansion is enabled, so the app could never tell it was disabled. macspanso now keeps its own record of the last enable/disable it sent. A toggle made with espanso's own hotkey or menu isn't visible to macspanso.
- **Restore could leave you with no matches** — restoring a snapshot or importing with Replace deleted the current files before checking the backup was readable, and carried on even if the safety snapshot failed. The backup is now verified and the snapshot must succeed before anything is deleted. `.yaml` files are now included, Merge also takes a snapshot first, and backing up a very large match folder can no longer hang.
- **Regex matches with named groups couldn't be saved** — `(?P<name>…)` with `{{name}}` in the replacement, the example from espanso's own docs, was rejected as an undeclared variable, and the regex tester called the pattern invalid.
- **Matches with a cross-file trigger conflict couldn't be edited** — a trigger also defined in another file blocked saving entirely. It is now a warning; only a duplicate in the same file blocks saving.
- **Unsaved edits were discarded without warning** — selecting another match, switching tabs, pressing +, or closing the window now asks first. Cancel on an existing match now reverts your changes instead of doing nothing.
- **New File…** — the destination picker no longer goes blank after choosing a new file, `.yaml` names are kept, and locations outside the espanso match folder (which espanso never loads) are refused.
- **Matches with no replacement could be saved**, and the New Match From Clipboard shortcut accepted empty or duplicate triggers.

### Added
- **Global shortcuts** — turn on "Global Shortcuts" in the menu to open the Match Manager (⌃⌥⌘M) or start a new match (⌃⌥⌘N) from any app. Off by default.
- **Search covers alternate triggers** — the match list and quick switcher now search every trigger on a multi-trigger match, and regex patterns.

### Improved
- **Lower background activity** — espanso's status is checked every 30 seconds instead of every 5, and whenever the menu opens. A hung espanso command is stopped instead of piling up.
- **Bulk delete and move** write each affected file once instead of once per match.
- **Uninstall cleanup** — the Homebrew cask's `zap` now removes the right preferences file and the snapshots folder.
- **Release safety** — the release pipeline refuses a tag that doesn't match the app's version; the test suite now covers every write path, including in-place saves, external edits and restores.

## [1.4.1] - 2026-06-28

### Fixed
- **Match Manager sometimes didn't open after switching displays** — opening Match Manager from the menu bar could silently do nothing, most often right after disconnecting an external monitor or switching to the built-in display. A display change can leave the window straddling a screen edge with only a sliver on screen; the previous check treated any overlap as "visible", so the window was ordered front where you couldn't see it. It now recenters unless a real portion of the window is reachable on a current display, and the app is brought forward more reliably as a menu-bar (accessory) app.

## [1.4.0] - 2026-06-10

### Fixed
- **Settings beyond matches no longer deleted on save** — editing a match in a file containing `global_vars:`, `imports:`, or any other top-level key used to silently erase those keys when the file was rewritten. Unmodelled per-match options (`markdown:`, `priority:`, `paste_shortcut:`, app filters, …) were dropped the same way. All YAML the editor doesn't model now survives every save.
- **espanso commands could hang the app** — command output larger than 64 KB (e.g. `espanso log`) deadlocked the process runner, and a missing espanso binary left it blocked forever. Match-directory detection now also times out after 3 seconds and falls back to the default location instead of waiting on a stuck binary.
- **References to global variables blocked saving** — a `{{name}}` referencing a `global_vars:` declaration in another file was flagged as unresolved and disabled the Save button.
- **Regex toggle could write invalid YAML** — switching a multi-trigger match to Regex and back produced both `trigger:` and `triggers:` keys on the same match.
- **Failed saves no longer desync the app** — if a disk write failed, deletes and adds could show state that didn't match the file, and external-edit detection could be silently disabled for the rest of the session. All write paths now keep memory and disk consistent and recover cleanly.
- **Snooze now ends on time after sleep** — sleeping the Mac through a snooze's end time left espanso disabled; expiry is now checked by the regular status poll.
- **Date preview literal text** — formats like `Updated: %Y` or `%d days` no longer mangle literal letters in the preview, and `%%` renders as a literal percent.
- **Backups no longer touch espanso packages** — exports skip `packages/`, and restores never overwrite installed packages, even from older backups that contained them.
- **Window stays visible when switching apps** — the Match Manager no longer hides when macspanso loses focus.
- **Symlinked match directories** — file identity now resolves symlinks, preventing duplicate file entries when the config path goes through a symlink.

### Added
- **`.yaml` support** — match files with the `.yaml` extension are now loaded alongside `.yml`.
- **Live detection in subfolders** — files added or removed inside subdirectories of the match folder are now picked up immediately, not just at the top level.
- **Conflict badges in the match list** — triggers defined in more than one file show an inline warning badge in the main list, not just the file tree.
- **Delete confirmations** — deleting multiple matches at once now asks first.
- **Session safety snapshot** — opening the Match Manager automatically snapshots your match files (rotating, last 10 kept), so any editing session can be rolled back from "Restore from Snapshot".
- **Update check feedback** — "Check for Updates…" now reports up to date, update available, or network failure instead of silently doing nothing.

### Improved
- **Menu freshness** — the menu bar menu rebuilds each time it opens, so the snapshot list and Launch at Login state are always current; stale update checks re-run on open.
- **Release safety** — CI and the release pipeline now run the full test suite (71 tests, up from 43) with per-test timeouts before any build ships.

## [1.3.5] - 2026-05-06

### Fixed
- **Match Manager window invisible after display changes** — when docking, undocking, or disconnecting an external monitor, opening Match Manager from the menu bar could fail silently because the window was being restored at coordinates no longer covered by any screen. The window now recenters if its frame doesn't intersect a visible screen.
- **Match Manager window stuck on another Space** — the panel now follows you to the active Space instead of staying on whichever Space it was last opened on.

## [1.3.0] - 2026-05-05

### Added
- **Duplicate match** — context menu and ⌘D create a copy with an auto-suffixed trigger.
- **Move match between files** — "Move to" submenu in row context menu, with atomic write and rollback on failure.
- **Choose destination file** — when creating a new match, pick which `.yml` file it lands in. New File… prompts a save panel. Last-used destination is remembered.
- **Live expansion preview** — read-only preview pane below the replacement field resolves date, echo, clipboard, and random variables. Shell and script values render as safe placeholders without executing.
- **Quick switcher (⌘P)** — Spotlight-style fuzzy finder over all triggers, labels, and replacements. Arrow keys to navigate, Enter to jump.
- **Empty-state onboarding** — first-run experience with starter chips for signature, current date, and clipboard paste.
- **Sort options** — flat list can sort by file order, trigger A→Z, or trigger Z→A. Choice persists.
- **Search filter chips** — filter by All / Text / Form / Regex / Vars; combines with search text.
- **Match counts** — toolbar shows total matches and current filtered count.
- **Reorder alternate triggers** — up/down arrows reorder triggers within a multi-trigger match.
- **Regex tester** — when regex mode is on, a test-input field shows live match results.
- **Multi-select operations** — ⌘-click and shift-click to select many matches; bulk-action panel offers Delete All and Move to.
- **Snooze espanso** — temporarily disable for 15 min, 1 hour, 4 hours, or until tomorrow. State persists across launches and the menu header reflects the snooze window.
- **Cross-file conflict detection** — duplicate triggers spanning multiple files now show a badge in the file tree and a Conflicts section in Diagnostics.
- **Espanso log viewer** — live tail of `espanso log` with auto-refresh and error highlighting, accessible from About.
- **Versioned auto-backups** — destructive imports and snapshot restores automatically snapshot the current state first. "Restore from Snapshot" submenu lists the last 10.
- **App Intents** — Toggle Espanso, Restart Espanso, Snooze Espanso, and New Match From Clipboard intents are now available in Shortcuts.app, Spotlight, and Siri.

### Improved
- **Stable match identity** — selection now survives external file edits. When a file is reloaded, UUIDs are re-associated to existing matches by trigger so the editor stays open on the same match.
- **Match list rows** — regex matches now show a `regex` badge alongside the existing `form` badge.

## [1.2.0] - 2026-04-20

### Fixed
- **About screen** — version number now correctly reflects the current release; app icon displayed at full resolution instead of the low-res menu bar icon.

### Improved
- **About screen** — added a Website link (`jeffcaldwellca.github.io/macspanso`) alongside the existing GitHub and espanso.org links.
- **Form match editor** — the template field now has a "Template" section label and an inline placeholder hint (`e.g. Hello [[name]], your email is [[email]]`) so it is clear where to type. A descriptive caption explains the `[[placeholder]]` syntax. When no placeholders have been added yet, a guidance message is shown where the field cards will appear.

## [1.1.0] - 2026-04-14

### Added
- **Launch at Login** — toggle macspanso to start automatically at login from the menu bar. The setting integrates with System Settings › General › Login Items.
- **Backup & Restore** — export all espanso matches to a `.macspanso` backup file and restore them on any machine. Import supports two modes: *Merge* (adds backup matches alongside existing ones) or *Replace* (replaces existing matches with the backup).
- **Clipboard shortcut** — quickly insert clipboard contents via an espanso match shortcut.

## [1.0.0] - 2026-03-01

Initial release.
