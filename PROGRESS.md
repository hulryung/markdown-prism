# markdown-prism Status

> Last updated: 2027-01-02
> Status: shipping — signed, notarized, distributed via the `hulryung/tap` Homebrew cask

All four planned phases (viewer, editor, Quick Look, polish) are done. This
document describes how the app is put together today and what is still open;
per-release detail lives in the git history.

---

## Architecture

Native shell, web renderer:

```
[.md file] ──> MarkdownFileDocument ──> ContentView ──┬──> EditorView   (NSTextView + MarkdownHighlighter)
                                    DiffSession ──────┴──> PreviewView  (WKWebView)
                                                             │
                        evaluateJavaScript("renderMarkdown(...)" / "renderDiff(...)")
                                                             ▼
                                        preview.html ──> js/preview.js ──> js/diff.js
                                                             │
                            ┌────────────┬───────────┬───────┴──────┬──────────┐
                            ▼            ▼           ▼              ▼          ▼
                       markdown-it  highlight.js   KaTeX        Mermaid    DOMPurify
```

- **Documents**: the app is a `DocumentGroup` over `MarkdownFileDocument`
  (`FileDocument`). Open, save, save as, duplicate, rename, revert, autosave,
  versions, unsaved-changes prompts, window tabs, per-window dirty state and an
  Open Recent that survives relaunch inside the sandbox all come from there
  rather than from hand-written code.
- **Title bar**: `AppDelegate` catches a double-click whose hit view is the
  unified toolbar's title and performs the system double-click action itself
  (Zoom, Fill, Minimize or None from Desktop & Dock). On macOS 26 and later
  the title container stretches from the traffic lights to the first toolbar
  item and keeps double-clicks to itself, so only the thin strip above it
  zoomed; Finder behaves the same way there. `.windowToolbarStyle(.expanded)`
  also fixes it but splits the title bar into two rows, and `.unifiedCompact`,
  `.toolbarTitleDisplayMode(.inline)` and a principal spacer do not help. The
  event is swallowed so the strip that already worked does not act twice.
- **Swift → JS**: markdown is JSON-encoded and passed to `window.renderMarkdown`,
  or to `window.renderDiff` with the version to mark it against.
- **JS → Swift**: `WKScriptMessageHandler` for link clicks, preview scroll
  position and task checkbox clicks (`TaskListToggle` turns the latter into a
  one-character edit of the source line).
- **Rendering logic** lives in `Resources/js/preview.js`, `js/diff.js` and
  `js/markdown-extensions.js` (math, alerts, front matter and heading anchors as
  markdown-it rules), shared by two shells:
  - `preview.html` — in-app preview, allows remote images.
  - `preview-quicklook.html` — same page under a strict Content-Security-Policy,
    since a Quick Look preview renders whatever file Finder points at.
- **Quick Look** (`Sources/QuickLookExtension`) loads that shell straight out of
  the bundle; nothing is copied per preview.
- All JS/CSS is vendored under `Resources/vendor/`. The app renders offline.

### Showing changes

Both versions are rendered to HTML and the difference is taken over the
resulting elements (`js/diff.js`), so the result stays a readable document
rather than a wall of +/- lines.

`preview.js` navigates the result and draws the overview ruler. A change is a
contiguous run of marked blocks — the unit git calls a hunk — which is what
keeps a single highlighted band from asking to be visited twice.

Two sandbox constraints shape the Swift side, both verified against a signed
sandboxed build:

- Opening `spec.md` grants that file alone, not the `.git` beside it. The
  reader hands over the repository folder once through an open panel and
  `FolderAccess` keeps it as a security-scoped bookmark. The extension that
  bookmark opens **is** inherited by the `git` child process — before
  `startAccessingSecurityScopedResource` the child gets `Operation not
  permitted`, after it the read succeeds.
- `/usr/bin/git` is the `xcrun` shim, and `xcrun` refuses to run inside an App
  Sandbox at all. `GitRepository` therefore resolves the real binary — via
  `/var/db/xcode_select_link`, then the Command Line Tools and Xcode paths —
  which does run, and stays subject to the sandbox. Anything that picks the
  shim passes the unsandboxed tests and fails in the shipped app, so
  `GitRepositoryTests` guards the choice.

### Linked documents

`MarkdownLink` resolves relative `.md` and `.markdown` URLs against the current
document, decoding escaped filenames and removing queries/fragments from the
file path. `DocumentOpener` restores a covering folder grant before asking
`NSDocumentController` to open the file. Permission failures offer **Grant
Access…**, followed by a folder picker and one retry. Missing or corrupt files
keep their normal errors.

`FolderAccess` shares grants between links and Git comparisons, including grants
saved by older versions under `repositoryBookmarks`. Link prompts start in the
current document's folder when it contains the target, otherwise in the target's
folder; the reader can choose a parent. Cancelling leaves the current document
alone. The folder grant is reused after relaunch without enabling Git diff.

## Layout

```
Sources/MarkdownPrism/
  App/         MarkdownPrismApp, AppDelegate, menu commands
  Views/       ContentView, EditorView, PreviewView, FindBarView, DiffBarView,
               LineNumberGutter, SettingsView
  Models/      MarkdownFileDocument, MarkdownDocument (decoding), AppSettings,
               TextFileFormat,
               FileWatcher, MarkdownHighlighter, ZoomState, LineIndex, ScrollSync,
               DefaultAppHelper,
               GitRepository, FolderAccess, DocumentOpener, MarkdownLink,
               DiffSession, DiffBaseline, DiffStats
  Resources/   preview.html, preview-quicklook.html, js/, css/, vendor/
Sources/QuickLookExtension/
Tests/MarkdownPrismTests/
```

## Implemented

- GFM rendering: tables, task lists, strikethrough, autolinks, emoji, footnotes,
  alerts, and front matter shown as a YAML block
- Math is recognised while parsing, not afterwards in the rendered page, where
  Markdown has already eaten `\\`, `*` and `_`. A single `$` has to hug its
  content and may not close in front of a digit, so prices stay prices
- Heading anchors match GitHub's (`Links & Images` is `#links--images`). A
  `data-anchor` copy covers the ids DOMPurify drops for clobbering `document`
- Clicking a rendered task checkbox edits the `[ ]`/`[x]` on its source line.
  The edit goes through the editor's text view so it can be undone; with the
  editor hidden the document is changed directly. Quick Look, which has no
  message handler to tell, keeps its checkboxes inert, and a removed item in
  a comparison has no source line to edit
- Syntax highlighting (highlight.js), LaTeX (KaTeX), Mermaid diagrams
- Document-based: multiple windows and native tabs, each with its own document
- Launching with nothing open shows the welcome sample; File > New is empty
- Split-pane editor with debounced live preview and markdown syntax highlighting
- Two-way scroll sync between editor and preview
- Line number gutter
- Find and replace, with regex, across both panes
- Quick Look extension
- File watching that reverts the document when the file changes underneath it,
  prompting first if there are unsaved edits
- Saves preserve the encoding the file was read in
- Settings for theme (system/light/dark) and editor and preview fonts
- Zoom, full-width toggle, internal heading links, "set as default app"
- Rich diff against Git: the preview renders changes in place — tinted blocks
  for whole additions and removals, inline `ins`/`del` for edited wording —
  against the last commit, the index, or between the two
- Stepping between changes (⌥⌘↓ / ⌥⌘↑) and an overview ruler down the right of
  the preview, so a long document shows where its edits are

## Open items

| Area | Item |
|------|------|
| UI | No localization — the app is English-only while the site ships a Korean page. |
| Testing | UI behaviour (menus, window lifecycle, drag and drop) is still only checked by hand; the renderer and the model layer are covered. The title-bar double-click fix was verified with synthetic mouse events against the title text, the empty title-bar area, the top strip and a toolbar button, but that harness is not in the repository. |

## Not pursued

Running as a `git difftool` was tried and set down (#10, closed). Reading the
two versions git extracts, and telling which is older, works; showing them in
exactly one window does not, which turns on how `DocumentGroup` treats a launch
that opens no document rather than on anything to do with diffing. The issue
records what was measured about handing files to a sandboxed app that way, and
the `difftool-experiment` branch holds the attempt as reference.

## Release

- Version lives once, as `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in
  `project.yml`. Both `Info.plist` files are generated from it by xcodegen — do
  not edit them by hand.
- `scripts/build-dmg.sh` builds and signs the Release app and packages
  `build/MarkdownPrism-<version>.dmg`. Set `NOTARY_PROFILE` to a notarytool
  keychain profile to notarize and staple; without it the DMG is signed but
  Gatekeeper rejects it on other Macs. Two submissions run: the app is
  notarized and stapled before packaging so the ticket ships inside the
  bundle, then the DMG is signed, notarized and stapled as well. The disk
  image is signed because Gatekeeper assesses what the reader downloaded, not
  only the app inside it — `hdiutil` leaves it unsigned, and `spctl -t open`
  then answers "no usable signature" however well notarized the app is. The
  script makes that assessment itself and fails rather than let an unusable
  image reach a release.
- `scripts/validate-dmg.sh <dmg>` checks the app bundle name inside the DMG.
- `scripts/update-cask.sh <dmg>` regenerates the Homebrew cask, reading the
  version from `project.yml` and the app name from the DMG.
- CI (`.github/workflows/ci.yml`) runs `swift build`, `swift test`, and an
  xcodegen + xcodebuild Release build on every push and pull request.

## Site

`docs/` is the site at [prism.hulryung.com](https://prism.hulryung.com), served
by Cloudflare Workers as static assets. `wrangler.jsonc` holds the settings:
there is no Worker script, and the domain is a Workers custom domain, so its
DNS record and certificate are managed by Cloudflare.

**Pushing does not deploy it.** A change under `docs/` reaches the site only
when someone signed in to the personal Cloudflare account runs:

```
npx wrangler deploy
```

Check the hero line on the live page before calling a release done.

Files in `docs/` are published unless `docs/.assetsignore` lists them.
`docs/_redirects` serves `index.html` at `/`, which `html_handling: none` would
otherwise leave as a 404; that setting keeps `/ko.html` from redirecting to
`/ko`, which the canonical links and sitemap don't use.

The page images are WebP copies of the PNGs, which the README still uses. `docs/_headers` lets browsers
keep them for a year, so after changing one, raise its `?v=` number in both
`index.html` and `ko.html`.

The previous address, `prism.huconn.com`, is a 404 rather than a
redirect — the project behind it was deleted, so old links and the search index
did not carry over.
