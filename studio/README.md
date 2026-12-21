# Keel Studio — architecture map (prototype)

An interactive map of a project's architecture, built from Keel's own data and
shipped as **one HTML file** that anyone can open: no install, no network, no
libraries. Send it to a new hire, attach it to a ticket, open it offline.

> **Status: prototype, on a branch.** It is not a Keel command yet, it is not part
> of the phase plan, and nothing in `Sources/` uses it. It is here so the work is
> not lost and can be judged.

## Try it

```bash
open studio/sample/flowmotion-map.html        # a public sample, ready to open

keel inspect path/to/YourApp --json > app.json
python3 studio/build_map.py app.json app-map.html
open app-map.html
```

The page embeds your type names and file paths. Share it only where you would
share the source.

## What the page does

- Types as dots, coloured and outlined by module, sized by how connected they are.
- **Click a type** to see what it depends on, what uses it, and how many types a
  change to it could reach. Related types and links are highlighted, with arrows.
- **Start here** lists the app's composition root and the most depended-on types.
- **Layers** lines modules up left to right: modules that use others first,
  foundations last. **Focus** shows only a type and its direct neighbours.
- Search, hide modules, show only structural links, **Fit**, **Save image** (PNG).

## How it works

`build_map.py` reads `keel inspect --json` (`typeGraph.nodes`, `typeGraph.references`
and `architecture.compositionRoot`), keeps the references between the project's own
types, and embeds them as JSON in `template.html`. The page lays the graph out
itself, with a small force simulation.

## Checks

```bash
node studio/test/test_page.js studio/sample/flowmotion-map.html
```

runs the page's script against a stubbed DOM on the sample data: it builds the lists,
runs search, Focus, Layers and Fit, and fails if any drawing call receives a NaN. It
**cannot judge how the page looks**, how it feels with a mouse, or whether Save image
works; those were checked by eye only on one private app.

## Known limits

- **It can only show what `keel inspect` finds.** A pure Swift package is not read
  at all (see [#2](https://github.com/GRimAce11/Keel/issues/2)), and a package with a
  demo app shows only the demo.
- **It is a type-level graph.** On an app with no declared features and folder-only
  "modules", Layers and the module outlines say little. It has not been tried on a
  large, properly modular app.
- **Violations are not drawn yet.** `keel check` rule breaks would be the natural red
  highlights; none of the projects tried had any, so that view is unbuilt.
- "Start here" ranks by how many types use a type, so a design-token type that every
  view uses ranks high.

## Before this could be a command

Keel's [CONTRIBUTING](../CONTRIBUTING.md) asks for an issue first and keeps a narrow
scope. The page already meets the hard rules (offline, no AI, no dependencies, read-only),
but a `keel studio` command would need an issue, a place in the phase plan, the page
embedded in the binary instead of read from a Python script, and Linux CI for it.
