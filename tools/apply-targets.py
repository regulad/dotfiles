#!/usr/bin/env python3
"""Print the chezmoi targets that commits change on this machine.

    apply-targets.py [REV | A..B] [--format list|command]
    apply-targets.py --hook

The first form maps what REV changed (HEAD by default), or the range A..B, to
the targets this machine manages, for a scoped `chezmoi apply`: one per line,
or with --format command as the commands to run, in the order to run them. The
second is the PostToolUse hook in .claude/settings.json: after a Bash or
PowerShell call that moved HEAD by a commit, it hands the agent that scoped
apply, to relay to the user. Neither form applies anything.

A changed source file maps to its own target (`chezmoi target-path`). A changed
shared file maps to the targets that render from it: a .chezmoitemplates file
through `template` and `includeTemplate`, any source file through `include`,
and a .chezmoidata file through its top-level keys, each followed through the
templates that include the one that uses it. A change to the system instance
(system/), or to a shared file its templates use, maps to the user apply's
000-system script, which applies all of system/ as root: there is no scoped
apply of the system instance. Only targets `chezmoi managed` lists here are
kept. A target whose parent directory is missing becomes the
outermost missing managed directory, since a scoped apply doesn't create one
(AGENTS.md, "Applying changes"). The age identity's directory goes first, in an
apply of its own, since the rest may decrypt with it; then run_before_ scripts,
files, and the other scripts, as a full apply orders them, which one scoped
apply does not (it goes by path, .chezmoiscripts first).

Requires Python 3.11+, git and chezmoi.
"""
import argparse
import json
import os
from pathlib import Path, PurePosixPath
import re
import shlex
import subprocess
import sys

HOOK_STATE = "apply-targets-head"  # under the worktree's git dir
SYSTEM = "system"  # the system instance's source, beside the user's (docs/system-instance.md)
SYSTEM_APPLY = ".chezmoiscripts/00-{}/run_before_000-system.sh.tmpl"
TEMPLATE_REF = re.compile(r'\b(?:template|includeTemplate)\s+"([^"]+)"')
INCLUDE_REF = re.compile(r'\binclude\s+"([^"]+)"')
ACTION = re.compile(r"\{\{(.*?)\}\}", re.S)
COMMENT = re.compile(r"/\*.*?\*/", re.S)
TEXT_LIMIT = 1 << 20  # larger files are data, not templates


def run(args, *, check=True, cwd=None):
    result = subprocess.run(args, cwd=cwd, capture_output=True, text=True, encoding="utf-8", errors="replace")
    if check and result.returncode:
        raise RuntimeError(f"{' '.join(args)}: {result.stderr.strip() or result.returncode}")
    return result.stdout


def key(path):
    """A comparable form of a filesystem path: chezmoi prints C:/... on Windows."""
    return os.path.normcase(os.path.normpath(str(path)))


def changed_paths(repo, rev):
    """(changed, deleted) repo-relative POSIX paths for REV or A..B."""
    if ".." in rev:
        base, _, tip = rev.partition("...") if "..." in rev else rev.partition("..")
        if "..." in rev:
            base = run(["git", "-C", repo, "merge-base", base or "HEAD", tip or "HEAD"]).strip()
        out = run(["git", "-C", repo, "diff", "--name-status", "-M", base or "HEAD", tip or "HEAD"])
    else:
        out = run(["git", "-C", repo, "diff-tree", "-r", "--no-commit-id", "--name-status", "-M", "--root", rev])
    changed, deleted = set(), set()
    for line in out.splitlines():
        status, *paths = line.split("\t")
        if status.startswith("D"):
            deleted.add(paths[0])
        elif status.startswith("R"):
            deleted.add(paths[0])
            changed.add(paths[1])
        elif paths:
            changed.add(paths[-1])
    return changed, deleted


def is_template(rel, text):
    return (rel.endswith(".tmpl") or rel.startswith(".chezmoitemplates/")
            or "chezmoi:modify-template" in text or "chezmoi:template:" in text)


def scan_templates(src):
    """rel -> the action text of every template in the source state."""
    actions = {}
    for path in src.rglob("*"):
        if not path.is_file() or ".git" in path.parts or path.stat().st_size > TEXT_LIMIT:
            continue
        rel = path.relative_to(src).as_posix()
        try:
            text = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        if "{{" in text and is_template(rel, text):
            actions[rel] = COMMENT.sub("", "\n".join(ACTION.findall(text)))
    return actions


def data_keys(repo, root, rel, rev_side):
    """Top-level keys of a .chezmoidata file, from the working tree or the commit."""
    import tomllib  # only needed when data changed; 3.11+

    path = Path(repo) / root / rel
    text = path.read_text(encoding="utf-8") if path.exists() else run(
        ["git", "-C", repo, "show", f"{rev_side}:{root}/{rel}"], check=False)
    if rel.endswith(".toml"):
        return set(tomllib.loads(text or ""))
    if rel.endswith(".json"):
        return set(json.loads(text or "{}"))
    return set()


def dependents(actions, seeds):
    """Templates reached from the changed shared items, transitively."""
    uses = {}
    for rel, text in actions.items():
        refs = {("tmpl", m) for m in TEMPLATE_REF.findall(text)}
        refs |= {("file", m) for m in INCLUDE_REF.findall(text)}
        uses[rel] = (refs, text)
    reached, queue = set(), list(seeds)
    while queue:
        item = queue.pop()
        for rel, (refs, text) in uses.items():
            if rel in reached:
                continue
            hit = item in refs or (item[0] == "data" and re.search(
                rf'\.{re.escape(item[1])}\b|index\s+\.\s+"{re.escape(item[1])}"', text))
            if hit:
                reached.add(rel)
                queue.append(("file", rel))
                if rel.startswith(".chezmoitemplates/"):
                    queue.append(("tmpl", rel.removeprefix(".chezmoitemplates/")))
    return reached


def report(repo, rev):
    """(groups of targets, notes, home) for REV or A..B in repo."""
    repo = str(repo)
    root = (Path(repo) / ".chezmoiroot").read_text().strip() if (Path(repo) / ".chezmoiroot").exists() else ""
    prefix = f"{root}/" if root else ""
    src = Path(run(["chezmoi", "source-path"]).strip())
    home = Path(run(["chezmoi", "execute-template", "{{ .chezmoi.homeDir }}"]).strip())
    notes = []
    if key(Path(repo) / root) != key(src):
        notes.append(f"these commits are in {repo}, not in chezmoi's source ({src}): "
                     "the targets below take effect once the commits reach it")

    changed, deleted = changed_paths(repo, rev)
    in_system = sorted(p for p in changed | deleted if p.startswith(f"{SYSTEM}/"))
    changed = {p.removeprefix(prefix) for p in changed if p.startswith(prefix)}
    deleted = {p.removeprefix(prefix) for p in deleted if p.startswith(prefix)}

    direct, seeds = set(), set()
    tip = rev.split("..")[-1] or "HEAD"
    for rel in sorted(changed | deleted):
        name = PurePosixPath(rel).name
        seeds.add(("file", rel))
        if rel.startswith(".chezmoitemplates/"):
            seeds.add(("tmpl", rel.removeprefix(".chezmoitemplates/")))
        elif rel.startswith(".chezmoidata/") or name.startswith(".chezmoidata."):
            try:
                seeds |= {("data", k) for k in data_keys(repo, root, rel, tip)}
            except ImportError:
                notes.append(f"{rel} changed, and reading it needs Python 3.11's tomllib: "
                             "the templates that read it are not listed")
        elif rel == ".chezmoi.toml.tmpl" or rel.startswith(".chezmoi.") and "/" not in rel:
            notes.append(f"{rel} changed: run `chezmoi init` first")
        elif name.startswith(".chezmoiignore"):
            notes.append(f"{rel} changed: a target it no longer ignores only comes with a full apply")
        elif name.startswith(".chezmoiremove"):
            notes.append(f"{rel} changed: a full apply removes what it lists")
        elif name.startswith(".chezmoiexternal"):
            notes.append(f"{rel} changed: a full apply, or one of the externals' targets, fetches them")
        elif name.startswith(".chezmoi") and not rel.startswith(".chezmoiscripts/"):
            notes.append(f"{rel} changed")
        elif rel in changed:
            direct.add(rel)
    gone = sorted(rel for rel in deleted if rel not in changed and not PurePosixPath(rel).name.startswith(".chezmoi"))
    if gone:
        notes.append("removed from the source; their targets stay as they are unless another entry "
                     "or .chezmoiremove takes them over: " + ", ".join(gone))

    # The system instance's templates share home/'s partials and data (its
    # .chezmoitemplates and .chezmoidata are symlinks to them), so a change
    # to those can reach system/ as well as home/.
    actions = scan_templates(src)
    actions |= {f"{SYSTEM}/{rel}": text for rel, text in scan_templates(Path(repo) / SYSTEM).items()
                if not rel.startswith((".chezmoitemplates/", ".chezmoidata/"))}
    reached = dependents(actions, seeds)
    sources = direct | {rel for rel in reached
                        if not rel.startswith((".chezmoitemplates/", ".chezmoidata/", f"{SYSTEM}/"))
                        and not PurePosixPath(rel).name.startswith(".chezmoi")}
    # system/ isn't applied entry by entry: the user apply's 000-system
    # script applies all of it as root, and is the one target to apply.
    through = sorted({r for r in reached if r.startswith(f"{SYSTEM}/")} | set(in_system))
    if through:
        os_name = run(["chezmoi", "execute-template", "{{ .chezmoi.os }}"]).strip()
        changes = ", ".join(through[:5]) + (f" and {len(through) - 5} more" if len(through) > 5 else "")
        if os_name in ("linux", "darwin"):
            sources.add(SYSTEM_APPLY.format("macos" if os_name == "darwin" else "linux"))
            notes.append(f"the system instance changed ({changes}): its 000-system script applies "
                         "all of system/ as root, with sudo, whatever else changed there")
        else:
            notes.append(f"the system instance changed ({changes}), which only Linux and macOS apply")
    present = sorted(rel for rel in sources if (src / rel).exists())
    missing = sorted(set(sources) - set(present))
    if missing:
        notes.append("not in chezmoi's source here, so not mapped: " + ", ".join(missing))

    targets = {}
    if present:
        out = run(["chezmoi", "target-path", *[str(src / rel) for rel in present]])
        for rel, line in zip(present, out.splitlines()):
            targets[key(line.strip())] = (Path(line.strip()), rel)

    managed = {key(line): Path(line) for line in
               run(["chezmoi", "managed", "--path-style", "absolute"]).splitlines() if line.strip()}
    skipped = [rel for k, (_, rel) in targets.items() if k not in managed]
    targets = {k: v for k, v in targets.items() if k in managed}
    if skipped:
        notes.append(f"{len(skipped)} changed target(s) are not managed on this machine")

    # A scoped apply doesn't create a missing parent directory: apply the
    # outermost missing one that chezmoi manages instead.
    scripts_dir = key(home / ".chezmoiscripts")
    final = {}
    for k, (path, rel) in targets.items():
        if not k.startswith(scripts_dir + os.sep) and not path.parent.exists():
            outer, cur = None, path.parent
            while not cur.exists() and cur != cur.parent:
                if key(cur) in managed:
                    outer = cur
                cur = cur.parent
            if outer is not None:
                path, k = outer, key(outer)
        final.setdefault(k, (path, rel))

    identity = run(["chezmoi", "execute-template", "{{ .chezmoi.config.age.identity }}"], check=False).strip()
    id_dir = key(Path(identity).parent) if identity else None
    groups = {"identity": [], "before": [], "files": [], "after": []}
    for k, (path, rel) in sorted(final.items()):
        if id_dir and (k == id_dir or k.startswith(id_dir + os.sep)):
            groups["identity"].append(path)
        elif k.startswith(scripts_dir + os.sep):
            groups["before" if "run_before_" in PurePosixPath(rel).name else "after"].append(path)
        else:
            groups["files"].append(path)
    if len(groups["identity"]) == len(final):  # nothing else to decrypt with it
        groups["files"], groups["identity"] = groups["identity"], []
    return [g for g in groups.values() if g], notes, home


def quote(path, home):
    try:
        rest = path.relative_to(home)
    except ValueError:
        rest = None
    if os.name == "nt":
        text = str(rest if rest is not None else path).replace("`", "``").replace("$", "`$").replace('"', '`"')
        return f'"$HOME\\{text}"' if rest is not None else f'"{text}"'
    if rest is not None:
        return "~/" + shlex.quote(rest.as_posix())
    return shlex.quote(str(path))


def commands(groups, notes, home):
    cont = " `" if os.name == "nt" else " \\"
    lines = ["chezmoi init"] if any("run `chezmoi init` first" in n for n in notes) else []
    for group in groups:
        args = [quote(p, home) for p in group]
        if len(args) == 1:
            lines.append(f"chezmoi apply {args[0]}")
        else:
            lines.append("chezmoi apply" + cont)
            lines += [f"    {a}{cont if i < len(args) - 1 else ''}" for i, a in enumerate(args)]
    return lines


def hook():
    """PostToolUse: report the commits that moved HEAD since the last call."""
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        payload = {}
    cwd = payload.get("cwd") or os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd()
    top = run(["git", "-C", cwd, "rev-parse", "--show-toplevel"], check=False).strip()
    if not top or not (Path(top) / ".chezmoiroot").exists():
        return
    head = run(["git", "-C", top, "rev-parse", "HEAD"], check=False).strip()
    state = Path(top) / run(["git", "-C", top, "rev-parse", "--git-path", HOOK_STATE]).strip()
    last = state.read_text().strip() if state.exists() else None
    if not head or last == head:
        return
    state.write_text(head + "\n")
    if last is None:
        return
    # Report only what a commit made: a checkout or a reset just moves HEAD.
    moved = []
    for line in run(["git", "-C", top, "reflog", "-n", "200", "--format=%H%x09%gs", "HEAD"]).splitlines():
        h, _, subject = line.partition("\t")
        if h == last:
            break
        moved.append(subject)
    if not moved or all(re.match(r"(checkout|reset|switch)\b", s) for s in moved):
        return
    base = run(["git", "-C", top, "merge-base", last, head], check=False).strip()
    if not base or base == head:
        return
    span = f"{base[:7]}..{head[:7]}"
    groups, notes, home = report(top, f"{base}..{head}")
    if groups:
        text = (f"apply-targets: {span} changes these chezmoi targets on this machine. Nothing was applied; "
                "if the user wants the change here now, relay this scoped apply:\n"
                + "\n".join(commands(groups, notes, home)))
    else:
        text = f"apply-targets: {span} changes no chezmoi target this machine manages."
    if notes:
        text += "\nNotes:\n" + "\n".join(f"- {n}" for n in notes)
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext": text}}))


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("rev", nargs="?", default="HEAD", help="a commit (its own change) or a range A..B")
    parser.add_argument("--format", choices=["list", "command"], default="list")
    parser.add_argument("--hook", action="store_true", help="run as the PostToolUse hook")
    args = parser.parse_args()
    if args.hook:
        try:
            hook()
        except Exception as e:  # a hook never stops the session; say why and go on
            print(f"apply-targets: {e}", file=sys.stderr)
            sys.exit(1)
        return
    repo = run(["git", "rev-parse", "--show-toplevel"], cwd=Path(__file__).resolve().parent).strip()
    groups, notes, home = report(repo, args.rev)
    if args.format == "command":
        print("\n".join(commands(groups, notes, home)))
    else:
        for group in groups:
            for path in group:
                print(path)
    for note in notes:
        print(f"note: {note}", file=sys.stderr)


if __name__ == "__main__":
    main()
