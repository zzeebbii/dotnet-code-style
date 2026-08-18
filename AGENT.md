# AGENT.md

Notes for coding agents working in this repo. The README is for humans using the
tool; this file is about changing it safely.

## What this repo is

A single ReSharper file-layout pattern, plus a wrapper that applies it to any
solution on the machine without installing anything into that solution.

| File | Role |
|------|------|
| `member-layout.xml` | Source of truth for member ordering. Edit this. |
| `regenerate-dotsettings.py` | Escapes the XML into `CodeStyle.DotSettings`. |
| `CodeStyle.DotSettings` | Generated. Never hand-edit; it is rewritten wholesale. |
| `reorder.sh` | Wrapper: picks the files, runs `jb`, then CSharpier. |

Both `member-layout.xml` and the generated `CodeStyle.DotSettings` are committed.
After editing the XML you **must** re-run the generator and commit both.

## The layout this produces

Verified empirically, not read off the XML — see "How to verify" below.

Members are grouped in this order; within each group, sort keys apply in the
order listed:

| # | Group | Sorted by |
|---|-------|-----------|
| 1 | Constants | access, then name |
| 2 | Static fields | readonly first, then access, then name |
| 3 | Instance fields | readonly first, then access, then name |
| 4 | Constructors | static ctor first; overloads keep source order |
| 5 | Finalizer | — |
| 6 | `InitializeAsync` | — |
| 7 | `Dispose`, `DisposeAsync` | name |
| 8 | Delegates | access, then name |
| 9 | Events | access, then name |
| 10 | Properties **and** indexers | access, then name |
| 11 | Methods **and** operators | access, then name |
| 12 | Nested types (all kinds) | name |

Access order everywhere is `public, internal, protected internal, protected,
private`. Access outranks name: a `public Z…` sorts above a `private A…`.
Readonly outranks name too, so `readonly _instanceReadonly` precedes
`_instanceField`.

Enums are exempt entirely — their member order is their values.

## Relationship to .NET conventions

This is **StyleCop's ordering with three deliberate deviations**. There is no
Microsoft-issued member-order rule: the official C# coding conventions do not
cover it and Roslyn ships no analyzer for it, so StyleCop.Analyzers is the only
de-facto standard.

What matches:

| Rule | Meaning | Here |
|------|---------|------|
| SA1201 | fields → ctors → finalizer → delegates → events → properties → indexers → methods → nested types | ✅ skeleton matches |
| SA1202 | order by access: public, internal, protected internal, protected, private | ✅ exact |
| SA1203 | constants before fields | ✅ |
| SA1204 | static before instance | ✅ |
| SA1214 | readonly fields before mutable ones | ✅ |

What deviates, all intentional:

1. **xUnit lifecycle is hoisted.** `InitializeAsync` and `Dispose`/`DisposeAsync`
   sit just after the finalizer, ahead of delegates and properties. StyleCop
   would scatter them among the methods by access. Setup-before-teardown needs
   two ordered `Entry` elements rather than one sorted entry, because only
   `<Access>` accepts an `Order` attribute.
2. **Alphabetical within every group.** StyleCop constrains grouping and access
   but says nothing about name order; sorting by name is an addition.
3. **Nested types are merged and last.** SA1201 places nested enums and
   interfaces before properties and only structs/classes at the end. Here every
   nested kind goes last, sorted by name — so `INested, NestedClass, NestedEnum,
   NestedRecord, NestedStruct` interleave. Properties and indexers are likewise
   one group, so an indexer can land between two properties.

## Known defect: `<HasAttribute>` does not work

The "Layout-sensitive types" pattern intends to exempt both enums and
`[StructLayout]` structs. **Only the enum half functions.** A sequential-layout
interop struct still gets its fields reordered, which silently changes the wire
format.

Ruled out, each tested against jb 2026.2.0.2: fully-qualified CLR name, short
name, `*` wildcard, `Inherited` true/false/absent, with and without the `<Or>`
wrapper, and running a real build instead of `--no-build`. Substituting
`<Kind Is="Struct"/>` in the same position *does* protect, so the empty-pattern
mechanism works and the attribute matcher is simply inert.

Options if this ever needs solving: exempt all structs by kind (over-broad —
most structs benefit from ordering), or keep interop structs out of the reorder
by other means. Do not silently "fix" the XML and assume it worked; re-run the
probe.

## How to verify a layout change

Reading the XML is not enough — a malformed pattern does not fail loudly.
`cleanupcode` either throws `ArgumentException` ("At least one object must
implement IComparable") or quietly falls back to ReSharper's default layout.

Write a probe file containing every member kind in deliberately wrong order,
run the tool on it, and read the result:

```bash
python3 regenerate-dotsettings.py
cd /some/solution/repo
/path/to/reorder.sh Probe/Layout.cs
```

When bisecting matcher variants, **reset `member-layout.xml` from a pristine
copy on every iteration**. A loop that edits the file in place will silently
reuse the first variant once its pattern stops matching, and every subsequent
result is then a lie.

## Tool behaviours worth not rediscovering

All verified against jb 2026.2.0.x.

- **`--settings` accepts any path and any filename**, and that layer *outranks*
  a solution's own `.DotSettings`. This is the whole reason nothing needs to be
  copied into target repos.
- **Reorder needs a solution.** Given a bare `.csproj`, cleanupcode enters
  "solution-less mode", runs reformat stages only, skips the reorder, and exits
  0. `reorder.sh` refuses a project argument for this reason.
- **A partial `--include` match exits 0.** If *no* path matches it exits
  non-zero, but if only *some* match it reports success having skipped the rest.
  `reorder.sh` reconciles requested against reported files and names the
  stragglers — this is what catches a changed file whose project is missing from
  the solution.
- **An empty `--include=""` is rejected outright**, so it never silently degrades
  into cleaning the whole solution.
- **`--include` is solution-relative; git is repo-root-relative.** Where the
  solution is not at the repo root, unrebased paths match nothing and the run
  succeeds having done nothing.
- **Use `jb`, not `dotnet jb`.** The latter resolves a local
  `.config/dotnet-tools.json`, the very per-repo file this repo exists to delete.
- **Scoping is blast radius, not speed.** Most runtime is fixed solution-load
  cost: ~7s for three files versus ~11s for a 70-file solution.

## Shell gotchas in `reorder.sh`

`die` inside a process substitution or `$( )` can only kill the subshell. An
early version resolved the merge-base inside `< <(...)`; a bad ref printed its
error, the read loop got nothing, and the script went on to report "nothing to
do" and exit 0. Anything that can fail must run in the main shell where
`|| die` actually aborts.
