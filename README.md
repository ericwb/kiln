# Kiln

A fast, native macOS text editor in the style of Sublime Text, written in Swift and AppKit.
No Electron, no web view, no third-party dependencies.

```
make app        # builds build/Kiln.app
make install    # copies it to /Applications and links the `kiln` launcher
make test       # core self-tests + performance checks
kiln .          # open a folder (like `subl .`)
```

Requires macOS 15+. Building needs the Swift toolchain (Command Line Tools are enough; Xcode is not needed).

## Install

```
brew install --cask ericwb/tap/kiln
```

This also links the `kiln` command. Or download the disk image for your Mac from
[Releases](https://github.com/ericwb/kiln/releases), open it, and drag Kiln to Applications.
Builds aren't notarized, so either way clear the download quarantine once:

```
xattr -dr com.apple.quarantine /Applications/Kiln.app
```

## What it does

- **Minimap** on the right edge: syntax-colored overview of the file with a draggable viewport box.
- **Multiple cursors**: `⌘D` add next occurrence, `⌘K ⌘D` skip, `⌃⌘G` all occurrences, `⇧⌘L` split
  selection into lines, `⌃⇧↑/↓` add cursor above/below, `⌘`-click, `⌥`-drag column selection.
- **Goto Anything** `⌘P` (fuzzy file search, `:line`, `@symbol`), **Goto Symbol** `⌘R`, **Goto Line** `⌃G`.
- **Command Palette** `⇧⌘P` — every command, with its key binding.
- **Find / Replace** `⌘F` / `⌥⌘F` with regex, case and whole-word toggles, incremental highlighting,
  Find All (`⌥↩`), and **Find in Files** `⇧⌘F` (double-click a result to jump to it).
- **Side bar** folder tree (`⌘K ⌘B`), preview tabs on single click, tabs, status bar.
- Line editing: `⌃⌘↑/↓` swap lines, `⇧⌘D` duplicate, `⌃⇧K` delete line, `⌘J` join, `⌘/` comment,
  `⌘]` / `⌘[` indent, `⌘↩` / `⇧⌘↩` insert line after/before, `⌘K ⌘U` / `⌘K ⌘L` case, `F5` sort, `⌃M` bracket jump.
- Auto-indent, bracket/quote auto-pairing, soft-tab backspace, indentation detection.
- **Hot exit**: quit without prompts; unsaved buffers, tabs, folders and cursor positions come back.
- Reloads files changed on disk; reads UTF-8, UTF-16 and Latin-1; preserves CRLF and BOM.
- Syntax highlighting for Python, Rust, Swift, C, C++, C#, Java, Kotlin, Go, JavaScript, TypeScript, Ruby,
  Shell, SQL, Lua, PHP, TOML, INI, Dockerfile, Makefile, HTML (with embedded JS/CSS), XML, CSS, YAML,
  JSON, Markdown and Diff. Jinja/Django tags are highlighted inside HTML and YAML.

## Settings

`Kiln ▸ Settings…` (`⌘,`) opens `~/Library/Application Support/Kiln/Preferences.json` in the editor.
Saving it applies the changes immediately. Keys use Sublime Text's names:

| Key | Meaning |
| --- | --- |
| `font_face`, `font_size` | Editor font |
| `color_scheme` | Path to a `.tmTheme` file (empty = built-in Monokai) |
| `theme` | `auto` (follow macOS light/dark), or a name containing `dark` / `adaptive` |
| `draw_white_space` | `all`, `selection` or `none` |
| `rulers` | Column guides, e.g. `[80]` |
| `tab_size`, `translate_tabs_to_spaces`, `detect_indentation` | Indentation |
| `trim_trailing_white_space_on_save`, `ensure_newline_at_eof_on_save` | Save hooks |
| `show_full_path`, `highlight_line`, `line_numbers`, `scroll_past_end` | Display |
| `auto_indent`, `auto_match_enabled`, `hot_exit` | Behaviour |
| `file_extensions` | Extra extension → syntax mappings, e.g. `{"sls": "YAML"}` |
| `folder_exclude_patterns`, `file_exclude_patterns` | Hidden from the side bar and Goto Anything |

On first launch, if Sublime Text is installed, its user preferences (including the color scheme and
per-syntax extension mappings) are imported as the starting point. Sublime's own files are only read.

## Performance

Measured by `make test` on a 58 MB, one-million-line file: load 56 ms, 3 µs per edit, 30 ms for a
full-buffer search. Cold start to first frame with a 72 MB file is about 0.2 s. The editor draws only
visible lines, highlights lazily in a window around the viewport, and never does per-keystroke work
proportional to file size.

## CI and releases

- **CI** (`.github/workflows/ci.yml`) tests, builds and verifies Apple silicon and Intel apps on
  every push to `main` and every pull request, and keeps their disk images for 14 days.
- **Release** (`.github/workflows/release.yml`): push a tag to publish drag-to-install disk
  images, with SHA-256 checksums, as a GitHub Release:

  ```
  git tag v1.0.0 && git push origin v1.0.0
  ```

- `scripts/make-dmg.sh <app> <dmg>` builds the same disk image locally.

## Layout

- `Sources/KilnCore` — UI-free core: text buffer, multi-cursor commands, undo, lexers, theme parser,
  fuzzy matcher, settings.
- `Sources/Kiln` — AppKit app: editor view, gutter, minimap, tabs, side bar, panels, window controller.
- `Sources/SelfTest` — `kiln-selftest`, a plain executable test runner (XCTest needs Xcode).
- `KILN_TEST` — environment variable that scripts the app for automated checks, e.g.
  `KILN_TEST="run:find;type:foo;wait:0.5;snap:/tmp/a.png;exit"`. Steps: `run:<command id>`, `type:<text>`,
  `press:<keys>`, `key:<selector>`, `goto:<line>`, `dump:<path>`, `snap:<path>`, `wait:<seconds>`, `quit`, `exit`.
  Set `KILN_SUPPORT_DIR` to keep such runs away from your real settings and session.

## Not implemented

Word wrap, split panes, multiple windows, code folding, tab drag-reordering, plugins/packages,
build systems, LSP, and loading `.sublime-syntax` grammars (highlighting uses built-in lexers).
