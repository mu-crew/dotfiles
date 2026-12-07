#!/usr/bin/env bash
# Check the harness hook examples against the entry builders and the mu hooks
# that `mu init` writes into an empty home and into relocated config directories.
# Run: tests/test_examples.sh (tests/test.sh runs it too)
#
# Set MU_CMD to test a specific executable, such as a checkout's dist/cli.js.
# A missing or older mu on PATH skips the live comparison unless REQUIRE_INITS
# is set. An executable named through MU_CMD must work.
# The muzzle comparison runs when a hook-writing muzzle is on PATH or named
# through MUZZLE_CMD. An executable named through MUZZLE_CMD must work.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
fail=0
trap 'rm -rf "$tmp"' EXIT

check() {
	if [[ $2 == "$3" ]]; then
		echo "ok   $1"
	else
		echo "FAIL $1: got [$2] want [$3]"
		fail=1
	fi
}

# Example file -> where mu init writes it, relative to the home directory.
examples=(
	"claude/settings.json:.claude/settings.json"
	"codex/hooks.json:.codex/hooks.json"
	"grok/hooks.json:.grok/hooks/hooks.json"
	"muse/settings.json:.config/muse/settings.json"
)

# Rebuild each complete example from its bridge, mu, and muzzle entries. Save
# the mu and muzzle configs separately for the live comparisons.
rebuilt=$(python3 -I - "$root" "$tmp/expected" "$tmp/expected-muzzle" <<'PYBLOCK'
import json
from pathlib import Path
import sys

root, expected, expected_muzzle = map(Path, sys.argv[1:])
expected.mkdir()
expected_muzzle.mkdir()
# Example, harness, Stop event, and muzzle event, matcher, command, extra fields.
targets = [
    ("claude/settings.json", "claude", "Stop",
     ("PreToolUse", "Bash", "muzzle hook claude", {})),
    ("codex/hooks.json", "codex", "Stop",
     ("PreToolUse", "^Bash$", "muzzle hook codex",
      {"statusMessage": "muzzle: matching the command"})),
    ("grok/hooks.json", "grok", "Stop",
     ("PreToolUse", "Bash", "muzzle hook grok", {})),
    ("muse/settings.json", "muse", "Stop",
     ("PreToolUse", "bash", "muzzle hook claude", {})),
]
STOP_HOOK_TIMEOUT_S = 600
GROK_BRIDGE = "$HOME/.local/share/mu-crew-dotfiles/grok/osc7577"
MUSE_BRIDGE = "~/.local/share/mu-crew-dotfiles/muse/osc7501"

def write_config(hooks):
    return {"hooks": hooks}

def add(hooks, event, command, *, matcher=None, **extras):
    handler = {"type": "command", "command": command, **extras}
    entry = {**({"matcher": matcher} if matcher else {}), "hooks": [handler]}
    hooks.setdefault(event, []).append(entry)

for path, harness, stop, (z_event, z_matcher, z_command, z_extra) in targets:
    mu = {}
    command = (f"mu hook record {harness} || true" if harness == "muse" else
               f"mu hook stop {harness} --timeout {STOP_HOOK_TIMEOUT_S} || true")
    add(mu, stop, command, timeout=STOP_HOOK_TIMEOUT_S)
    mu_path = expected / path
    mu_path.parent.mkdir()
    mu_path.write_text(json.dumps(write_config(mu), indent=2) + "\n")

    muzzle = {}
    add(muzzle, z_event, z_command, matcher=z_matcher, **z_extra)
    muzzle_path = expected_muzzle / path
    muzzle_path.parent.mkdir()
    muzzle_path.write_text(json.dumps(write_config(muzzle), indent=2) + "\n")

    hooks = {}
    if harness == "grok":
        for event in ("SessionStart", "UserPromptSubmit", "SessionEnd"):
            add(hooks, event, GROK_BRIDGE)
    if harness == "muse":
        for event in ("SessionStart", "UserPromptSubmit", "PermissionRequest", "Stop",
                      "StopFailure", "Interrupt", "SessionEnd", "PreToolUse"):
            extra = {"async": True} if event == "Interrupt" else {}
            add(hooks, event, MUSE_BRIDGE, **extra)
    for event, entries in mu.items():
        hooks.setdefault(event, []).extend(entries)
    hooks.setdefault(z_event, []).extend(muzzle[z_event])
    example = json.loads((root / path).read_text())
    rebuilt = write_config(hooks)
    if json.dumps(example) != json.dumps(rebuilt):
        print(f"{path}: want {json.dumps(rebuilt)}")
PYBLOCK
)
check "every example matches the entry builders" "$rebuilt" ""
# murmur's own test for codex's older notify line: an uncommented `notify = [...]`
# naming murmur.
check "codex/config.toml runs no notify line" \
	"$(grep -cE '^[[:space:]]*notify[[:space:]]*=.*murmur' "$root/codex/config.toml" || true)" 0
for entry in "${examples[@]}"; do
	check "docs/harnesses.md links ${entry%%:*}" "$(grep -c "(../${entry%%:*})" "$root/docs/harnesses.md")" 1
done

# --- live init comparisons -----------------------------------------------------
# in_home <home> [VAR=value...] <cmd...>: run with nothing of the caller's
# environment but PATH. The VAR=value pairs are the
# only variables added. It runs in the home, so a write to a relative path (an
# empty variable taken for a directory) lands there, where the checks see it.
in_home() {
	local home=$1
	shift
	mkdir -p "$home"
	(cd "$home" && exec env -i PATH="$PATH" HOME="$home" TMPDIR="$tmp" \
		XDG_CONFIG_HOME="$home/.config" XDG_STATE_HOME="$home/.local/state" \
		XDG_DATA_HOME="$home/.local/share" XDG_CACHE_HOME="$home/.cache" "$@")
}

matches() {
	if cmp -s "$2" "$3"; then
		check "$1" same same
	else
		diff -u "$2" "$3" || true
		check "$1" differs same
	fi
}

# in_home changes directory, so resolve a relative executable here.
resolve_cli() {
	local cmd=${1:-$(command -v "$2" || true)}
	if [[ $cmd == */* && $cmd != /* ]]; then
		cmd=$PWD/$cmd
	fi
	printf '%s\n' "$cmd"
}

check_muzzle() {
	local cmd=$1 scenario=$2 home="$tmp/muzzle-$2" entry dest rc=0
	local -a vars=() args=(--hooks all) targets
	targets=("${examples[@]}")
	case $scenario in
		seeded) args=() ;;
		moved)
			vars=(CLAUDE_CONFIG_DIR="$home/claude" CODEX_HOME="$home/codex" GROK_HOME="$home/grok")
			targets[0]="claude/settings.json:claude/settings.json"
			targets[1]="codex/hooks.json:codex/hooks.json"
			targets[2]="grok/hooks.json:grok/hooks/hooks.json"
			;;
	esac
	if [[ $scenario == seeded ]]; then
		for entry in "${targets[@]}"; do
			dest=$home/${entry#*:}
			mkdir -p "$(dirname "$dest")"
			cp "$root/${entry%%:*}" "$dest"
		done
	fi
	in_home "$home" ${vars[@]+"${vars[@]}"} "$cmd" init ${args[@]+"${args[@]}"} >"$tmp/muzzle-$scenario.log" 2>&1 || rc=$?
	check "muzzle init succeeds in the $scenario home" "$rc" 0
	for entry in "${targets[@]}"; do
		dest=$home/${entry#*:}
		if [[ $scenario == seeded ]]; then
			matches "muzzle init preserves ${entry%%:*} in the $scenario home" "$root/${entry%%:*}" "$dest"
		else
			matches "${entry%%:*} matches muzzle init in the $scenario home" "$tmp/expected-muzzle/${entry%%:*}" "$dest"
		fi
	done
	if [[ $scenario == moved ]]; then
		check "muzzle init uses the moved Claude, Codex and Grok directories" \
			"$([[ -e $home/.claude || -e $home/.codex || -e $home/.grok ]] && echo yes || echo no)" no
	fi
}

muzzle=$(resolve_cli "${MUZZLE_CMD:-}" muzzle)
if [[ -n $muzzle ]] && in_home "$tmp/help" "$muzzle" init --help 2>&1 | grep -- --hooks >/dev/null; then
	for scenario in fresh seeded moved; do
		check_muzzle "$muzzle" "$scenario"
	done
elif [[ -n ${MUZZLE_CMD:-} ]]; then
	echo "FAIL muzzle init with --hooks is required (MUZZLE_CMD=$MUZZLE_CMD)"
	fail=1
else
	echo "SKIP examples against muzzle init: muzzle with a hook-writing init is unavailable (set MUZZLE_CMD)"
fi

# written <example> <file> <where>: compare the mu entries byte for byte.
written() {
	matches "$1 matches mu init$3" "$tmp/expected/$1" "$2"
}

mu=$(resolve_cli "${MU_CMD:-}" mu)
if [[ -z $mu ]] ||
	! in_home "$tmp/help" "$mu" init --help 2>&1 | grep -- --harness >/dev/null ||
	! in_home "$tmp/help" "$mu" hook --help 2>&1 | grep -E '^[[:space:]]+record[[:space:]]' >/dev/null; then
	if [[ -n ${MU_CMD:-} || -n ${REQUIRE_INITS:-} ]]; then
		echo "FAIL mu with --harness and hook record is required (MU_CMD=${MU_CMD:-unset})"
		fail=1
	else
		echo "SKIP examples against mu init: mu with hook record is unavailable (set MU_CMD)"
	fi
	exit "$fail"
fi

# A fresh home with every harness enabled.
fresh="$tmp/fresh"
rc=0
in_home "$fresh" "$mu" init --harness all >"$tmp/fresh.log" 2>&1 || rc=$?
check "mu init succeeds in an empty home" "$rc" 0
for entry in "${examples[@]}"; do
	written "${entry%%:*}" "$fresh/${entry#*:}" ""
done
# Hook configs aside, mu init writes only state and mu's skill copies (every
# skill mu ships, not only `mu`).
check "mu init writes no other config file" \
	"$(cd "$fresh" && find . -type f ! -path './.local/*' ! -path './.cache/*' ! -path './*/skills/*' | sort | tr '\n' ' ')" \
	"./.claude/settings.json ./.codex/hooks.json ./.config/muse/settings.json ./.grok/hooks/hooks.json "
check "mu's skill lands in claude's, codex's and grok's skill dirs" \
	"$(ls "$fresh/.claude/skills/mu/SKILL.md" "$fresh/.codex/skills/mu/SKILL.md" "$fresh/.grok/skills/mu/SKILL.md" 2>/dev/null | wc -l | tr -d ' ')" 3
check "nothing is written under ~/.agents" "$(test -e "$fresh/.agents" && echo yes || echo no)" no
# A home already holding the examples, codex/config.toml included, with no
# harness named: mu init finds the four set up, and changes nothing.
seeded="$tmp/seeded"
for entry in "${examples[@]}"; do
	mkdir -p "$(dirname "$seeded/${entry#*:}")"
	cp "$root/${entry%%:*}" "$seeded/${entry#*:}"
done
cp "$root/codex/config.toml" "$seeded/.codex/config.toml"
rc=0
in_home "$seeded" "$mu" init >"$tmp/seeded.out" 2>"$tmp/seeded.err" || rc=$?
check "mu init succeeds over the examples" "$rc" 0
check "mu init warns about nothing over the examples" "$(cat "$tmp/seeded.err")" ""
changed=""
for entry in "${examples[@]}"; do
	cmp -s "$root/${entry%%:*}" "$seeded/${entry#*:}" || changed+="${entry%%:*} "
done
check "mu init leaves the examples as they are" "$changed" ""

# --- CLAUDE_CONFIG_DIR, CODEX_HOME and GROK_HOME ------------------------------
moved="$tmp/moved"
claude_dir="$tmp/moved-dirs/claude" codex_dir="$tmp/moved-dirs/codex" grok_dir="$tmp/moved-dirs/grok"
dirs=(CLAUDE_CONFIG_DIR="$claude_dir" CODEX_HOME="$codex_dir" GROK_HOME="$grok_dir")
moved_examples=(
	"claude/settings.json:$claude_dir/settings.json"
	"codex/hooks.json:$codex_dir/hooks.json"
	"grok/hooks.json:$grok_dir/hooks/hooks.json"
	"muse/settings.json:$moved/.config/muse/settings.json"
)
rc=0
in_home "$moved" "${dirs[@]}" "$mu" init --harness all >"$tmp/moved.log" 2>&1 || rc=$?
check "mu init succeeds with the directories moved" "$rc" 0
for entry in "${moved_examples[@]}"; do
	written "${entry%%:*}" "${entry#*:}" " with the directories moved"
done
check "with the directories moved, the home holds only the others' configs" \
	"$(cd "$moved" && find . -type f ! -path './.local/*' ! -path './.cache/*' ! -path './*/skills/*' | sort | tr '\n' ' ')" \
	"./.config/muse/settings.json "
check "with the directories moved, no ~/.claude, ~/.codex or ~/.grok" \
	"$(ls -d "$moved/.claude" "$moved/.codex" "$moved/.grok" 2>/dev/null | wc -l | tr -d ' ')" 0
check "with the directories moved, they hold only their own configs" \
	"$(cd "$tmp/moved-dirs" && find . -type f ! -path './*/skills/*' | sort | tr '\n' ' ')" \
	"./claude/settings.json ./codex/hooks.json ./grok/hooks/hooks.json "
check "mu's skill lands in the moved skill dirs" \
	"$(ls "$claude_dir/skills/mu/SKILL.md" "$codex_dir/skills/mu/SKILL.md" "$grok_dir/skills/mu/SKILL.md" 2>/dev/null | wc -l | tr -d ' ')" 3

# The examples already in the moved directories, codex/config.toml included,
# no harness named: mu init finds all four set up and changes nothing.
rc=0
for entry in "${moved_examples[@]}"; do
	cp "$root/${entry%%:*}" "${entry#*:}"
done
cp "$root/codex/config.toml" "$codex_dir/config.toml"
in_home "$moved" "${dirs[@]}" "$mu" init >"$tmp/moved-again.out" 2>"$tmp/moved-again.err" || rc=$?
check "mu init succeeds over the moved examples" "$rc" 0
check "mu init warns about nothing over the moved examples" "$(cat "$tmp/moved-again.err")" ""
changed=""
for entry in "${moved_examples[@]}"; do
	cmp -s "$root/${entry%%:*}" "${entry#*:}" || changed+="${entry%%:*} "
done
check "mu init leaves the moved examples as they are" "$changed" ""
check "over the moved examples, still no ~/.claude, ~/.codex or ~/.grok" \
	"$(ls -d "$moved/.claude" "$moved/.codex" "$moved/.grok" 2>/dev/null | wc -l | tr -d ' ')" 0

# Only the moved directories, empty, and no harness named: mu init finds Claude
# Code, codex and Grok set up through the variables alone.
found="$tmp/found" found_dirs="$tmp/found-dirs"
fdirs=(CLAUDE_CONFIG_DIR="$found_dirs/claude" CODEX_HOME="$found_dirs/codex" GROK_HOME="$found_dirs/grok")
mkdir -p "$found_dirs/claude" "$found_dirs/codex" "$found_dirs/grok"
rc=0
in_home "$found" "${fdirs[@]}" "$mu" init >"$tmp/found.log" 2>&1 || rc=$?
check "mu init succeeds with only the moved directories" "$rc" 0
written claude/settings.json "$found_dirs/claude/settings.json" " found through CLAUDE_CONFIG_DIR"
written codex/hooks.json "$found_dirs/codex/hooks.json" " found through CODEX_HOME"
written grok/hooks.json "$found_dirs/grok/hooks/hooks.json" " found through GROK_HOME"
check "with only the moved directories, the home holds no config" \
	"$(cd "$found" && find . -type f ! -path './.local/*' ! -path './.cache/*' | sort | tr '\n' ' ')" ""
check "with only the moved directories, no ~/.claude, ~/.codex or ~/.grok" \
	"$(ls -d "$found/.claude" "$found/.codex" "$found/.grok" 2>/dev/null | wc -l | tr -d ' ')" 0

# Set but empty is unset: the layout of the empty home above.
empty="$tmp/empty-vars"
rc=0
in_home "$empty" CLAUDE_CONFIG_DIR= CODEX_HOME= GROK_HOME= "$mu" init --harness all >"$tmp/empty.log" 2>&1 || rc=$?
check "mu init succeeds with the variables empty" "$rc" 0
changed=""
for entry in "${examples[@]}"; do
	cmp -s "$tmp/expected/${entry%%:*}" "$empty/${entry#*:}" || changed+="${entry%%:*} "
done
check "with the variables empty, mu init writes the hooks under the home" "$changed" ""
check "with the variables empty, mu init writes no other config file" \
	"$(cd "$empty" && find . -type f ! -path './.local/*' ! -path './.cache/*' ! -path './*/skills/*' | sort | tr '\n' ' ')" \
	"./.claude/settings.json ./.codex/hooks.json ./.config/muse/settings.json ./.grok/hooks/hooks.json "

exit $fail
