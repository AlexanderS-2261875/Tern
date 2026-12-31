<p align="center"><img src="Support/icon.png" width="128" height="128" alt="Tern icon"></p>

# Tern

A small native macOS code editor for Python, web and RDF work. Swift, AppKit and SwiftUI, with no dependencies.

<p align="center"><img src="docs/editor.png" width="820" alt="A Python file open in Tern, with the project's files beside it"></p>

- **[Python](#python-and-uv)** with completion, checks and the right uv environment for each file
- **[Notebooks](#notebooks)** that run in the same window, no browser needed
- **[Graphs](#graphs)** from formulas with Python ranges, typeset as you type
- **[RDF](#rdf)** with checks, prefixes that declare themselves, and the graph beside the text
- **[PDFs](#pdf)** with highlighting, drawing and forms, and **[pictures](#pictures)** down to the pixel
- **[On the iPad](#ipad)**: write on your PDFs with the Pencil, and find it in the same files on the Mac
- **[Video and audio](#video-and-audio)** in a player made for lectures: speed, subtitles, repeats and times in your notes
- **[Tab groups](#tab-groups)**: name, color and fold away the tabs that belong together
- **[Windows](#windows)**: drag a tab out to give it a window of its own
- **[Projects](#projects)**, a [terminal](#terminal), [Markdown](#markdown) pages and [plugins](#plugins) for Docker, Supabase, Vercel and Tailscale

## Install

Download `Tern.zip` from the [latest release](../../releases/latest), unzip it and drag `Tern.app` to Applications.
It needs macOS 15 or later on Apple silicon. The app is not notarized, so the first time macOS will refuse to open
it: allow it under System Settings › Privacy & Security › Open Anyway.

## Build

```bash
./build.sh
```

This makes `.build/Tern.app` (open the folder with `open .build`); drag it to Applications to install it. Run the tests with `swift test`.

The `prod` branch is the stable version and `main` the next one, tested but newer. Other branches are work in progress.

## Python and uv

Each Python file gets its environment the way uv would choose it:

1. Inline script metadata (`# /// script`): uv runs the file in its own environment.
2. An environment you picked by hand for that project, until you choose Automatic again.
3. The nearest `pyproject.toml` with a `[project]` table. Workspace members use the workspace root's `.venv`.
4. The nearest `.venv`, `venv` or `env` in a parent folder.

Switching tabs switches environments. ⌘R saves and runs with `uv run`, or with the environment's own Python outside a project.

Completion, checks and navigation come from [ty](https://docs.astral.sh/ty/), started with `uv tool run ty server`, one
per project and environment. Formatting uses Ruff the same way. uv downloads both the first time they are needed.
If ty cannot start, Tern falls back to checking syntax and imports with an installed Python.

Ruff also lints as you type: unused names, undefined names, risky defaults and the like. A project with its own Ruff
settings gets exactly those; otherwise Tern uses `E4,E7,E9,F,B,PLE`. Each problem is underlined and written after its line.

None of these run the code in the opened folder; pressing Run does.

| Action | Keys |
| --- | --- |
| Complete | as you type, or ⌃Space; Return or Tab accepts |
| Go to definition | ⌘-click or ⌘B |
| List usages | ⌘-right-click or ⇧⌘B |
| Go back | ⌥⌘← |
| Go to symbol in file | ⇧⌘O |
| Rename everywhere | ⇧⌘R |
| Format file | ⌥⌘L |

⇧⌘F searches all files of the opened folder for a text, upper and lower case alike, and ⌘P opens a file by name.

## Projects

Open as many folders as you like with ⌘O; each one is a project with its own tabs, file tree and terminal. The project in front is shown at the bottom of the sidebar. Click it, or press ⇧⌘P, to switch to another project, close one, or open a new one. ⌥⌘] and ⌥⌘[ step through the open projects. Tern reopens the same projects, with their tabs, the next time it starts.

## Tab groups

Put tabs that belong together, such as the slides, notes and code of one course, in a named group: drag one tab onto another and let go, right-click a tab, or press ⌃⌘G. Drag a tab onto a group to add it, and out of the group to take it out. Let go between two tabs to change the order; the name of a group can be dragged too, and takes its tabs along. Click the name of a group to fold its tabs away and again to bring them back; right-click it to rename it, change its color, or close all its tabs. Groups come back with their project the next time Tern starts.

## Unsaved changes

Tern asks before unsaved changes are lost. While you type it also keeps them aside every few seconds, readable only by you, in
`~/Library/Application Support/local.tern.editor/Drafts`. If Tern crashes or the Mac loses power, they are back as unsaved tabs
at the next start; saving, or choosing Don’t Save, removes them. PDF marks are not kept this way.

## Windows

Drag a tab out of its window, or a file out of the tree, and it opens in a window of its own, with all the same tools. ⌥⌘N does the same for the tab in front, and so does a right click. Drag a tab onto another window to move it there. A file is open in one window at a time. Closing a detached window closes its files, asking about unsaved changes first; these windows are not reopened the next time.

## Sharing

The share button at the top right sends the file in front to another device or app. ⌥⌘A goes straight to AirDrop, handy
for reading a PDF on an iPad. Both are also in the File menu, and in the right-click menu of a tab or a file in the tree.
Unsaved changes and PDF marks are sent along in a copy; your own file is not saved or changed.

## Plugins

Small panels for the tools that live beside the code. Each one asks the tool's own command line program how things stand and offers the everyday actions; nothing is sent anywhere by Tern itself.

| Plugin | Appears when | Shows | Actions |
| --- | --- | --- | --- |
| Docker | the project has a `Dockerfile` or compose file | containers, this project's first | start, stop, restart, logs, shell, open a port, compose up and down |
| Supabase | the project has `supabase/config.toml` | the local stack's addresses and keys | start, stop, open Studio, copy |
| Vercel | the project has `vercel.json` or `.vercel` | the linked project and account | deploy a preview or to production, list deployments, pull environment variables |
| Tailscale | Tailscale is installed | your devices and whether they are online | copy address or name, connect with SSH |

The buttons above the project switcher change the sidebar between the files and a plugin. The ··· button there, or View > Plugins, shows or hides each one. Actions that take a while or ask questions, such as a deploy, are typed into the project's terminal so you can follow them.

## Pictures

A picture opens as a picture, not as text: PNG, JPEG, GIF, WebP, HEIC, TIFF, BMP, icons and SVG.

- Pinch, ⌘-scroll, or ⌘+ and ⌘− to zoom; ⌘0 fits it again and a double-click switches between fitting and actual size
- Drag to move around. At 100% one pixel of the picture is one pixel of the screen, and close up every pixel stays a sharp square
- The status bar shows the size in pixels, the file size, and the color and position of the pixel under the pointer
- See-through parts show a checkerboard; choose white or black instead from the status bar
- Animated GIFs play, and a picture that changes on disk is shown again by itself

## Video and audio

A recording opens in a player: MP4, MOV, M4V, MP3, M4A, WAV, FLAC, AIFF and whatever else macOS can play. It waits until you
press play, and opens again where you stopped. It plays on while you work in another tab, whose icon then shows a speaker.

- Up to 3× speed, with voices at their own pitch
- Point at the timeline to see what is there; drag to go there. Audio shows its loudness, so silence is easy to skip
- Subtitles from inside the file, or from an `.srt` or `.vtt` beside it with the same name, and chapters if the file has them
- Mark a section with `[` and `]` to hear it over and over
- ⌘C copies the frame in view in full size, such as a slide. ⌃⌘T puts the time, like `[12:34]`, in the text you are writing
- Picture in picture, full screen, and the play key of the keyboard or headphones

| Keys, with the player in front | |
| --- | --- |
| Space or K | play or pause |
| ← → and J L | 5 and 10 seconds back or ahead |
| , and . | one frame back or ahead |
| < and > | slower, faster |
| ↑ ↓ and M | volume, mute |
| 0 to 9 | to that tenth of the recording |
| [ ] and \\ | start, end and clear the section that repeats |
| C, P and F | subtitles, picture in picture, full screen |

From any tab: ⌥⌘P plays or pauses, ⌃⌘← and ⌃⌘→ go 10 seconds back or ahead. macOS cannot play MKV, WebM, AVI or OGG; convert those first.

## Notebooks

A `.ipynb` file opens as cells: Markdown as a page, code in the editor's colors, and the saved output under it,
tables and plots included.

<p align="center"><img src="docs/notebook.png" width="820" alt="A notebook with a Markdown cell, two code cells and a table as output"></p>

- Double-click a Markdown cell to edit it. ⇧↩ runs a cell and moves on, ⌘↩ runs it and stays, ⌘R runs them all, ⌘. stops
- Add, move, delete and convert cells with the buttons above the notebook and on each cell; ⇧⌘B adds a code cell below
- Cells run on a Jupyter kernel in the same environment a Python file there would use. uv adds `ipykernel` on top,
  and downloads it the first time; the project's own dependencies stay as they are
- Saving keeps everything Tern does not show, so the file stays at home in Jupyter and Colab

Opening a notebook runs nothing, and scripts in its HTML output never run. Not there yet: completion and checks in
cells, ⌘F inside a notebook, LaTeX formulas, interactive widgets and `input()`.

## Graphs

⌥⌘G opens a grapher. Type a formula per line; each one shows typeset as you type, and as a curve beside it. It saves as a
`.graph` file, which is plain text.

<p align="center"><img src="docs/graph.png" width="820" alt="Typeset formulas with a slider, and their curves, points and areas beside them"></p>

| Type | And get |
| --- | --- |
| `y = sin(x)/x`, or just `sin(x)/x` | a curve; `x = y**2` gives one on its side |
| `y = x**2 for x in range(-5, 6)` | exactly the points Python would compute; steps can be fractions |
| `x = linspace(0, 10, 50)` | the same x values for every curve in the graph |
| `a = 2` | a slider; its own range is written beside it |
| `y = a*x for a in range(1, 6)`, or a line `a = range(1, 6)` | a curve for each value |
| `1 - (1 - s**r)**b` with `s = range(0, 1, 0.1)` | a curve along s; any list can take the place of x |
| `f(x) = x**2 + 1` | a function the other lines can use |
| `x**2 + y**2 = 9`, `y < x and y > 0` | equations and areas |
| `(cos(t), sin(t))`, `r = 2*cos(3*theta)`, `(1, 2)`, `[(0, 0), (1, 3)]` | parametric and polar curves, points |
| `x if x > 0 else -x` | pieces |
| `diff(sin(x), x)`, `integral(t**2, t, 0, x)`, `sum(1/n for n in range(1, 10))` | derivatives, integrals and sums |
| `2**10 / 3` | the answer |

<p align="center"><img src="docs/graph-completion.png" width="820" alt="Typing “gau” offers the normal distribution, with its formula typeset"></p>

- Completion offers functions and ready-made formulas by name or meaning: “gau” finds the normal distribution, “fourier” the
  square wave. The list shows each formula typeset, and accepting one adds sliders for its parameters. It starts at two letters; ⌃Space asks for it after one
- `for t in (0, 12*pi)` sets where a curve starts and ends without picking out values
- Drag or scroll to move, pinch or ⌘-scroll to zoom, ⌘+ and ⌘− too, ⌘0 to go back. The axes are ranges in the status bar; type others there
- Point at a curve to read its values. Right-click a formula to copy it as LaTeX, or the plane to copy a picture

## PDF

A PDF opens as pages with the tools above them, much like Preview.

- Highlight, underline or strike through: choose the tool and drag over the text, or select text first and then choose
- Draw by hand, add rectangles, ovals, lines, arrows, text boxes and notes, in several colors and line widths
- With the arrow tool, click a mark to select it, drag to move it, press Delete to remove it; the eraser removes on touch
- Fill in forms, search with ⌘F, jump between pages with the thumbnails
- With a PDF in front: ⌃⌘H highlight, ⌃⌘U underline, ⌃⌘X strike through, ⇧⌘D draw, ⇧⌘K rectangle, ⇧⌘I oval,
  ⇧⌘L line, ⇧⌘A arrow, ⇧⌘T text box, ⇧⌘N note, ⇧⌘E eraser. The same keys again, or Esc, put the tool down
- ⌘Z and ⇧⌘Z undo and redo, ⌘S saves the marks into the PDF, where other PDF readers see them too

Password-protected and restricted PDFs open read only.

## iPad

Tern for iPad is for writing on PDFs with the Apple Pencil. The handwriting is saved into the PDF itself, in the folder on
the Mac where it already was.

1. On the Mac, choose File > iPad and a folder. Tern copies its PDFs, and nothing else, to a Tern folder in iCloud Drive
2. On the iPad, choose that Tern folder in iCloud Drive, not one of the folders in it. iPadOS asks this once; after that Tern
   starts with all your folders, for you to pick the one to work in, and the PDF you were in
3. Write, and tap Sync when it should go to the Mac. Until then it is kept on the iPad, also when you close the app. The start
   screen syncs all PDFs at once. If the Mac changed the same PDF, you choose: keep both, or use the Mac’s version. The Mac puts it into the original as soon as iCloud has brought it over

- Pens, a highlighter, an eraser, a lasso and a ruler; ink stays sharp when you zoom in
- The bar above the page has the tools of the Mac: highlight, underline, strike through, shapes, lines, arrows, text boxes,
  notes and an eraser. With the arrow you select, move and delete marks, also those made on the Mac
- The moon shows the pages light on dark, as on the Mac. The file and the colors of your ink do not change
- Each stroke is an ordinary PDF annotation: Preview and other readers show it, and Tern on the Mac can move or erase it
- Marks made on the Mac appear on the iPad. If a PDF changed on both before they could sync, the iPad’s version is kept beside
  yours as “name (iPad).pdf”
- Tern has to be open on the Mac for handwriting to reach the originals; what was written meanwhile waits in iCloud
- The first time a PDF gets handwriting, the Mac keeps it as it was in `~/Library/Application Support/local.tern.editor/PDFs before iPad`
- Deleting a PDF on the iPad does not delete the one on the Mac. Password-protected PDFs open read only

To install it, open `iPad/Tern.xcodeproj` in Xcode, put `DEVELOPMENT_TEAM = ` and your team in `iPad/Team.xcconfig`, choose your
iPad and press Run. It needs iPadOS 18. With a free Apple account the app has to be installed again every seven days.

## Markdown

⇧⌘M shows a Markdown file as a page beside its text, and follows what you type. Code blocks keep the editor's
colors, pictures next to the file are shown, links to other files open them in Tern and web links open in the browser.
Nothing in the page can run scripts.

## Terminal

⌘T opens a terminal under the editor, next to the program's output, and gives it the keyboard; ⌘T again hides it.
It runs your login shell in the project folder and keeps running while hidden. Typing `exit` closes it.
It handles colors, the prompt, and full-screen programs such as `less` and `vim`; mouse reporting is not supported.

## RDF

Turtle, TriG, N-Triples and N-Quads have a full syntax check, undeclared prefixes included. SPARQL is checked for
undeclared prefixes only. RDF/XML and JSON-LD are checked as XML and JSON.

Common prefixes declare themselves: type or paste `rdfs:` in Turtle, TriG, Notation3 or SPARQL, and
`@prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .` is added at the top if it was not there. After `@prefix`, Tern offers the
names it knows and writes the rest of the line. A file that was opened with one missing has a button for it.

⇧⌘M shows a Turtle, TriG, N-Triples or N-Quads file as a graph beside its text, and follows what you type. Every statement is one
arrow from its subject to its object, with the property written on it:

- Resources are grey boxes with their short name, and a blank node is an empty one
- Literals are white boxes with sharp corners, written as in Turtle: `“Ann”@en`, `“1999-08-16”^^xsd:date`. Equal ones are one box
- Classes and properties that the file describes are light blue, with thin grey arrows for `rdfs:subClassOf`, `rdfs:domain`,
  `rdfs:range` and the rest. What is more general stands above
- Lists are the chain of `rdf:first` and `rdf:rest` that they stand for

<p align="center"><img src="docs/rdf.png" width="820" alt="A Turtle file with its graph beside it"></p>

- Click a node to find it in the text, point at it to see what it is linked to, drag it to move it
- Drag or scroll to move, pinch or ⌘-scroll to zoom. Right-click to copy a picture of the whole graph
- Types and Values below it take those out of the picture; types are then written under each name
- Named graphs are drawn together. Of a big file, the first 400 nodes are shown

## Code

- `Sources/TernCore`: highlighting, checks, uv discovery, editing rules and the maths of graphs. No UI, fully testable.
- `Sources/Tern`: the app. `AppModel` holds the state, `EditorController` runs one text view, `Assist` shows
  completion and hints, `LanguageServer` talks to ty.
- `Sources/TernInk`: handwriting inside PDFs, shared by both apps. `iPad`: the iPad app.
- `Sources/Tern/SmokeTest.swift`: debug builds only; drives the real app and saves screenshots.
  `TERN_ONLY=readme` takes the ones in `docs`.

To add a language, add a case to `Language` and a grammar to `Highlighter.swift`.

## Licence

MIT, see [LICENSE](LICENSE).
