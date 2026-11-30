#!/usr/bin/env python3
"""Muse OSC 7501 mapping, tty output, and async interrupt ordering."""

from __future__ import annotations

import base64
from contextlib import ExitStack
import fcntl
import importlib.machinery
import importlib.util
import io
import json
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

# Selected rows from murmur release/2.x test/fixtures/u0-muse.jsonl.
# Keep event fields and ancestor names, with session and turn IDs anonymized.
FIXTURE = Path(__file__).with_name("fixtures") / "muse_osc7501.jsonl"
RECORDED = {row["line"]: row for row in map(json.loads, FIXTURE.read_text().splitlines())}

SCRIPT = Path(__file__).resolve().parents[1] / "muse" / "osc7501"


def load():
    loader = importlib.machinery.SourceFileLoader("muse_osc7501", str(SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec is not None
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def verify(seq: bytes) -> dict[str, str]:
    """Mirror the receiver's framing and field decoding for Muse reports."""
    packet = re.fullmatch(rb"\x1b\]7501;([\x20-\x7e]+)\x1b\\", seq)
    if packet is None:
        raise ValueError("invalid OSC 7501 envelope")
    pairs = [pair.split("=", 1) for pair in packet[1].decode("ascii").split(":")]
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError("repeated OSC 7501 field")
    if "msg" in fields:
        msg = base64.b64decode(fields["msg"], validate=True)
        if len(msg) > 200:
            raise ValueError("oversized message")
        fields["msg"] = msg.decode("utf-8")
        if re.search(r"[\x00-\x1f\x7f-\x9f]", fields["msg"]):
            raise ValueError("control character in message")
    return fields


class BridgeTests(unittest.TestCase):
    def setUp(self) -> None:
        self.hook = load()
        stack = ExitStack()
        self.addCleanup(stack.close)
        tmp = stack.enter_context(tempfile.TemporaryDirectory())
        stack.enter_context(mock.patch.object(self.hook.tempfile, "gettempdir", return_value=tmp))
        self.writer = stack.enter_context(mock.patch.object(self.hook, "write_all"))

    def run_hook(self, event, tty="/dev/ttys004", parents=None, **fields):
        payload = json.dumps({"hook_event_name": event, "session_id": "session", **fields})
        parents = parents or [[300, "muse"], [1, "launchd"]]
        rows = {
            str(pid): f"{ppid} {tty.removeprefix('/dev/')} {comm}"
            for (pid, comm), (ppid, _) in zip(parents, parents[1:])
        }
        self.writer.reset_mock()
        with (
            mock.patch("sys.stdin", io.StringIO(payload)),
            mock.patch.object(os, "getppid", return_value=parents[0][0]),
            mock.patch.object(
                subprocess, "run",
                side_effect=lambda argv, **_: subprocess.CompletedProcess(
                    argv, 0, stdout=rows[argv[-1]]
                ),
            ),
            mock.patch.object(
                self.hook, "_open_tty", side_effect=lambda _: os.open(os.devnull, os.O_WRONLY)
            ),
        ):
            self.assertEqual(self.hook.main(), 0)
        if self.writer.called:
            self.writer.assert_called_once()
            return verify(self.writer.call_args.args[1])
        return None

    def replay(self, line, *, parents=None, **overrides):
        row = RECORDED[line]
        fields = {**row["payload"], **overrides}
        return self.run_hook(fields.pop("hook_event_name"), parents=parents or row["parents"], **fields)

    def test_replay_nested_run_leaves_outer_status_and_session_intact(self) -> None:
        states = {17: "working", 27: "blocked", 29: "done"}
        for line in range(17, 30):
            with self.subTest(line=line):
                report = self.replay(line)
                self.assertEqual(report["state"] if report else None, states.get(line))

    def test_live_different_owner_rejects_foreign_events_until_session_start(self) -> None:
        other_parents = RECORDED[47]["parents"]
        self.assertEqual(self.replay(17)["state"], "working")
        with mock.patch.object(os, "kill", return_value=None):
            for line in (20, 21, 25):
                with self.subTest(line=line):
                    self.assertIsNone(self.replay(line, parents=other_parents))
            self.assertEqual(self.replay(47), {"state": "idle", "app": "muse"})

    def test_nested_run_cannot_claim_an_unowned_tty(self) -> None:
        self.assertIsNone(self.replay(19))
        self.assertEqual(self.replay(17)["state"], "working")

    def test_new_process_can_claim_tty_after_previous_owner_exits(self) -> None:
        self.assertEqual(self.replay(17)["state"], "working")
        with mock.patch.object(os, "kill", side_effect=ProcessLookupError):
            report = self.replay(48, hook_event_name="PreToolUse")
        self.assertEqual(report, {"state": "working", "app": "muse"})

    def test_session_start_takes_over_from_unknown_owner(self) -> None:
        unrecognized = [[300, "muse"], [1, "launchd"]]
        self.assertEqual(self.replay(17, parents=unrecognized)["state"], "working")
        self.assertEqual(self.replay(47), {"state": "idle", "app": "muse"})
        self.assertEqual(self.replay(48)["state"], "working")

    def test_same_process_can_start_a_new_session_without_session_end(self) -> None:
        parents = RECORDED[17]["parents"]
        self.assertEqual(self.replay(17)["state"], "working")
        self.assertEqual(self.replay(47, parents=parents), {"state": "idle", "app": "muse"})
        self.assertEqual(self.replay(48, parents=parents)["state"], "working")

    def test_unnamed_outer_protects_session_from_nested_run(self) -> None:
        outer = [[300, "custom-muse"], [1, "launchd"]]
        nested = [[400, "custom-muse"], [300, "custom-muse"], [1, "launchd"]]
        self.assertEqual(self.replay(17, parents=outer)["state"], "working")
        with mock.patch.object(os, "kill", return_value=None):
            # Even SessionStart from a nested child of the live outer owner is dropped.
            self.assertIsNone(self.replay(47, parents=nested))
            self.assertIsNone(self.replay(48, parents=nested))

    def test_late_stop_from_old_session_after_new_does_not_flicker(self) -> None:
        parents = RECORDED[17]["parents"]
        self.assertEqual(self.replay(17, parents=parents)["state"], "working")
        # /new in the same process starts session 2.
        self.assertEqual(self.replay(47, parents=parents), {"state": "idle", "app": "muse"})
        # Late Stop from session 1 in the same process must be dropped.
        self.assertIsNone(self.replay(29, parents=parents))
        # Session 2 still owns the tty.
        self.assertEqual(self.replay(48, parents=parents)["state"], "working")

    def test_corrupt_state_non_int_owner_and_lock_timeout_do_not_crash(self) -> None:
        tty = "/dev/ttys004"
        state_file = self.hook._turn_file(tty)
        for bad in (["other", "t1", "not-a-pid"], ["other", "t1", True], ["other", "t1", 0]):
            state_file.write_text(json.dumps(bad))
            self.assertEqual(self.run_hook("PreToolUse", tty=tty), {"state": "working", "app": "muse"})
        # A held flock times out cleanly without hanging or writing.
        with state_file.open("r+b") as holder:
            fcntl.flock(holder, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with mock.patch.object(self.hook, "_LOCK_TIMEOUT_S", 0.02):
                self.assertIsNone(self.run_hook("Stop", tty=tty))

    def test_replay_interrupt_after_its_stop_preserves_done(self) -> None:
        for line, expected in [(47, "idle"), (48, "working"), (49, "done"),
                               (50, None), (51, None), (52, "clear")]:
            with self.subTest(line=line):
                report = self.replay(line)
                self.assertEqual(report["state"] if report else None, expected)

    def test_interrupt_after_stop_failure_preserves_error(self) -> None:
        self.replay(48)
        failure = self.replay(49, hook_event_name="StopFailure", turn_id=None, error="rate limit")
        self.assertEqual(failure["state"], "error")
        self.assertIsNone(self.replay(51))

    def test_active_turn_can_first_appear_in_a_tool_or_permission_hook(self) -> None:
        for event, state in [("PreToolUse", "working"), ("PermissionRequest", "blocked")]:
            with self.subTest(event=event):
                self.replay(17)
                self.replay(29)
                # Recorded Stop on line 37 belongs to a turn started by a subagent
                # result. Use its identifiers to exercise the tool/permission path.
                self.assertEqual(self.replay(37, hook_event_name=event)["state"], state)
                report = self.replay(37, hook_event_name="Interrupt")
                self.assertEqual(report, {"state": "idle", "app": "muse"})

    def test_lifecycle_events(self) -> None:
        cases = [
            ("SessionStart", {}, {"state": "idle", "app": "muse"}),
            ("UserPromptSubmit", {"turn_id": "t1"}, {"state": "working", "app": "muse"}),
            ("PreToolUse", {"tool_name": "bash"}, {"state": "working", "app": "muse", "msg": "bash"}),
            ("PermissionRequest", {}, {"state": "blocked", "app": "muse", "kind": "permission"}),
            ("Stop", {"turn_id": "t1"}, {"state": "done", "app": "muse"}),
            ("StopFailure", {"error": "rate limit", "error_details": "retry later"},
             {"state": "error", "app": "muse", "msg": "rate limit: retry later"}),
            ("SessionEnd", {}, {"state": "clear"}),
            ("SubagentStop", {}, None),
        ]
        for event, payload, expected in cases:
            with self.subTest(event=event):
                self.assertEqual(self.run_hook(event, **payload), expected)

    def test_message_is_sanitized_and_capped_at_a_utf8_boundary(self) -> None:
        result = self.run_hook("PreToolUse", tool_name="a\t\x1b\x85b " + "界" * 100)
        self.assertEqual(result["msg"], "a b " + "界" * 65)
        result = self.run_hook("PreToolUse", tool_name="x" * 201)
        self.assertEqual(result["msg"], "x" * 200)

    def test_delayed_interrupt_can_only_idle_its_own_turn(self) -> None:
        self.run_hook("UserPromptSubmit", turn_id="old")
        self.run_hook("Stop", turn_id="old")
        self.assertIsNone(self.run_hook("Interrupt", turn_id="old"))
        self.run_hook("UserPromptSubmit", turn_id="new")
        self.run_hook("PreToolUse", tool_name="bash")
        self.assertIsNone(self.run_hook("Interrupt", turn_id="old"))
        self.assertEqual(self.run_hook("Interrupt", turn_id="new"), {"state": "idle", "app": "muse"})

    def test_interrupt_state_is_per_tty_and_reset_by_session_boundaries(self) -> None:
        self.run_hook("UserPromptSubmit", turn_id="t1")
        self.assertIsNone(self.run_hook("Interrupt", tty="/dev/ttys005", turn_id="t1"))
        self.assertIsNone(self.run_hook("Interrupt"))
        self.run_hook("SessionEnd")
        self.assertIsNone(self.run_hook("Interrupt", turn_id="t1"))
        self.run_hook("UserPromptSubmit", turn_id="t2")
        self.run_hook("SessionStart")
        self.assertIsNone(self.run_hook("Interrupt", turn_id="t2"))

    def test_prompt_and_interrupt_hold_the_tty_lock_through_the_write(self) -> None:
        tty = "/dev/ttys004"
        state_file = self.hook._turn_file(tty)

        def check_lock(_fd, _seq):
            with state_file.open("rb") as other_hook:
                with self.assertRaises(BlockingIOError):
                    fcntl.flock(other_hook, fcntl.LOCK_EX | fcntl.LOCK_NB)

        self.writer.side_effect = check_lock
        self.assertEqual(self.run_hook("UserPromptSubmit", tty=tty, turn_id="t1")["state"], "working")
        self.assertEqual(self.run_hook("Interrupt", tty=tty, turn_id="t1")["state"], "idle")

    def test_token_does_not_add_an_osc7577_report(self) -> None:
        with mock.patch.dict(os.environ, {"OSC7577_TOKEN": "token"}):
            self.assertEqual(self.run_hook("SessionStart"), {"state": "idle", "app": "muse"})

    def test_invalid_input_and_missing_tty_are_silent(self) -> None:
        with mock.patch.object(self.hook, "_ancestry", return_value=(None, None, False, ())):
            for raw in ("{not json", "[]", '{"hook_event_name":"Stop"}'):
                with (
                    self.subTest(raw=raw),
                    mock.patch("sys.stdin", io.StringIO(raw)),
                    mock.patch.object(self.hook.os, "open", side_effect=OSError),
                ):
                    self.assertEqual(self.hook.main(), 0)
                    self.writer.assert_not_called()


class TtyTests(unittest.TestCase):
    def test_walk_skips_detached_parent_and_opens_ancestor_tty(self) -> None:
        hook = load()
        responses = [
            subprocess.CompletedProcess([], 0, stdout="  200 ?? sh\n"),
            subprocess.CompletedProcess([], 0, stdout="  1 ttys004 /opt/muse/bin/muse\n"),
        ]
        with mock.patch.object(subprocess, "run", side_effect=responses) as run:
            tty, muse_pid, nested, _ancestors = hook._ancestry(300)
            self.assertEqual((muse_pid, nested), (200, False))
            self.assertEqual([call.args[0][-1] for call in run.call_args_list], ["300", "200"])
        with mock.patch.object(os, "open", side_effect=[OSError, 7]) as opener:
            self.assertEqual(hook._open_tty(tty), 7)
            flags = os.O_WRONLY | os.O_NOCTTY | os.O_NONBLOCK
            self.assertEqual(opener.call_args_list, [
                mock.call("/dev/tty", flags),
                mock.call("/dev/ttys004", flags),
            ])

    def test_write_handles_short_writes_and_bounds_retries(self) -> None:
        hook = load()
        with mock.patch.object(os, "write", side_effect=[1, 2]) as write:
            self.assertTrue(hook.write_all(7, b"abc"))
            self.assertEqual(write.call_args_list, [mock.call(7, b"abc"), mock.call(7, b"bc")])
        with (
            mock.patch.object(os, "write", side_effect=BlockingIOError) as write,
            mock.patch.object(hook.time, "sleep"),
        ):
            self.assertFalse(hook.write_all(7, b"abc", retries=2))
            self.assertEqual(write.call_count, 3)


if __name__ == "__main__":
    unittest.main()
