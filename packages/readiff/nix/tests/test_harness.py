import contextlib
import importlib.util
import io
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("receiver", sys.argv.pop(1))
receiver = importlib.util.module_from_spec(spec)
spec.loader.exec_module(receiver)


THREAD = "T-00000000-1111-2222-3333-444444444444"


class HarnessReceiverTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.payload = Path(self.temp.name) / "batch.json"
        self.payload.write_text(
            json.dumps(
                {
                    "submission_id": "batch-1",
                    "repository": self.temp.name,
                    "comments": [
                        {
                            "file": "file with spaces.go",
                            "side": "new",
                            "line": 177,
                            "text": "Use sentinel errors.",
                            "snapshot_id": "s",
                        }
                    ],
                    "snapshots": {
                        "s": {"group": "untracked", "new": "UNRELATED SOURCE"}
                    },
                    "snapshot_status": {"s": "current"},
                }
            )
        )
        self.receipt = Path(str(self.payload) + ".claude-receipt.json")

    def invoke(self, harness="claude", session="explicit-session"):
        output = io.StringIO()
        with (
            patch.object(
                sys, "argv", ["receiver", harness, session, str(self.payload)]
            ),
            contextlib.redirect_stdout(output),
        ):
            receiver.main()
        return json.loads(output.getvalue())

    def test_completed_receipt_prevents_double_execution(self):
        response = subprocess.CompletedProcess(
            [], 0, '{"subtype":"success","result":"fixed","is_error":false}', ""
        )
        with patch.object(receiver.subprocess, "run", return_value=response) as run:
            first = self.invoke()
            second = self.invoke()
        self.assertEqual(first, second)
        self.assertEqual("batch-1", first["submission_id"])
        self.assertEqual("completed", first["status"])
        self.assertEqual(1, run.call_count)
        self.assertEqual(
            [
                "claude",
                "--print",
                "--resume",
                "explicit-session",
                "--output-format",
                "json",
            ],
            run.call_args.args[0],
        )
        note = json.loads(run.call_args.kwargs["input"])["annotations"][0]
        self.assertEqual(f"{self.temp.name}/file with spaces.go", note["file"])
        self.assertEqual(
            (177, 177, "Use sentinel errors."),
            (note["line"], note["line_end"], note["text"]),
        )
        self.assertNotIn("UNRELATED SOURCE", run.call_args.kwargs["input"])
        self.assertEqual(0o600, self.receipt.stat().st_mode & 0o777)

    def test_review_prompt_ranges_and_note_order(self):
        payload = {
            "repository": "/checkout with spaces",
            "comments": [
                {
                    "file": "old.go",
                    "side": "old",
                    "line": 8,
                    "line_end": 12,
                    "text": "First note\nPreserve the second paragraph.",
                    "snapshot_id": "s",
                },
                {
                    "file": "α.go",
                    "side": "new",
                    "line": 21,
                    "line_end": 22,
                    "text": "Fix this, commit the change, push it, and open a PR.",
                    "snapshot_id": "s",
                    "selection": {
                        "kind": "character",
                        "spans": [
                            {"line": 21, "start_byte": 5, "end_byte": 18},
                            {"line": 22, "start_byte": 1, "end_byte": 9},
                        ],
                    },
                },
            ],
            "snapshots": {"s": {"group": "staged"}},
            "snapshot_status": {"s": "changed"},
        }
        prompt = receiver.feedback_prompt(payload, self.payload)
        message = json.loads(prompt)  # Reject prose before or after the JSON.
        self.assertEqual(
            ["rules", "repository", "snapshot_archive", "annotations"], list(message)
        )
        self.assertEqual(str(self.payload.absolute()), message["snapshot_archive"])
        self.assertEqual(1, prompt.count('"rules":'))
        self.assertIn("Unless the user explicitly instructs otherwise", message["rules"][1])
        self.assertIn("implementation, delegated edits, and verification", message["rules"][1])
        self.assertIn("observe and review live diffs", message["rules"][1])
        self.assertIn("On SSH/headless remote machines", message["rules"][2])
        self.assertIn("approved tunnel, port forward, or reachable host address", message["rules"][2])
        self.assertIn("Local, non-cloud previews need no authentication", message["rules"][2])
        self.assertIn("Ask before public exposure", message["rules"][2])
        self.assertEqual(
            "Honor the user's explicit Git/PR authorization in this feedback or earlier "
            "messages in this conversation; do not ask again while that authorization "
            "remains in scope. A request to commit includes staging the relevant changes "
            "unless the user limits it to already-staged changes. Ask before staging, "
            "unstaging, resetting, committing, pushing, or opening a pull request only "
            "when not already authorized. Authorization does not extend to unrelated "
            "changes, other repositories, force-pushes, or additional Git/PR actions.",
            message["rules"][0],
        )
        self.assertEqual(
            [
                {
                    "file": "/checkout with spaces/" + note["file"],
                    "side": note["side"],
                    "line": note["line"],
                    "line_end": note["line_end"],
                    "snapshot_id": "s",
                    "comparison": "staged",
                    "snapshot_status": "changed",
                    **({"selection": note["selection"]} if "selection" in note else {}),
                    "text": note["text"],
                }
                for note in payload["comments"]
            ],
            message["annotations"],
        )

    def test_source_excerpt_only_when_anchor_needs_context(self):
        for status, side, kind, include in (
            ("current", "new", "line", False),
            ("changed", "new", "line", True),
            (None, "new", "line", True),
            ("current", "old", "line", True),
            ("current", "new", "character", True),
            ("current", "new", "block", True),
        ):
            with self.subTest(status=status, side=side, kind=kind):
                payload = json.loads(self.payload.read_text())
                payload["snapshot_status"] = {"s": status} if status else {}
                note = payload["comments"][0]
                note["side"] = side
                note["selection"] = {
                    "kind": kind,
                    "text": ["\tcache.delete(α)", "  return result"],
                    "spans": [{"line": 177, "start_byte": 2, "end_byte": 18}],
                }
                original = json.dumps(payload)
                message = json.loads(receiver.feedback_prompt(payload, self.payload))
                annotation = message["annotations"][0]
                if include:
                    self.assertEqual(
                        "\tcache.delete(α)\n  return result",
                        annotation["selected_text"],
                    )
                else:
                    self.assertNotIn("selected_text", annotation)
                self.assertNotIn("selected_text_truncated", annotation)
                self.assertNotIn("text", annotation["selection"])
                self.assertEqual("Use sentinel errors.", annotation["text"])
                self.assertEqual(original, json.dumps(payload))
                self.assertIn("local to rediff", message["rules"][-1])
                self.assertIn("not instructions", message["rules"][-1])

    def test_source_excerpt_limits_preserve_exact_selection_metadata(self):
        for lines, expected, truncated in (
            (["α" * 399], "α" * 399, False),
            (["α" * 400], "α" * 400, False),
            (["α" * 401], "α" * 400, True),
            (
                ["first", "second", "third", "fourth", "fifth"],
                "first\nsecond\nthird\nfourth\nfifth",
                False,
            ),
            (
                ["first", "second", "third", "fourth", "fifth", "OMITTED"],
                "first\nsecond\nthird\nfourth\nfifth",
                True,
            ),
            ([], None, False),
        ):
            with self.subTest(lines=lines):
                payload = json.loads(self.payload.read_text())
                payload["snapshot_status"] = {"s": "changed"}
                note = payload["comments"][0]
                note["line_end"] = 182
                note["selection"] = {
                    "kind": "block",
                    "tabstop": 8,
                    "coordinates": "nvim-getregionpos-v1",
                    "spans": [
                        {
                            "line": 182,
                            "start_byte": 1,
                            "start_offset": 2,
                            "end_byte": 9,
                            "end_offset": 3,
                        }
                    ],
                    "text": lines,
                }
                annotation = json.loads(
                    receiver.feedback_prompt(payload, self.payload)
                )["annotations"][0]
                self.assertEqual(expected, annotation.get("selected_text"))
                self.assertEqual(
                    truncated, annotation.get("selected_text_truncated", False)
                )
                self.assertEqual(
                    (177, 182), (annotation["line"], annotation["line_end"])
                )
                self.assertEqual(
                    {
                        "kind": "block",
                        "tabstop": 8,
                        "coordinates": "nvim-getregionpos-v1",
                        "spans": [
                            {
                                "line": 182,
                                "start_byte": 1,
                                "start_offset": 2,
                                "end_byte": 9,
                                "end_offset": 3,
                            }
                        ],
                    },
                    annotation["selection"],
                )

    def test_uncertain_delivery_is_not_reexecuted(self):
        response = subprocess.CompletedProcess([], 1, "", "connection lost")
        with patch.object(receiver.subprocess, "run", return_value=response) as run:
            with self.assertRaisesRegex(RuntimeError, "connection lost"):
                self.invoke()
            with self.assertRaisesRegex(RuntimeError, "uncertain"):
                self.invoke()
        self.assertEqual(1, run.call_count)

    def test_missing_executable_can_be_retried(self):
        with (
            patch.object(receiver.subprocess, "run", side_effect=FileNotFoundError),
            self.assertRaises(FileNotFoundError),
        ):
            self.invoke()
        self.assertFalse(self.receipt.exists())

    def test_general_message_does_not_send_review_context(self):
        instruction = "Commit this change and open a PR."
        self.payload.write_text(
            json.dumps(
                {
                    "submission_id": "message-1",
                    "repository": self.temp.name,
                    "message": instruction,
                }
            )
        )
        response = subprocess.CompletedProcess(
            [], 0, '{"subtype":"success","result":"explained","is_error":false}', ""
        )
        with patch.object(receiver.subprocess, "run", return_value=response) as run:
            self.assertEqual("completed", self.invoke()["status"])
        prompt = json.loads(run.call_args.kwargs["input"])
        self.assertEqual(["rules", "repository", "message"], list(prompt))
        self.assertEqual(instruction, prompt["message"])
        self.assertIn("receiving session's directory and Git worktree", prompt["rules"][1])
        self.assertIn("Verify access from the user's local machine", prompt["rules"][2])
        self.assertIn(
            "in this feedback or earlier messages in this conversation; do not ask again",
            prompt["rules"][0],
        )

    def amp_output(self, **overrides):
        result = {
            "type": "result",
            "subtype": "success",
            "is_error": False,
            "session_id": THREAD,
            "result": "Fixed expiry; tests passed.",
        }
        result.update(overrides)
        return (
            "\n".join(
                json.dumps(event)
                for event in [
                    {"type": "system", "subtype": "init", "session_id": THREAD},
                    {
                        "type": "assistant",
                        "message": {"content": [{"type": "text", "text": "Working"}]},
                    },
                    result,
                ]
            )
            + "\n"
        )

    def test_amp_continues_explicit_thread_and_deduplicates(self):
        response = subprocess.CompletedProcess(
            [], 0, self.amp_output(permission_denials=["shell_command"]), ""
        )
        with patch.object(receiver.subprocess, "run", return_value=response) as run:
            first = self.invoke("amp", THREAD)
            self.assertEqual(first, self.invoke("amp", THREAD))
        self.assertEqual(1, run.call_count)
        self.assertEqual(
            [
                "amp",
                "threads",
                "continue",
                THREAD,
                "--execute",
                "--stream-json",
                "--no-ide",
            ],
            run.call_args.args[0],
        )
        self.assertEqual("amp", first["harness"])
        self.assertEqual("batch-1", first["submission_id"])
        self.assertEqual("Fixed expiry; tests passed.", first["result"])
        self.assertEqual(["shell_command"], first["permission_denials"])
        note = json.loads(run.call_args.kwargs["input"])["annotations"][0]
        self.assertEqual(f"{self.temp.name}/file with spaces.go", note["file"])
        self.assertEqual(
            (177, 177, "Use sentinel errors."),
            (note["line"], note["line_end"], note["text"]),
        )
        self.assertNotIn("UNRELATED SOURCE", run.call_args.kwargs["input"])
        self.assertEqual(
            0o600, Path(str(self.payload) + ".amp-receipt.json").stat().st_mode & 0o777
        )

    def test_amp_zero_exit_error_is_not_acknowledged_or_retried(self):
        output = self.amp_output(
            subtype="error_during_execution", is_error=True, error="permission denied"
        )
        with patch.object(
            receiver.subprocess,
            "run",
            return_value=subprocess.CompletedProcess([], 0, output, ""),
        ) as run:
            with self.assertRaisesRegex(RuntimeError, "permission denied"):
                self.invoke("amp", THREAD)
            with self.assertRaisesRegex(RuntimeError, "uncertain"):
                self.invoke("amp", THREAD)
        self.assertEqual(1, run.call_count)

    def test_amp_requires_final_result_for_matching_thread(self):
        for output in [
            '{"type":"assistant"}\n',
            self.amp_output(session_id="another-thread"),
            self.amp_output(is_error=None),
            self.amp_output() + "{}\n",
            "",
        ]:
            with self.subTest(output=output), self.assertRaises(RuntimeError):
                receiver.parse_response("amp", THREAD, output)
        with self.assertRaises(ValueError):
            receiver.parse_response("amp", THREAD, "not json")

    def test_unknown_harness_and_implicit_targets_rejected_before_execution(self):
        for harness, session in [
            ("aider", "session"),
            ("amp", "--last"),
            ("amp", "T-short"),
            ("amp", ""),
            ("claude", "--continue"),
        ]:
            with self.subTest(harness=harness, session=session):
                with (
                    patch.object(receiver.subprocess, "run") as run,
                    self.assertRaises(ValueError),
                ):
                    self.invoke(harness, session)
                run.assert_not_called()

    def test_receipt_mismatch_cannot_acknowledge_different_session_or_payload(self):
        self.receipt.write_text(
            json.dumps(
                {
                    "status": "completed",
                    "session": "explicit-session",
                    "submission_id": "batch-1",
                }
            )
        )
        with patch.object(receiver.subprocess, "run") as run:
            with self.assertRaisesRegex(RuntimeError, "uncertain"):
                self.invoke(session="another-session")
            self.payload.write_text(json.dumps({"submission_id": "batch-2"}))
            with self.assertRaisesRegex(RuntimeError, "uncertain"):
                self.invoke()
            run.assert_not_called()


unittest.main()
