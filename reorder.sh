#!/usr/bin/env bash
#
# Reorder C# type members in any solution, using the shared layout in this repo.
#
#   ./reorder.sh                      # uncommitted work: staged + unstaged + untracked, vs HEAD
#   ./reorder.sh --base origin/main   # everything on this branch, vs its merge-base
#   ./reorder.sh --all                # every file in the solution
#   ./reorder.sh Foo/Bar.cs Baz.cs    # explicit paths
#
# --allow-skipped downgrades "some changed files are in no project of this
# solution" from an error to a warning.
#
# Nothing needs to be copied into the target repo: the layout travels as
# --settings, which mounts a custom layer that outranks the solution's own
# .DotSettings. Run it from anywhere inside the repo you want tidied.
#
set -euo pipefail

STYLE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETTINGS="$STYLE_DIR/CodeStyle.DotSettings"
PROFILE="Reorder"

die() { printf 'reorder: %s\n' "$*" >&2; exit 1; }
note() { printf 'reorder: %s\n' "$*" >&2; }

usage() {
    sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//; $d'
}

# ---- arguments ----------------------------------------------------------------

base=""
all=0
allow_skipped=0
solution=""
explicit=()

while [ $# -gt 0 ]; do
    case "$1" in
        --base)     base="${2:-}"; [ -n "$base" ] || die "--base needs a git ref"; shift 2 ;;
        --base=*)   base="${1#*=}"; shift ;;
        --solution) solution="${2:-}"; [ -n "$solution" ] || die "--solution needs a path"; shift 2 ;;
        --solution=*) solution="${1#*=}"; shift ;;
        --all)      all=1; shift ;;
        --allow-skipped) allow_skipped=1; shift ;;
        -h|--help)  usage; exit 0 ;;
        --)         shift; while [ $# -gt 0 ]; do explicit+=("$1"); shift; done ;;
        -*)         die "unknown option: $1 (try --help)" ;;
        *)          explicit+=("$1"); shift ;;
    esac
done

[ -f "$SETTINGS" ] || die "$SETTINGS is missing. Run: python3 $STYLE_DIR/regenerate-dotsettings.py"

# `dotnet jb` resolves a LOCAL tool manifest, which is exactly the per-repo file
# this whole setup exists to avoid. The global tool is on PATH as bare `jb`.
command -v jb >/dev/null 2>&1 \
    || die "jb not found. Install it once: dotnet tool install -g JetBrains.ReSharper.GlobalTools"

# ---- locate the solution ------------------------------------------------------

find_solution_in() {
    local dir="$1" cands=()
    shopt -s nullglob
    cands=( "$dir"/*.slnx "$dir"/*.sln )
    shopt -u nullglob
    [ ${#cands[@]} -eq 1 ] && printf '%s\n' "${cands[0]}"
}

git rev-parse --show-toplevel >/dev/null 2>&1 || die "not inside a git repository"
repo_root="$(git rev-parse --show-toplevel)"

if [ -z "$solution" ]; then
    solution="$(find_solution_in "$PWD" || true)"
fi
if [ -z "$solution" ]; then
    solution="$(find_solution_in "$repo_root" || true)"
fi
[ -n "$solution" ] || die "no single .slnx/.sln found in $PWD or $repo_root — pass --solution"
[ -f "$solution" ] || die "no such solution: $solution"

# Reordering is a solution-only capability. Pointed at a bare project, cleanupcode
# drops into "solution-less mode", which runs reformat stages only — it skips the
# reorder and still exits 0, so this has to be refused rather than passed through.
case "$solution" in
    *.sln|*.slnx) ;;
    *) die "$solution is not a solution. Reorder is skipped silently in solution-less mode." ;;
esac

solution="$(cd "$(dirname "$solution")" && pwd)/$(basename "$solution")"
sln_dir="$(dirname "$solution")"

# --include paths are relative to the SOLUTION; git reports them relative to the
# REPO ROOT. Where the two differ, an unrebased path matches nothing and the run
# exits 0 having done absolutely nothing — so compute the offset up front.
prefix="${sln_dir#"$repo_root"}"
prefix="${prefix#/}"

# ---- decide which files to touch ----------------------------------------------

collect_changed() {
    # ACMR deliberately omits D: a deleted path would just be ignored, but
    # dropping it keeps the count guard below honest.
    git diff --name-only --diff-filter=ACMR "$1" -- '*.cs'
    git ls-files --others --exclude-standard -- '*.cs'
}

declare -a files=()
if [ "$all" -eq 1 ]; then
    :
elif [ ${#explicit[@]} -gt 0 ]; then
    for f in "${explicit[@]}"; do
        [ -f "$f" ] || die "no such file: $f"
        abs="$(cd "$(dirname "$f")" && pwd)/$(basename "$f")"
        case "$abs" in
            "$sln_dir"/*) files+=( "${abs#"$sln_dir"/}" ) ;;
            *) die "$f is outside the solution directory $sln_dir" ;;
        esac
    done
else
    # Resolve the ref and collect the list in THIS shell. Both steps used to sit
    # inside a process substitution, where a failure could only kill the subshell:
    # the error was printed, the read loop got nothing, and the run went on to
    # report "nothing to do" and exit 0 — a silent no-op of exactly the kind the
    # count guard further down exists to prevent.
    diff_ref="HEAD"
    if [ -n "$base" ]; then
        diff_ref="$(git merge-base HEAD "$base")" \
            || die "no merge base between HEAD and $base — is $base fetched?"
    fi
    changed="$(collect_changed "$diff_ref" | sort -u)" || die "could not list changed files"

    outside=()
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        case "$p" in */obj/*|*/bin/*|obj/*|bin/*) continue ;; esac
        [ -f "$repo_root/$p" ] || continue          # vanished between diff and now
        if [ -z "$prefix" ]; then
            files+=( "$p" )
        elif [ "${p#"$prefix"/}" != "$p" ]; then
            files+=( "${p#"$prefix"/}" )
        else
            outside+=( "$p" )
        fi
    done <<< "$changed"

    if [ ${#outside[@]} -gt 0 ]; then
        note "skipped ${#outside[@]} changed file(s) outside $prefix/ — not part of this solution:"
        printf '  %s\n' "${outside[@]}" >&2
    fi
fi

# ---- run ----------------------------------------------------------------------

declare -a include_args=()
if [ "$all" -eq 1 ]; then
    note "reordering the WHOLE solution: $(basename "$solution")"
else
    if [ ${#files[@]} -eq 0 ]; then
        note "no changed C# files — nothing to do"
        exit 0
    fi
    # An empty --include is rejected outright by the tool, so the early exit above
    # is what keeps a no-change run quiet instead of noisy.
    include="$(printf '%s;' "${files[@]}")"
    include_args=( "--include=${include%;}" )
    note "reordering ${#files[@]} file(s) in $(basename "$solution")"
fi

set +e
output="$(jb cleanupcode \
    --settings="$SETTINGS" \
    --profile="$PROFILE" \
    --no-build \
    "${include_args[@]}" \
    "$solution" 2>&1)"
status=$?
set -e

printf '%s\n' "$output"
[ $status -eq 0 ] || die "jb cleanupcode exited $status"

# jb lists every file it touched as "<Project>\path\to\File.cs". An --include
# entry that matches nothing is not an error to it: if NONE match it exits
# non-zero, but if only SOME match it exits 0 having quietly skipped the rest.
# Reconciling the two lists is what turns that partial success into a real
# failure.
if [ "$all" -eq 0 ]; then
    # Reported paths are project-relative and prefixed with the project name, so
    # they cannot be compared directly — match them as suffixes of what we asked
    # for, which is enough to name the files that fell through.
    processed="$(printf '%s\n' "$output" \
        | sed -n 's/^<[^>]*>\\\(.*\)$/\1/p' | tr '\\' '/' | sort -u)"

    skipped=()
    for f in "${files[@]}"; do
        matched=0
        while IFS= read -r q; do
            [ -n "$q" ] || continue
            case "$f" in *"$q") matched=1; break ;; esac
        done <<< "$processed"
        [ "$matched" -eq 1 ] || skipped+=( "$f" )
    done

    if [ ${#skipped[@]} -gt 0 ]; then
        note "${#skipped[@]} of ${#files[@]} changed file(s) were not touched:"
        printf '  %s\n' "${skipped[@]}" >&2
        note "a file whose project is not in $(basename "$solution") is skipped"
        note "silently. Add the project to the solution, or re-run with --allow-skipped."
        [ "$allow_skipped" -eq 1 ] || die "refusing to report success on a partial run"
    fi
fi

# ---- format -------------------------------------------------------------------

# Reorder moves members; CSharpier owns everything else about how they look. The
# same file set goes through both so the two never disagree.
if command -v csharpier >/dev/null 2>&1; then
    if [ "$all" -eq 1 ]; then
        ( cd "$sln_dir" && csharpier format . )
    else
        ( cd "$sln_dir" && csharpier format "${files[@]}" )
    fi
else
    note "csharpier not on PATH — skipping formatting (dotnet tool install -g csharpier)"
fi
