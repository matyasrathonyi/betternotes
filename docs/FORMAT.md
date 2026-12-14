# Nib file format

This is the human-readable spec of a Nib notebook on disk. The code that reads and writes it is `NibKit/Sources/NibFormat` (types) and `NibKit/Sources/NibStore` (file IO). When the two disagree, fix one of them; this file is meant to stay in sync.

Everything is plain files: a notebook is a folder you can open in Files or Finder, and every file except the ink payload is JSON. Page ink is Nib's own binary ink file (`.nibink`, section 15) since format version 3; before that it was Apple's PencilKit binary (`.pkdrawing`). Whiteboard tiles (section 10) and study card handwriting (section 13) are the same file. An open stroke spec (`nib.ink`, section 7) is the export path that does not need Apple frameworks.

## 1. Package layout

A notebook is a directory package named `<Title>.nibnote`, declared as the exported type `com.matyasrathonyi.nib.notebook` conforming to `com.apple.package`.

```
Biology.nibnote/
  manifest.json                            notebook metadata and ordered page list
  manifest.prev.json                       previous manifest, copied before each manifest write
  ink/<pageID>.nibink                      Nib's ink file of one page (section 15)
  ink/<pageID>.conflict-<8hex>.nibink      our version of a page someone else changed at the same time
  objects/<pageID>.json                    layers and objects of one page (absent = ink only)
  assets/<sha256>.<ext>                    imported PDFs and images, content-addressed, never modified
  thumbs/<pageID>.png                      cache, regenerable, safe to delete
  removed/<pageID>.nibink                  ink of pages deleted inside the notebook (not recovered)
```

Coordinates are points (1/72 inch), page-local, origin top-left, y down.

Rules:
- Every file is written atomically. Nothing ever writes a zero-byte file.
- Write order of a save: ink files first, then object files, then `manifest.json` last. Before `manifest.json` is replaced, the old one is copied to `manifest.prev.json`.
- The manifest is written only on page operations (add, remove, reorder), the first ink of a page, and metadata edits. Stroke edits never touch it.
- Any `.nibink` file in `ink/` that the manifest does not list is a page. Readers bring it back when they open the notebook: a plain `<id>.nibink` is appended at the end with `origin: "recovered"`, a `<id>.conflict-<8hex>.nibink` is placed right after page `<id>` with `origin: "conflict"`. This one rule covers crashes between the ink write and the manifest write, lost manifest conflicts, and conflict pages.
- Notebooks written before version 3 (no converter: there were no users yet). A `.pkdrawing` file anywhere in the package (`ink/`, `removed/`, a `.conflict-<8hex>.pkdrawing`) is never read, never recovered as a page, and never written, moved or deleted. A manifest page entry whose `ink` names `<path>.pkdrawing` is read as `ink` `<path>.nibink` with `inked: false` and no `inkContentVersion` or `inkSHA256` (those described the old file): the page is blank and writable unless that `.nibink` exists (another device wrote it: it is read) or is an iCloud placeholder (downloading, read-only). Its first ink creates the `.nibink`; the old file stays beside it. Its ink no longer shows.
- The same rule applies to `objects/`: an `objects/<id>.json` that no page lists (no page has that `id` or that `objects` path) is a page with `inked: false` and `objects` set to that file, appended with `origin: "recovered"`, or placed after page `<orig>` with `origin: "conflict"` when `<id>` is `<orig>.conflict-<8hex>`. An objects file whose page's ink is in `removed/` (a removal that was interrupted) is not brought back. This covers a page that only has text boxes or images and was added in the same save as the crash, and objects-only conflict copies.
- A page the manifest marks `inked: true` whose ink file is missing from `ink/` but present in `removed/` was being deleted when the writer stopped; readers finish the removal.
- Files inside a package are never renamed to mark them bad. A page that fails to decode may be from a newer OS and decode fine elsewhere, and a rename would sync. Readers keep a private copy and treat the page as read-only.
- Nothing in the format depends on PencilKit stroke ids (they do not exist before iOS 27).
- In iCloud Drive a file may be a placeholder named `.<name>.icloud` until it downloads. Readers treat it as the file `<name>` that is not available yet, never as missing or empty.

## 2. `manifest.json` (format `nib.notebook`, version 3)

```json
{
  "format": "nib.notebook",
  "formatVersion": 3,
  "minReaderFormatVersion": 3,
  "id": "6F1C2D9E-0000-4000-8000-000000000000",
  "title": "Biology",
  "createdAt": "2026-11-06T21:00:00Z",
  "modifiedAt": "2026-11-06T21:30:00Z",
  "createdBy": { "app": "Nib", "appVersion": "0.1.0", "os": "iPadOS 26.1" },
  "cover": { "kind": "color", "rgba": "#2E5E4EFF" },
  "defaults": {
    "pageSize": { "w": 612, "h": 792 },
    "paper": { "kind": "template", "template": "lined", "spacing": 24, "rgba": "#FFFFFFFF", "lineRGBA": "#C9D3E0FF", "margin": 72 }
  },
  "pages": [
    {
      "id": "A1B2C3D4-0000-4000-8000-000000000001",
      "size": { "w": 612, "h": 792 },
      "paper": { "kind": "template", "template": "grid", "spacing": 20, "rgba": "#FFFFFFFF", "lineRGBA": "#D9D9D9FF" },
      "ink": "ink/A1B2C3D4-0000-4000-8000-000000000001.nibink",
      "inked": true,
      "inkContentVersion": 1,
      "objects": "objects/A1B2C3D4-0000-4000-8000-000000000001.json"
    },
    {
      "id": "C3D4E5F6-0000-4000-8000-000000000002",
      "size": { "w": 595.28, "h": 841.89 },
      "paper": { "kind": "pdf", "asset": "assets/9f86d0....pdf", "pageIndex": 3, "box": "crop" },
      "ink": "ink/C3D4E5F6-0000-4000-8000-000000000002.nibink",
      "inked": false
    }
  ]
}
```

Top-level fields:

| Field | Type | Notes |
|---|---|---|
| `format` | string | always `nib.notebook` |
| `formatVersion` | int | version of the writer |
| `minReaderFormatVersion` | int | oldest reader that may write the file back |
| `id` | UUID string | notebook identity across renames and moves |
| `title` | string | display title; the package name is the sanitized title but may differ after a rename |
| `createdAt`, `modifiedAt` | ISO 8601 UTC | `modifiedAt` changes on metadata saves only |
| `createdBy` | `{app, appVersion?, os?}` | informational |
| `cover` | `{kind: "color", rgba}`, `{kind: "image", asset}` or (version 2) `{kind: "pdf", asset, pageIndex}` | optional. From version 1 it mirrors page 1 when page 1 is a cover page (section 3, "Cover page") and is absent otherwise |
| `defaults` | `{pageSize, paper}` | used for new pages |
| `pages` | array | ordered |
| `outline` | array of outline items | optional, omitted when empty; see "Outline" below |

Page fields:

| Field | Type | Notes |
|---|---|---|
| `id` | string | stable. New ids are uppercase UUIDs; recovered pages use the stem of their ink file name, so every device derives the same id for the same file |
| `size` | `{w, h}` points | Letter is 612 x 792, A4 is 595.28 x 841.89 |
| `paper` | object | section 3 |
| `ink` | path | `ink/<id>.nibink`; present even before the file exists. A `.pkdrawing` path (before version 3) reads as the `.nibink` path with `inked: false` (section 1) |
| `inked` | bool | `true` once the ink file has been written. `false` and no file: blank, writable. `true` and the file missing or a placeholder: still downloading, read-only. Absent means `false` |
| `inkContentVersion` | int | the ink file's `minReaderVersion` at the last save (section 15; 1). A page above the reader's version is read-only. Before version 3 it was `PKDrawing.requiredContentVersion`, dropped on read with the `.pkdrawing` path |
| `objects` | path | `objects/<id>.json`, written only when that file exists |
| `origin` | `"recovered"` or `"conflict"` | optional badge |
| `bookmarked` | bool | optional, written only when `true`. The user bookmarked the page; Nib lists it in the sidebar Bookmarks tab and in the library's Favorites |
| `rotation` | int | optional, written only when not 0. Quarter turns clockwise (1, 2 or 3) applied to the paper only: a reader draws the paper (template or PDF page) for the unrotated size (`h` by `w` for 1 and 3) and turns it into `size`. `size`, ink and objects are already stored in the rotated page's coordinates (Rotate Page turns them once), so only the paper needs this field. A reader that ignores it shows the paper unturned under correctly placed ink; nothing is lost |
| `label` | string | optional (version 2), written only when not empty. The page's label, like a PDF page label (`iv`, `A-3`): Nib shows it in place of the page's number in the Pages tab and before the number in the page indicator (`iv (4 of 10)`), and edits it with Page Label... in the page menus. One line, at most 64 characters (readers trim and cut longer ones). Concurrent edits merge like `bookmarked`: a label this writer set or cleared wins. A reader that ignores it shows the number; nothing else depends on it |
| `inkSHA256` | string | optional. Lowercase hex SHA-256 of the ink file as of this manifest write (written by Nib). The manifest is written after the ink, at the latest 30 s after new ink and on close, so the value can lag behind the file when the app stopped in between. A reader that finds a different hash keeps using the file (it is not damage) and may flag the page; a reader that ignores the field loses nothing |

### Outline

The notebook's custom table of contents, shown in the sidebar Outline tab.

```json
"outline": [
  { "id": "0B7E...", "title": "Cells", "pageId": "A1B2C3D4-0000-4000-8000-000000000001",
    "children": [ { "id": "5C21...", "title": "Membrane", "pageId": "C3D4E5F6-0000-4000-8000-000000000002" } ] }
]
```

| Field | Type | Notes |
|---|---|---|
| `id` | string | stable item id; new ids are uppercase UUIDs |
| `title` | string | display title |
| `pageId` | string | the page the item leads to; several items may lead to the same page |
| `children` | array | nested items, omitted when empty. Nib builds at most 3 levels (item, child, grandchild) and keeps deeper trees from other writers unchanged |

An item whose `pageId` is not in `pages` (the page was deleted, possibly by another device or an older reader) is dropped: readers ignore it, and its children take its place in the parent's list, so items that still lead somewhere survive. Writers save the pruned outline the next time they write the manifest.

Concurrent edits (section 6, step 3): the outline is merged as a whole. If this writer edited the outline since it read the manifest, its outline wins; otherwise the other writer's does. The result is then pruned against the merged page list. A `bookmarked` flag this writer set or cleared is applied on top of the other writer's page entry; flags it did not touch come from the other writer.

Colors are hex strings `#RRGGBBAA`. A reader that meets a color it cannot parse keeps the string unchanged.

### Versioning and unknown fields

- Every object in every Nib JSON file keeps fields the reader does not know and writes them back unchanged. Enum-like string values the reader does not know (`paper.kind`, `template`, `origin`, `cover.kind`, link kinds) are kept too.
- Additive changes bump `formatVersion` only; old readers keep and rewrite the new fields.
- Changes old readers would corrupt bump `minReaderFormatVersion`. A reader whose version is below `minReaderFormatVersion` opens the notebook read-only. A `format` other than `nib.notebook` is also read-only.
- If `manifest.json` cannot be decoded, readers try `manifest.prev.json`, then rebuild a page list from `ink/`. Either way the notebook opens read-only until the user confirms.
- Optional fields are omitted when absent, never written as `null`. Readers accept `null` as absent.

Version history: 3 (2026-11-15): page ink is Nib's own ink file, `ink/<id>.nibink` (section 15), and `minReaderFormatVersion` is 3: a version 2 reader would show `.nibink` pages as damaged and write PencilKit data under the `.nibink` name on blank pages, so it opens the notebook read-only. A version 3 reader treats every manifest it reads as version 3 (in memory and when writing it back); `.pkdrawing` entries are read as section 1 says. 0, initial format. 1 (2026-11-09): the cover is a page, paper kind `cover` (section 3, "Cover page"); additive, `minReaderFormatVersion` stays 0. 2 (2026-11-13): page `label` and PDF covers (cover kind `pdf`); additive, `minReaderFormatVersion` stays 0: an older reader keeps `label` as an unknown field, and keeps a `pdf` cover unchanged as a cover kind it does not know (no cover page is added, `manifest.cover` is not rewritten; it draws the cover page's paper with the asset as an image it cannot decode, so plain). Writers raise `formatVersion` to 2 when they write a label or a PDF cover. `outline` and page `bookmarked` were added to version 0 before any release, without a version bump: they are optional, and version 0 readers keep and rewrite them as unknown fields. The only effect of an older reader is that it may delete a page an outline item leads to, which the pruning rule above covers.

### Imported notebooks (`import`)

A notebook written by an importer carries a top-level `import` object, keyed by source. It is an ordinary unknown field to readers that do not know it (kept and written back). An import keyed `goodnotes`:

```json
"import": {
  "goodnotes": {
    "documentId": "6E769C79-C8B7-556E-...",
    "sha256": "<lowercase hex SHA-256 of the source file>",
    "importedAt": "2026-11-13T14:00:00Z",
    "importerVersion": 1,
    "goodnotesSchema": 35
  }
}
```

- `documentId`: the source notebook's id. With `sha256` it lets a later import of the same library skip an unchanged notebook and add a changed one as a new copy, never overwriting.
- `goodnotesSchema`: an opaque import-origin key: an integer the importer reads from the source file and keeps as is; absent when the source has none. Readers may ignore it.
- `importerVersion`: bumped when the mapping changes what an import writes (2: objects, outline, rotation; 3: page labels, PDF covers, links; 8: whiteboards; 9: math items; 10: typed text documents).

A typed text document in such an import becomes a text document (section 11) with the same `import.goodnotes` object. Each block keeps the source block's attributes as read in `extra.goodnotes` (`type`, `id`, and where set `indent`, `listStyleType`, `listStart`, `marginLeft`, `colSizes`). The document's own attributes, if any, are kept in `text/document.json`'s `extra.goodnotes`. A table block's `extra.goodnotes.rows` holds each row's attributes and `extra.goodnotes.cells`, row by row, each cell's attributes (`type` `th` or `td`, `id`), its `paragraphs`' attributes, and its `runs` (formatting a table cell cannot show yet, offsets into the cell's text). A text format Nib does not know is kept in its run's `extra.goodnotes`.

Imported values Nib cannot hold yet stay next to what they belong to, under `goodnotes` keys in the `extra` bags readers already keep, so a later importer or format version can use them. These are opaque import-origin keys: the importer writes them to keep values from the source notebook, and readers may ignore them (they are kept and written back like any unknown field):
- page `extra.goodnotes`: `labels` (array of strings, only when the source held more than one label for the page; the page's `label` holds them joined with ", "), `templateType` (number, when not 0), `rotation` (number, a raw rotation value the importer could not read as quarter turns).
- outline item `extra.goodnotes`: `rect` (`[x, y, w, h]` points, the entry's target area on its page), `outlineType` (number).
- paragraph run `extra.goodnotes`: `spacingAfter`, `spacingBefore` (points).
- text run `extra.goodnotesFontWidth` (number, a font width value kept as read; Nib has no equivalent); shape stroke `extra.goodnotesDash` (`[dash, gap]` points); connector `extra.goodnotesMiddlePoints` (`[[x, y], ...]` points, a curved connector's own route). Earlier importers wrote the last two; current imports store them as `dashLengths` and connector middle points (section 4).

Additive: no format version change.

## 3. Paper

Stored flat: `kind` plus the fields that kind uses. Unknown kinds are kept and drawn blank.

| `kind` | Fields |
|---|---|
| `blank` | `rgba` |
| `template` | `template` (`blank`, `lined`, `grid`, `dotted`, `cornell`, `legal`, `singleColumn`, `singleColumnMix`, `threeColumn`, `twoColumn`, `accounting`, `todos`, `weeklyPlanner`, `monthlyPlanner`, `music`, `guitarScore`, `guitarTab`, `engineering`, `isometric`, `twoColumnLeft`, `twoColumnRight`, `math`, `flashcard`, `weeklyPlannerB`, `monthlyPlannerB`, `enclosed1` to `enclosed6`), `spacing` (points), `rgba` (paper), `lineRGBA`, `margin` (points, optional), `accentRGBA` (optional) |
| `pdf` | `asset` (`assets/<sha256>.pdf`), `pageIndex` (zero-based), `box` (`crop` or `media`) |
| `image` | `asset` (`assets/<sha256>.<ext>`) |
| `cover` | `rgba`, `design`, `variant` (a colour cover), `asset` (an image cover), or `asset` and `pageIndex` (version 2: a PDF cover, the zero-based page of a PDF asset); see "Cover page" below |

Templates (all geometry in page points, origin top left; `s` is `spacing`, the header band is `3s` tall):

| `template` | Drawn |
|---|---|
| `lined` | rules every `s` from `3s` down; a vertical line at `margin` when set |
| `grid`, `dotted` | lines or dots every `s`, centred so both edges get the same leftover |
| `cornell` | header line at `3s`, cue column line at `margin` (default 30% of the width), summary line at 80% of the height, rules between |
| `legal` | rules as `lined`, plus a vertical line at `margin` (default 14% of the width) in `accentRGBA` (default `#E59A9AFF`) |
| `singleColumn` | header line at `3s`, rules inset by `margin` (default 7% of the width) on both sides |
| `singleColumnMix` | as `singleColumn`, but the lower 45% below the header is a squared grid of `s` |
| `threeColumn` | as `singleColumn`, plus two column lines splitting the inset width in thirds |
| `twoColumn` | as `singleColumn`, plus one column line in the middle of the inset width |
| `accounting` | as `singleColumn`, plus column lines at 15%, 70% and 85% of the inset width |
| `todos` | header line at `3s`, then rows every `1.5s` inset as `singleColumn`; each row has a checkbox `0.6s` square at the left inset and its rule starts `s` after the box |
| `weeklyPlanner` | header line at `3s`; below it two columns by four rows of boxes (seven days and a notes box, left to right, top to bottom); each box has rules every `s` from `s` below its top |
| `monthlyPlanner` | header line at `3s`, a weekday strip `s` tall, then a 7 x 5 grid of boxes filling the rest; side inset 5% of the width |
| `music` | staves of five lines `s` apart (default `s` 7), the first staff at `6s`, staves `6s` apart (top line to top line `10s`), inset as `singleColumn`, with a bar line at both ends |
| `guitarTab` | as `music` with six lines per staff and staves `5s` apart |
| `guitarScore` | pairs of a five-line staff and, `3s` below it, a six-line tablature; pairs `6s` apart |
| `engineering` | as `grid`, with every fifth line (counted from the first) drawn as a structure line |
| `isometric` | dots on a triangular lattice: rows `s * sqrt(3) / 2` apart, every other row shifted by `s / 2` |
| `twoColumnLeft`, `twoColumnRight` | as `twoColumn`, but the column line sits at 30% (Left) or 70% (Right) of the inset width |
| `math` | header line at `3s`; below it a squared grid of `s` inset as `singleColumn` (whole cells only), with a structure line `2s` from the left inset for problem numbers |
| `flashcard` | two framed cards (structure boxes) inset as `singleColumn`, from `2s` below the top to `2s` above the bottom, `s` apart; the lower card has a line `2s` below its top and rules every `s` under it |
| `weeklyPlannerB` | header line at `3s`, seven equal day rows down to `1.5s` above the bottom, a label column line at 18% of the inset width, rules every `s` right of it in each row |
| `monthlyPlannerB` | header line at `3s`, 31 equal day rows down to `1.5s` above the bottom (a rule under each), column lines at 10% and 20% of the inset width |
| `enclosed1` to `enclosed6` | a frame inset by `margin` (default 6% of the width) on every side. `enclosed1`: nothing more. The others add a title line `2s` below the frame top and, below it: `enclosed2` rules every `s`; `enclosed3` a squared grid of `s`; `enclosed4` dots every `s`; `enclosed5` a cue column line at 28% of the frame width with rules right of it; `enclosed6` a middle column line with rules in both halves |

`margin` of `twoColumn`, `twoColumnLeft`, `twoColumnRight`, `math`, `flashcard`, `weeklyPlannerB`, `monthlyPlannerB`, `accounting`, `todos`, `music`, `guitarTab` and `guitarScore` is the side inset (default 7% of the width).

Readers that do not know a template draw its paper colour only (blank) and keep every field. `margin` and `accentRGBA` are optional; their defaults are part of the format.

Added to version 0 without a version bump (additive, unreleased): `legal`, `singleColumn`, `singleColumnMix`, `threeColumn`, `accentRGBA`, and the cover fields below; later: `twoColumn`, `accounting`, `todos`, `weeklyPlanner`, `monthlyPlanner`, `music`, `guitarScore`, `guitarTab`, `engineering`, `isometric`. Then: `twoColumnLeft`, `twoColumnRight`, `math`, `flashcard`, `weeklyPlannerB`, `monthlyPlannerB`, `enclosed1` to `enclosed6`, the cover designs of the Patterns, Brown and Black and White groups, and the `nib.template` file (below).

### Template files (`.nibtemplate`)

A custom template shared from a gallery (`Edit`, select one, `Share`) is one JSON file, UTI `com.matyasrathonyi.nib.template`, extension `nibtemplate`: `{format: "nib.template", version: 1, name, group, groupID, kind: "image" | "pdf", ext, pageSize, data}`. `data` is the image or PDF bytes, base64; `ext` is its file extension (`png`, `jpg`, `jpeg`, `heic`, `heif`, `gif`, `tiff`, `tif`, `webp`, or `pdf` exactly when `kind` is `pdf`); `pageSize` (`{w, h}` points) is the first PDF page's size, for PDFs; `group` and `groupID` name the gallery row it came from (optional). Readers refuse other formats, newer versions, other file types and `data` over 64 MB. A received template goes to the built-in row with that `groupID`, else the user's group named `group`, else a new group of that name (`Imported Templates` when it names none). Template files never go into a notebook: a page made from one stores the image or PDF as an ordinary asset.

### Cover

### Cover page

From format version 1 the notebook's cover is a real page, page 1: it is numbered, counted in the page pill, Go to Page and search, exported and printed, takes ink and objects, and can be bookmarked, moved, rotated, duplicated or deleted like any page. Its paper is `{kind: "cover"}` with the cover's own fields: `rgba`, `design`, `variant` for a colour cover (designed or flat), `asset` for an image cover. Readers draw it as the cover: the design over `rgba`, `rgba` alone, or the image filling the page. Version 0 readers keep the page and its fields and draw it blank (unknown kind).

- `manifest.cover` stays and mirrors page 1: when page 1's paper is `cover`, `cover` is that look; when page 1 is any other page (the cover page was deleted, moved away or got a paper template), `cover` is absent. Writers keep the two in step on every manifest write. A `cover` this reader cannot draw as a page (an unknown `kind`, an image cover without `asset`) is kept unchanged and has no page.
- Migration. A notebook (`kind` absent or `notebook`) with a `cover` that makes a page and whose page 1 is not a cover page gets a cover page inserted in front of page 1 when it is opened, and is then written as version 1. The page's id is `<notebook id>-cover` (only ASCII letters, digits and `-` of the notebook id; `cover` when none are left), so devices that migrate the same notebook make the same page and their manifests merge as one. It is not added when a page with that id already exists anywhere in the notebook (a cover page moved away). Its size is the first page's unturned size, its rotation 0, `inked` false. No other page, file or field changes: outline items, bookmarks, links and audio page marks name page ids and keep pointing at the same content pages; only page numbers move up by one. Readers that only look (the library summary, the search index) apply the same migration in memory without writing.
- Notebooks without a cover (none chosen, imported PDFs) and other document kinds have no cover page.
- A new notebook created with a cover starts with the cover page and one paper page.

`{kind: "color", rgba}` is a flat cover. A built-in design adds `design` (the Route covers: `junction`, `bundle`, `jog`, `transfer`, `bow`, `highway`, `spread`, `bend`, `crossing`, `overpass`, `stagger`, `switch`) and `variant` (the colourway's id: `metro`, `tangerine`, `harbor`, `jade`, `ruby`, `graphite`, `midnight`, `lemon`, `slate`, `coral`). Files written before then carry the earlier design ids (`bright`, `journey`, `simple`, `solid`, `plain`, `stats`, `fluid`, `ripple`, `liquid`, `worms`, `checkbox`, `dots`, `sticks`, `waves`, `zigzag`, `blossom`, `fruitful`, `luck`, `wealth`, `brushes`, `circle-and-dots`, `flowers`, `geometric`, `seeds`, `soft`, `koi`, `lotus`, `line-waves`, `letters`, `lines`, `line-waves-black`, `www`) and their variant ids; they are kept as written, and Nib draws each as a fixed Route design in the colourway nearest the stored `rgba` (`NibRender/CoverCatalog+Legacy.swift`). An unknown design id draws the default cover (`junction`, `metro`); `rgba` is still written as the variant's main colour, so a reader that does not know the design or variant draws a flat cover of the right colour. Designs are drawn in code (Nib: `NibRender/CoverCatalog.swift`); no cover image is stored for them. `{kind: "image", asset}` is an image cover. `{kind: "pdf", asset, pageIndex}` (manifest version 2) is a PDF cover: page `pageIndex` (zero-based, 0 when absent) of the PDF asset, drawn filling the cover page like `pdf` paper (crop box). On the cover page's paper it is `{kind: "cover", asset, pageIndex}`: `pageIndex` is always written for a PDF cover and marks the asset as a PDF (a cover paper with an `asset` ending in `.pdf` and no `pageIndex`, from another writer, is read as page 0). The notebook import makes PDF covers.

## 4. `objects/<pageID>.json` (format `nib.page.objects`, version 3)

Text boxes, images and shapes live in their own object layer, one file per page that has objects. Object edits never touch the manifest.

```json
{
  "format": "nib.page.objects",
  "formatVersion": 0,
  "minReaderFormatVersion": 0,
  "pageId": "A1B2C3D4-0000-4000-8000-000000000001",
  "layers": [
    {
      "id": "default",
      "visible": true,
      "locked": false,
      "opacity": 1,
      "items": [
        { "id": "ink-default", "type": "ink", "z": "a0",
          "src": "ink/A1B2C3D4-0000-4000-8000-000000000001.nibink", "role": "main" },
        { "id": "7D0B6C1E-1111-4111-8111-000000000001", "type": "image", "z": "Zz",
          "frame": { "x": 72, "y": 96, "w": 240, "h": 180 }, "rotation": 0, "opacity": 1, "locked": false,
          "createdAt": "2026-11-06T21:10:00Z", "modifiedAt": "2026-11-06T21:12:00Z",
          "asset": "assets/9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08.jpg",
          "pixelSize": { "w": 4032, "h": 3024 }, "crop": { "x": 0.1, "y": 0.05, "w": 0.8, "h": 0.9 },
          "flipX": false, "flipY": false, "alt": "Whiteboard photo from the lecture" },
        { "id": "3C2E9A40-2222-4222-8222-000000000002", "type": "text", "z": "a1",
          "frame": { "x": 72, "y": 320, "w": 300, "h": 64 }, "rotation": 0, "opacity": 1, "locked": false,
          "createdAt": "2026-11-06T21:15:00Z", "modifiedAt": "2026-11-06T21:16:30Z",
          "text": "Exam on Friday\nRead chapter 4",
          "style": { "font": "system", "size": 17, "rgba": "#1C1C1EFF", "align": "left", "lineSpacing": "auto",
                     "autoHeight": true, "padding": 6, "cornerRadius": 0, "shadow": false },
          "runs": [
            { "start": 0, "length": 4, "bold": true },
            { "start": 8, "length": 6, "highlight": "#FFE066FF" },
            { "start": 15, "length": 14, "link": { "kind": "page", "pageId": "C3D4E5F6-0000-4000-8000-000000000002" } }
          ],
          "paragraphs": [ { "start": 15, "length": 14, "list": "check", "checked": false, "indent": 0 } ] }
      ]
    }
  ]
}
```

Here the image (`z = "Zz"`, below `"a0"`) renders under the ink and the text box (`"a1"`) over it.

### Layers

- `layers` is ordered back to front. v0 writes exactly one layer, id `default`.
- Each layer has exactly one `ink` item. The default layer's ink `src` equals the manifest page's `ink`. Additional layers (later) use `ink/<pageID>/<layerID>.nibink`.
- Layer fields: `id`, `name` (optional), `visible`, `locked` (reserved), `opacity`, `items`.
- Ink item `role`: `main`; `highlight` is reserved for highlighter strokes kept under the writing. v0 writes only `main`.

### Z-order

- `z` is a fractional index key: base-62 digits (`0-9A-Za-z`), compared as plain bytes. It is the scheme of the CC0 `fractional-indexing` package used by tldraw and Excalidraw: an integer part whose head letter gives its length (`a0` is the first key, `Zz` sorts just below it), then an optional fraction with no trailing `0`.
- Items sort by `(z, id)`. Inserting between two items makes a new key and rewrites nothing else, so two devices reordering different objects rarely conflict.
- Objects whose `z` sorts below the layer's ink item render under the ink; above it, over the ink.

### Common object fields

| Field | Type | Notes |
|---|---|---|
| `id` | UUID string | stable forever; links and selection refer to it |
| `type` | string | `text`, `image`, `shape` (version 1), `tape` (version 2), `link` (version 3, see below). A sticky note is a `text` item with a `sticky` member (version 2), not a type of its own |
| `z` | string | fractional index key |
| `frame` | `{x, y, w, h}` page points | unrotated box, origin top-left |
| `rotation` | radians | about the frame center |
| `opacity` | 0...1 | |
| `locked` | bool | version 2 (was reserved): Lock Shape / Textbox / Image / Sticky Note. A locked object cannot be moved, resized, rotated, cut or deleted; it is not picked up by the lasso, a tap shows it with an outline only, and ink can be written over it. Copy, Duplicate and restyling still work; the copy is not locked |
| `groupId` | string | reserved: grouping |
| `createdAt`, `modifiedAt` | ISO 8601 | |
| `audio` | `{recordingId, t}` | reserved: anchor into an audio recording |
| `meta` | object | free bag for extensions, preserved |
| `meta.comment` | string | version 2 addition: Add Comment, a local note on the object written by the person using the device. Absent or empty means no comment. It lives in `meta`, so a reader that does not know it keeps it and writes it back unchanged; nothing else changes and the file's versions stay as they are |
| `meta.commentResolved` | bool | version 2 addition: the comment was resolved. Its mark on the page hides unless Show Resolved Comments is on; the comment is kept. Absent means false; written only together with `meta.comment` and removed with it. Same rules as `meta.comment` (no version change) |

Items of an unknown `type` are kept as they are, not drawn, not selectable, and survive saves.

### `text`

- `text`: the full plain string. Search, export and old readers work from this alone.
- `runs`: sorted, non-overlapping character runs. `start` and `length` are UTF-16 code units (the same as `NSRange`). Optional keys: `bold`, `italic`, `underline`, `strike`, `rgba`, `size`, `font`, `highlight` (rgba), `link`.
- `link`: `{kind: "page", pageId}`, `{kind: "notebook", notebookId, pageId?}`, `{kind: "url", url}`, `{kind: "audio", recordingId, t}`.
- `paragraphs`: runs covering whole paragraphs: `align` (`left`, `center`, `right`, `justified`), `list` (`bullet`, `number`, `check`), `checked`, `indent`, `lineSpacing`.
- `style`: box defaults and look: `font`, `size`, `rgba`, `align`, `lineSpacing` (`"auto"` or a number), `autoHeight`, `background` (rgba, optional), `border` (`{rgba, width}`, optional), `padding`, `cornerRadius`, `shadow`.
- `paragraphs[].preset` (version 2): the paragraph style picked from the list (`title`, `heading`, `subheading`, `body`, `caption`, `overline`, `heading1` to `heading4`). Informational: the look is in the runs (size, bold), so a reader that ignores it draws the same text.
- Lists (version 2): a paragraph whose `list` is `bullet`, `number` or `check` keeps its visible marker at the start of its text: `• ` for bullets, `1. ` (its number, a full stop and a space) for numbers, `☐ ` or `☑ ` for checks, after one tab per `indent` level. So a plain reader, search and export show the list as written. A Nib reader recognises the marker only when `list` says the paragraph is a list item; it renumbers numbered paragraphs after an edit. Typing `- `, `* ` or `1. ` / `1) ` at the start of a paragraph starts a list.
- `fullPage` (version 2, bool, optional): the page's Full-Page Typing text (Start Typing). One per page at most; its frame spans the page between the margins and its height follows the text. Older readers draw it as a plain text box.
- `sticky` (version 2, object, optional): the text item is a sticky note. Fields: `collapsed` (bool, default false). The note's colour is `style.background` (the nine pastels and white of the Sticky Note tool), its text the item's text and runs. A collapsed note draws as a small note icon at its frame's top-left corner (24 x 24 page points) instead of the whole note; its frame keeps the expanded size. Older readers draw a sticky note as a text box with a coloured background.
- `font` (in `style` and in runs): `modern` (system sans), `classic` (serif), `technical` (monospaced), `system` (same as `modern`), or the family name of an installed font (for example `Avenir Next`). A reader that does not have that family draws the text in the default face (Modern in Nib). Nothing else changes, so this needs no version bump.

### `tape` (version 2)

A tape strip: an opaque band that hides what is under it until it is tapped. Nib writes it since version 2; a later build gives it its own item, so the lasso selects, moves, resizes, recolours and deletes it like any object. The JSON is unchanged from what earlier builds wrote, so no file changes and no version bump: an earlier build reads it as before.

```json
{ "id": "...", "type": "tape", "z": "a1",
  "frame": { "x": 60, "y": 400, "w": 320, "h": 20 }, "rotation": 0, "opacity": 1, "locked": false,
  "createdAt": "2026-11-06T21:20:00Z", "modifiedAt": "2026-11-06T21:20:00Z",
  "points": [[0, 0.5], [1, 0.5]], "width": 20, "rgba": "#FF5E67FF" }
```

- The common fields of every object; `frame` is the strip's bounds (its centre line grown by half the width).
- `points`: the centre line, two or more `[x, y]` normalised to `frame` (as for shapes). `width`: the strip's width in page points. `rgba`: its colour (Nib writes it opaque). The ends are square.
- `rotation` stays 0: a writer that turns a strip (lasso rotate, Rotate Page) maps its points instead, and scales `width` with a uniform resize.
- New strips go above the ink and above every object (a fresh `z` at the top).
- `pattern` (version 3, optional): washi tape. `{asset, scale, rotation}`: `asset` is `assets/<sha256>.<ext>` (PNG or JPEG the notebook holds; an imported strip uses the pattern image from the user's own notebook file). The image is tiled along each straight piece of the centre line from its first point, one tile across the strip: a tile is `width * scale` page points tall (`scale` default 1, drawn within 0.05...20) and as wide as the image's aspect gives, turned by `rotation` radians (default 0) within the strip. The strip's `rgba` shows where the image is transparent and is what a reader without patterns draws. A `pattern` a reader cannot decode is kept as it is and the strip draws in its colour. Copying a strip to another notebook copies its pattern asset; when that fails the strip keeps its colour.
- Whether a strip is revealed (shown at 35% after a tap) is a view state of the open document, never saved.
- A `tape` item a reader cannot decode (fewer than two points, a missing `width` or `rgba`) is kept as an unknown item and written back unchanged.
- Readers older than the tape item keep tape as an unknown item (not drawn by them, written back unchanged).

### `link` (version 3)

A link area: a box on the page that leads somewhere. Nib makes one with Add Link in a selection's More menu (the selection's bounds plus 4 pt, at least 24 pt a side), and the notebook import writes the source's links as them.

```json
{ "id": "...", "type": "link", "z": "a3",
  "frame": { "x": 72, "y": 120, "w": 180, "h": 40 }, "rotation": 0, "opacity": 1, "locked": false,
  "createdAt": "2026-11-13T10:00:00Z", "modifiedAt": "2026-11-13T10:00:00Z",
  "target": { "kind": "page", "pageId": "C3D4E5F6-0000-4000-8000-000000000002" } }
```

- The common fields of every object. `frame` is the area, an upright box: `rotation` stays 0 (a writer that turns a link, with the lasso or Rotate Page, stores the turned box's bounds), and links are not drawn turned.
- `target`: the same object as a text run's `link`: `{kind: "page", pageId}`, `{kind: "notebook", notebookId, pageId?}`, `{kind: "url", url}`. Readers open only `http`, `https` and `mailto` addresses (links come from imported files); other schemes are kept and not opened. A `page` target that is no longer in the notebook shows an error when followed.
- New links go above the ink and every object (a fresh `z` at the top): they are tapped, so nothing covers them.
- Nib shows a link as a light tint with a thin edge in the link colour, over the writing. A finger tap with a writing tool follows it; the Lasso selects it (Open Link, Edit Link in its More menu), as with linked text. Thumbnails and exported pages do not draw it; an exported PDF gets a link annotation over the area (a page link only when that page is in the export).
- A `link` item a reader cannot decode (no `target`, a frame that is not a box) is kept as an unknown item. Readers before version 3 keep every link as an unknown item (not drawn, written back unchanged).

### `image`

- `asset`: `assets/<sha256>.<ext>`, SHA-256 of the original file bytes, original extension. The same image on many pages is one file.
- `pixelSize`: natural pixel size after EXIF orientation.
- A vector image (Nib's Basics stickers) is a one-page PDF asset (`assets/<sha256>.pdf`); its `pixelSize` is the page's media box in points. Readers draw the page scaled into `frame`, sharp at any zoom. A reader that cannot draw PDF images skips the object's picture and keeps the object unchanged. Stickers placed by older builds are PNG assets and stay so.
- `crop`: optional normalised rect (0...1) in the oriented image. `cropPath`: optional freehand crop polygon `[[x, y], ...]` in the same space.
- `flipX`, `flipY`, `alt` (accessibility description).
- `page` (version 3, optional): for a PDF asset, the page (1-based) the image shows; absent means page 1, and a number past the end draws page 1. The whole PDF stays one asset. A value a reader cannot decode is kept as it is.
- A GIF asset with several frames animates in the editor (frames decoded one at a time; still with Reduce Motion, off screen and past 6 playing at once or 4 MP per frame). Thumbnails, image and PDF export draw its first frame. Nothing in the file changes.

### `shape` (version 1)

A vector shape drawn with the Shapes tool or recognised from a stroke (AutoShape). Not ink: it keeps its geometry, so it can be recoloured, restyled and resized without losing its form.

```json
{ "id": "5B1C0D2E-3333-4333-8333-000000000003", "type": "shape", "z": "a2",
  "frame": { "x": 100, "y": 420, "w": 142, "h": 96 }, "rotation": 0, "opacity": 1, "locked": false,
  "createdAt": "2026-11-06T21:20:00Z", "modifiedAt": "2026-11-06T21:20:00Z",
  "shape": "rectangle",
  "stroke": { "rgba": "#1E1B1BFF", "width": 1.7, "dash": "solid" },
  "fill": "#1E1B1B1A" }
```

- `shape`: `rectangle`, `roundedRectangle`, `ellipse`, `triangle` (apex at the top centre, base along the bottom edge), `diamond` (the four edge midpoints), `line` (open, through `points`), `polygon` (through `points`), `path` (version 3, through `contours`). Unknown kinds are kept; a reader draws them from `points` when present, else as the frame's outline.
- `contours` (version 3, `path` only): `[{closed, segments}]`, normalised to the frame like `points` (control points may lie outside 0...1). The first segment is `[x, y]`, the start; each next one ends at its last two numbers: `[x, y]` a straight line, `[cx, cy, x, y]` a quadratic, `[c1x, c1y, c2x, c2y, x, y]` a cubic. `closed` returns to the start. The fill covers every closed contour (non-zero winding); a path whose contours are all open gets no fill. A contour that is not of this form makes the whole shape an unknown item (kept, not drawn). Smooth imported shapes import as `path` (Hobby's curve through their points, as cubics).
- `shadow` (version 3, optional): `{rgba, blur, offset: [dx, dy]}`, page points, x right and y down; one shadow under the whole shape (fill, outline and arrow heads). It does not scale with a resize. Readers draw the blur and each offset within 50 pt (the importer clamps larger imported values to that, `shape.shadowClamped`). The blur reaches one blur width past the shape (CoreGraphics' Gaussian at that radius, in page points at every scale).
- `points`: `[[x, y], ...]` normalised to the frame (0...1 on each axis, origin top-left). Required for `line` (two or more points) and `polygon` (three or more); ignored by the other kinds. Because they are normalised, a resize only changes `frame`.
- `closed`: `polygon` only, default `true`.
- `cornerRadius`: `roundedRectangle` only, page points, default 12 (clamped to half the shorter side when drawn).
- `stroke`: `{rgba, width, dash, rounded, dashLengths}`; `width` in page points, `dash` `solid` (default), `dashed`, `dotted` (unknown values draw solid; dashes are 4 widths long with 3 width gaps, dots one width across and one width apart). `rounded` (version 2, optional, default true): false draws sharp (mitred) corners and square line ends. `dashLengths` (version 3, optional): exact `[dash, gap, ...]` lengths in page points (an even count, at most 16, none negative), drawn instead of `dash`'s ratios; `dash` still says `dashed` or `dotted` for older readers. Picking a pattern in Stroke Settings removes it. Absent means no outline.
- `fill`: rgba. Absent means no fill. Nib's default fill is the stroke colour at 10% alpha.
- `startHead`, `endHead` (version 2, `line` only, optional): an arrow head at the line's first or last point, `open` (two barbs stroked like the line) or `filled` (a solid triangle; the line stops at its base). Unknown values draw a filled head. `endHead` wins over `arrowEnd`; with neither, connectors draw a filled end head.
- `extra` members `inkFill` (true) and `inkFillDate` (seconds since 2001) mark a fill Nib made for a shape snapped from ink (Draw Shape, Draw and Hold with Fill Color); its outline is the ink strokes whose path creation date is `inkFillDate`. The eraser removes the fill with its outline. Other readers draw it as an ordinary filled shape.
- The stroke is drawn centred on the outline and does not scale with a resize; `opacity` and `rotation` work as for every object.
- `label` (version 2, optional): text inside the shape, `{text, style, runs, paragraphs}` with the same meaning as in a `text` item. It is laid out in the shape's frame (inset by `style.padding`), centred vertically, and moves, scales and rotates with the shape.
- Connectors (version 2): a `line` with `route` `straight` (default), `elbow` or `curved`, and optional `start` and `end` attachments `{objectId, at: [x, y]}` where `at` is normalised to the attached object's unrotated frame. `points` hold the two ends (normalised to the frame); a writer moves them whenever an attached object moves, so a reader that ignores `route` and the attachments still draws a straight line between the right ends. An elbow runs horizontally from the start to the middle, vertically, then horizontally to the end (vertically first when the ends are further apart vertically); a curved connector is a cubic from start to end with both control points at the middle x of the frame. Version 3: a curved connector may hold middle points between its ends (`points` has more than two); it is then Hobby's curve through all of them (tension 1, curl 1 at the ends; `HobbyCurve` in NibFormat), the frame their bounding box. Readers draw a connector with more than 66 points as the plain two-end curve; the importer keeps at most 64 middle points (`line.tooManyPoints` drops the item). When an attached end moves, the middle points follow by the turn, scale and shift that takes the old ends to the new ones. Changing the route to straight or elbow drops the middle points. `arrowEnd` (bool, default true for connectors) draws an arrow head at the end. An attachment to an object that no longer exists is ignored.
- A `shape` item whose fields a reader cannot decode is kept as an unknown item (not drawn, written back unchanged); the rest of the page opens normally.
- Readers that only know version 0 keep `shape` items as unknown items (they are not drawn there) and write them back unchanged, so a shape survives an older Nib. That is why version 1 leaves `minReaderFormatVersion` at 0.

### Version 3

Two sets, both additive (`minReaderFormatVersion` stays 0); writers raise a file to 3 when they add any of them:
- `link` items (see `link` above). Older readers keep them as unknown items.
- Shape kind `path` and `contours`, shape `shadow`, stroke `dashLengths`, curved connectors through middle points, tape `pattern`, image `page`. A version 2 reader keeps the new members as unknown fields and draws: a `path` shape as an unknown kind (its frame), dashes at their ratios, no shadow, a curved connector from its first to its last point, tape in its colour, a PDF image's first page.

Version history: 3 (2026-11-13), `link` items, shape `path`, `shadow`, `dashLengths`, curved connectors through middle points, tape `pattern`, image `page`; additive. Later addition: `tape` read as its own item and `meta.commentResolved`, both within version 2 (no new members in files a version 2 reader would not keep). Earlier: 0, initial objects format. 1 (2026-11-06), `shape` objects; additive, `minReaderFormatVersion` stays 0. 2 (2026-11-06), sticky notes (`text` + `sticky`), Full-Page Typing (`text` + `fullPage`), list markers and paragraph `preset`, shape `label`, connectors (`route`, `start`, `end`, `arrowEnd`), shape `startHead`, `endHead` and `stroke.rounded` and `locked` in use; all additive, `minReaderFormatVersion` stays 0: a version 0 or 1 reader keeps the new members as unknown fields and writes them back. Writers write `formatVersion` 2 for files they create and raise an existing file's version when they add one of these members; a version 2 file without them is a valid version 0 or 1 file.

## 5. Library layout and storage

Notebooks live in one storage root per session, chosen at launch and never switched automatically.

```
iCloud mode
<container>/Documents/                    visible as "Nib" in Files and Finder
  .nib                                    tiny hidden file so the folder appears
  Biology.nibnote/
  Folder A/Physics.nibnote/               folders are plain directories, nested freely
<container>/Recently Deleted/             outside Documents, so not shown in Files
  Biology <8hex>.nibnote/trash.json
<container>/Kept/<uuid>/                  text documents switched to Markdown notes (section 11, "Switching kind")
  kept.json, Biology.nibnote/
<container>/Favorites/<device id>.nibfavorites   each device's stars and unstars (FavoritesLog, below)

Local mode
<app>/Documents/                          visible in Files under On My iPad > Nib
<app>/Library/Application Support/Nib/Recently Deleted/
<app>/Library/Application Support/Nib/Kept/
<app>/Library/Application Support/Nib/Favorites/

Both modes, never synced
<app>/Library/Application Support/Nib/
  state.json                              storage mode, device id, hash of the iCloud identity
  Snapshots/<notebookID>/<yyyyMMdd-HHmmss>-<reason>/<name>.nibnote
  Quarantine/<notebookID>/<file>-<yyyyMMdd-HHmmss>
  Recovered/<notebookID>/<pageID>[-N].nibink   unsaved pages kept when a save or close failed, or the package was deleted while open (older `.pkdrawing` copies are not listed)
  Staging/<uuid>/                         private work copies (Duplicate); always removed afterwards
  SearchIndex/<notebookID>.json           search index cache (nib.search.index), rebuilt when the notebook's fingerprint changes; safe to delete
```

### Favorites

Stars on library items sync: `Favorites/<device id>.nibfavorites` beside Recently Deleted (`StorageRoot.favorites`, NibStore `SyncedFavorites.swift`). The device id is made once per install in `Application Support/Nib/favorites-device`.

```json
{ "format": "nib.favorites", "version": 1, "device": "<uuid>",
  "marks": { "id:<manifest id>": { "on": true, "at": 1765400000123 },
             "note:Folder/Note.md": { "on": false, "at": 1765400000456 },
             "folder:Folder": { "on": true, "at": 1765400000789 } } }
```

- Keys: packages by manifest id (`id:`), so the star follows a package through any rename or move on any device; Markdown notes (`note:`) and folders (`folder:`) by path relative to `Documents`. Nothing is written into a note or a package.
- Each device writes only its own file, with its own last mark per key (unstars stay as `"on": false`). Every device reads every file and its iCloud conflict versions and joins them: per key the later `at` (milliseconds since 1970) wins, and on a tie the star wins. A change is stamped after every mark the device has seen for that key, so it wins over them even with a slow clock.
- A write is one coordinated write (`.forMerging`) that joins the file's marks and every conflict version's into the log, writes the result and marks those versions resolved: a write never drops a mark the file held. A file not downloaded yet (placeholder or evicted) is asked for and the write waits for the next read after the download; a read error leaves the file alone. A file whose bytes do not decode is kept beside it as `<device id>.nibfavorites.unreadable-<ms>`. A failed write shows no alert; the stars stay in memory and the next read that finds the file lacking them writes again. In iCloud mode nothing is written before the first listing finished. Other devices' changes are read when the iCloud listing is read: per batch while a library shows, and when it shows again or the app goes to the background (the listing pacer).
- A rename or move made in Betternotes on any device unstars the old path and stars the new one, for the item and everything in a moved folder. Recently Deleted keeps stars, as before: a package by id, a note or folder by path, so a restored item shows starred (and a new item made at a trashed folder's path shows starred too).
- Not followed: a note or folder renamed or moved outside Betternotes (Files, Finder, Obsidian) loses its star; so does a case-only rename that iCloud does not pass on. A star set on one device on an item that another device renamed, before the two synced, stays on the old path. A device that renames a starred note offline and syncs later stars the new path even if another device unstarred the old one meanwhile. While a device still runs a build from before synced stars, a star it changes there dates its old file, and that file is imported with that date when it updates.
- Marks are never pruned (a few dozen bytes each). The old device-only `Application Support/Nib/favorites.json` is read in once, stamped with its file date. Once its marks are in this device's file it is copied to `favorites.imported.json`, which marks the import as done; `favorites.json` itself stays, unchanged, for 1.0.0, which reads only that file. In iCloud mode the device-only library's `Favorites` file of this device is joined in at each launch, so stars survive Move to iCloud Drive (the other way, they stay in the iCloud file).

### Tags

Tags on library items. Markdown notes keep theirs in the note, as Obsidian reads them: the frontmatter `tags` (or `tag`) property and inline `#tags`. Every other kind keeps them in the favourites files above, in an optional `tags` object beside `marks` (left out while a device has none, so its file is what it was):

```json
{ "format": "nib.favorites", "version": 1, "device": "<uuid>", "marks": { },
  "tags": { "id:<manifest id>": { "school": { "on": true, "at": 1765400000123 },
                                  "trip":   { "on": false, "at": 1765400000456 } } } }
```

- Keys: packages by manifest id only (`id:`), so tags follow renames and moves by any app on any device; folders carry no tags. A tag is written without `#`, as typed after `MarkdownTags.normalized` (letters, digits, `_`, `-`, `/`, anything outside ASCII; not digits only).
- The merge is the stars' merge per tag: per item key and tag the later `at` wins, a tie keeps the tag, untags stay as `"on": false`, a change is stamped after every mark the device has seen for that tag on that item. Spellings that fold to the same tag (`Work`, `work`) are one tag: untagging marks every spelling off; tagging an item that carries the tag in another spelling changes nothing.
- A kind switch between packages moves the tags to the new id. A switch to a Markdown note writes them into the note's frontmatter `tags` and marks them off in the file; a switch from a note makes its tags (frontmatter and inline) the new package's. Recently Deleted keeps them (the id stays). Duplicates do not copy them.
- Concurrent changes: per spelling the later mark wins, so a tag one device removes while another, offline, adds it in another spelling comes back in that spelling. Clocks are trusted as for stars (a change is stamped after every mark the device saw).
- A build from before tags reads and writes the file without `tags`: a device that goes back to one drops its own tag marks at its next write.
- Markdown notes: adding or removing a tag from Betternotes changes only the frontmatter `tags` list (`MarkdownTags`, through `MDFrontmatter.setItems`): a block list stays a block list, a flow list stays a flow list, a scalar or empty `tags:` becomes a block list (`  - tag`), a missing `tags` property is added last (also when the note has only the singular `tag`, which Obsidian 1.9 no longer reads; `tag` is still read), a note without frontmatter gets one at its start; the note's line endings are kept. Control and format characters are dropped from a typed tag. An inline `#tag` is never edited: removing a tag that is also in the text leaves it there and says so. A note the person did not tag or untag from Betternotes is never written. YAML this reader does not edit (a nested or block `tags` value, a line it cannot place) leaves the note as it is, with a message; so does removing a tag no frontmatter list holds.
- Counting and filtering (sidebar Tags, the tag page, `#tag` in search): case folded, a nested tag counts for each level, `a` covers `a/b`.

### Recently Deleted

Deleting a notebook or folder moves it to `Recently Deleted/<name> <8hex>[.nibnote]` and writes `trash.json` inside it:

```json
{ "originalPath": "Folder A/Biology.nibnote", "trashedAt": "2026-11-06T21:00:00Z", "kind": "notebook" }
```

`kind` is `notebook` or `folder`. Restore moves the item back to `originalPath`, recreating missing parent folders, with a ` 2`, ` 3` suffix on a name clash, and removes `trash.json`. Items are purged 30 days after `trashedAt`. Items whose `trash.json` is missing or not downloaded are never purged automatically. An automatic purge deletes at most 3 items (oldest first), and nothing at all when any item's `trashedAt` is more than 10 minutes in the future (the device clock looks wrong).

### Snapshots

A local copy of a notebook is taken before the first write of each editing session (skipped if one exists from the last 10 minutes), and before conflict resolution or migration. Retention per notebook: the newest 5, plus the newest of each UTC day for 7 days, within a 1 GB cap per notebook (the newest snapshot is always kept). Snapshots and Recently Deleted are pruned only after the first iCloud listing has finished.

### Names

A new notebook's package name is its title with `/` and `:` replaced by `-`, control characters removed, leading dots removed, and whitespace trimmed; empty becomes `Untitled`. If that name, its iCloud placeholder or a known library entry exists, ` 2`, ` 3` and so on is appended. When the first iCloud listing has not finished in time, the name always gets ` (<first 4 hex of the notebook id>)` so two devices never pick the same name.

### Conflicts (iCloud losing versions)

When iCloud keeps a losing version of a package or of a file in it (two devices wrote the same file while apart), Nib keeps the loser's content before it resolves the version (`ConflictPlan.rule(for:)`, `NibStore/CloudConflicts.swift`). Every file of the package is checked, at any depth.

| Path | Rule for the losing version |
|---|---|
| the package itself | copied next to it as a new document, `<Title> (conflict <device> <date>)` |
| `manifest.json` | its pages are union-merged into the current manifest |
| `cards/set.json` | merged into the current set: every card of either side is kept; a card both have keeps the current content and the later review, and when the loser's front, back or source differs the loser's card is added after it as `<id>-<8hex>` |
| `audio/recordings.json` | merged into the current list (union by id; a recording both list keeps the current entry, but takes the loser's title when the current one is still `Recording N`) |
| `text/document.json` | merged into the current document block by block with no common base (section 11, "Merging"); a loser that does not decode or is from a newer Nib is kept beside as `document.conflict-<8hex>.json` |
| `manifest.prev.json`, `text/document.prev.json`, `cards/set.prev.json`, `audio/recordings.prev.json` (these four names) | resolved without a copy: previous copies |
| everything under `thumbs/`, `assets/`, `cards/ink/`, and under `audio/` except the two list files above | resolved without a copy: caches, and files written once under a name that fixes their content |
| `removed/<path>` | resolved without a copy when `<path>` would be (for example `removed/audio/<id>.m4a`); otherwise kept beside |
| every other file: `ink/*`, `objects/*`, `boards/<id>/ink/*`, `boards/<id>/objects/*`, `boards/<id>/board.json`, `lock.json`, `trash.json`, conflict copies, files this build does not know | written beside as `<stem>.conflict-<8hex>.<ext>`, the tag being the first 8 hex digits of the SHA-256 of the loser's plain bytes. Page ink and objects come back as a conflict page, whiteboard tiles and objects show on the board; the others are kept and not read |

A loser whose bytes equal the current file, or a conflict file or copy an earlier run already wrote, is resolved without writing again. When `manifest.json`, `cards/set.json` or `audio/recordings.json` cannot be merged (either side does not decode or is from a newer Nib), the loser is kept beside instead. One resolution runs per package at a time; a snapshot is taken first unless every loser is resolved without a copy.

In a locked package the losing version is opened with the notebook's key and written back sealed once; while the key is not in memory the version stays unresolved, and so does a sealed loser in a package that is no longer locked.

## 6. Saving a page (what a writer must do)

1. Never write a page whose ink was not read in this session, and never write default or empty content over anything.
2. Before replacing `ink/<id>.nibink`, compare its current hash with the hash seen when it was read. If it changed, leave it alone and write ours to `ink/<id>.conflict-<8hex>.nibink` instead, which comes back as a page next to the original. Every file is written to a temporary file and renamed over the old one, so a crash leaves the old or the new file, never part of one.
3. Write ink, then objects, then copy `manifest.json` to `manifest.prev.json` and write the new manifest. If the manifest on disk changed since it was read, merge: the other writer's page order, plus pages we added, minus pages we removed, plus our title and cover if we edited them, plus our outline if we edited it and the bookmark flags we changed (section 2, Outline).
4. Objects follow the same rule as ink: never write an objects file that was not read in this session (an absent file counts as read), compare its hash before replacing it, and on a change write neither half over the other writer: the page comes back as a conflict copy that carries our ink and our objects (`objects/<copyID>.json`, its `pageId` and ink item `src` rewritten). An objects file that cannot be decoded is quarantined and the page's objects are read-only. A file from a newer Nib is shown and never written.
5. Pages removed in the session have their ink and object files moved to `removed/`.
6. Never create the package folder while saving. If it is no longer at the path it was opened from (moved or deleted), stop and keep the unsaved pages elsewhere (Nib: `Recovered/`).
7. A non-empty page ink file that is not a sound `.nibink` (wrong magic, cut short, CRC32C mismatch, or anything else `NibInkFile` refuses; section 15) is damaged: show the page read-only, keep a private copy (Quarantine) and never write over it. One whose `minReaderVersion` is above the reader's is read-only the same way ("needs a newer version of Nib"). A sound file with zero strokes is a blank, writable page. (Before version 3: a `.pkdrawing` without the `wrd` header, or decoding to zero strokes while larger than 42 bytes. Whiteboard tiles still use that rule until they move to `.nibink`.)

## 7. Open ink export (nib.ink v1)

The export is written from Nib's own model and read back into it (`NibDrawing.nibInkDocument`, `NibDrawing.fromNibInk`, NibDrawingReaders.swift; engine strokes only, other strokes in an older export are left out and counted). The PencilKit exporter and importer and their fidelity measurements below are history.

An open JSON description of a page's PencilKit ink, so ink stays readable without Apple frameworks and Nib can rebuild it exactly. Not written on every save in v0; it is the export (and later backup) path, Share > Export as Nib Ink. Code: `NibKit/Sources/NibInk` (`NibInkDocument` model, `NibInkExporter`, `NibInkImporter`), tests in `NibKit/Tests/NibInkTests`.

```json
{
  "format": "nib.ink",
  "formatVersion": 1,
  "coordinateSpace": "page-points-top-left-y-down",
  "strokes": [
    {
      "id": "0E8F2C41-7D0B-4F1E-9C3A-5B6D7E8F9A0B",
      "ink": "com.apple.ink.pen",
      "tool": "pen",
      "rgba": [0.0, 0.0, 0.0, 1.0],
      "colorSpace": "extendedSRGB",
      "transform": [1, 0, 0, 1, 0, 0],
      "randomSeed": 2873462211,
      "createdAt": 1793000221.793852,
      "mask": [["m", 35.09, 23.49], ["l", 36.11, 24.07], ["c", 1, 2, 3, 4, 5, 6], ["z"]],
      "points": {
        "fields": ["x", "y", "t", "w", "h", "opacity", "force", "azimuth", "altitude", "secondaryScale", "threshold"],
        "values": [[21.932777404785156, 20, 0, 2.346428394317627, 2.346428394317627, 0.8169069962615396, 0.782, 1.1589881069022727, 0.5592883419460153, 1, 0]]
      }
    }
  ]
}
```

### Document

| Field | Type | Notes |
|---|---|---|
| `format` | string | always `nib.ink`; anything else is refused |
| `formatVersion` | int | 1. A newer version is read best effort: its additions are kept as unknown members |
| `coordinateSpace` | string | `page-points-top-left-y-down`: PencilKit drawing space of a page, points, origin top-left, y down |
| `strokes` | array | back to front, the order PencilKit draws them |

### Stroke

| Field | Type | Notes |
|---|---|---|
| `id` | UUID string | optional. PencilKit 27 stroke id, written only on 27 and later; a 26 importer ignores it |
| `ink` | string | raw PencilKit ink identifier: `com.apple.ink.pen`, `.pencil`, `.marker`, `.monoline`, `.fountainpen`, `.watercolor`, `.crayon`, `.reedcalligraphy` |
| `tool` | string | Nib's class, informational: `marker` is `highlighter`, `pencil` and `crayon` are `pencil`, everything else is `pen`. Importers derive the ink from `ink` |
| `rgba` | 4 numbers | colour components in `colorSpace`. Extended sRGB values may leave 0...1 (wide-gamut colours) |
| `colorSpace` | string | `extendedSRGB` (written); readers also accept `sRGB`, `displayP3`, `extendedDisplayP3` |
| `transform` | 6 numbers | affine `[a, b, c, d, tx, ty]` from stroke space to page space |
| `randomSeed` | uint32 | required for fidelity: pencil, watercolor, crayon and reed texture changes in 50 to 67% of inked pixels without it |
| `createdAt` | number | path creation date, seconds since 1970-01-01 UTC (survives the round trip bit for bit) |
| `mask` | path | optional. What is left visible after the bitmap eraser, in stroke space. Without it, erased strokes come back whole |
| `renderGroupID` | UUID string | optional, PencilKit 27 |
| `renderState` | object | optional, PencilKit 27: `{"grainOffset": [x, y]}` |
| `points` | object | column layout, below |

Mask path elements are arrays: `["m", x, y]` move, `["l", x, y]` line, `["q", cx, cy, x, y]` quadratic, `["c", c1x, c1y, c2x, c2y, x, y]` cubic, `["z"]` close. Fill rule non-zero.

### Points

`fields` names the columns and every row of `values` is one point, in order. New columns are appended (PencilKit 27 `lateralJitter` is written only when a point has a non-zero value), so readers look columns up by name and keep columns they do not know.

| Column | Meaning | Default when the column is missing |
|---|---|---|
| `x`, `y` | location in stroke space, points | 0 |
| `t` | seconds since the stroke began | index / 240 |
| `w`, `h` | brush size, points | `w`: 1, `h`: `w` |
| `opacity` | 0...1 (above 1 allowed by PencilKit) | 1 |
| `force` | Pencil force | 1 |
| `azimuth`, `altitude` | radians | 0, pi / 2 |
| `secondaryScale` | PencilKit secondary scale | 1 |
| `threshold` | alpha clip threshold for some inks (reed) | 0 |
| `lateralJitter` | PencilKit 27 | 0 |

### Values and quantisation

Values are the exact PencilKit getter values as Doubles, written in shortest round-trip form. Location, size and `t` are Float32-exact. PencilKit quantises the rest when it builds a stroke: force in steps of 0.001, azimuth about 2 pi / 65535, altitude about (pi / 2) / 65535, opacity about 1 / 32768. Mask coordinates are on a 0.01 pt grid (PencilKit truncates toward zero onto it, as measured).

Feeding a stored value straight back into PencilKit sometimes lands one bucket lower (and a stored mask coordinate such as 32.3, really 32.29999..., floors to 32.29). That naive rebuild changes up to 9% of inked pixels for crayon and about 1 to 2% for marker and reed. The exact importer therefore:
1. builds each stroke's path, reads every point back, and nudges each mismatching force, azimuth, altitude or opacity by fractions of its step (0.5, 0.25, 0.75, 1, 1.5, either way) until PencilKit reads back the stored value; values that never match (hand-written files) are left as written;
2. moves every mask coordinate 0.4 of a step up, which lands in the right 0.01 pt bucket whether PencilKit floors or rounds, and checks the read-back (a closed polygon whose start vertex PencilKit rotated counts as equal).

PencilKit rewrites a few masks it produced itself whatever the input (repeated vertices, self-crossing polygons); those are counted (`NibInkImporter.Report.unmatchedMasks`, 5 of 1,441 on the dense test page) and rendered 0 differing pixels in the tests.

### Measured (macOS 27.2 host, `swift test`, renders at 2x in the light appearance, compared to the drawing as loaded from its own binary)

| Fixture | Differing pixels |
|---|---|
| Unerased, each of the 8 inks (8 strokes x 60 points, random force, tilt, opacity, seeds, transforms, 5 colours incl. alpha 0.6 and Display P3) | 0 |
| Same, bitmap-erased with `PKDrawing.erasePath` (16 strokes per ink after splitting, all masked) | 0 |
| Masks set directly on `PKStroke` (the iOS 26 path) | 0 |
| Dense page: 504 strokes x 120 points, erased into 1,441 strokes, 172,920 points | 0 of 1,062,258 inked |

Dense page size and time: PKDrawing 2.81 MB, `nib.ink` JSON 29.4 MB (10.5x), JSON + LZFSE 4.35 MB; export 0.18 s, JSON encode 0.42 s, decode 0.76 s, exact import 1.7 to 2.1 s (debug build). Fine for an export, too slow and too large to be the saved form, which stays `PKDrawing` (section 1).

Tests compare renders, never bytes: `PKDrawing ==` and byte equality are false even for pixel-identical rebuilds. Host tests need a bundle identifier in the process and the light appearance (see `NibInkTests/Support.swift`).

### Export files

Nib writes this format from the editor's Share menu, Export as Nib Ink (.json). This Page writes one document, `<notebook title> - Page N.json`. All Pages writes a folder `<notebook title> (Nib Ink)` with one document per page, `Page 001.json`, `Page 002.json` and on (zero padded to at least three digits, so name order is page order). An empty page or one whose ink cannot be read is a document with no strokes. Each file is a plain `nib.ink` v1 document as above (compact JSON, UTF-8); no index file and no container, so every page reads on its own. Page size and paper are not part of the ink document; they stay in `manifest.json`.

### Unknown members

Members the reader does not know are kept at every level (document, stroke, `renderState`, `points`) and written back unchanged, as in the other Nib JSON files. Absent optional members are omitted, never written as `null`; readers accept `null` as absent. An `ink` the reader's PencilKit does not know draws as monoline of the point widths.

## 8. Locked packages (document lock)

A locked notebook keeps the normal package layout (section 1). It adds one plaintext file, `lock.json`, and every other file in the package (manifest, `manifest.prev.json`, `ink/`, `objects/`, `assets/`, `thumbs/`, `removed/`, conflict copies, hidden files) is an encrypted envelope. A package is locked exactly when `lock.json` exists. Code: `NibKit/Sources/NibFormat/PackageLock.swift`, `NibStore/DocumentLock.swift`.

Envelope (every file but `lock.json`):

| Bytes | Content |
|---|---|
| 0 to 7 | ASCII `NIBLOCK1` |
| 8 to 19 | AES-GCM nonce (12 bytes, random per write) |
| 20 to n-17 | ciphertext of the plain file |
| last 16 | GCM tag |

AES-256-GCM with the notebook's document key (DK). Associated data: UTF-8 `nib.lock.file.v1:<lockID>`. A file of another notebook, a changed byte, a truncated file or a plain file in a locked package fails to open; readers report it as damaged and never decode it. Empty files stay empty (they mean "missing", as in unlocked packages). The page checksum `inkSHA256` (section 2) is the SHA-256 of the plain ink, so it does not change when a notebook is locked or unlocked.

`lock.json` (JSON, ISO 8601 dates, binary values base64):

| Field | Meaning |
|---|---|
| `format` | `nib.lock` |
| `version` | 1. A reader refuses a higher version. |
| `lockID` | Random UUID per lock: the envelope's associated data. Duplicates keep it (same key). |
| `notebookID` | The manifest id, so the library lists, favorites and tabs find the notebook while locked. |
| `createdAt`, `lockedAt` | Notebook creation date (for sorting) and when it was locked. |
| `cipher` | `AES-256-GCM` |
| `libraryKeyID` | Which library key (LLK) wraps the DK. |
| `wrappedDocumentKey` | DK sealed with the LLK (AES-GCM combined form; associated data `nib.lock.dk.v1:<lockID>`). |
| `password` | `{kdf: "PBKDF2-HMAC-SHA256", salt (16 bytes), iterations (600000 for new passwords), wrappedLibraryKey}`: the LLK sealed with the password-derived key (associated data `nib.lock.llk.v1:<libraryKeyID>`). |
| `recovery` | Optional `{kdf: "HKDF-SHA256", salt, iterations: 0, wrappedLibraryKey}`: the LLK sealed with a key derived from the recovery key (160 random bits, 32 Crockford base32 characters). |
| `hint` | Optional password hint, plaintext. |

`lock.json` holds no title, cover, page count or page data. The library shows a locked notebook under its package (file) name with a lock cover. The password alone opens the notebook on any device (`password` wrap), so backups, exports in Nib format and restored devices keep working; the Keychain on the device only adds Face ID and the master record used to lock new notebooks.

Writers: every write into a locked package must go through `PackageIO.writeFile` (seals) and every read through `PackageFiles.read` (opens); both refuse (`PackageLockError.locked`) while the notebook's key is not in memory, so plaintext is never written into a locked package. Locking and removing a lock rewrite the whole package into a sibling copy, verify every file, then swap it in with `replaceItemAt`.

Older readers: a build without this section sees a manifest it cannot decode and no readable `manifest.prev.json`; `NotebookPackage.open` then rebuilds a read-only manifest from `ink/` whose pages fail to load. It never writes to the package while read-only, so no data is lost; the notebook just does not open there.

## 9. Document kinds: whiteboards and text documents

A whiteboard and a text document are `.nibnote` packages too, so the library lists, moves, renames, duplicates, trashes, backs up and imports them with the notebook code, unchanged. What they are is a top-level manifest field:

| Field | Type | Notes |
|---|---|---|
| `kind` | string | optional. Absent or `notebook`: a notebook (sections 1 to 7). `whiteboard`: section 10. `textDocument`: section 11. `studySet`: section 13. Unknown kinds are kept; a reader that does not know a kind opens the package read-only and shows its preview pages |

The manifest of both kinds keeps every notebook rule (format `nib.notebook`, atomic writes, `manifest.prev.json`, unknown fields kept, merge on a changed manifest). `pages` is used as the document's **preview page list**:

- a whiteboard has one page per board, in board order, with `id` equal to the board id, `size` 1024 x 768 (the library card's 4:3), `paper` the board background (section 10) and `inked: false`. It never has an ink file in `ink/` or an objects file in `objects/`, so the orphan rules of section 1 never fire;
- a text document has one page, Letter size, blank white paper, `inked: false`.

`thumbs/<pageID>.png` is the preview the library shows (the board as last seen, the top of the text). An older reader that knows nothing of `kind` therefore lists the document with the right title, cover art and preview, and opens it as a notebook of blank preview pages. `minReaderFormatVersion` stayed 0 (it is 3 since format version 3, as in every manifest this build writes) so the library's title, cover, duplicate and import code (which rewrites the manifest through the notebook writer) keeps working; the editors route by `kind`, so this build never opens a whiteboard or text document in the notebook editor. A build from before document kinds may: it can only add ink to a preview page (`ink/<id>.pkdrawing`), which whiteboards and text documents ignore and keep. Nothing of the board or text content is reachable to it.

The editor picks the document's editor from `kind`. If the manifest is not readable yet (iCloud placeholder), the folder decides: `boards/` means whiteboard, `text/` means text document.

## 10. Whiteboards (`kind: "whiteboard"`)

```
Ideas.nibnote/
  manifest.json                                  kind "whiteboard"; one preview page per board
  boards/<boardID>/board.json                    board metadata (format nib.board)
  boards/<boardID>/ink/<tx>_<ty>.nibink          ink of tile (tx, ty), Nib's ink file (section 15), board coordinates
  boards/<boardID>/ink/<tx>_<ty>.conflict-<8hex>.nibink      our version of a tile someone else changed
  boards/<boardID>/objects/<tx>_<ty>.json        objects of tile (tx, ty) (format nib.page.objects)
  removed/boards/<boardID>/                      a deleted board, kept
  assets/<sha256>.<ext>                          shared with notebooks (section 1)
  thumbs/<boardID>.png                           cache
```

### Board coordinates and tiles

A board is a plane in points, origin at the board's centre, y down. Everything on it is stored in board coordinates. The plane is cut into square **tiles** of `tileSize` points (2048 by default); tile `(tx, ty)` covers `[tx * tileSize, (tx + 1) * tileSize)` on x and the same on y, so tile indices are negative left of and above the centre. Tile names are the two integers joined by `_`, for example `-1_0`.

- A stroke lives in the tile that holds the centre of its bounds; an object in the tile that holds the centre of its `frame`. The tile only says which file holds an item: the item's coordinates are never tile-local, so moving an item to another tile never changes its geometry, and reading a board is the union of its tile files with no transforms.
- A tile file exists only while the tile has content. A save writes only the tiles whose content changed (so a board of thousands of strokes saves in a few small writes) and removes a tile file whose last item went away.
- A reader loads the tiles nearest the viewport first; the order of strokes between tiles is the tile order (ty, then tx), inside a tile the file's order.
- Nib keeps content inside `extent` (default 40,000 points each side of the centre, the Board Limits warning); readers accept items anywhere.

Writing rules (the notebook rules of section 6, per tile file):
1. Never write a tile file that was not read in this session (an absent file counts as read).
2. Before replacing or removing a tile file, compare its hash with the one seen when it was read. If it changed, leave it and write ours to `<tx>_<ty>.conflict-<8hex>.nibink` (or `.json` for objects). Every `.nibink` and objects file in the board's folders contributes its items, so a conflict copy simply shows both versions on the board; the next save of the board files their items into the right tiles and removes the copy (with the same hash check).
3. Ink before objects before `board.json` before the manifest. `board.json` and the manifest are written only on board operations (add, rename, background, viewport on close), never on stroke edits.
4. A tile file that fails the checks of section 15 (magic, versions, lengths, CRC32C, then a full decode) makes the board read-only (it is kept, never written over). So does a sound tile whose strokes carry extension blocks: the board's drawing cannot keep them, and a save would lose them. A file of zero strokes is a valid empty tile (a writer never leaves one: it removes the file instead).
5. Deleting a board removes its preview page from the manifest (written first) and then moves `boards/<boardID>` to `removed/boards/<boardID>`; no file is deleted. A board folder that no preview page lists and that is not in `removed/` is a board that was added when the writer stopped: readers append it to the board list.

### Ink on a board: Nib Ink strokes

A tile file is Nib's ink file (section 15), exactly as a notebook page's: the strokes whose bounds' centre (radius included) lies in the tile, in board points, transforms baked into points and masks. A tile left with no strokes has no file. In the app every tile read and write goes through `App/Whiteboard/BoardInkStore.swift` (codec: `BoardInkTiles` in NibInkFile). A board holds its ink in memory as Nib's own model (`NibDrawing`, section 15's strokes with their dates) from load to save, so it can hold only Nib Ink strokes; tiles decode straight into it and encode straight from it.

Old tiles (`<tx>_<ty>.pkdrawing` and `.conflict-<8hex>.pkdrawing`, PencilKit data, written by older builds) are not read: a board that has only those opens blank and writable. Nib never writes, moves or removes them (no converter; there were no users yet). Deleting or duplicating a board moves or copies its whole folder, old files included.

- **Order.** In memory and on screen a board's ink is in drawing order. A save partitions that order by tile, so each tile file keeps it. A reader joins tiles in tile order (above); strokes of different tiles therefore keep "tile order, then file order".
- **Widths.** A board has no page width. Nib Ink's widths that scale with the page (section 14: the ball pen's fitted width rule, the fountain and brush pens) are those of the reference page width, 612 points (US Letter), at every zoom. A stroke drawn on a board is as wide in board points as the same tool's stroke on a 612 point wide page.
- **Coordinates.** Engine points are board points like any stroke's. In memory Nib shifts the whole board by `extent` (content points, 0 to `2 * extent`); the shift never reaches the file.
- **Undo.** Each stroke, eraser gesture, ruler line and lasso move is one step of the board's own undo (not stored).

### `board.json` (format `nib.board`, version 0)

```json
{
  "format": "nib.board",
  "formatVersion": 0,
  "minReaderFormatVersion": 0,
  "id": "0F8A...",
  "title": "Board 1",
  "background": { "pattern": "dots", "color": "white" },
  "tileSize": 2048,
  "extent": 40000,
  "viewport": { "x": -600, "y": -400, "zoom": 0.42 },
  "createdAt": "2026-11-06T21:00:00Z"
}
```

| Field | Type | Notes |
|---|---|---|
| `title` | string | shown in the Boards sidebar (`Board 1`, `Board 2`) |
| `background.pattern` | `blank`, `dots`, `grid` | shown as Blank, Dot Grid, Square Grid. Unknown values draw blank and are kept |
| `background.color` | `white`, `yellow`, `black`, or `#RRGGBBAA` | shown as White, Yellow, Black |
| `tileSize` | number | points; readers use the stored value, writers keep it for the life of the board |
| `extent` | number | half-width of the board limit in points |
| `viewport` | `{x, y, zoom}` | optional: board point at the top-left of the screen and the zoom (1 = 100%) when the board was last closed |

The preview page of a board in the manifest carries the background as paper: `blank` is `{kind: blank}`, `dots` and `grid` are `template` papers `dotted` and `grid` with `spacing` 24, in the board colour, so an older reader draws the right background.

### Objects

`boards/<id>/objects/<tile>.json` is a `nib.page.objects` file (section 4) whose `pageId` is the board id and whose one layer holds the tile's objects; the ink item's `src` names the tile's ink file. Every object type of section 4 works on a board (text, sticky notes, shapes, connectors, images, tape), with frames in board coordinates. The editor edits board objects with the notebook's object tools; this changes nothing on disk (frames stay in board coordinates, a save still writes only the tiles whose bytes changed, and an object that was not edited is written back byte for byte). A connector attached to an object in another tile keeps working: attachments refer to object ids, not tiles. Templates (Blueprints) are added as ordinary objects sharing a `groupId`.

### Converting a notebook (Convert to Whiteboard)

Makes a new whiteboard package next to the notebook (the notebook is not changed) with one board. Page `n` (0-based) is placed at x = `n * (w + 48)` (pages side by side with a 48 pt gap, `w` the widest page), top at 0. Each page becomes: an image object of the page's paper (a rendered PNG asset; PDF pages keep vector quality in the PNG at 2x), the page's ink strokes moved by the page's offset into board coordinates, and the page's objects moved likewise. Background Dot Grid, White.

Version history: whiteboards added 2026-11-06, `nib.board` version 0. Later, boards draw Nib Ink strokes (section 14) in their tile files; the order and width rules above. No version change: every reader of tile files already reads tagged strokes as strokes. Then: tile files are `.nibink` (section 15). No version change: the manifest of every document this build writes already has `minReaderFormatVersion` 3 (`.nibink` pages), so builds before format version 3 do not open boards at all. A build from format version 3 but before `.nibink` tiles lists only `.pkdrawing` tiles: it shows such a board without its new ink and leaves the `.nibink` files alone (it never read them, so rules 1 and 2 keep it from writing over or removing them). `board.json` is written only on board operations, so a version there would not stop such a build either; with no users yet, that window was accepted.

## 11. Text documents (`kind: "textDocument"`)

```
Lecture.nibnote/
  manifest.json            kind "textDocument"; one preview page
  text/document.json       the blocks (format nib.text)
  text/document.prev.json  previous version, copied before each write
  text/versions/<id>.json  version history: one whole copy of the document per file (below)
  assets/<sha256>.<ext>    images, shared rules of section 1
  thumbs/<pageID>.png      cache
  text/markdown-source.md   only in a document made by switching a Markdown note (below): the note's bytes
  text/markdown-source.json and {"format": "nib.markdown-source", "documentDigest", "markdownSHA256", "fileName"}
```

A pageless document stored as an ordered list of blocks. The whole file is rewritten on each save (text documents are kilobytes; one atomic write keeps blocks consistent with each other); the previous version is copied to `document.prev.json` first, and readers fall back to it when `document.json` does not decode (read-only until the user edits). The write rules of section 6 apply to `document.json` (hash compare before replace); when another writer changed it, the two versions are merged block by block ("Merging" below) and the merge is written. Only when the file on disk does not decode, is from a newer Nib or is not downloaded does our version go to `text/document.conflict-<8hex>.json` beside it.

```json
{
  "format": "nib.text",
  "formatVersion": 1,
  "minReaderFormatVersion": 1,
  "blocks": [
    { "id": "A1...", "type": "title", "text": "Cell biology" },
    { "id": "B2...", "type": "heading1", "text": "Membranes" },
    { "id": "C3...", "type": "paragraph", "text": "Lipids form a bilayer.",
      "runs": [ { "start": 0, "length": 6, "bold": true, "font": "Georgia", "size": 20 } ],
      "align": "justified", "lineSpacing": 1.5, "spaceAfter": 12, "firstLineIndent": 36 },
    { "id": "D4...", "type": "check", "text": "Read chapter 4", "checked": true },
    { "id": "E5...", "type": "bullet", "text": "Phospholipids", "indent": 1 },
    { "id": "F6...", "type": "table", "rows": [ ["Organelle", "Role"], ["Nucleus", "DNA"] ] },
    { "id": "G7...", "type": "image", "asset": "assets/9f86....jpg", "pixelSize": { "w": 1200, "h": 800 } },
    { "id": "H8...", "type": "divider" }
  ],
  "page": { "paper": "letter", "orientation": "portrait", "margins": { "top": 72, "left": 54, "bottom": 72, "right": 54 } }
}
```

Versions: 1.1.0 reads `nib.text` versions 0 and 1 and writes `formatVersion` 1 and `minReaderFormatVersion` 1 (both raised, never lowered). 1.0.0 (build 5) reads version 0 only, so it opens a document 1.1.0 wrote read-only (its `minReaderFormatVersion` gate). The reason: 1.0.0 rebuilds every block when it saves and does not keep run `font` and `size`, and its Return and style changes set a paragraph's attributes whole, which erases comment and suggestion marks (a suggestion would become permanent text). Only a write of new or changed content stamps version 1: creating a document (new, import, convert, a Markdown template), a save that changes the document, and the merge such a save writes. A Document template is a byte copy, so a template made from a version-0 document stays version 0. Opening, viewing, indexing, thumbnails, Quick Look, a remote change merged while nothing is unsaved (the merge starts from the document as read, not the editor's rebuild of it), and a save whose content (blocks without `sync`, fields without `writes`) equals the version-0 file it was opened from leave the file as it is. A merge of iCloud conflict versions of two version-0 files writes the merged content and keeps versions 0. So a document 1.0.0 wrote stays editable there until someone changes it in 1.1.0. A merge keeps the larger versions.

Document fields besides `blocks`:

| Field | Type | Notes |
|---|---|---|
| `writes` | array of strings | write lineage of the merge ("Merging"): `"<run>.<seq>"` entries, newest first. Absent when empty |
| `page` | object | page setup (Page Setup in the editor's More panel): Pages or Pageless, and the paper of the page view and of PDF export (which writes the page view's pages). Absent: A4 portrait with 72 pt (1 inch) margins. Written only when it differs from that |
| `page.paper` | string | `a4` (595.28 x 841.89 pt), `letter` (612 x 792), `a5` (419.53 x 595.28), `legal` (612 x 1008); absent is `a4`. Other names are kept and drawn as A4 |
| `page.orientation` | string | `portrait` or `landscape`; absent is portrait. Other values are kept and drawn as portrait |
| `page.margins` | object | `top`, `left`, `bottom`, `right` in points, 0 to 288; a side that is missing, not a number or out of range reads as 72. Where two opposite margins leave less than 72 pt of body, both shrink in proportion when drawn (the stored values stay) |

| `page.header`, `page.footer` | object | text at the top and bottom of every page: `text` (one paragraph; `\n` is a line break), `runs` (the runs of section 4; Nib uses `bold`, `italic`, `underline`, `strike`, `size`, `font`), `align` (`left`, `center`, `right`; absent is left). `{page}` in the text is the page number and `{pages}` the page count, filled in when drawn. Absent, or text that is only spaces: none. Drawn 11 pt unless a run sets `size`, from 36 pt below the paper's top (header) and ending 36 pt above its bottom (footer), between the left and right margins; when a band and 12 pt under it reach past its margin the body moves in by the difference |
| `page.differentFirstPage` | bool | the first page shows `firstHeader` and `firstFooter` (absent: nothing) instead of `header` and `footer` |
| `page.firstHeader`, `page.firstFooter` | object | as `header` and `footer`, for the first page |
| `page.pageless` | bool | the document is shown pageless: one column that fills the window, without sheets, headers or footers; a `pageBreak` shows as its marked line. Absent: page view (sheets of `page`'s paper). Written only when `true`; `false` or a value of the wrong type reads as absent. The rest of `page` is kept and PDF export still writes its pages. A reader that cannot show pages (Nib on an iPhone) shows the document pageless and leaves the field as it is. Merged like every document field ("Merging": per key) |

| `comments` | object | comment threads by id (uppercase UUID): `text` (the comment), `created` (ISO 8601), `author` (optional; Nib writes none), `resolved` (bool, absent is false), `quote` (the text the comment marked when it was made, shown once that text is gone), `replies` (object by id: `text`, `created`, `author`). Records keep unknown fields; a record that is not an object, and a value of the wrong type, read as absent. A comment's anchor is the run field `comments` (below). Written only when there is a comment |
| `suggestions` | object | suggested edits by id (uppercase UUID): `created`, `author` (optional). The kind and place are on the runs (`suggestInsert`, `suggestDelete`, below), so a mark whose record is missing still works; records with no mark are dropped on save. Written only when there is a suggestion |

`page` and `page.margins` keep unknown fields; so do `header`, `footer`, `firstHeader` and `firstFooter`. A side out of range is rewritten as 72 on the next save, so a later reader that widens the range must raise `minReaderFormatVersion`. A `page` value that is not an object reads as absent.

Block fields:

| Field | Type | Notes |
|---|---|---|
| `id` | string | stable block id (uppercase UUID for new blocks) |
| `type` | string | below. Unknown types are kept, shown as their `text` (plain paragraph) and written back unchanged |
| `text` | string | the block's plain text, no trailing newline. A block holds one paragraph: newlines inside are line breaks (code blocks, equations) |
| `runs` | array | inline formatting, the `runs` of section 4 (`bold`, `italic`, `underline`, `strike`, `rgba`, `highlight`, `link`, `font`, `size`), UTF-16 offsets into `text`. `code: true` marks inline code, `equation: true` an inline equation (its text is the source). `font` is a font family name; Nib offers families that ship with iOS, iPadOS and macOS (`TextFonts.families`: Arial, Avenir Next, Baskerville, Charter, Courier New, Georgia, Gill Sans, Helvetica Neue, Menlo, Palatino, Times New Roman, Trebuchet MS, Verdana); absent is the system font. `size` is in points; absent is the block type's size |
| `runs[].comments` | array of strings | the ids of the comments over these characters (sorted). A comment over several paragraphs has a run in each. The editor keeps them on the text, so they move with edits: typing inside the range grows it, typing at either end does not, and deleting all of its text leaves the record (shown with its `quote`). Ids with no record in `comments` are dropped on save. Paragraph breaks and atomic blocks carry none |
| `runs[].suggestInsert`, `runs[].suggestDelete` | string | the id of a pending suggestion that inserted these characters, or that deletes them (they stay in `text` until it is accepted). Accepting an insertion or rejecting a deletion drops the field; rejecting an insertion or accepting a deletion removes the characters. PDF and Markdown export write the text without pending suggestions (insertions left out, deletions kept) unless the user picks Export as PDF with Suggestions. Word export and import carry them as tracked changes (`w:ins`, `w:del`), and comments as Word comments (`comments.xml`, replies through `commentsExtended.xml`, resolved as `w15:done`); Markdown drops both. Paragraph breaks and atomic blocks are never suggested |
| `indent` | int | nesting level of list items and paragraphs, 0 when absent (28 pt a level) |
| `align` | string | `left`, `center`, `right` or `justified`; absent is the type's (left; `equation` centred). Other values are kept and drawn left-aligned |
| `lineSpacing` | number | line height multiple, 0.5 to 5 (Single 1, 1.15, 1.5, Double 2); absent is the type's (1.15 for paragraphs, list items and quotes, 1 otherwise) |
| `spaceBefore`, `spaceAfter` | number | points above and below the block, 0 to 400; absent is the type's |
| `firstLineIndent` | number | points the first line starts further in than the block's indent, 0 to 400 |
| `hangingIndent` | number | points the lines after the first start further in than the block's indent (a hanging indent), 0 to 400 |
| `checked` | bool | `check` only |
| `collapsed` | bool | `toggle` only: the blocks after it with a larger `indent` are hidden |
| `rows` | array of arrays of strings | `table` only, row-major; every row has the same number of cells |
| `columnWidths` | array of numbers | `table` only: the columns' widths relative to each other, one positive number per column (Nib writes fractions that add up to 1); the table's width is shared in proportion. Absent, a count that is not the table's, or a value that is not a positive number: equal columns |
| `repeatHeader` | bool | `table` only: whether the first row repeats at the top of each page a split table continues on, in the page view and in print and PDF. Absent is true (a table of one row has nothing to repeat); Nib writes `false` only |
| `cellFormats` | array of arrays of objects | `table` only: each cell's formatting, row-major like `rows`. A cell object holds `runs` (the runs of `runs` above, UTF-16 offsets into the cell's text) and `align` (`left`, `center`, `right`, `justified`; absent is left; `justified` is kept and drawn left-aligned, other values too). A missing row or cell, `null` or `{}` is a plain cell; a value that is not an array of arrays reads as absent. Written only when a cell has formatting. Cell objects keep unknown fields |
| `asset`, `pixelSize`, `alt` | | `image` only: as the image object of section 4 |
| `language` | string | `code` only, informational |
| `sync` | object | merge lineage, written on save ("Merging"): `rev` (8 hex), `seq` (int, at least 1), `past` (array of `"<rev>.<seq>"`, newest first, at most 32; absent when empty), `h` (8 hex of the block's content without `sync`). A value of the wrong shape, or one whose `h` does not match the block (an older build edited the text and kept the field), reads as absent |
| `conflict` | object | on a block a merge kept next to another because both devices edited it: `of` (the other block's `id`), `from` (the saving device's name, optional). Removed when the user resolves it |

Types: `title` (the first block is the document's title, and the manifest `title` follows it on save; a later `title` block is a paragraph in the Title style), `subtitle` (the Subtitle style), `paragraph`, `heading1`, `heading2`, `heading3`, `quote`, `bullet`, `number` (numbered from the previous non-`number` block), `check`, `toggle`, `code`, `equation` (block equation source), `divider`, `table`, `image`, `toc` (table of contents, generated from the headings when drawn; stores nothing else), `columns` (reserved: `columns` is an array of block arrays; Nib keeps it and shows the columns' text), `pageBreak` (a manual page break: in the page view and in PDF export the block after it starts a new page; it stores nothing else and prints nothing; the editor shows it as a dashed line labelled Page break, and older readers keep it as an unknown type).

The paragraph fields apply to text blocks; atomic blocks ignore them. A value of the wrong type or out of range reads as absent. A document without them reads and draws as before they existed, so they need no version bump. The editor and the paginator (NibKit `NibTextLayout`) resolve them with one rule, `TextLayoutStyle.paragraphMetrics`.

Version history (`text/versions/<id>.json`, format `nib.text.version`, version 0): `{ "format", "formatVersion", "id", "created", "name" (optional), "reason": "auto" | "named" | "beforeRestore", "document": <the whole nib.text document> }`. Listing the folder is the index; a file that does not decode is skipped. Nib keeps an automatic version after a save when the newest one is 10 minutes old or more and differs, or the plain text length moved by 2,000 or more since it (and, the first time, the document as it was before the save); a named one on Name Current Version; a `beforeRestore` copy of the current document before a restore. Caps: 100 versions and 10 MB in the folder; over a cap the oldest automatic versions are removed first, named ones only when named ones alone are over, never the newest. Restoring makes the version's document current (a normal save) and never changes or removes later versions. Each device writes its own files (ids are UUIDs), so versions need no merge. A version's images are the package's `assets/`, which are never removed.

Search, export and older readers can read the document from `text` alone: the plain text of a document is the blocks' `text` joined with newlines, table cells joined with tabs.

### Merging

Two devices edit one document through iCloud Drive; each save, each settled file presenter message in an open document and each iCloud conflict version merges the other version into ours by block `id` (NibFormat `TextMerge`, pure).

- Base: an open document merges against the last `document.json` it read or wrote (a three-way merge), when the other file was made from it: the other file's `writes` include that version's newest write. Otherwise (iCloud put in place a version made from an older file), and for an iCloud losing version, there is no known base: the blocks' `sync` lineage decides instead, and every block either side has is kept.
- Writes: `writes` (document field, array of `"<run>.<seq>"`, newest first, at most 256) lists the write runs a version includes. Each editor session that changes the file has one run: its first write adds `<run>.1` at the front, later writes move it to the front with the next seq. A merge of a losing iCloud version that changes the file adds a run of its own, named from both versions' `writes` and the merged content (two devices merging the same pair write the same bytes); one that changes nothing but `writes` leaves the file as it is. A merge keeps both sides' runs at their highest seq, and when one side already includes the other's, that side's list exactly; when cut at 256, both sides' newest runs stay. Version B was made from version A when B holds A's newest run with a seq at least A's. Absent in older files; a base without it is used as it is.
- Lineage: on save, a block whose content (everything but `sync`) changed keeps its `rev` and bumps `seq` when this editor session started that `rev`; otherwise it gets a new random `rev`, `seq` 1, and the previous `"<rev>.<seq>"` goes to the front of `past`. A block without `sync` gets one on its next save. Version B includes version A when they share `rev` and B's `seq` is at least A's, or B's `past` holds A's `rev` with a `seq` at least A's. Two different contents with the same step (one version copied and marked on two devices) each include the other: the one with the smaller content hash is kept. A block the previous save lacks gets a new run on save, whatever stamp it brings; except a conflict copy the editor made when typing landed during a merge (it merges the typing onto the merge): that copy keeps its stamp, and its block is stamped over the version the typing was made on.
- Same content on both sides: one block. One side unchanged against the base, or included in the other's lineage: the other side's block. Both changed: merged field by field when a base is known (`text` and `runs` count as one field); a field changed differently on both sides, or no base and no lineage answer, is a conflict.
- Leading side: with a base, ours. Without one: the side that already holds everything of the other (merging changes nothing for it); when both or neither do, the side whose content (blocks without `sync`, fields without `writes`) has the smaller SHA-256 of its JSON. Both devices pick the same side and agree after one round. Below, "ours" means the leading side.
- Conflict: ours stays; theirs follows it with `id` `<id>.c<8 hex of its content>` (a repeated merge makes the same id, so it is added once) and `conflict`. A title block's copy becomes `heading1`. A copy whose lineage the block of `of` now includes is dropped (two devices typing in one block keep one copy, not one per round), and so is a copy whose lineage another copy of the same block includes (a newer version of it).
- Deleted on one side and unchanged on the other: gone. Deleted on one side and edited on the other: kept. Without a base, every block either side has is kept (a deletion on one device can come back).
- Order: the side that reordered the blocks both share leads (ours when both did, neither did, or there is no base); blocks only the other side has follow the block they followed there.
- Document fields (`page`, `comments`, `extra` and fields added later): merged key by key, objects recursively; a key both sides changed differently, or any difference without a base, keeps ours. Records (`comments`, each comment's `replies`, `suggestions`) merge by id like blocks: a record one side removed and the other changed stays (a reply to a comment the other device deleted brings the comment back), and a record map one side emptied, which is then not written, merges record by record.
- Keep Both on a conflict copy: the comment and suggestion marks it shares with another block get ids of their own (`<id>-<8 hex of the block id>`), their records copied, so the two paragraphs' comments and suggestions no longer act on each other. `formatVersion` and `minReaderFormatVersion` take the larger value.
- A table is one block (cells have no ids); so is `columns`.

### Switching kind

A library item switches kind in place from its tab menu: Document, Hybrid or Markdown note.

- `markdownTyping` (document field, optional): `true` Hybrid (Markdown typed formats as you type), `false` Document. Absent: the app's Markdown Typing setting. Merged like the other document fields.
- `defaultFont` (document field, optional string): the family new text takes, one of the run `font` families; set once when the document is made, from Settings > Editor > New Document Font (not for documents made from a template or an import, which keep their own fonts). Text typed into an empty paragraph gets it as its run `font`, so 1.1.0 readers need nothing new (1.0.0 opens such a document read-only, see Versions above). Absent, or a family the reader does not offer: the system font. Merged like the other document fields.
- Document to Markdown: the note is written beside the package under a free name (never replacing a file), then the package moves unchanged into `Kept/<uuid>/`, after `kept.json` is written:

```json
{ "format": "nib.kept", "notebookID": "<manifest id>", "packageName": "Biology.nibnote", "markdownPath": "Folder A/Biology.md",
  "markdownSHA256": "<hex>", "noteCreated": "<the note file's creation date>", "imagesFolder": "Folder A/Biology images",
  "images": { "image-1.png": "<hex>" }, "keptAt": "2026-12-09T21:00:00Z" }
```

- Markdown back to a document: an entry belongs to the note when it is recorded at the note's path with the note's creation date (within 2 s), or, for a note that moved, when the note's bytes are the recorded ones and the note recorded is not still at its own path with them. Unedited (same bytes): the package moves back unchanged, then the note goes if its bytes are still those, and only then the images the switch wrote if unchanged (a folder holding anything else, an iCloud placeholder included, stays), then the entry. Edited: the note converts as it reads, the formatting of paragraphs it did not change is put back from the kept document, the kept document becomes the version "Before Markdown" of the new package, and the entry goes to Recently Deleted (as a `notebook` item) when that version was written and every picture is in the new package; otherwise the entry stays.
- Entries never expire. Renaming or moving the note in Betternotes, or restoring it under another name, updates `markdownPath`. Deleting the note for good (from Recently Deleted, or its folder) moves the entries recorded at its path with its creation date to Recently Deleted; bytes alone never do. Entries whose note cannot be found stay.
- A document made from a note keeps the note's bytes in `text/markdown-source.md`; switching it back while its content (without `markdownTyping`) still has the recorded digest writes those bytes under the recorded file name, so the note is the same file.
- Notes outside the library (vaults) do not switch.

Version history: version 1 (`formatVersion` 1, `minReaderFormatVersion` 1) on 2026-12-11 for 1.1.0, with no change to the fields: 1.0.0 opens what 1.1.0 wrote read-only (Versions above). The notes below that an older reader "keeps" a field hold for reading and for 1.0.0's own unknown fields, not for run `font` and `size` or for comment and suggestion marks in paragraphs it edits: those it dropped, which is why version 1 exists. `defaultFont` added, still version 0: an older reader keeps the field and types new text in the system font. `markdownTyping`, `Kept/` and `text/markdown-source.*` added, `nib.text` still version 0: an older reader keeps the field, ignores the files and never looks in `Kept/`. Text documents added 2026-11-06, `nib.text` version 0. Paragraph fields (`align`, `lineSpacing`, `spaceBefore`, `spaceAfter`, `firstLineIndent`, `hangingIndent`) and run `font` and `size` in the editor added, still version 0. Page setup (`page`: paper, orientation, margins) added, still version 0. Headers, footers and page number fields (`page.header`, `footer`, `differentFirstPage`, `firstHeader`, `firstFooter`) added, still version 0. Page view as the default and `page.pageless` added, still version 0: an older reader keeps the field (unknown fields of `page` are kept) and shows the document in its default view. Named styles (Normal text, Title, Subtitle, Headings 1 to 3 as the types `paragraph`, `title`, `subtitle`, `heading1` to `heading3`; `subtitle` and `title` past the first block) added, still version 0: an older reader shows a `subtitle` as a plain paragraph and keeps its type. Table cell formatting (`cellFormats`) added, still version 0: an older reader keeps the field (unknown fields are kept) and shows the cells plain. Table column widths (`columnWidths`) and the repeated header row (`repeatHeader`) added, still version 0: an older reader keeps both fields and shows equal columns with no repeated header. Block type `pageBreak` added, still version 0. Comments (`comments` and the run field `comments`) added, still version 0: an older reader keeps both (unknown fields are kept) and shows no comments. Block merge (`sync`, `conflict`, document `writes`; losing iCloud versions merged instead of copied) added, still version 0: an older reader keeps the fields as unknown fields and writes them back. Suggested edits (`suggestions`, run fields `suggestInsert` and `suggestDelete`) added, still version 0: an older reader keeps them and shows the suggested insertions and deletions as plain text. Version history (`text/versions/`) added: an older reader ignores the folder and keeps it.

## 12. Audio recordings

A notebook can hold audio recordings (Record and the sidebar's Audio tab). They live in their own folder, next to the notebook files, and nothing in sections 1 to 11 changes: the manifest gains no field, `formatVersion` and `minReaderFormatVersion` stay as they are, and a reader that does not know this section keeps the folder untouched (it copies, duplicates, locks, backs up and exports it with the rest of the package, because all of those work on whole packages). Code: `NibKit/Sources/NibFormat/AudioRecordings.swift` (model and sync mapping), `NibStore/NotebookPackage+Audio.swift` (files), `NibStore/RecordingStaging.swift` (recordings in progress).

```
Biology.nibnote/
  audio/recordings.json            the recording list (format nib.audio)
  audio/recordings.prev.json       previous list, copied before each write
  audio/<recordingID>.m4a          one recording: AAC-LC in MPEG-4
  removed/audio/<recordingID>.m4a  a deleted recording, kept like removed pages
```

### Audio files

`audio/<recordingID>.m4a` is AAC-LC in an MPEG-4 container, mono, at the input's sample rate (44.1 or 48 kHz), about 64 kbit/s (about 29 MB an hour). Any reader that plays `.m4a` plays it; nothing Nib-specific is inside. A file is written once, atomically, when its recording is finished, and never modified afterwards (rename and the time links only change `recordings.json`).

While recording, Nib writes the audio outside the package (below, "Recordings in progress") and moves it in when the recording stops. So a synced or copied package never holds a half-written recording, and a locked package never holds unsealed audio.

### `audio/recordings.json` (format `nib.audio`, version 0)

```json
{
  "format": "nib.audio",
  "formatVersion": 0,
  "minReaderFormatVersion": 0,
  "recordings": [
    {
      "id": "5E0B7A2C-0000-4000-8000-000000000001",
      "title": "Recording 1",
      "file": "audio/5E0B7A2C-0000-4000-8000-000000000001.m4a",
      "createdAt": "2026-11-07T10:15:00Z",
      "duration": 1206.42,
      "spans": [
        { "start": 1794046500.125, "offset": 0, "duration": 600.5 },
        { "start": 1794047400.780, "offset": 600.5, "duration": 605.92 }
      ],
      "pageMarks": [
        { "t": 0, "pageId": "A1B2C3D4-0000-4000-8000-000000000001" },
        { "t": 412.5, "pageId": "C3D4E5F6-0000-4000-8000-000000000002" }
      ],
      "sha256": "9f86d081884c7d65..."
    }
  ]
}
```

| Field | Type | Notes |
|---|---|---|
| `id` | string | stable; new ids are uppercase UUIDs. The file name stem |
| `title` | string | shown in the Audio tab; Rename changes only this |
| `file` | path | `audio/<id>.m4a` |
| `createdAt` | ISO 8601 UTC | when recording started |
| `duration` | number | seconds of audio in the file |
| `spans` | array | the stretches of wall-clock time the file holds, in order; one per Record or Resume. `start` is Unix time in seconds (fractional, like `createdAt` of `nib.ink` strokes), `offset` is where the span begins in the audio, `duration` its length in seconds |
| `pageMarks` | array | optional. `{t, pageId}`: from audio time `t` on, the user was on page `pageId` (the first entry is the page Record was pressed on). Drawn as dots on the timeline; tapping one plays from there and shows that page |
| `sha256` | string | optional. Lowercase hex SHA-256 of the plain audio file |

Every object keeps unknown fields, and unknown recordings fields are written back unchanged (section 2, Versioning).

### Writing in sync with the audio (stroke-to-time links)

Nib does not store a list of strokes per recording. Every PencilKit stroke already carries the time it was drawn (`PKStrokePath.creationDate`, `createdAt` in `nib.ink`), in the ink file itself, so the link survives copy, paste, moving with the lasso, export and import, and needs no stroke ids (section 1). A stroke drawn at wall-clock time `d` is linked to audio time

- `offset + (d - start)` when `d` falls inside a span;
- the end of the previous span when `d` falls in a pause between two spans (the stroke appears where recording resumed);
- nothing when `d` is before the first span or after the last one: the stroke was not written during this recording and Note Replay shows it as it is.

Replay at audio time `t` shows the linked strokes whose audio time is `<= t` normally and those still to come faded; unlinked strokes are always shown. `pageMarks` let replay turn to the page being written on. A stroke erased and redrawn gets the new time; a stroke split by the pixel eraser keeps its original time (PencilKit keeps the path's date).

### Recordings in progress (outside the package)

```
<app>/Library/Application Support/Nib/Recording/<recordingID>/
  audio.aac        AAC-LC in ADTS frames, appended while recording
  recording.json   notebook id, package path, title, spans and page marks so far
```

ADTS is self-framing: if the app is stopped, killed or the device loses power mid-recording, every complete frame already written is playable (about 23 ms per frame are at risk). `recording.json` is rewritten (atomically) at every span and page change and every 10 s. The folder has file protection `completeUnlessOpen`, so recording continues with the screen locked, and it is excluded from backups.

Finishing (on Stop, or on the next launch for a recording that was interrupted): the ADTS frames are remuxed without re-encoding into `.m4a`, the duration is read from the result (the last span is cut to it), the file is written into the package with `PackageIO.writeFile`, then `recordings.json`; then the staging folder is removed. A recording whose notebook cannot be found or is locked and not unlocked stays in staging and is offered again the next time that notebook opens. If remuxing fails the ADTS file itself is written into the package as `audio/<id>.aac` (any `file` path is accepted).

### Writing rules

1. `recordings.json` is rewritten whole and atomically, with the previous copy in `recordings.prev.json`; readers fall back to it when `recordings.json` does not decode.
2. Before replacing it, compare its hash with the hash seen when it was read. If it changed, merge: the union of recordings by `id`; for a recording both sides know, the side that edited it in this session wins its `title`; a recording this side deleted stays deleted.
3. Audio file first, then `recordings.json`. An `audio/<id>.m4a` (or `.aac`) that no entry lists is a recording that was added when the writer stopped: readers list it as `Recovered Recording` with its duration read from the file, and write the entry with the next list write.
4. Deleting moves `audio/<id>.m4a` to `removed/audio/<id>.m4a` after writing the list without it; nothing is deleted. An entry whose file is in `removed/audio/` and not in `audio/` was being deleted: readers drop it.
5. A file that is still an iCloud placeholder is listed with its entry and plays once downloaded.

### Locked notebooks

A locked notebook (section 8) seals `audio/recordings.json`, every audio file and `removed/audio/` like every other file. A recording of a locked notebook is played from memory after opening the envelope; no plain copy is written to disk. Its staging folder (in progress) is plain on disk but protected by file protection and never synced or backed up; it is sealed into the package on finish. Exporting one recording (Share > Export Audio) writes a plain `.m4a` to a temporary folder for the share sheet, as PDF export does for pages.

### Export

| Export | Audio |
|---|---|
| Nib (the `.nibnote` package) | included: the whole package, recordings and list |
| PDF, Image, Nib Ink | not included |
| One recording (Audio tab, a recording's `...` > Export Audio) | the `.m4a` file, named after its title |

Version history: audio added 2026-11-07, `nib.audio` version 0.

## 13. Study sets (`kind: "studySet"`)

A study set is a deck of flash cards: each card has a front and a back made of typed text, handwriting, an image, or a mix, plus its spaced repetition state. Like whiteboards and text documents (section 9) it is a `.nibnote` package, so the library lists, renames, moves, duplicates, trashes, restores, locks, backs up and exports it with the notebook code, unchanged. Code: `NibKit/Sources/NibFormat/StudySet.swift` (model, scheduler, merge), `NibStore/StudySetPackage.swift` (files).

```
Spanish.nibnote/
  manifest.json                  kind "studySet"; one preview page
  cards/set.json                 the cards and their schedule (format nib.studyset)
  cards/set.prev.json            previous version, copied before each write
  cards/ink/<sha256>.nibink      handwriting of one card side (Nib's ink file, section 15), content-addressed, never modified
  assets/<sha256>.<ext>          images of card sides, shared rules of section 1
  thumbs/<pageID>.png            the library cover (a stack of cards with the title), cache
```

The manifest follows section 9: `kind` is `studySet`, `pages` holds one preview page (612 x 792, blank paper, `inked: false`) whose thumbnail is the set's cover. `minReaderFormatVersion` of the manifest stays 0 for the reasons in section 9: an older reader sees a notebook with one blank page and the cover; it can only add ink to that page, which a study set ignores and keeps. When the manifest is not readable (iCloud placeholder, locked without the key), the `cards/` folder marks the kind.

### `cards/set.json` (format `nib.studyset`, version 0)

```json
{
  "format": "nib.studyset",
  "formatVersion": 0,
  "minReaderFormatVersion": 0,
  "startWith": "back",
  "shuffle": true,
  "cards": [
    {
      "id": "3F2A...",
      "createdAt": "2026-11-07T10:00:00Z",
      "front": { "ink": "cards/ink/5d1c....nibink" },
      "back": { "text": "Makes ATP", "image": "assets/9f86....png" },
      "source": { "notebookID": "6F1C...", "pageID": "A1B2...", "title": "Biology", "pageNumber": 3,
                  "rect": { "x": 72, "y": 140, "w": 210, "h": 64 } },
      "review": { "ease": 2.36, "interval": 6, "repetitions": 2, "lapses": 1,
                  "due": "2026-11-13T00:00:00Z", "lastReviewed": "2026-11-07T10:05:00Z" }
    }
  ]
}
```

| Field | Type | Notes |
|---|---|---|
| `cards` | array | in the order the set shows them |
| `startWith` | `"front"` or `"back"` | optional, default `front`: the side a study session shows first. Unknown values are kept |
| `shuffle` | bool | optional, written only when `true`: study sessions shuffle the order |

Card fields:

| Field | Type | Notes |
|---|---|---|
| `id` | string | stable card id (uppercase UUID for new cards) |
| `front`, `back` | side | below; `{}` is an empty side |
| `createdAt` | ISO 8601 | |
| `source` | object | optional: where the card was made from (lasso > Create Card). `notebookID` is the notebook's manifest id and `pageID` the page id, which lead back to the page across renames and moves; `title` and `pageNumber` are what they were when the card was made (shown when the notebook is gone); `rect` is the selection on the page in page points |
| `review` | object | optional, absent on a card never studied. Below |

Side fields (all optional; a side may have any mix):

| Field | Type | Notes |
|---|---|---|
| `text` | string | typed text, drawn centred on the card; omitted when empty |
| `ink` | path | `cards/ink/<sha256>.nibink`: Nib's ink file (section 15) of the side's engine strokes in card face coordinates, a 480 x 320 point space (3:2), origin top-left. Readers scale it to the card they draw. The side editor draws with the Nib Ink ball pen. In the app every read and write of card ink goes through `App/StudySets/CardInk.swift`. Sets made by older builds name `.pkdrawing` files (PencilKit data): Nib does not read them (the side shows no handwriting), and a side saved without new ink keeps its path; the file is never removed (no converter). A file that is not a sound `.nibink` reads the same way |
| `image` | path | `assets/<sha256>.<ext>`, drawn aspect-fit under the text and the ink |

Ink files and images are content-addressed and written once, before `set.json` refers to them, so a sync conflict on `set.json` never involves them. A writer does not delete ink files or images that no card refers to (another device's `set.json` may still refer to them); they are a few kilobytes each.

Review fields (SM-2, see below):

| Field | Type | Notes |
|---|---|---|
| `ease` | number | SM-2 easiness factor, at least 1.3; 2.5 for a new card |
| `interval` | int | days from the last answer's day to `due` |
| `repetitions` | int | Knew It answers in a row; 0 after Still Learning |
| `lapses` | int | times a known card became Still Learning again |
| `due` | ISO 8601 | the start (local midnight) of the day the card is due |
| `lastReviewed` | ISO 8601 | the last answer |

A card's progress is derived: no `review` is New, `repetitions` 0 is Still Learning, otherwise Knew It.

### Scheduling (SM-2)

Nib schedules cards with SM-2 (P. Wozniak, 1990), with two answers. Knew It is SM-2 quality 4, Still Learning quality 2. After Knew It: `repetitions` + 1; `interval` 1 day for the first, 6 for the second, then the previous interval times `ease`, rounded (and at least one more day than before). After Still Learning: `repetitions` 0, `interval` 0 (due again today), `lapses` + 1 if the card was known. `ease` becomes `ease + 0.1 - (5 - q) * (0.08 + (5 - q) * 0.02)`, at least 1.3 (Knew It leaves it as it is, Still Learning lowers it by 0.32, at most once per card per study session). `due` is local midnight of the day `interval` days after the answer's day, so a card answered late at night is due all of its day.

Why SM-2: it is small, public, deterministic and well understood; it needs only the four numbers above per card, so the file stays readable and another app can continue the schedule. FSRS schedules better with many reviews, but its parameters are fitted to a person's history and it expects four answer grades; with two answers and an offline app, SM-2 is the honest fit. A later version may add FSRS fields next to these (unknown fields are kept).

A study session (Smart Learn) shows the due cards, soonest first, then the new cards in set order; Practice All shows every card that is not empty. A Still Learning card goes to the end of the session's queue until it is known. Both kinds of session write each answer into `review`.

### Writing rules

1. `set.json` is rewritten whole and atomically after its previous copy is saved as `set.prev.json`; readers fall back to `set.prev.json`, read-only, when `set.json` does not decode. A missing `set.json` is an empty set.
2. Before replacing it, the writer compares its hash with the one seen at the last read or write. If it changed, the writer merges three ways (base: what it read; ours; theirs: the file now) and writes the result: a card only one side changed takes that side's version; a card both changed takes ours, but if we only studied it their content edits are kept, and the `review` with the later `lastReviewed` wins; a card deleted on one side stays deleted unless the other side changed it; new cards of both sides are kept, theirs placed after the card that precedes them in their order. `startWith` and `shuffle` take ours if we changed them. A file that is a placeholder or does not decode is never written over.
3. Files (ink, images) first, then `set.json`, then the manifest when the title changed.
4. A `set.json` whose `minReaderFormatVersion` is above the reader's, or whose `format` is not `nib.studyset`, opens read-only.

### Search, lock and export

- Library search indexes each card's front and back text as one entry on the preview page (the title stays a title match). Handwriting on cards is not indexed yet.
- A locked study set (section 8) seals `cards/set.json`, `cards/set.prev.json`, every ink file and image like every other file; readers go through the lock layer.
- Export in Nib format copies the package (as for notebooks). Export as CSV writes one row per card: front text, back text (sides without text are empty cells; handwriting and images are not in the CSV).

Version history: study sets added 2026-11-07, `nib.studyset` version 0. Later, new card ink is `.nibink` (section 15). No version change: `ink` is a path and its extension names the format; an older reader that meets a `.nibink` side shows it without handwriting and never rewrites the file (content-addressed).

## 14. Nib engine strokes (`nib.stroke` version 1)

Nib links no PencilKit and reads or writes no PencilKit data. This section stays as the per-stroke layout of a `nib.ink` export (section 7: ink identifier, random seed tag, point sizes and mask), which `NibDrawing.nibInkDocument` writes and `NibDrawing.fromNibInk` reads straight from and into Nib's own model. Older builds stored the same layout inside `PKDrawing` pages.

Since format version 3 notebook pages store engine strokes in Nib's own ink file (section 15) and nothing else: a page saves only its engine strokes, and a PencilKit stroke left on a page (drawn with Nib Ink off, pasted from a whiteboard) is not stored. What follows is the tagged PencilKit form, which whiteboards, study cards and the notebook surfaces not yet moved to Nib's own page model still hold in memory (Nib's own model replaces it; notebook pages are held as `NibDrawing`, decoded straight from section 15's file); no file stores it any more (whiteboard tiles and study card ink are section 15 files too). Nib draws some tools with its own stroke engine instead of PencilKit (first the Ball Pen on notebook pages). Their strokes were stored inside the page's ink file (`ink/<pageID>.pkdrawing`), as PencilKit strokes that carry a tag. Nothing else in the package changes, so the change is additive: every reader that opens a version 0 notebook keeps working, and a reader that does not know the tag draws these strokes as PencilKit monoline strokes of the same centre line and width (nearly the same look).

### The tag

A stroke is an engine stroke exactly when all of these hold:

- its ink is `com.apple.ink.monoline`, or `com.apple.ink.pen` (PencilKit's `dataRepresentation()` writes a monoline stroke under the pen ink identifier, so a saved and reloaded engine stroke reads back as pen; it renders the same);
- it has no mask, or it has one and the mask flag below;
- its `randomSeed` (a UInt32, kept by PencilKit's own encoding and by `nib.ink` export, section 7) is `0x4E1B0000 | version << 8 | tool`, where `version` is the engine stroke format version (1) and `tool` is the engine tool code: `1` Ball Pen. Other codes are reserved; a reader that meets an unknown version or tool code treats the stroke as a plain PencilKit stroke.
- a dashed or dotted stroke (pen Stroke Settings) is tagged `0x4E1B0000 | (0x80 | step) << 8 | kind << 5 | tool` instead: bit 15 set, `step` (0 to 127) the pattern's size `0.1 x 1.05^step` page points, `kind` `1` dashed (2.89 sizes of centre line on, 3.92 off, so a dash shows 3.89 sizes long with its round caps), `2` dotted (a round dot every 1.94 sizes) or `3` dash-dotted (2.89 sizes on, 2.5 off, 0.01 on, 2.5 off, so a dash and a round dot in turn), `tool` the tool code (5 bits; only the pens, codes 1 to 3, use this layout: any other code is not an engine tag, so 4,608 of the 2^32 seed values read as dashed tags: 128 steps, 3 kinds, 3 pens, with or without the mask flag and the shape flag below). The points are the whole line; only the pattern's on parts are drawn, measured along the fitted centre line from the stroke's first point, which is always the start of a dash. A reader without this layout sees an unknown version and draws the stroke solid.
- a masked engine stroke (eraser masks) sets bit 7 of the tool byte in either layout (`0x80 | tool`, or `0x80 | kind << 5 | tool` dashed) and carries the stroke's `mask`: the part left visible, with PencilKit's meaning (stroke space, non-zero fill, PencilKit's 0.01 pt grid). The engine draws the stroke's full geometry and shows it only inside the mask (the ink's coverage times the mask's, the same edge ramp; the pencil's graphite likewise, per pixel as it is laid); every point stays stored, so the erased ink is kept. Writers apply the stroke's transform to its points and its mask together. The flag without a mask is an engine stroke without a mask. A reader without the flag sees an unknown tool code and a masked stroke, and PencilKit draws it as a monoline with the same mask, so nothing erased comes back (an older Nib build with Nib Ink on may also convert it at page load into pen pieces along its visible ranges and save those; no compatibility with such builds is kept: existing notes were test data).

- a snapped ink shape's stroke (Draw Shape and Draw and Hold, every dash of a dashed shape included) sets bit 4 of the tool byte in either layout (`0x10 | tool`, or `0x80 | 0x10 | tool` masked, or `kind << 5 | 0x10 | tool` dashed). Settings > Pen Gestures > Erase Shapes and Highlighter off keeps such strokes from the eraser and from Scribble to Erase. Bit 4 is free in both layouts: the tool codes in use are 1 to 5 (bits 0 to 2), the mask flag is bit 7 and the dash kind bits 5 and 6, so tool codes stay below 16. Writers keep the bit on every stroke made from a marked one (eraser pieces, moves, copies). A reader without the bit sees an unknown tool code and draws the stroke as a plain PencilKit monoline (solid, for a dashed one). A PencilKit stroke (not an engine stroke) snapped into a shape carries `0x4E1C53` in the upper 24 bits of its random seed instead (its low byte stays its own; the mark is set as the snap makes the stroke, so a pencil shape's grain follows the marked seed from the start); it is not an engine tag. A stroke drawn by an older build has no mark and counts as ordinary ink.

The monoline ink does not use its random seed, so the tag changes nothing in how PencilKit draws the stroke. A PencilKit stroke whose random seed happens to match (a chance of 1 in 2^32 per monoline or pen stroke) is drawn by the engine as an even-width line along its points.

### Points (version 1)

The path's control points (`PKStrokePath` subscript, not the interpolated points) are the engine's shaped centre line after input filtering and stabilisation, one per accepted Pencil sample:

| Field | Meaning |
|---|---|
| `location` | centre line point, stroke space (apply the stroke's `transform` for page space) |
| `timeOffset` | seconds since the stroke began |
| `size` | `r + 2` points square, so PencilKit's monoline draws the same width (measured on macOS 27.2: monoline renders `2 * size - 4` points wide); the engine's radius is `size.width - 2` (`EngineInk.radius(pencilKitSize:)`) |
| `force`, `azimuth`, `altitude` | the Pencil's raw values for the sample (late estimated values applied) |
| `opacity` | 1 |
| `secondaryScale` | the nib's minor over major axis (1, round, unless noted): the Fountain Pen's (code 2) flat nib, and a Brush Pen (code 3) stroke converted from PencilKit's brush ink, whose elliptical nib it keeps (0.25). With a value under 1 the radius is the major semi-axis, the major axis lies across the angle in `azimuth`, and the minor axis along it; every other tool reads 1 |

Colour is the ink colour (sRGB, alpha included). Geometry is derived, not stored: version 1 fits quadratic pieces to the points greedily from the first point, in order (`QuadFitter`, NibStroke). A piece grows one point at a time while its least-squares quadratic through its first and last point stays within 0.05 pt RMS and 0.1 pt of every point, with the radius within 0.05 pt, at most 24 points and 8 pt of chord; the next piece starts at the last point of the one before (pieces join continuously, not always smoothly). The derivation is deterministic, so a page renders the same everywhere and the live stroke ends exactly as the stored one. (Before any release, version 1 used one piece per point with chord midpoints as ends; nothing was shipped with it, so the version stayed 1.) The stroke is the area swept by a circle of radius `r(t)` along those pieces (round ends and joins). A future version may change the derivation; a reader always derives with the version written in the tag.

### Order and rendering

Writers keep engine strokes before PencilKit strokes in a page (each group in drawing order), and draw them under the PencilKit ink. Exports draw them as vector paths (PDF) or as anti-aliased renders of the same geometry (images, thumbnails); Editable PDF writes them as ink annotations of their centre line and width.

### Editing rules

- Lasso moves and resizes set the stroke's `transform` (the radius scales with the square root of the transform's determinant); recolouring changes the ink colour. Both keep the tag.
- The stroke eraser removes an engine stroke and the Standard eraser cuts it into tagged strokes made of the remaining points. The Precision eraser masks it: it cuts the swept area out of the stroke's mask (without one, out of the box of its points grown by four times the largest radius plus 8 pt, in stroke space) and sets the mask flag; every point stays stored. The swept area is written as line polygons around the eraser's circles, at most 0.02 pt past them (a polygon at each eraser point and a band along each step), since PencilKit flattens curves itself. A stroke with none of its ink left showing, or whose region would be thinner than 0.05 pt or smaller than 0.25 square points, is deleted instead (PencilKit drops an empty mask, and the whole stroke would show again). On a dashed or dotted stroke only the drawn ink counts (an eraser that touches only a gap changes nothing), and cut pieces keep their dashes in place: a piece starts at a dash of the stroke it came from (one that would start in a gap starts at the next dash), and the rest of a dash the eraser cut into is stored as its own solid stroke. A masked stroke without the mask flag (written by an older Nib that erased it with PencilKit's bitmap eraser) is no longer an engine stroke and is drawn by PencilKit with its mask, so nothing erased comes back. A stroke with the mask flag keeps its mask through every edit: the partial erasers' pieces keep it, and the stroke eraser removes it only where its visible ink is touched.

### Conversion of existing notebooks (designed, not built)

When the engine covers every tool, Nib converts PencilKit ink to engine strokes when a notebook opens. Plan: take a snapshot of the package first (section 5, reason `ink-conversion`), then rewrite each page's ink file with every stroke whose ink the engine supports as a tagged stroke (control points kept, widths mapped per tool), leave strokes it cannot convert (masked strokes, inks without an engine tool) as they are, write the manifest last with `inkEngineVersion` on each converted page, and never convert a page that is read-only, locked without its key, or newer than the reader. The page stays a valid PencilKit drawing throughout, so a reader that does not know engine strokes still shows it. A later step may move engine strokes to their own file (`ink/<pageID>.nibink`, binary columns of the `nib.ink` point fields); that step bumps `formatVersion` and is out of scope here.

Version history: engine strokes added 2026-11-07, engine stroke format version 1, no change to `nib.notebook` `formatVersion` (additive inside the ink file).

## 15. Nib ink file (`.nibink`, version 1)

Nib's own binary ink file. The codec is `NibKit/Sources/NibInkFile` (`NibInkFile.encode`, `decode`, `decode(_:visibleIn:)`, `header`, `isNibInk`; no PencilKit, no UIKit or AppKit). Notebook pages store `ink/<pageID>.nibink` (section 1; app: `PageInk` in NibInk, the store's check in `NibStore/InkCheck.swift`). Whiteboard tiles (`boards/<id>/ink/<tx>_<ty>.nibink`, section 10; `BoardInkTiles`) and study card ink (`cards/ink/<sha256>.nibink`, section 13) are this file too, in board points and card face points.

One file holds the engine strokes of one page (or one whiteboard tile, or one card side), in drawing order: a small uncompressed header with a colour table and a stroke directory, one body of stroke records (one LZFSE block when that is smaller), and a CRC32C.

### The grid

Every value is stored as an integer on a fixed grid (`InkGrid`, NibStroke). Writers snap once; decoded values are on the grid, so writing them again gives the same bytes.

| Channel | Unit | Notes |
|---|---|---|
| x, y, radius | 0.01 pt | page points, origin top left, y down; magnitudes up to 2^40 units; radius never below 0 |
| t | 0.1 ms | seconds since the stroke began |
| force | 0.001 | floored as PencilKit keeps it (`PencilGrain.storedForce`), 0 for none |
| altitude | (pi / 2) / 65535 | step index 0 to 65535 |
| azimuth | 2 pi / 65535 from -pi | step index 0 to 65534 |
| nib ratio | 1 / 65535 | u16 |
| colour | 1 / 255 | RGBA8, straight sRGB, `round(c x 255)` |
| creation time | 1 ms | since 2001-01-01 |
| mask coordinates | 0.01 pt | |

**Pose by tool** (`InkGrid.pose(for:)`): the pencil (5) stores force, altitude and azimuth; the fountain pen (2) stores only azimuth, which holds its nib angle; the ball pen (1), brush (3) and highlighter (4) store none. A channel that is not stored reads force 0, altitude pi / 2, azimuth 0.

### Byte layout

All fixed-width integers are little endian. `uv` is unsigned LEB128 (at most 10 bytes, no bits past 64). `sv` is zigzag then LEB128: `(v << 1) ^ (v >> 63)`.

```
File
  0   4  magic            "NIBI" (4E 49 42 49)
  4   1  formatVersion    1
  5   1  minReaderVersion 1
  6   2  flags            bit 0: the body is one LZFSE block (Apple Compression, COMPRESSION_LZFSE); others 0
  8   uv strokeCount
      uv colourCount, then colourCount x u32 RGBA8 (r in the low byte, then g, b, a)
      directory, strokeCount x:
          uv recordLength                     bytes of this stroke's record in the decompressed body
          sv minX, sv minY, sv maxX, sv maxY  whole points: floor of the minimum and ceil of the maximum of
                                              x - r, y - r, x + r, y + r over the stroke's stored points
      uv bodyLength                           decompressed; at most 64 MB
      uv storedLength                         as stored (equal to bodyLength when bit 0 is clear)
      body                                    storedLength bytes: the stroke records, in order, back to back
      u32 crc32c                              of every byte before it

Stroke record
      u8 tool                                 1 ball, 2 fountain, 3 brush, 4 highlighter, 5 pencil (EngineTool)
      u8 flags                                0 mask, 1 shape, 2 dash, 3 radius constant, 4 pose constant,
                                              5 nib ratio present, 6 pose present, 7 extensions follow
      uv colourIndex                          into the colour table
      [u16 nibRatio]                          flag 5, x 65535 (only for a ratio below 1)
      [u8 dashStep, u8 dashKind]              flag 2: StrokeDash.Pattern step 0...127, kind 1 dashed, 2 dotted,
                                              3 dash-dotted (the same kinds and patterns as section 14's tag)
      sv createdMs                            the first record: ms since 2001-01-01; the others: the difference to
                                              the record before
      uv n                                    points, at least 1
      x   sv x0, sv (x1 - x0), then n - 2 x sv second difference (x[i] - 2 x[i-1] + x[i-2])
      y   same
      t   same, t0 is normally 0
      r   flag 3: one sv; else sv r0, then n - 1 x sv first difference
      pose: the stored channels (all three with flag 6; azimuth only for a fountain pen without flag 6;
            none otherwise), in the order force, altitude, azimuth:
          flag 4: one sv per stored channel
          else    force and altitude: sv first value, then n - 1 first differences;
                  azimuth: sv first value, then n - 1 first differences wrapped into -32767...32767
      mask, flag 0:
          uv opCount, opCount x u8 op (0 move, 1 line, 2 quad, 3 cubic, 4 close; the first is a move),
          then every point of every op in order (quad: control, end; cubic: control 1, control 2, end) as
          sv dx, sv dy from the point before (the first from 0, 0); non-zero fill
      extensions, flag 7:
          uv blockCount (at least 1), then blockCount x (uv length, length bytes)
```

### Rules

- **Transforms are baked in.** A writer stores the stroke's page-space points (`EngineStroke.pagePoints`: the transform applied, the radius scaled by its mean scale, a flat nib's angle turned), its mask in page space (the mask path through the transform) and its dash with the transform's scale in the pattern's size, rounded to its step (as `EngineInk.storedDash`). Readers get identity transforms.
- **Width is derived:** `2 x median radius / BallPen.widthFactor` (the radius in the middle of the sorted radii, index n / 2), as section 14.
- **Constant channels once:** flag 3 when every radius is equal, flag 4 when every stored pose channel is constant (a single-point stroke sets both).
- **The pose flag** is set by writers for the pencil only; a fountain pen stroke stores its azimuth without it. A reader honours the flag on any tool.
- **Strokes without points are not written.** A mask with no elements is written as it is (opCount 0) and reads back as an empty mask: the stroke shows nowhere. Writers delete a fully erased stroke instead (section 14), so this only keeps a damaged state from showing erased ink again.
- **Extension blocks** are opaque bytes per stroke; readers keep them and write them back unchanged. No kinds are defined yet.
- **Creation time** is kept to the ms (section 12's audio links read it).
- **The body is compressed** only when LZFSE makes it smaller; flag bit 0 says which.
- **Readers refuse** (`NibInkFile.Failure`):
  - wrong magic (`notNibInk`);
  - a file shorter than its header says (`truncated`);
  - a CRC32C mismatch (`checksum`);
  - `minReaderVersion` above 1 (`newerVersion`); a higher `formatVersion` with `minReaderVersion` 1 reads;
  - anything else (`corrupt`): unknown file flags, bytes after the CRC, unknown tool codes or dash kinds, a colour index past the table, record lengths that do not add up to `bodyLength`, a record longer or shorter than its fields, a varint past 64 bits, a point or op count larger than the record could hold, a value off the grid's range, a compressed body that does not decode to exactly `bodyLength` bytes.
  - A page whose file is refused is read-only, never written over (section 6 rule 7).
- **Partial reads:** the directory gives every stroke's bounds before the body, so `decode(_:visibleIn:)` decodes only the records whose bounds meet a rect (the body is still decompressed whole).

Measured on a Mac (Release, real Pencil input replayed through StrokeBuilder): a light page of 48 strokes is 5,921 B, encodes in 0.12 ms and decodes in 0.23 ms; a dense page of 500 strokes is 120,307 B, 3.5 ms and 3.7 ms. Reading the header with its CRC check takes 0.06 ms for the dense page.
