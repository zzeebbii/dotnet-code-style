# dotnet-code-style

One shared C# member-ordering layout, usable from any solution on the machine
without copying a single config file into it.

## Why this exists

ReSharper's file-layout pattern normally travels as a `<Solution>.DotSettings`
sitting next to the solution, which means every repo carries its own copy and
they drift. `jb cleanupcode --settings=<path>` sidesteps that: it mounts any
file as a custom settings layer, from any path, under any name — and that layer
**outranks** the solution's own `.DotSettings`. So the layout can live here and
be pointed at whatever you are working on.

## Setup (once per machine)

```bash
dotnet tool install -g JetBrains.ReSharper.GlobalTools   # provides `jb`
dotnet tool install -g csharpier                         # optional, for formatting
git clone git@github.com:zzeebbii/dotnet-code-style.git ~/repos/dotnet-code-style
```

Then add a global task to `~/.config/mise/config.toml`:

```toml
[tasks.reorder]
description = "Reorder C# members using the shared layout"
run = "~/repos/dotnet-code-style/reorder.sh"
```

Global mise tasks resolve from any directory, so `mise run reorder` now works
inside any repo.

## Usage

```bash
mise run reorder                        # uncommitted work: staged + unstaged + untracked, vs HEAD
mise run reorder -- --base origin/main  # everything on this branch, vs its merge-base
mise run reorder -- --all               # every file in the solution
mise run reorder -- Foo/Bar.cs          # explicit paths
```

`./reorder.sh` works the same way if you would rather not go through mise.

Add `--allow-skipped` when a repo keeps a project outside its solution on
purpose, to downgrade the partial-run failure described below to a warning.

The solution is found automatically — first in the current directory, then at
the repo root. Pass `--solution path/to/Your.slnx` when a repo has more than one.

Each run reorders members, then hands the same file set to CSharpier. Reordering
and formatting are deliberately separate jobs: this repo owns *where members go*,
CSharpier owns *how they look*.

## Changing the layout

`member-layout.xml` is the source of truth. `CodeStyle.DotSettings` is generated
from it and should never be hand-edited:

```bash
python3 regenerate-dotsettings.py
```

Then verify against a real solution and read the diff — a malformed pattern does
not fail loudly. `cleanupcode` either throws `ArgumentException` ("At least one
object must implement IComparable") or quietly falls back to ReSharper's default
layout.

Known constraint: only the `<Access>` sort key accepts an `Order` attribute.
`<Name Order="..."/>` and `<Kind Order="..."/>` throw that `IComparable` error.
Use several ordered `<Entry>` elements instead of one sorted entry.

## Things worth knowing

**It needs a solution, not a project.** Pointed at a bare `.csproj`,
`cleanupcode` drops into "solution-less mode", which runs reformat stages only —
it skips the reorder *and still exits 0*. `reorder.sh` refuses a project rather
than let that pass as success.

**Unmatched paths are not errors.** `--include` entries that match nothing are
ignored. If none match, `jb` exits non-zero; but if only *some* match, it exits 0
having quietly skipped the rest. `reorder.sh` reconciles the files it asked for
against the ones `jb` reports touching and names any that fell through, which is
what catches a changed `.cs` file whose project is not in the solution. This is
not hypothetical — it caught `ZettleNetvisor/SalesSyncTest.cs` in
`integrations-tests-playwright`, whose project is on disk but absent from
`IntegrationTestsPlaywright.slnx`.

**`--include` is solution-relative; git is repo-root-relative.** Where the
solution is not at the repo root, unrebased paths match nothing. `reorder.sh`
rebases them and reports anything that falls outside the solution directory.

**Use `jb`, not `dotnet jb`.** The latter resolves a local
`.config/dotnet-tools.json`, which is exactly the per-repo file this setup exists
to avoid.

**Scoping is about blast radius, not speed.** Most of the runtime is fixed
solution-load cost — on a 70-file solution, three files took ~7s against ~11s for
everything. The point is that touching two files should not rewrite seventy.

## IDE

This does not configure Rider or ReSharper. They only discover a team-shared
layer named after the solution and sitting beside it, so live reordering while
you type still needs either that per-solution file or a one-time import of
`CodeStyle.DotSettings` into the per-machine global layer.
