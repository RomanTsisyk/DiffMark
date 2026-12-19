<p align="center">
  <img src="Resources/AppIcon.png" width="128" alt="DiffMark icon">
</p>

<h1 align="center">DiffMark</h1>

<p align="center">
  A small, fast, native macOS viewer for <b>diffs, patches and Markdown</b> — all in tabs of one window.
</p>

<p align="center">
  <img src="docs/screenshots/diff-side-by-side-dark.jpg" width="880" alt="Side-by-side diff in dark mode">
</p>

## Why

Reviewing a `git format-patch` file or reading a `README.md` on a Mac usually means opening
an IDE, a browser or a paid app. DiffMark opens these files with a double-click, shows them
the way GitHub does, and stays out of the way.

## Features

**Diffs and patches** (`.diff`, `.patch`)
- Side by side or inline view, one click (⌘1 / ⌘2). The last choice is remembered.
- Syntax highlighting, word-level changes, collapsible files.
- A sidebar lists the changed files. Click a file to jump to it, and tick it when you have **viewed** it.
  The tick stays after a restart and goes away when that file changes.
- **Ignore whitespace** (⌘3) hides changes that are only spaces and indents.
- **Will it apply?** (⌥⌘A) checks the patch against a folder with `git apply --check`.
  It names the files and the hunks that do not match. DiffMark never writes to your repository.
- **Patch series:** open a folder with `0001-….patch`, `0002-….patch` and so on as one tab.
  The sidebar shows the title and size of each patch. The apply check tests the whole series in order
  and stops at the first patch that fails.
- The commit message of a `git format-patch` file shows above the changes.
- Compare any two files or folders: **File › Compare Two Files…** (⌘⇧O).

**Markdown** (`.md`, `.markdown`)
- GitHub-style rendering: tables, task lists, code blocks with highlighting, images, links.
- [Mermaid](https://mermaid.js.org) diagrams in ```` ```mermaid ```` blocks.
- A sidebar with the headings of the document.
- **Export as PDF** (⌘⇧E): paged, always in the light theme.
- Links to other `.md` or `.patch` files open in a new tab.

**Editing — off by default**
- Files open read-only, so you cannot change them by accident.
- **Edit** (⌘E) turns on a plain text editor. ⌘S saves.
- For Markdown, the editor sits next to a **live preview**, with a formatting bar:
  headings, bold, italic, lists, task lists, quotes, links, images, tables, code blocks.
- For patches, smart quotes, dashes and line wrap stay off, so the patch still applies.

**Share**
- **Copy All** puts the whole file on the clipboard.
- **Gmail** opens a new Gmail draft in your browser with the file as the body.
  The subject is the patch title (`Subject:` line, without `[PATCH]`), or the first `#` heading of a Markdown file.
  When the file is too long for a link, DiffMark copies it and you paste it with ⌘V.

**Quick Look**
- Select a `.patch`, `.diff` or `.md` file in Finder and press Space to see it without opening the app.
  Local images in Markdown do not show there, because macOS gives a preview access to one file only.

**Everywhere**
- Native tabs: every file opens as a tab in the same window.
- Light and dark theme follow macOS, or choose one in **View › Appearance**.
- Zoom (⌘+ / ⌘− / ⌘0), Find (⌘F, ⌘G).
- The view reloads when the file changes on disk.
- Works offline. No tracking, no accounts. Only images that a Markdown file links from the web use the network.

<p align="center">
  <img src="docs/screenshots/markdown-edit-light.jpg" width="880" alt="Markdown editor with live preview">
</p>

<table>
  <tr>
    <td><img src="docs/screenshots/diff-inline-light.jpg" alt="Inline diff in light mode"></td>
    <td><img src="docs/screenshots/markdown-dark.jpg" alt="Markdown in dark mode"></td>
  </tr>
</table>

<p align="center">
  <img src="docs/screenshots/patch-series-dark.jpg" width="880" alt="Patch series with the result of the apply check">
</p>

<p align="center">
  <img src="docs/screenshots/mermaid-dark.jpg" width="700" alt="Markdown with Mermaid diagrams and the heading sidebar">
</p>

## Install

### Download

1. Download `DiffMark-x.y.z.zip` from [Releases](../../releases).
2. Unzip it and move **DiffMark.app** to **Applications**.
3. The app is not notarized by Apple. On the first start, right-click the app and choose **Open**.
   Or run:
   ```bash
   xattr -dr com.apple.quarantine /Applications/DiffMark.app
   ```
4. To make DiffMark the default viewer, choose **DiffMark › Make Default Viewer for .diff, .patch, .md**.

### Build from source

Requirements: macOS 13 or later, Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/RomanTsisyk/DiffMark.git
cd DiffMark
./build.sh                # build, install to /Applications, set as default viewer
./build.sh --no-install   # build only, into build/
./build.sh --zip          # build a release zip into build/
./build.sh --notarize     # the same, signed with your Developer ID and notarized by Apple
```

`--notarize` needs a paid Apple Developer account. Save your notary login once, then set two variables:

```bash
xcrun notarytool store-credentials diffmark
export DIFFMARK_SIGN_ID="Developer ID Application: Your Name (TEAMID)" DIFFMARK_NOTARY=diffmark
```

Tests: `node tests/patch.test.js` and, after a build, `tests/apply.test.sh`.

The build makes a universal app (Apple silicon and Intel) with `swiftc`. No Xcode project, no packages to download.

## Use from Terminal

```bash
open -a DiffMark change.patch notes.md     # each file in its own tab
git diff | open -f -a DiffMark             # view any diff output
git format-patch -1 --stdout | open -f -a DiffMark
open -a DiffMark my-patches/               # a patch series in one tab

DM=/Applications/DiffMark.app/Contents/MacOS/DiffMark
$DM --check-apply ~/my-repo 000*.patch     # exit code 0 when all patches apply
$DM --export-pdf notes.md notes.pdf
```

## Keyboard shortcuts

| Action | Keys |
|---|---|
| Side by side / inline | ⌘1 / ⌘2 |
| Ignore whitespace | ⌘3 |
| Sidebar | ⌥⌘S |
| Check if the patch applies | ⌥⌘A |
| Next / previous patch in a series | ⌘] / ⌘[ |
| Edit on / off | ⌘E |
| Export as PDF | ⌘⇧E |
| Save / Save As | ⌘S / ⌘⇧S |
| Reload from disk | ⌘R |
| Copy whole file / send with Gmail | ⌥⌘C / ⌘⇧M |
| Find / next / previous | ⌘F / ⌘G / ⌘⇧G |
| Zoom in / out / actual size | ⌘+ / ⌘− / ⌘0 |
| Compare two files | ⌘⇧O |
| Next / previous tab | ⌘⇧] / ⌘⇧[ |
| Bold / italic / code / link | ⌘B / ⌘I / ⌘\` / ⌘K |
| Heading / list / task / quote | ⌥⌘H / ⌥⌘L / ⌥⌘T / ⌥⌘Q |

## How it works

- `Sources/main.swift` — the AppKit app: tabs, toolbar, editor, file watching, default-app setup.
- `Sources/PatchTools.swift` — patch series and the apply check. `Sources/PDFExport.swift` — the PDF export.
- `QuickLook/` — the Finder preview extension.
- `Resources/web/` — the page shown in a `WKWebView`. It renders diffs with
  [diff2html](https://github.com/rtfpessoa/diff2html) Markdown with [marked](https://github.com/markedjs/marked)
  and diagrams with [Mermaid](https://github.com/mermaid-js/mermaid).
- `Resources/web/vendor/` — the bundled libraries. `tools/update-vendor.sh` refreshes them from npm.
- `tools/make-icon.swift` — draws the app icon.

## License

Copyright 2026 Roman Tsisyk.
Apache License 2.0 with the Commons Clause condition — see [LICENSE](LICENSE).
You can use, change and share DiffMark freely; you cannot sell it.
Bundled libraries keep their own licenses — see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
