import unittest

from model import (
    PLAINTEXT_CREDENTIAL_FIELDS,
    PLAINTEXT_CREDENTIAL_VALUES,
    Capability,
    CryptoConfig,
    InvariantViolation,
    InvalidTransitionError,
    MigrationMachine,
    descriptor_for,
    descriptor_values_for,
    make_symmetric_cipher,
    validate_descriptor,
    validate_descriptor_fields,
)

PAYLOAD = b"payload-bytes-for-migration"
CREDENTIAL = b"secret-credential-value"

MATCHING_REFS = frozenset({"ref-a"})
MISMATCHED_REFS = frozenset({"ref-b"})
DRV_PATH = "/nix/store/aaa-oikos-home"
OTHER_DRV_PATH = "/nix/store/bbb-oikos-home"


def verify_pass(machine):
    return machine.verify(MATCHING_REFS, MATCHING_REFS, DRV_PATH, DRV_PATH)


def verify_refs_mismatch(machine):
    return machine.verify(MATCHING_REFS, MISMATCHED_REFS, DRV_PATH, DRV_PATH)


def collected_machine():
    machine = MigrationMachine()
    machine.collect(True, payload=PAYLOAD, credentials=CREDENTIAL)
    return machine


def drive_to_restored(credentials_with_bundle=True, ciphertext_only=True):
    machine = MigrationMachine()
    machine.collect(
        credentials_with_bundle, payload=PAYLOAD, credentials=CREDENTIAL
    )
    machine.seal(ciphertext_only)
    machine.transport()
    machine.restore()
    return machine


def drive_to_verified(
    credentials_with_bundle=True, ciphertext_only=True, *, reauthenticate=False
):
    machine = drive_to_restored(credentials_with_bundle, ciphertext_only)
    verify_pass(machine)
    if reauthenticate:
        machine.reauthenticate(b"re-authenticated-credential")
    return machine


class Invariant1ResumeOnlyAfterVerify(unittest.TestCase):
    def test_positive_resume_after_successful_verify(self):
        machine = drive_to_verified(True, True)
        machine.resume()
        self.assertEqual(machine.phase, "Resumed")
        self.assertTrue(machine.verified)
        self.assertFalse(machine.class_b_failed)

    def test_negative_resume_before_verify_is_blocked(self):
        machine = drive_to_restored(True, True)
        self.assertEqual(machine.phase, "Restored")
        with self.assertRaises(InvalidTransitionError):
            machine.resume()
        self.assertNotEqual(machine.phase, "Resumed")

    def test_negative_tampered_resumed_without_verify_fails_invariant(self):
        machine = drive_to_restored(True, True)
        machine.phase = "Resumed"
        with self.assertRaises(AssertionError):
            machine.check_invariants()


class Invariant2NoPlaintextCredentialInDescriptor(unittest.TestCase):
    def test_positive_all_undecided_branches_have_no_plaintext_credential_field(self):
        for cwb in (True, False):
            for co in (True, False):
                with self.subTest(credentials_with_bundle=cwb, ciphertext_only=co):
                    machine = drive_to_restored(cwb, co)
                    self.assertFalse(
                        machine.descriptor_fields & PLAINTEXT_CREDENTIAL_FIELDS
                    )
                    self.assertFalse(
                        machine.sealed_descriptor_fields
                        & PLAINTEXT_CREDENTIAL_FIELDS
                    )

    def test_negative_plaintext_descriptor_fields_rejected_by_validator(self):
        for bad in (
            "plaintext_credential",
            "password_plaintext",
            "token_plaintext",
        ):
            with self.subTest(bad_field=bad):
                with self.assertRaises(InvariantViolation):
                    validate_descriptor_fields({"namespace_config", bad})

    def test_negative_tampered_descriptor_blocks_next_transition(self):
        machine = MigrationMachine()
        machine.collect(True, payload=PAYLOAD, credentials=CREDENTIAL)
        machine.seal(True)
        machine.descriptor_fields.add("token_plaintext")
        with self.assertRaises(AssertionError):
            machine.check_invariants()
        with self.assertRaises(AssertionError):
            machine.transport()
        self.assertEqual(machine.phase, "Sealed")

    def test_positive_descriptor_for_both_credential_modes(self):
        self.assertIn(
            "credential_ciphertext_ref", descriptor_for("in_bundle_encrypted", True)
        )
        self.assertIn(
            "credential_pending_reauth", descriptor_for("pending_reauth", False)
        )


class Invariant3EpochRotationInvalidatesOldCapabilities(unittest.TestCase):
    def test_positive_current_epoch_capability_validates(self):
        machine = collected_machine()
        cap = machine.mint_capability("cap-a")
        self.assertEqual(cap.epoch, machine.current_epoch)
        self.assertTrue(machine.validate_capability(cap))
        self.assertIs(machine.require_capability(cap), cap)

    def test_negative_old_capability_invalid_after_rotation(self):
        machine = collected_machine()
        old = machine.mint_capability("cap-a")
        machine.rotate_epoch()
        self.assertEqual(machine.current_epoch, 1)
        self.assertEqual(machine.capabilities, set())
        self.assertFalse(machine.validate_capability(old))
        with self.assertRaises(InvariantViolation):
            machine.require_capability(old)

    def test_negative_tampered_old_epoch_capability_fails_invariant(self):
        machine = collected_machine()
        machine.mint_capability("cap-a")
        machine.rotate_epoch()
        machine.capabilities.add(Capability(id="cap-old", epoch=0))
        with self.assertRaises(AssertionError):
            machine.check_invariants()

    def test_negative_revoked_cap_id_cannot_be_reused_after_rotation(self):
        machine = collected_machine()
        machine.mint_capability("cap-a")
        machine.rotate_epoch()
        self.assertIn("cap-a", machine.revoked_cap_ids)
        with self.assertRaises(InvalidTransitionError):
            machine.mint_capability("cap-a")
        fresh = machine.mint_capability("cap-b")
        self.assertEqual(fresh.epoch, machine.current_epoch)
        self.assertTrue(machine.validate_capability(fresh))


class Invariant4ClassBFailureIsExplicit(unittest.TestCase):
    def test_positive_class_b_failure_enters_failed_and_latches(self):
        machine = drive_to_restored(True, True)
        phase = verify_refs_mismatch(machine)
        self.assertEqual(phase, "Failed")
        self.assertEqual(machine.phase, "Failed")
        self.assertTrue(machine.class_b_failed)
        self.assertFalse(machine.verified)
        machine.check_invariants()

    def test_positive_class_b_pass_is_not_failed(self):
        machine = drive_to_verified(True, True)
        self.assertFalse(machine.class_b_failed)
        self.assertTrue(machine.verified)

    def test_negative_failure_state_tampered_back_to_restored_fails_invariant(self):
        machine = drive_to_restored(True, True)
        verify_refs_mismatch(machine)
        machine.phase = "Restored"
        with self.assertRaises(AssertionError):
            machine.check_invariants()

    def test_negative_failed_machine_blocks_further_actions(self):
        machine = drive_to_restored(True, True)
        verify_refs_mismatch(machine)
        for action in (
            machine.resume,
            lambda: machine.mint_capability("cap-x"),
            machine.rotate_epoch,
            lambda: machine.collect(True),
        ):
            with self.subTest(action=action):
                with self.assertRaises(InvalidTransitionError):
                    action()
        self.assertEqual(machine.phase, "Failed")


class Invariant5FailedPhaseOnlyFromClassB(unittest.TestCase):
    def test_positive_failed_phase_always_has_class_b_failed_latched(self):
        machine = drive_to_restored(False, False)
        verify_refs_mismatch(machine)
        self.assertEqual(machine.phase, "Failed")
        self.assertTrue(machine.class_b_failed)

    def test_negative_failed_without_class_b_failure_fails_invariant(self):
        machine = MigrationMachine()
        machine.phase = "Failed"
        with self.assertRaises(AssertionError):
            machine.check_invariants()


class Invariant6DescriptorStableAfterSeal(unittest.TestCase):
    def test_positive_descriptor_unchanged_from_seal_through_resume(self):
        machine = MigrationMachine()
        machine.collect(True, payload=PAYLOAD, credentials=CREDENTIAL)
        sealed = machine.seal(True)
        for action in (machine.transport, machine.restore):
            action()
            self.assertEqual(machine.descriptor_fields, machine.sealed_descriptor_fields)
            self.assertEqual(frozenset(machine.descriptor_fields), sealed)
        verify_pass(machine)
        machine.resume()
        self.assertEqual(machine.descriptor_fields, machine.sealed_descriptor_fields)

    def test_negative_mutated_descriptor_blocks_next_transition(self):
        machine = drive_to_restored(True, True)
        machine.descriptor_fields.add("extra_field")
        with self.assertRaises(AssertionError):
            machine.check_invariants()

    def test_negative_mutated_descriptor_after_seal_blocks_transport(self):
        machine = MigrationMachine()
        machine.collect(True, payload=PAYLOAD, credentials=CREDENTIAL)
        machine.seal(True)
        machine.descriptor_fields.add("extra_field")
        with self.assertRaises(AssertionError):
            machine.transport()
        self.assertEqual(machine.phase, "Sealed")


class Invariant7ResumeRequiresUsableCredential(unittest.TestCase):
    def test_positive_in_bundle_credential_resolved_on_restore(self):
        machine = drive_to_verified(True, True)
        self.assertTrue(machine.credential_resolved)
        machine.resume()
        self.assertEqual(machine.phase, "Resumed")

    def test_positive_pending_credential_resolved_after_reauthenticate(self):
        machine = drive_to_verified(False, False, reauthenticate=True)
        self.assertTrue(machine.credential_resolved)
        machine.resume()
        self.assertEqual(machine.phase, "Resumed")

    def test_negative_pending_verified_but_unresolved_resume_blocked(self):
        machine = drive_to_verified(False, True)
        self.assertEqual(machine.phase, "Verified")
        self.assertFalse(machine.credential_resolved)
        with self.assertRaises(InvalidTransitionError):
            machine.resume()
        self.assertEqual(machine.phase, "Verified")

    def test_negative_tampered_resumed_without_resolved_credential_fails_invariant(self):
        machine = drive_to_verified(False, True)
        machine.phase = "Resumed"
        with self.assertRaises(AssertionError):
            machine.check_invariants()


class UndecidedAxes(unittest.TestCase):
    def test_undecided1_in_bundle_side(self):
        machine = drive_to_restored(credentials_with_bundle=True, ciphertext_only=True)
        self.assertTrue(machine.undecided_credentials_with_bundle)
        self.assertEqual(machine.credential_mode, "in_bundle_encrypted")
        self.assertIn("credential_ciphertext_ref", machine.descriptor_fields)
        self.assertTrue(machine.credential_resolved)
        self.assertEqual(machine.credential_usable, CREDENTIAL)
        self.assertIsNotNone(machine._credential_ciphertext)
        self.assertNotEqual(machine._credential_ciphertext, CREDENTIAL)

    def test_undecided1_pending_side(self):
        machine = drive_to_restored(credentials_with_bundle=False, ciphertext_only=False)
        self.assertFalse(machine.undecided_credentials_with_bundle)
        self.assertEqual(machine.credential_mode, "pending_reauth")
        self.assertIn("credential_pending_reauth", machine.descriptor_fields)
        self.assertFalse(machine.credential_resolved)
        self.assertIsNone(machine._credential_ciphertext)
        verify_pass(machine)
        machine.reauthenticate(b"fresh-login")
        machine.resume()
        self.assertEqual(machine.credential_usable, b"fresh-login")

    def test_undecided2_ciphertext_only_side(self):
        machine = MigrationMachine()
        machine.collect(True, payload=PAYLOAD, credentials=CREDENTIAL)
        machine.seal(ciphertext_only=True)
        self.assertTrue(machine.undecided_ciphertext_only)
        self.assertIn("payload_ciphertext", machine.descriptor_fields)
        self.assertNotEqual(machine._payload_stored, PAYLOAD)
        self.assertIsNone(machine._source_payload)
        machine.transport()
        machine.restore()
        self.assertEqual(machine.restored_payload, PAYLOAD)

    def test_undecided2_plaintext_copy_side(self):
        machine = MigrationMachine()
        machine.collect(True, payload=PAYLOAD, credentials=CREDENTIAL)
        machine.seal(ciphertext_only=False)
        self.assertFalse(machine.undecided_ciphertext_only)
        self.assertIn("payload_plaintext_copy", machine.descriptor_fields)
        self.assertEqual(machine._payload_stored, PAYLOAD)
        machine.transport()
        machine.restore()
        self.assertEqual(machine.restored_payload, PAYLOAD)

    def test_all_four_undecided_combinations_reach_resumed(self):
        for cwb in (True, False):
            for co in (True, False):
                with self.subTest(credentials_with_bundle=cwb, ciphertext_only=co):
                    machine = drive_to_verified(
                        cwb, co, reauthenticate=not cwb
                    )
                    machine.resume()
                    self.assertEqual(machine.phase, "Resumed")
                    self.assertEqual(
                        machine.undecided_credentials_with_bundle, cwb
                    )
                    self.assertEqual(machine.undecided_ciphertext_only, co)


class CryptoPlaceholderHonesty(unittest.TestCase):
    def test_defaults_label_pq_names_as_parameter_names_only(self):
        config = CryptoConfig()
        self.assertEqual(config.kem_algorithm_name, "ML-KEM-1024")
        self.assertEqual(config.signature_algorithm_name, "ML-DSA-87")
        self.assertEqual(
            config.symmetric_algorithm, "placeholder-xor-hmac-sha256"
        )
        machine = MigrationMachine()
        self.assertEqual(machine.crypto_config.kem_algorithm_name, "ML-KEM-1024")

    def test_placeholder_roundtrip_and_tamper_detected(self):
        cipher = make_symmetric_cipher(CryptoConfig())
        ciphertext = cipher.encrypt(b"hello migration")
        self.assertNotEqual(ciphertext, b"hello migration")
        self.assertEqual(cipher.decrypt(ciphertext), b"hello migration")
        tampered = ciphertext[:-1] + bytes([ciphertext[-1] ^ 0xFF])
        with self.assertRaises(ValueError):
            cipher.decrypt(tampered)

    def test_unimplemented_algorithm_names_are_refused_not_faked(self):
        for name in ("ML-KEM-1024", "ML-DSA-87", "AES-256-GCM"):
            with self.subTest(algorithm=name):
                with self.assertRaises(NotImplementedError):
                    make_symmetric_cipher(CryptoConfig(symmetric_algorithm=name))

    def test_algorithm_selected_by_parameter_drives_ciphertext_branch(self):
        config = CryptoConfig(
            kem_algorithm_name="CUSTOM-KEM-NAME",
            signature_algorithm_name="CUSTOM-SIG-NAME",
        )
        machine = MigrationMachine(config)
        machine.collect(True, payload=PAYLOAD, credentials=CREDENTIAL)
        machine.seal(True)
        self.assertNotEqual(machine._payload_stored, PAYLOAD)


class ExplicitParametersAndOrdering(unittest.TestCase):
    def test_undecided_parameters_must_be_explicit_bool(self):
        machine = MigrationMachine()
        with self.assertRaises(TypeError):
            machine.collect(1, payload=PAYLOAD, credentials=CREDENTIAL)
        machine.collect(True, payload=PAYLOAD, credentials=CREDENTIAL)
        with self.assertRaises(TypeError):
            machine.seal("yes")
        machine.seal(True)
        machine.transport()
        machine.restore()
        with self.assertRaises(TypeError):
            machine.verify("ref-a", MATCHING_REFS, DRV_PATH, DRV_PATH)
        with self.assertRaises(TypeError):
            machine.verify(MATCHING_REFS, MATCHING_REFS, 1, DRV_PATH)

    def test_out_of_order_actions_blocked(self):
        machine = MigrationMachine()
        with self.assertRaises(InvalidTransitionError):
            machine.seal(True)
        with self.assertRaises(InvalidTransitionError):
            machine.transport()
        with self.assertRaises(InvalidTransitionError):
            machine.resume()


class TruePredicateTests(unittest.TestCase):

    def test_refs_mismatch_verify_fails_and_resume_blocked(self):
        machine = drive_to_restored(True, True)
        phase = machine.verify(
            MATCHING_REFS, MISMATCHED_REFS, DRV_PATH, DRV_PATH
        )
        self.assertEqual(phase, "Failed")
        self.assertFalse(machine.verified)
        self.assertTrue(machine.class_b_failed)
        self.assertEqual(machine.expected_version_refs, MATCHING_REFS)
        self.assertEqual(machine.actual_version_refs, MISMATCHED_REFS)
        with self.assertRaises(InvalidTransitionError):
            machine.resume()
        self.assertNotEqual(machine.phase, "Resumed")

        machine = drive_to_restored(True, True)
        phase = machine.verify(
            MATCHING_REFS, MATCHING_REFS, DRV_PATH, OTHER_DRV_PATH
        )
        self.assertEqual(phase, "Failed")
        self.assertFalse(machine.verified)
        with self.assertRaises(InvalidTransitionError):
            machine.resume()

        machine = drive_to_restored(True, True)
        self.assertEqual(verify_pass(machine), "Verified")
        self.assertTrue(machine.verified)
        self.assertEqual(machine.expected_drv_path, machine.actual_drv_path)

    def test_plaintext_credential_value_rejected_by_descriptor_validation(self):
        for bad_value in sorted(PLAINTEXT_CREDENTIAL_VALUES):
            with self.subTest(bad_value=bad_value):
                with self.assertRaises(InvariantViolation):
                    validate_descriptor(
                        {
                            "namespace_config": "ns:oikos",
                            "credential_ciphertext_ref": bad_value,
                        }
                    )
        with self.assertRaises(InvariantViolation):
            validate_descriptor({"token_plaintext": "ref:cipher-1"})
        with self.assertRaises(InvariantViolation):
            validate_descriptor({"credential_ciphertext_ref": "not-a-cipher-ref"})
        self.assertEqual(
            validate_descriptor({"credential_ciphertext_ref": "ref:cipher-1"}),
            {"credential_ciphertext_ref": "ref:cipher-1"},
        )
        for cwb_mode in ("in_bundle_encrypted", "pending_reauth"):
            for co in (True, False):
                with self.subTest(credential_mode=cwb_mode, ciphertext_only=co):
                    values = descriptor_values_for(cwb_mode, co)
                    self.assertEqual(validate_descriptor(values), values)
        machine = MigrationMachine()
        machine.collect(True, payload=PAYLOAD, credentials=CREDENTIAL)
        machine.seal(True)
        machine.descriptor_values["credential_ciphertext_ref"] = (
            "plaintext-credential-value"
        )
        with self.assertRaises(AssertionError):
            machine.transport()
        self.assertEqual(machine.phase, "Sealed")

    def test_mint_at_wrong_phase_is_blocked(self):
        idle = MigrationMachine()
        with self.assertRaises(InvalidTransitionError):
            idle.mint_capability("cap-a")

        machine = collected_machine()
        cap = machine.mint_capability("cap-a")
        self.assertTrue(machine.validate_capability(cap))
        machine.seal(True)
        with self.assertRaises(InvalidTransitionError):
            machine.mint_capability("cap-b")
        machine.transport()
        machine.restore()
        with self.assertRaises(InvalidTransitionError):
            machine.mint_capability("cap-b")


import contextlib as _contextlib
import io as _io
import tempfile as _tempfile
import textwrap as _textwrap
import types as _types
from pathlib import Path as _Path


def _load_import_helper_module():
    nix_path = _Path(__file__).resolve().parent.parent / "pkgs" / "oikos-run-task.nix"
    text = nix_path.read_text(encoding="utf-8")
    start = text.index("# OIKOS_IMPORT_HELPER_START")
    end = text.index("# OIKOS_IMPORT_HELPER_END")
    line_start = text.rfind("\n", 0, start) + 1
    source = _textwrap.dedent(text[line_start:end])
    module = _types.ModuleType("oikos_import_helper_under_test")
    module.__file__ = str(nix_path)
    exec(compile(source, str(nix_path), "exec"), module.__dict__)
    return module


import_helper = _load_import_helper_module()


class GuestImportHelperTests(unittest.TestCase):
    def _run_helper(self, argv):
        stdout = _io.StringIO()
        stderr = _io.StringIO()
        with _contextlib.redirect_stdout(stdout), _contextlib.redirect_stderr(stderr):
            code = import_helper.main(argv)
        return code, stdout.getvalue(), stderr.getvalue()

    def test_symlink_output_refused_and_secret_not_copied(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            secret = base / "fake-secret.txt"
            secret.write_text("FAKE-SECRET-DO-NOT-LEAK\n", encoding="utf-8")
            link = base / ".oikos-output.log"
            os.symlink(secret, link)
            dst = base / "imported-output.log"
            code, out, _err = self._run_helper(
                ["oikos-import", "output", str(link), str(dst), "64"]
            )
            self.assertEqual(code, 73)
            self.assertEqual(out.strip(), "")
            self.assertFalse(dst.exists())
            self.assertNotIn("FAKE-SECRET", dst.read_text(encoding="utf-8") if dst.exists() else "")

    def test_symlink_status_refused(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            secret = base / "fake-secret.txt"
            secret.write_text("0\n", encoding="utf-8")
            link = base / ".oikos-status"
            os.symlink(secret, link)
            code, out, _err = self._run_helper(
                ["oikos-import", "status", str(link)]
            )
            self.assertEqual(code, 73)
            self.assertEqual(out.strip(), "")

    def test_regular_output_truncated_to_byte_bound(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            src = base / ".oikos-output.log"
            src.write_bytes(b"A" * 200)
            dst = base / "imported-output.log"
            code, out, _err = self._run_helper(
                ["oikos-import", "output", str(src), str(dst), "64"]
            )
            self.assertEqual(code, 0)
            self.assertEqual(out.strip(), "true")
            self.assertEqual(dst.read_bytes(), b"A" * 64)

    def test_regular_output_and_status_pass_through(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            src = base / ".oikos-output.log"
            src.write_bytes(b"hello\n")
            dst = base / "imported-output.log"
            code, out, _err = self._run_helper(
                ["oikos-import", "output", str(src), str(dst), "64"]
            )
            self.assertEqual(code, 0)
            self.assertEqual(out.strip(), "false")
            self.assertEqual(dst.read_bytes(), b"hello\n")
            status = base / ".oikos-status"
            status.write_text("0\n", encoding="utf-8")
            code, out, _err = self._run_helper(
                ["oikos-import", "status", str(status)]
            )
            self.assertEqual(code, 0)
            self.assertEqual(out.strip(), "0")

    def test_state_mode_symlink_refused_and_secret_not_copied(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            secret = base / "fake-secret.txt"
            secret.write_text("FAKE-SECRET-DO-NOT-LEAK\n", encoding="utf-8")
            link = base / ".oikos-state.json"
            os.symlink(secret, link)
            dst = base / "imported-state.json"
            code, out, _err = self._run_helper(
                ["oikos-import", "state", str(link), str(dst), "65536"]
            )
            self.assertEqual(code, 73)
            self.assertEqual(out.strip(), "")
            self.assertFalse(dst.exists())

    def test_state_mode_copy_bounded_like_output(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            src = base / ".oikos-state.json"
            src.write_bytes(b"S" * 200)
            dst = base / "imported-state.json"
            code, out, _err = self._run_helper(
                ["oikos-import", "state", str(src), str(dst), "64"]
            )
            self.assertEqual(code, 0)
            self.assertEqual(out.strip(), "true")
            self.assertEqual(dst.read_bytes(), b"S" * 64)


import json as _guest_json
import os
import shutil as _guest_shutil
import subprocess as _guest_subprocess

_GUEST_COREUTILS_DIR = (
    os.path.dirname(_guest_shutil.which("timeout") or "/usr/bin/timeout")
)
_GUEST_DEPS_OK = (
    _guest_shutil.which("jq") is not None
    and _guest_shutil.which("timeout") is not None
    and _guest_shutil.which("env") is not None
)
_GUEST_SKIP_REASON = (
    "缺少 jq/timeout/env：guest 腳本測試需系統 jq 與 coreutils，"
    "以有 jq 的環境執行（CI ubuntu runner 預裝 jq）"
)


def _load_guest_script():
    nix_path = _Path(__file__).resolve().parent.parent / "shared" / "task-guest.nix"
    text = nix_path.read_text(encoding="utf-8")
    start = text.index("# OIKOS_GUEST_SCRIPT_START")
    end = text.index("# OIKOS_GUEST_SCRIPT_END")
    segment = text[start:end]
    segment = segment.split("\n", 1)[1]
    segment = segment.replace("''${", "${")
    segment = segment.replace("${pkgs.jq}/bin/jq", "jq")
    segment = segment.replace("${pkgs.coreutils}/bin", _GUEST_COREUTILS_DIR)
    segment = segment.replace("${pkgs.util-linux}/bin/runuser", "runuser")
    segment = segment.replace("${toString maxOutputBytes}", "10485760")
    segment = segment.replace('"$runuser_bin" -u task -- ', "")
    assert "${pkgs" not in segment and "${toString" not in segment, (
        "guest 腳本出現未登錄的 nix 插值，測試載入器需同步更新"
    )
    assert "runuser -u" not in segment, "guest 腳本的 runuser 呼叫未剝除"
    return segment


@unittest.skipUnless(_GUEST_DEPS_OK, _GUEST_SKIP_REASON)
class GuestScriptStateStepsTests(unittest.TestCase):
    def _run_guest(self, workspace, outdir, spec, state=None, expected_rc=0, output_cap=None):
        (workspace / "runtime-spec.json").write_text(
            _guest_json.dumps(spec), encoding="utf-8"
        )
        if state is not None:
            (workspace / ".oikos-state.json").write_text(
                _guest_json.dumps(state), encoding="utf-8"
            )
        script_path = workspace.parent / "guest-script.sh"
        script_text = _load_guest_script()
        script_path.write_text(script_text, encoding="utf-8")
        env = {
            "PATH": os.environ.get("PATH", ""),
            "OIKOS_SPEC_PATH": str(workspace / "runtime-spec.json"),
            "OIKOS_WORKSPACE_ROOT": str(workspace),
            "OIKOS_OUT_ROOT": str(outdir),
        }
        if output_cap is not None:
            env["OIKOS_MAX_OUTPUT_BYTES"] = str(output_cap)
        proc = _guest_subprocess.run(
            ["/bin/sh", str(script_path)],
            cwd=str(workspace),
            env=env,
            capture_output=True,
            text=True,
            timeout=60,
        )
        self.assertEqual(proc.returncode, expected_rc, proc.stderr)
        return proc

    def _spec(self, **kw):
        spec = {
            "task_id": "example",
            "run_id": "run-1",
            "timeout_seconds": 10,
            "vcpu": 1,
            "mem_mib": 128,
            "command": "echo legacy-ok",
            "workspace": "/workspace",
            "account": "default",
        }
        spec.update(kw)
        return spec

    def _read_state(self, workspace):
        return _guest_json.loads(
            (workspace / ".oikos-state.json").read_text(encoding="utf-8")
        )

    def _status(self, outdir):
        return (outdir / ".oikos-status").read_text(encoding="utf-8").strip()

    def _out_lines(self, outdir):
        return (outdir / ".oikos-output.log").read_text(encoding="utf-8").splitlines()

    def test_legacy_command_state_running_then_done(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            ws, out = base / "ws", base / "out"
            ws.mkdir(); out.mkdir()
            spec = self._spec(
                command="cp .oikos-state.json at-start.json; echo legacy-ok"
            )
            self._run_guest(ws, out, spec)
            at_start = _guest_json.loads(
                (ws / "at-start.json").read_text(encoding="utf-8")
            )
            self.assertEqual(at_start["phase"], "running")
            self.assertEqual(at_start["run_id"], "run-1")
            state = self._read_state(ws)
            self.assertEqual(state["phase"], "done")
            self.assertEqual(state["steps_done"], [])
            self.assertEqual(state["steps_total"], 0)
            self.assertEqual(self._status(out), "0")
            self.assertEqual(self._out_lines(out), ["legacy-ok"])

    def test_steps_pause_then_resume_runs_only_remaining(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            ws, out = base / "ws", base / "out"
            ws.mkdir(); out.mkdir()
            steps = [
                "cp .oikos-state.json at-start.json; echo step-1",
                "echo step-2",
                "echo step-3",
                "echo step-4",
                "echo step-5",
            ]
            paused_spec = self._spec(steps=steps, pause_after_step=2)
            self._run_guest(ws, out, paused_spec)
            at_start = _guest_json.loads(
                (ws / "at-start.json").read_text(encoding="utf-8")
            )
            self.assertEqual(at_start["phase"], "running")
            state = self._read_state(ws)
            self.assertEqual(state["phase"], "paused")
            self.assertEqual(state["steps_done"], [0, 1])
            self.assertEqual(state["last_completed_step"], 1)
            self.assertEqual(self._status(out), "86")
            self.assertEqual(self._out_lines(out), ["step-1", "step-2"])
            resume_spec = self._spec(run_id="run-2", steps=steps)
            self._run_guest(ws, out, resume_spec)
            state = self._read_state(ws)
            self.assertEqual(state["phase"], "done")
            self.assertEqual(state["run_id"], "run-2")
            self.assertEqual(state["resumed_from_run_id"], "run-1")
            self.assertEqual(state["steps_done"], [0, 1, 2, 3, 4])
            self.assertEqual(state["last_completed_step"], 4)
            self.assertEqual(self._status(out), "0")
            self.assertEqual(self._out_lines(out), ["step-3", "step-4", "step-5"])

    def test_pause_after_zero_pauses_before_any_step(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            ws, out = base / "ws", base / "out"
            ws.mkdir(); out.mkdir()
            spec = self._spec(
                steps=["echo step-1", "echo step-2"], pause_after_step=0
            )
            self._run_guest(ws, out, spec)
            state = self._read_state(ws)
            self.assertEqual(state["phase"], "paused")
            self.assertEqual(state["steps_done"], [])
            self.assertEqual(self._status(out), "86")
            self.assertEqual(self._out_lines(out), [])

    def test_completed_steps_rerun_is_noop(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            ws, out = base / "ws", base / "out"
            ws.mkdir(); out.mkdir()
            steps = ["echo step-1", "echo step-2"]
            self._run_guest(ws, out, self._spec(steps=steps))
            self._run_guest(ws, out, self._spec(run_id="run-2", steps=steps))
            state = self._read_state(ws)
            self.assertEqual(state["phase"], "done")
            self.assertEqual(state["steps_done"], [0, 1])
            self.assertEqual(state["resumed_from_run_id"], "run-1")
            self.assertEqual(self._out_lines(out), [])

    def test_legacy_resume_reruns_whole_command(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            ws, out = base / "ws", base / "out"
            ws.mkdir(); out.mkdir()
            self._run_guest(ws, out, self._spec())
            self._run_guest(ws, out, self._spec(run_id="run-2"))
            state = self._read_state(ws)
            self.assertEqual(state["phase"], "done")
            self.assertEqual(state["resumed_from_run_id"], "run-1")
            self.assertEqual(self._out_lines(out), ["legacy-ok"])

    def test_invalid_steps_spec_fails_65(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            ws, out = base / "ws", base / "out"
            ws.mkdir(); out.mkdir()
            proc = self._run_guest(
                ws, out, self._spec(steps="not-an-array"), expected_rc=65
            )
            self.assertIn("steps", proc.stderr)
            self.assertEqual(self._status(out), "65")

    def test_egress_allow_injects_proxy_env(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            ws, out = base / "ws", base / "out"
            ws.mkdir(); out.mkdir()
            command = 'printf "proxy=%s\n" "${HTTP_PROXY:-none}"'
            spec = self._spec(command=command, egressAllow=["example.com:443"])
            self._run_guest(ws, out, spec)
            self.assertEqual(
                self._out_lines(out), ["proxy=http://127.0.0.1:3128"]
            )
            self.assertEqual(self._status(out), "0")

    def test_egress_empty_or_missing_leaves_proxy_env_unset(self):
        for extra in ({}, {"egressAllow": []}):
            with self.subTest(extra=extra):
                with _tempfile.TemporaryDirectory() as td:
                    base = _Path(td)
                    ws, out = base / "ws", base / "out"
                    ws.mkdir(); out.mkdir()
                    command = 'printf "proxy=%s\n" "${HTTP_PROXY:-none}"'
                    spec = self._spec(command=command)
                    spec.update(extra)
                    self._run_guest(ws, out, spec)
                    self.assertEqual(self._out_lines(out), ["proxy=none"])

    def test_invalid_egress_allow_fails_65(self):
        for bad in ("example.com", [""], [123], {"host": "example.com"}):
            with self.subTest(bad=bad):
                with _tempfile.TemporaryDirectory() as td:
                    base = _Path(td)
                    ws, out = base / "ws", base / "out"
                    ws.mkdir(); out.mkdir()
                    proc = self._run_guest(
                        ws,
                        out,
                        self._spec(egressAllow=bad),
                        expected_rc=65,
                    )
                    self.assertIn("egressAllow", proc.stderr)
                    self.assertEqual(self._status(out), "65")

    def test_timeout_seconds_above_cap_fails_65(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            ws, out = base / "ws", base / "out"
            ws.mkdir(); out.mkdir()
            proc = self._run_guest(
                ws, out, self._spec(timeout_seconds=3601), expected_rc=65
            )
            self.assertIn("timeout_seconds", proc.stderr)
            self.assertEqual(self._status(out), "65")

    def test_timeout_seconds_at_cap_allowed(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            ws, out = base / "ws", base / "out"
            ws.mkdir(); out.mkdir()
            self._run_guest(
                ws, out, self._spec(timeout_seconds=3600, command="echo cap-ok")
            )
            self.assertEqual(self._out_lines(out), ["cap-ok"])
            self.assertEqual(self._status(out), "0")

    def test_stderr_captured_into_output_log(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            ws, out = base / "ws", base / "out"
            ws.mkdir(); out.mkdir()
            command = "printf 'out-line\\n'; printf 'err-line\\n' >&2"
            self._run_guest(ws, out, self._spec(command=command))
            self.assertEqual(sorted(self._out_lines(out)), ["err-line", "out-line"])
            self.assertEqual(self._status(out), "0")

    def test_multi_step_output_cumulative_cap_via_env_param(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            ws, out = base / "ws", base / "out"
            ws.mkdir(); out.mkdir()
            steps = [
                "python3 -c \"import sys; sys.stdout.write('a' * 600)\"",
                "python3 -c \"import sys; sys.stdout.write('b' * 600)\"",
                "echo should-not-run-past-cap",
            ]
            self._run_guest(ws, out, self._spec(steps=steps), output_cap=1024)
            data = (out / ".oikos-output.log").read_bytes()
            self.assertLessEqual(len(data), 1024)
            self.assertTrue(data.startswith(b"a" * 600))
            self.assertNotIn(b"should-not-run-past-cap", data[:1024])

    def test_output_truncated_during_execution_is_bounded_and_marked(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            ws, out = base / "ws", base / "out"
            ws.mkdir(); out.mkdir()
            command = "python3 -c \"import sys; sys.stdout.write('x' * 20000)\""
            self._run_guest(
                ws, out, self._spec(command=command), output_cap=1024
            )
            data = (out / ".oikos-output.log").read_bytes()
            self.assertLessEqual(len(data), 1024)
            self.assertIn(b"oikos-task: output truncated", data)
            self.assertEqual(self._status(out), "0")


import json as _json
import random as _random
import shutil as _shutil
import tempfile as _tempfile
import textwrap as _textwrap
import types as _types
from pathlib import Path as _Path


def _load_bundle_module():
    nix_path = _Path(__file__).resolve().parent.parent / "pkgs" / "oikos-bundle.nix"
    text = nix_path.read_text(encoding="utf-8")
    start = text.index("# OIKOS_BUNDLE_SOURCE_START")
    end = text.index("# OIKOS_BUNDLE_SOURCE_END")
    line_start = text.rfind("\n", 0, start) + 1
    source = _textwrap.dedent(text[line_start:end])
    module = _types.ModuleType("oikos_bundle_under_test")
    module.__file__ = str(nix_path)
    exec(compile(source, str(nix_path), "exec"), module.__dict__)
    return module


try:
    import blake3 as _blake3_probe
    import zstandard as _zstandard_probe

    _HAS_BUNDLE_DEPS = True
except ImportError:
    _HAS_BUNDLE_DEPS = False

bundle = _load_bundle_module() if _HAS_BUNDLE_DEPS else None

_BUNDLE_SKIP_REASON = (
    "缺少 blake3/zstandard 依賴：bundle 整合測試於 CI 以 nix 釘版環境執行"
    "（見 pkgs/oikos-bundle.nix passthru.pythonEnv）；無依賴本地環境明確 skip"
)


def _make_small_tree(root):
    (root / "sub" / "deep").mkdir(parents=True)
    (root / "empty_dir").mkdir(parents=True)
    (root / "a.txt").write_text("hello oikos bundle\n" * 200, encoding="utf-8")
    (root / "sub" / "b.bin").write_bytes(_random.Random(42).randbytes(300 * 1024))
    (root / "sub" / "deep" / "c.txt").write_text("nested\n", encoding="utf-8")
    (root / "empty.txt").write_bytes(b"")
    os.symlink("a.txt", root / "link.txt")


import os


@unittest.skipUnless(_HAS_BUNDLE_DEPS, _BUNDLE_SKIP_REASON)
class BundleRoundtripTests(unittest.TestCase):
    def test_small_tree_seal_clear_restore_blake3_matches_per_file(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            src, bundle_dir, dest = base / "src", base / "bundle", base / "dest"
            src.mkdir()
            _make_small_tree(src)
            expected = {}
            for path in sorted(src.rglob("*")):
                if path.is_file() and not path.is_symlink():
                    expected[path.relative_to(src).as_posix()] = bundle.blake3_hex(
                        path.read_bytes()
                    )
            manifest = bundle.seal(src, bundle_dir, version_refs=["ref-a"])
            self.assertEqual(manifest["stats"]["file_count"], len(expected))
            _shutil.rmtree(src)
            bundle.restore(
                bundle_dir, dest, expected_version_refs=["ref-a"], workers=2
            )
            for rel, digest in expected.items():
                restored = (dest / rel).read_bytes()
                self.assertEqual(bundle.blake3_hex(restored), digest, rel)
            self.assertTrue((dest / "empty_dir").is_dir())
            self.assertEqual(os.readlink(dest / "link.txt"), "a.txt")
            self.assertEqual((dest / "empty.txt").read_bytes(), b"")

    def test_manifest_interface_fields_and_no_plaintext_credential_shape(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            src, bundle_dir = base / "src", base / "bundle"
            src.mkdir()
            (src / "f.txt").write_text("data\n", encoding="utf-8")
            manifest = bundle.seal(
                src,
                bundle_dir,
                version_refs=["ref-a"],
                capability_set=["caps:v1"],
                drv_path="/nix/store/aaa-oikos",
            )
            for field in (
                "namespace_config",
                "version_refs",
                "capability_set",
                "algo",
                "crypto",
                "chunks",
                "files",
                "pack",
            ):
                self.assertIn(field, manifest)
            self.assertEqual(manifest["algo"]["hash"], "blake3")
            self.assertEqual(manifest["algo"]["cdc"], "gear-nc")
            self.assertEqual(manifest["algo"]["compression"], "zstd-seekable")
            self.assertEqual(manifest["crypto"]["mode"], "plaintext")
            self.assertFalse(set(manifest) & PLAINTEXT_CREDENTIAL_FIELDS)
            self.assertFalse(
                set(manifest["crypto"]) & PLAINTEXT_CREDENTIAL_FIELDS
            )
            blob = _json.dumps(manifest, ensure_ascii=False)
            for bad in PLAINTEXT_CREDENTIAL_VALUES:
                self.assertNotIn(bad, blob)
            for entry in manifest["files"]:
                if entry["type"] == "file":
                    for digest in entry["chunks"]:
                        self.assertEqual(len(digest), 64)
                        int(digest, 16)

    def test_seekable_pack_any_frame_decompresses_independently(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            src, bundle_dir = base / "src", base / "bundle"
            src.mkdir()
            (src / "big.bin").write_bytes(_random.Random(7).randbytes(400 * 1024))
            manifest = bundle.seal(src, bundle_dir, version_refs=["ref-a"])
            pack = bundle_dir / "pack.zst"
            entries = bundle.read_seek_table(pack)
            self.assertEqual(len(entries), manifest["pack"]["frame_count"])
            self.assertGreater(len(entries), 1)
            raw_pack = pack.read_bytes()
            by_index = {c["frame_index"]: c for c in manifest["chunks"]}
            for idx in (0, len(entries) // 2, len(entries) - 1):
                offset, csize, dsize = entries[idx]
                frame = raw_pack[offset : offset + csize]
                plain = bundle.zstd_mod.ZstdDecompressor().decompress(
                    frame, max_output_size=dsize
                )
                self.assertEqual(bundle.blake3_hex(plain), by_index[idx]["hash"])


@unittest.skipUnless(_HAS_BUNDLE_DEPS, _BUNDLE_SKIP_REASON)
class BundleCdcTests(unittest.TestCase):
    def test_cdc_boundary_stability_after_one_byte_head_insertion(self):
        data = _random.Random(99).randbytes(1024 * 1024)
        shifted = b"X" + data
        first = bundle.cdc_chunk_hashes(data)
        second = bundle.cdc_chunk_hashes(shifted)
        self.assertGreater(len(first), 8)
        tail = set(second[1:])
        shared = len(tail & set(first))
        self.assertGreater(shared / max(1, len(tail)), 0.8)
        self.assertLessEqual(abs(len(first) - len(second)), 3)

    def test_duplicate_files_share_chunks_and_pack_dedups(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            src, bundle_dir = base / "src", base / "bundle"
            src.mkdir()
            payload = _random.Random(3).randbytes(300 * 1024)
            (src / "one.bin").write_bytes(payload)
            (src / "two.bin").write_bytes(payload)
            manifest = bundle.seal(src, bundle_dir, version_refs=["ref-a"])
            self.assertEqual(
                manifest["stats"]["unique_chunks"],
                manifest["pack"]["frame_count"],
            )
            self.assertLess(
                manifest["stats"]["unique_chunks"],
                manifest["stats"]["chunk_refs"],
            )


@unittest.skipUnless(_HAS_BUNDLE_DEPS, _BUNDLE_SKIP_REASON)
class BundleVerifyTests(unittest.TestCase):
    def _sealed(self, base):
        src, bundle_dir = base / "src", base / "bundle"
        src.mkdir()
        (src / "f.txt").write_text("payload\n", encoding="utf-8")
        manifest = bundle.seal(src, bundle_dir, version_refs=["ref-a"])
        return bundle_dir, manifest

    def test_verify_refs_mismatch_rejected_and_restore_writes_nothing(self):
        with _tempfile.TemporaryDirectory() as td:
            bundle_dir, _manifest = self._sealed(_Path(td))
            with self.assertRaises(bundle.VerifyError):
                bundle.verify(bundle_dir, ["ref-b"])
            dest = _Path(td) / "dest"
            with self.assertRaises(bundle.VerifyError):
                bundle.restore(bundle_dir, dest, expected_version_refs=["ref-b"])
            self.assertFalse(dest.exists())

    def test_verify_refs_match_passes_by_equality(self):
        with _tempfile.TemporaryDirectory() as td:
            bundle_dir, _manifest = self._sealed(_Path(td))
            self.assertTrue(bundle.verify(bundle_dir, ["ref-a"]))

    def test_missing_chunks_reports_only_absent_hashes(self):
        with _tempfile.TemporaryDirectory() as td:
            bundle_dir, manifest = self._sealed(_Path(td))
            all_hashes = {c["hash"] for c in manifest["chunks"]}
            missing_one = sorted(all_hashes)[0]
            self.assertEqual(
                bundle.missing_chunks(manifest, all_hashes - {missing_one}),
                [missing_one],
            )
            self.assertEqual(bundle.missing_chunks(manifest, all_hashes), [])

    def test_tampered_pack_frame_detected_on_restore(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            bundle_dir, _manifest = self._sealed(base)
            copy_dir = base / "copy"
            _shutil.copytree(bundle_dir, copy_dir)
            pack = copy_dir / "pack.zst"
            data = bytearray(pack.read_bytes())
            data[20] ^= 0xFF
            pack.write_bytes(bytes(data))
            with self.assertRaises((bundle.IntegrityError, bundle.BundleError)):
                bundle.restore(copy_dir, base / "dest")


@unittest.skipUnless(_HAS_BUNDLE_DEPS, _BUNDLE_SKIP_REASON)
class BundleSecurityTests(unittest.TestCase):
    def _sealed(self, base, files=None):
        src, bundle_dir = base / "src", base / "bundle"
        src.mkdir()
        if files is None:
            files = {"f.txt": "payload\n", "sub/g.txt": "nested\n"}
        for rel, data in files.items():
            target = src / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            if isinstance(data, bytes):
                target.write_bytes(data)
            else:
                target.write_text(data, encoding="utf-8")
        manifest = bundle.seal(src, bundle_dir, version_refs=["ref-a"])
        return src, bundle_dir, manifest

    def _rewrite_manifest(self, bundle_dir, mutate):
        mpath = bundle_dir / "manifest.json"
        manifest = _json.loads(mpath.read_text(encoding="utf-8"))
        mutate(manifest)
        mpath.write_text(
            _json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )
        return manifest

    def test_restore_rejects_traversal_and_absolute_paths(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            _src, bundle_dir, _manifest = self._sealed(base)
            for index, evil_path in enumerate(
                ["../evil.txt", str(base / "evil-abs.txt")]
            ):
                copy_dir = base / f"copy{index}"
                _shutil.copytree(bundle_dir, copy_dir)

                def mutate(manifest, evil_path=evil_path):
                    manifest["files"][0]["path"] = evil_path

                self._rewrite_manifest(copy_dir, mutate)
                dest = base / f"dest{index}"
                with self.assertRaises(bundle.BundleError):
                    bundle.restore(
                        copy_dir, dest, expected_version_refs=["ref-a"]
                    )
                self.assertFalse(dest.exists())
            self.assertFalse((base / "evil.txt").exists())
            self.assertFalse((base / "evil-abs.txt").exists())

    def test_restore_rejects_escaping_symlink_target(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            _src, bundle_dir, _manifest = self._sealed(base)
            copy_dir = base / "copy"
            _shutil.copytree(bundle_dir, copy_dir)

            def mutate(manifest):
                manifest["files"].append(
                    {
                        "path": "link-out",
                        "type": "symlink",
                        "target": "../outside.txt",
                    }
                )

            self._rewrite_manifest(copy_dir, mutate)
            dest = base / "dest"
            with self.assertRaises(bundle.BundleError):
                bundle.restore(copy_dir, dest, expected_version_refs=["ref-a"])
            self.assertFalse(dest.exists())
            self.assertFalse((base / "outside.txt").exists())

    def test_seal_rejects_escaping_symlink(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            src = base / "src"
            src.mkdir()
            (src / "f.txt").write_text("payload\n", encoding="utf-8")
            (base / "outside.txt").write_text("outside\n", encoding="utf-8")
            os.symlink("../outside.txt", src / "link")
            with self.assertRaises(bundle.BundleError):
                bundle.seal(src, base / "bundle", version_refs=["ref-a"])

    def test_restore_sanitizes_setuid_and_writable_mode(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            src, bundle_dir = base / "src", base / "bundle"
            src.mkdir()
            (src / "f.txt").write_text("payload\n", encoding="utf-8")
            os.chmod(src / "f.txt", 0o4777)
            bundle.seal(src, bundle_dir, version_refs=["ref-a"])
            dest = base / "dest"
            bundle.restore(bundle_dir, dest, expected_version_refs=["ref-a"])
            self.assertEqual(os.stat(dest / "f.txt").st_mode & 0o7777, 0o755)

    def test_verify_rejects_tampered_pack_and_content(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            _src, bundle_dir, _manifest = self._sealed(base)
            copy_dir = base / "copy"
            _shutil.copytree(bundle_dir, copy_dir)
            pack = copy_dir / "pack.zst"
            data = bytearray(pack.read_bytes())
            data[20] ^= 0xFF
            pack.write_bytes(bytes(data))
            with self.assertRaises(bundle.IntegrityError):
                bundle.verify(copy_dir, ["ref-a"])

            def mutate(manifest):
                manifest["pack"]["pack_blake3"] = bundle.blake3_hex(pack.read_bytes())

            self._rewrite_manifest(copy_dir, mutate)
            with self.assertRaises(bundle.IntegrityError):
                bundle.verify(copy_dir, ["ref-a"])

    def test_seek_table_and_chunk_bounds_reject_oversized_claims(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            _src, bundle_dir, manifest = self._sealed(base)
            pack = bundle_dir / "pack.zst"
            entries = bundle.read_seek_table(pack)
            original = pack.read_bytes()
            forged_frames = base / "forged-frames.zst"
            data = bytearray(original)
            data[-9:-5] = (2**32 - 1).to_bytes(4, "little")
            forged_frames.write_bytes(bytes(data))
            with self.assertRaises(bundle.BundleError):
                bundle.read_seek_table(forged_frames)
            forged_dsize = base / "forged-dsize.zst"
            data = bytearray(original)
            seek_start = len(data) - (8 + 8 * len(entries) + 9)
            dsize_at = seek_start + 12
            data[dsize_at : dsize_at + 4] = (2**32 - 1).to_bytes(4, "little")
            forged_dsize.write_bytes(bytes(data))
            with self.assertRaises(bundle.BundleError):
                bundle.read_seek_table(forged_dsize)
            copy_dir = base / "copy"
            _shutil.copytree(bundle_dir, copy_dir)

            def mutate(manifest_doc):
                manifest_doc["chunks"][0]["size"] = 2**31

            self._rewrite_manifest(copy_dir, mutate)
            with self.assertRaises((bundle.BundleError, bundle.IntegrityError)):
                bundle.restore(copy_dir, base / "dest", expected_version_refs=["ref-a"])
            copy_over_algo = base / "copy-over-algo"
            _shutil.copytree(bundle_dir, copy_over_algo)

            def mutate_over_algo(manifest_doc):
                manifest_doc["chunks"][0]["size"] = manifest_doc["algo"]["max_chunk"] + 1

            self._rewrite_manifest(copy_over_algo, mutate_over_algo)
            with self.assertRaises((bundle.BundleError, bundle.IntegrityError)):
                bundle.verify(copy_over_algo, ["ref-a"])
            self.assertEqual(manifest["pack"]["frame_count"], len(entries))

    def test_seal_rejects_renamed_credential_content_and_hardlink(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            src = base / "src"
            src.mkdir()
            (src / "innocent.txt").write_text("-----BEGIN OPENSSH PRIVATE KEY-----\nfake\n", encoding="utf-8")
            with self.assertRaises(bundle.BundleError):
                bundle.seal(src, base / "b1", version_refs=["ref-a"])
            src2 = base / "src2"
            src2.mkdir()
            (src2 / "orig.txt").write_text("payload\n", encoding="utf-8")
            os.link(src2 / "orig.txt", src2 / "alias.txt")
            with self.assertRaises(bundle.BundleError):
                bundle.seal(src2, base / "b2", version_refs=["ref-a"])

    def test_restore_rejects_symlink_chain_escaping_root(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            _src, bundle_dir, _manifest = self._sealed(base)
            copy_dir = base / "copy"
            _shutil.copytree(bundle_dir, copy_dir)

            def mutate(manifest):
                manifest["files"].extend([
                    {"path": "chain-a", "type": "symlink", "target": "chain-b"},
                    {"path": "chain-b", "type": "symlink", "target": "../outside.txt"},
                ])

            self._rewrite_manifest(copy_dir, mutate)
            with self.assertRaises(bundle.BundleError):
                bundle.restore(copy_dir, base / "dest", expected_version_refs=["ref-a"])
            self.assertFalse((base / "dest").exists())

    def test_seal_excludes_credential_files_and_records_them(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            src, bundle_dir = base / "src", base / "bundle"
            src.mkdir()
            (src / "keep.txt").write_text("keep\n", encoding="utf-8")
            secrets = {
                "creds/claude-credentials.json": b"creds-secret-bytes\n",
                "creds/plain.txt": b"plain-secret-bytes\n",
                ".credentials.json": b"dot-secret-bytes\n",
                "my-credential-note.txt": b"note-secret-bytes\n",
                "ssh_host_rsa_key": b"ssh-secret-bytes\n",
            }
            for rel, data in secrets.items():
                target = src / rel
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(data)
            manifest = bundle.seal(src, bundle_dir, version_refs=["ref-a"])
            excluded = manifest["excluded_credentials"]
            for rel in secrets:
                self.assertIn(rel, excluded)
            self.assertEqual(manifest["stats"]["file_count"], 1)
            manifest_blob = _json.dumps(manifest, ensure_ascii=False).encode("utf-8")
            pack_bytes = (bundle_dir / "pack.zst").read_bytes()
            for data in secrets.values():
                digest = bundle.blake3_hex(data).encode("ascii")
                self.assertNotIn(digest, manifest_blob)
                self.assertNotIn(digest, pack_bytes)
            dest = base / "dest"
            bundle.restore(bundle_dir, dest, expected_version_refs=["ref-a"])
            self.assertTrue((dest / "keep.txt").is_file())
            self.assertFalse((dest / "creds" / "claude-credentials.json").exists())
            self.assertFalse((dest / ".credentials.json").exists())

    def test_pack_filename_must_be_plain_basename(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            _src, bundle_dir, _manifest = self._sealed(base)
            for index, bad_name in enumerate(["../pack.zst", "sub/pack.zst", "/tmp/pack.zst"]):
                copy_dir = base / f"copy{index}"
                _shutil.copytree(bundle_dir, copy_dir)

                def mutate(manifest, bad_name=bad_name):
                    manifest["pack"]["filename"] = bad_name

                self._rewrite_manifest(copy_dir, mutate)
                with self.assertRaises(bundle.BundleError):
                    bundle.verify(copy_dir, ["ref-a"])
                dest = base / f"dest{index}"
                with self.assertRaises(bundle.BundleError):
                    bundle.restore(copy_dir, dest, expected_version_refs=["ref-a"])
                self.assertFalse(dest.exists())


@unittest.skipUnless(_HAS_BUNDLE_DEPS, _BUNDLE_SKIP_REASON)
class BundleCryptoInterfaceTests(unittest.TestCase):
    def test_ciphertext_branch_refuses_instead_of_faking_mlkem(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td)
            src = base / "src"
            src.mkdir()
            (src / "f.txt").write_text("x\n", encoding="utf-8")
            with self.assertRaises(NotImplementedError):
                bundle.seal(
                    src, base / "b1", version_refs=["ref-a"], ciphertext_only=True
                )
            with self.assertRaises(NotImplementedError):
                bundle.seal(
                    src,
                    base / "b2",
                    version_refs=["ref-a"],
                    credentials_with_bundle=True,
                )
            with self.assertRaises(TypeError):
                bundle.seal(
                    src, base / "b3", version_refs=["ref-a"], ciphertext_only="yes"
                )


import importlib.util as _egress_importlib
import socket as _egress_socket
import threading as _egress_threading


def _load_py_module(name, rel_path):
    path = _Path(__file__).resolve().parent.parent / rel_path
    spec = _egress_importlib.spec_from_file_location(name, path)
    module = _egress_importlib.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


host_proxy = _load_py_module(
    "oikos_host_proxy_under_test", _Path("pkgs") / "oikos-host-proxy.py"
)
guest_bridge = _load_py_module(
    "oikos_guest_bridge_under_test", _Path("pkgs") / "oikos-guest-bridge.py"
)


def _recv_until(sock, marker, timeout=5):
    sock.settimeout(timeout)
    data = b""
    while marker not in data:
        chunk = sock.recv(4096)
        if not chunk:
            break
        data += chunk
    return data


def _recv_exact(sock, count, timeout=5):
    sock.settimeout(timeout)
    data = b""
    while len(data) < count:
        chunk = sock.recv(count - len(data))
        if not chunk:
            break
        data += chunk
    return data


def _fake_upstream():
    proxy_end, test_end = _egress_socket.socketpair()
    test_end.settimeout(5)
    calls = []

    def connector(ip, port, timeout):
        calls.append((ip, port))
        return proxy_end

    return connector, calls, test_end, proxy_end


class EgressConnectParseTests(unittest.TestCase):
    def test_positive_connect_target_and_request_line(self):
        self.assertEqual(
            host_proxy.parse_connect_target("Example.COM:443"),
            ("example.com", 443),
        )
        self.assertEqual(
            host_proxy.parse_connect_target("example.com.:1"),
            ("example.com", 1),
        )
        self.assertEqual(
            host_proxy.parse_connect_target("93.184.216.34:65535"),
            ("93.184.216.34", 65535),
        )
        self.assertEqual(
            host_proxy.parse_connect_target("[2001:db8::1]:8443"),
            ("2001:db8::1", 8443),
        )
        method, target, version = host_proxy.parse_request_line(
            b"CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443"
        )
        self.assertEqual(
            (method, target, version),
            ("CONNECT", "example.com:443", "HTTP/1.1"),
        )

    def test_negative_connect_targets_rejected(self):
        for target in (
            "example.com",
            "example.com:0",
            "example.com:65536",
            "example.com:abc",
            ":443",
            "exa mple.com:443",
            "user@example.com:443",
            "example.com:443:22",
            "[2001:db8::1]",
            "[2001:db8::1:443",
            "-bad.example.com:443",
            "bad..example.com:443",
            "example.com:443/path",
            "example.com:-1",
        ):
            with self.subTest(target=target):
                with self.assertRaises(ValueError):
                    host_proxy.parse_connect_target(target)

    def test_negative_request_lines_rejected(self):
        for head in (
            b"CONNECT example.com:443\r\n",
            b"CONNECT example.com:443 HTTP/2.0\r\n",
            b"\r\n",
            b"CONNECT\r\n",
        ):
            with self.subTest(head=head):
                with self.assertRaises(ValueError):
                    host_proxy.parse_request_line(head)


class EgressAllowlistTests(unittest.TestCase):
    def test_exact_wildcard_and_port_cases(self):
        cases = (
            ("api.example.com", 443, ["*.example.com"], True),
            ("deep.sub.example.com", 443, ["*.example.com"], True),
            ("example.com", 443, ["*.example.com"], False),
            ("badexample.com", 443, ["*.example.com"], False),
            ("example.com.evil.com", 443, ["*.example.com"], False),
            ("api.example.com", 8443, ["*.example.com:443"], False),
            ("api.example.com", 443, ["*.example.com:443"], True),
            ("anything.test", 12345, ["*"], True),
            ("anything.test", 443, ["*:443"], True),
            ("anything.test", 12345, ["*:443"], False),
            ("EXAMPLE.com.", 443, ["example.com"], True),
            ("example.com", 443, [], False),
            ("1.2.3.4", 443, ["1.2.3.4:443"], True),
            ("1.2.3.4", 8443, ["1.2.3.4:443"], False),
            ("example.com", 443, ["other.com", "example.com:443"], True),
            ("example.com", 443, ["", "example.com:99999", "example.com:bad"], False),
        )
        for host, port, allow, expected in cases:
            with self.subTest(host=host, port=port, allow=allow):
                self.assertEqual(
                    host_proxy.match_allowlist(host, port, allow), expected
                )

    def test_parse_allow_entry_forms(self):
        self.assertEqual(
            host_proxy.parse_allow_entry("*.Example.com:443"),
            ("*.example.com", 443),
        )
        self.assertEqual(host_proxy.parse_allow_entry("example.com"), ("example.com", None))
        self.assertEqual(
            host_proxy.parse_allow_entry("[2001:db8::1]:443"),
            ("2001:db8::1", 443),
        )
        self.assertEqual(host_proxy.parse_allow_entry("*"), ("*", None))
        with self.assertRaises(ValueError):
            host_proxy.validate_allowlist(["example.com", 123])
        with self.assertRaises(ValueError):
            host_proxy.validate_allowlist("example.com")

    def test_select_targets_dns_and_ip_cases(self):
        self.assertEqual(
            host_proxy.select_targets(
                "example.com", 443, ["example.com"], ["93.184.216.34"]
            ),
            (True, "allowed", ["93.184.216.34"]),
        )
        self.assertEqual(
            host_proxy.select_targets(
                "example.com", 443, ["example.com"], ["10.0.0.5"]
            ),
            (False, "non-global-destination", []),
        )
        self.assertEqual(
            host_proxy.select_targets(
                "example.com",
                443,
                ["example.com"],
                ["93.184.216.34", "169.254.169.254"],
            ),
            (False, "non-global-destination", []),
        )
        self.assertEqual(
            host_proxy.select_targets("example.com", 443, ["example.com"], []),
            (False, "dns-empty", []),
        )
        self.assertEqual(
            host_proxy.select_targets(
                "other.com", 443, ["example.com"], ["93.184.216.34"]
            ),
            (False, "not-allowed", []),
        )
        self.assertEqual(
            host_proxy.select_targets("93.184.216.34", 443, ["*"], []),
            (True, "allowed", ["93.184.216.34"]),
        )
        self.assertEqual(
            host_proxy.select_targets("127.0.0.1", 18080, ["*"], []),
            (False, "non-global-destination", []),
        )
        self.assertEqual(
            host_proxy.select_targets(
                "127.0.0.1", 18080, ["127.0.0.1:18080"], []
            ),
            (True, "allowed", ["127.0.0.1"]),
        )


class EgressMuxHeaderTests(unittest.TestCase):
    def test_connect_and_ok_roundtrip(self):
        self.assertEqual(host_proxy.format_mux_connect(3128), b"CONNECT 3128\n")
        self.assertEqual(host_proxy.parse_mux_connect(b"CONNECT 3128\n"), 3128)
        self.assertEqual(host_proxy.parse_mux_connect(b"CONNECT 3128\r\n"), 3128)
        self.assertEqual(
            host_proxy.format_mux_ok(1073741824), b"OK 1073741824\n"
        )
        self.assertEqual(
            host_proxy.parse_mux_ok(b"OK 1073741824\n"), 1073741824
        )

    def test_mux_rejects_malformed_lines(self):
        for data in (
            b"CONNECT 3128",
            b"CONNECT3128\n",
            b"CONNECT abc\n",
            b"CONNECT -1\n",
            b"CONNECT 3128 extra\n",
            b"OK 3128\n",
            b"CONNECT 4294967296\n",
            b"CONNECT \n",
        ):
            with self.subTest(data=data):
                with self.assertRaises(ValueError):
                    host_proxy.parse_mux_connect(data)
        with self.assertRaises(ValueError):
            host_proxy.parse_mux_ok(b"CONNECT 3128\n")
        with self.assertRaises(TypeError):
            host_proxy.parse_mux_connect("CONNECT 3128\n")

    def test_mux_format_rejects_bad_ports(self):
        for port in (-1, 0, 4294967296, True, "3128"):
            with self.subTest(port=port):
                with self.assertRaises((ValueError, TypeError)):
                    host_proxy.format_mux_connect(port)

    def test_guest_uds_path_derivation(self):
        self.assertEqual(
            host_proxy.guest_uds_path("/run/inst/notify.vsock", 3128),
            "/run/inst/notify.vsock_3128",
        )
        with self.assertRaises((ValueError, TypeError)):
            host_proxy.guest_uds_path("/run/inst/notify.vsock", 0)

    def test_dial_guest_via_mux_over_unix_socket(self):
        with _tempfile.TemporaryDirectory() as td:
            base = _Path(td) / "notify.vsock"
            listener = host_proxy.make_unix_listener(str(base))
            seen = []
            server_error = []

            def server():
                try:
                    conn, _addr = listener.accept()
                    conn.settimeout(5)
                    line = host_proxy.read_mux_line(conn)
                    seen.append(host_proxy.parse_mux_connect(line))
                    conn.sendall(host_proxy.format_mux_ok(1073741824))
                    conn.close()
                except BaseException as exc:
                    server_error.append(exc)

            thread = _egress_threading.Thread(target=server, daemon=True)
            thread.start()
            try:
                sock, assigned = host_proxy.dial_guest_via_mux(str(base), 3128, timeout=5)
                sock.close()
            finally:
                thread.join(timeout=5)
                listener.close()
            self.assertEqual(server_error, [])
            self.assertFalse(thread.is_alive())
            self.assertEqual(seen, [3128])
            self.assertEqual(assigned, 1073741824)

    def test_unix_listener_rebind_after_path_unlinked(self):
        with _tempfile.TemporaryDirectory() as td:
            path = str(_Path(td) / "notify.vsock_3128")
            listener = host_proxy.make_unix_listener(path)
            try:
                self.assertTrue(os.path.exists(path))
                os.unlink(path)
                listener = host_proxy.rebind_unix_listener_if_missing(listener, path)
                self.assertTrue(os.path.exists(path))
            finally:
                listener.close()


class EgressHandlerSocketpairTests(unittest.TestCase):
    def _pair(self):
        client, proxy_side = _egress_socket.socketpair()
        client.settimeout(5)
        proxy_side.settimeout(5)
        return client, proxy_side

    def test_allowed_connect_returns_200_and_tunnels_bytes(self):
        client, proxy_side = self._pair()
        connector, calls, upstream_test, upstream_proxy = _fake_upstream()
        events = []
        thread = None
        try:
            client.sendall(
                b"CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n"
            )
            upstream = host_proxy.handle_proxy_connection(
                proxy_side,
                ["example.com:443"],
                resolver=lambda host, port: ["93.184.216.34"],
                connector=connector,
                logger=events.append,
            )
            self.assertIsNotNone(upstream)
            response = _recv_until(client, b"\r\n\r\n")
            self.assertTrue(response.startswith(b"HTTP/1.1 200"))
            self.assertEqual(calls, [("93.184.216.34", 443)])
            self.assertEqual(events[-1]["decision"], "allow")
            self.assertEqual(events[-1]["host"], "example.com")
            forward_thread = _egress_threading.Thread(
                target=host_proxy.forward_bidirectional,
                args=(proxy_side, upstream),
                daemon=True,
            )
            forward_thread.start()
            thread = forward_thread
            client.sendall(b"hello-tunnel")
            self.assertEqual(_recv_exact(upstream_test, 12), b"hello-tunnel")
            upstream_test.sendall(b"reply-bytes")
            self.assertEqual(_recv_exact(client, 11), b"reply-bytes")
        finally:
            client.close()
            upstream_test.close()
            upstream_proxy.close()
            proxy_side.close()
            if thread is not None:
                thread.join(timeout=5)
            try:
                upstream.close()
            except Exception:
                pass
        self.assertIsNotNone(thread)
        self.assertFalse(thread.is_alive())

    def test_leftover_after_connect_head_forwarded_upstream(self):
        client, proxy_side = self._pair()
        connector, calls, upstream_test, upstream_proxy = _fake_upstream()
        try:
            client.sendall(
                b"CONNECT example.com:443 HTTP/1.1\r\n\r\nEARLYBYTES"
            )
            upstream = host_proxy.handle_proxy_connection(
                proxy_side,
                ["example.com"],
                resolver=lambda host, port: ["93.184.216.34"],
                connector=connector,
                logger=lambda event: None,
            )
            self.assertIsNotNone(upstream)
            self.assertTrue(
                _recv_until(client, b"\r\n\r\n").startswith(b"HTTP/1.1 200")
            )
            self.assertEqual(_recv_exact(upstream_test, 10), b"EARLYBYTES")
            upstream.close()
        finally:
            client.close()
            upstream_test.close()
            upstream_proxy.close()
            proxy_side.close()

    def test_denied_connect_403_and_no_upstream_or_dns(self):
        client, proxy_side = self._pair()
        connector, calls, upstream_test, upstream_proxy = _fake_upstream()
        resolver_calls = []
        events = []
        try:
            client.sendall(b"CONNECT blocked.example.com:443 HTTP/1.1\r\n\r\n")

            def resolver(host, port):
                resolver_calls.append((host, port))
                return ["93.184.216.34"]

            upstream = host_proxy.handle_proxy_connection(
                proxy_side,
                ["example.com"],
                resolver=resolver,
                connector=connector,
                logger=events.append,
            )
            self.assertIsNone(upstream)
            response = _recv_until(client, b"\r\n\r\n")
            self.assertTrue(response.startswith(b"HTTP/1.1 403"))
            self.assertEqual(calls, [])
            self.assertEqual(resolver_calls, [])
            self.assertEqual(events[-1]["decision"], "deny")
            self.assertEqual(events[-1]["reason"], "not-allowed")
        finally:
            client.close()
            upstream_test.close()
            upstream_proxy.close()
            proxy_side.close()

    def test_empty_allowlist_denies_all(self):
        client, proxy_side = self._pair()
        connector, calls, upstream_test, upstream_proxy = _fake_upstream()
        try:
            client.sendall(b"CONNECT example.com:443 HTTP/1.1\r\n\r\n")
            upstream = host_proxy.handle_proxy_connection(
                proxy_side,
                [],
                resolver=lambda host, port: ["93.184.216.34"],
                connector=connector,
                logger=lambda event: None,
            )
            self.assertIsNone(upstream)
            self.assertTrue(
                _recv_until(client, b"\r\n\r\n").startswith(b"HTTP/1.1 403")
            )
            self.assertEqual(calls, [])
        finally:
            client.close()
            upstream_test.close()
            upstream_proxy.close()
            proxy_side.close()

    def test_non_connect_method_gets_405(self):
        client, proxy_side = self._pair()
        connector, calls, upstream_test, upstream_proxy = _fake_upstream()
        events = []
        try:
            client.sendall(b"GET http://example.com/ HTTP/1.1\r\nHost: example.com\r\n\r\n")
            upstream = host_proxy.handle_proxy_connection(
                proxy_side,
                ["*"],
                resolver=lambda host, port: ["93.184.216.34"],
                connector=connector,
                logger=events.append,
            )
            self.assertIsNone(upstream)
            self.assertTrue(
                _recv_until(client, b"\r\n\r\n").startswith(b"HTTP/1.1 405")
            )
            self.assertEqual(events[-1]["reason"], "unsupported-method")
            self.assertEqual(calls, [])
        finally:
            client.close()
            upstream_test.close()
            upstream_proxy.close()
            proxy_side.close()

    def test_malformed_connect_gets_400(self):
        client, proxy_side = self._pair()
        connector, calls, upstream_test, upstream_proxy = _fake_upstream()
        events = []
        try:
            client.sendall(b"CONNECT example.com HTTP/1.1\r\n\r\n")
            upstream = host_proxy.handle_proxy_connection(
                proxy_side,
                ["*"],
                resolver=lambda host, port: ["93.184.216.34"],
                connector=connector,
                logger=events.append,
            )
            self.assertIsNone(upstream)
            self.assertTrue(
                _recv_until(client, b"\r\n\r\n").startswith(b"HTTP/1.1 400")
            )
            self.assertEqual(events[-1]["reason"], "bad-request")
            self.assertEqual(calls, [])
        finally:
            client.close()
            upstream_test.close()
            upstream_proxy.close()
            proxy_side.close()

    def test_dns_failure_gets_502(self):
        client, proxy_side = self._pair()
        connector, calls, upstream_test, upstream_proxy = _fake_upstream()
        events = []

        def resolver(host, port):
            raise OSError(110, "timed out")

        try:
            client.sendall(b"CONNECT example.com:443 HTTP/1.1\r\n\r\n")
            upstream = host_proxy.handle_proxy_connection(
                proxy_side,
                ["example.com"],
                resolver=resolver,
                connector=connector,
                logger=events.append,
            )
            self.assertIsNone(upstream)
            self.assertTrue(
                _recv_until(client, b"\r\n\r\n").startswith(b"HTTP/1.1 502")
            )
            self.assertEqual(events[-1]["reason"], "dns-failed")
            self.assertEqual(calls, [])
        finally:
            client.close()
            upstream_test.close()
            upstream_proxy.close()
            proxy_side.close()

    def test_private_dns_answer_denied_before_connect(self):
        client, proxy_side = self._pair()
        connector, calls, upstream_test, upstream_proxy = _fake_upstream()
        events = []
        try:
            client.sendall(b"CONNECT example.com:443 HTTP/1.1\r\n\r\n")
            upstream = host_proxy.handle_proxy_connection(
                proxy_side,
                ["example.com"],
                resolver=lambda host, port: ["10.0.0.5"],
                connector=connector,
                logger=events.append,
            )
            self.assertIsNone(upstream)
            self.assertTrue(
                _recv_until(client, b"\r\n\r\n").startswith(b"HTTP/1.1 403")
            )
            self.assertEqual(events[-1]["reason"], "non-global-destination")
            self.assertEqual(calls, [])
        finally:
            client.close()
            upstream_test.close()
            upstream_proxy.close()
            proxy_side.close()

    def test_upstream_connect_failure_gets_502(self):
        client, proxy_side = self._pair()
        events = []

        def connector(ip, port, timeout):
            raise OSError(111, "Connection refused")

        try:
            client.sendall(b"CONNECT example.com:443 HTTP/1.1\r\n\r\n")
            upstream = host_proxy.handle_proxy_connection(
                proxy_side,
                ["example.com"],
                resolver=lambda host, port: ["93.184.216.34"],
                connector=connector,
                logger=events.append,
            )
            self.assertIsNone(upstream)
            self.assertTrue(
                _recv_until(client, b"\r\n\r\n").startswith(b"HTTP/1.1 502")
            )
            self.assertEqual(events[-1]["reason"], "upstream-connect-failed")
        finally:
            client.close()
            proxy_side.close()

    def test_egress_log_file_appends_json_lines(self):
        with _tempfile.TemporaryDirectory() as td:
            path = _Path(td) / "egress.log"
            host_proxy.append_egress_log(
                str(path),
                host_proxy.make_log_event("deny", "not-allowed", "x.test", 443, [], 403),
            )
            host_proxy.append_egress_log(
                str(path),
                host_proxy.make_log_event(
                    "allow", "allowed", "example.com", 443, ["93.184.216.34"], 200
                ),
            )
            lines = path.read_text(encoding="utf-8").splitlines()
            self.assertEqual(len(lines), 2)
            first = _json.loads(lines[0])
            second = _json.loads(lines[1])
            self.assertEqual(first["decision"], "deny")
            self.assertEqual(first["status"], 403)
            self.assertEqual(second["decision"], "allow")
            self.assertEqual(second["resolved"], ["93.184.216.34"])
            self.assertIn("ts", first)


class HostProxyLimitAndSocketTests(unittest.TestCase):
    def test_idle_timeout_inf_clamped_not_crash(self):
        import math as _math
        self.assertEqual(host_proxy.normalize_idle_timeout(_math.inf), float(host_proxy.MAX_LIFETIME_SECONDS))
        self.assertEqual(host_proxy.normalize_idle_timeout(999999), float(host_proxy.MAX_LIFETIME_SECONDS))
        with self.assertRaises(ValueError):
            host_proxy.normalize_idle_timeout(0)

    def test_serve_thread_start_failure_releases_semaphore_slot(self):
        with _tempfile.TemporaryDirectory() as td:
            path = str(_Path(td) / "notify.vsock_3128")
            listener = host_proxy.make_unix_listener(path)
            stop_event = _egress_threading.Event()
            original_thread = host_proxy.threading.Thread
            attempts = {"n": 0}

            class FlakyThread(original_thread):
                def start(self):
                    if getattr(self, "_target", None) is host_proxy._run_serve_connection:
                        attempts["n"] += 1
                        if attempts["n"] == 1:
                            raise RuntimeError("start failed")
                    return super().start()

            connector, _calls, upstream_test, upstream_proxy = _fake_upstream()
            host_proxy.threading.Thread = FlakyThread
            thread = _egress_threading.Thread(
                target=host_proxy.serve,
                args=(listener, ["example.com"]),
                kwargs={"resolver": lambda host, port: ["93.184.216.34"], "connector": connector, "logger": lambda e: None, "timeout": 5, "idle_timeout": 30, "stop_event": stop_event, "max_connections": 1},
                daemon=True,
            )
            thread.start()
            try:
                first = _egress_socket.socket(_egress_socket.AF_UNIX, _egress_socket.SOCK_STREAM)
                first.settimeout(5)
                first.connect(path)
                self.assertEqual(first.recv(16), b"")
                first.close()
                host_proxy.threading.Thread = original_thread
                client = _egress_socket.socket(_egress_socket.AF_UNIX, _egress_socket.SOCK_STREAM)
                client.settimeout(5)
                client.connect(path)
                client.sendall(b"CONNECT example.com:443 HTTP/1.1\r\n\r\n")
                self.assertTrue(_recv_until(client, b"\r\n\r\n").startswith(b"HTTP/1.1 200"))
                client.close()
            finally:
                host_proxy.threading.Thread = original_thread
                stop_event.set()
                thread.join(timeout=5)
                self.assertFalse(thread.is_alive())
                listener.close()
                upstream_test.close()
                upstream_proxy.close()


    def test_unix_socket_mode_is_0600(self):
        with _tempfile.TemporaryDirectory() as td:
            path = str(_Path(td) / "proxy.sock")
            listener = host_proxy.make_unix_listener(path)
            try:
                self.assertEqual(os.stat(path).st_mode & 0o777, 0o600)
            finally:
                listener.close()

    def test_forward_bidirectional_idle_timeout_closes(self):
        left_client, left = _egress_socket.socketpair()
        right, right_client = _egress_socket.socketpair()
        thread = _egress_threading.Thread(
            target=host_proxy.forward_bidirectional,
            args=(left, right, 1),
            daemon=True,
        )
        thread.start()
        try:
            thread.join(timeout=5)
            self.assertFalse(thread.is_alive())
        finally:
            left_client.close()
            right_client.close()
            left.close()
            right.close()

    def test_serve_rejects_beyond_connection_cap_and_logs(self):
        with _tempfile.TemporaryDirectory() as td:
            path = str(_Path(td) / "notify.vsock_3128")
            listener = host_proxy.make_unix_listener(path)
            events = []
            connector, _calls, upstream_test, upstream_proxy = _fake_upstream()
            stop_event = _egress_threading.Event()
            thread = _egress_threading.Thread(
                target=host_proxy.serve,
                args=(listener, ["example.com"]),
                kwargs={
                    "resolver": lambda host, port: ["93.184.216.34"],
                    "connector": connector,
                    "logger": events.append,
                    "timeout": 5,
                    "idle_timeout": 30,
                    "stop_event": stop_event,
                    "max_connections": 1,
                },
                daemon=True,
            )
            thread.start()
            client1 = _egress_socket.socket(_egress_socket.AF_UNIX, _egress_socket.SOCK_STREAM)
            client2 = _egress_socket.socket(_egress_socket.AF_UNIX, _egress_socket.SOCK_STREAM)
            try:
                client1.settimeout(5)
                client1.connect(path)
                client1.sendall(
                    b"CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n"
                )
                self.assertTrue(
                    _recv_until(client1, b"\r\n\r\n").startswith(b"HTTP/1.1 200")
                )
                client2.settimeout(5)
                client2.connect(path)
                try:
                    client2.sendall(
                        b"CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n"
                    )
                except (BrokenPipeError, ConnectionResetError):
                    pass
                try:
                    rejected = client2.recv(4096)
                except ConnectionResetError:
                    rejected = b""
                self.assertEqual(rejected, b"")
                self.assertTrue(
                    any(event.get("reason") == "connection-limit" for event in events)
                )
            finally:
                client1.close()
                client2.close()
                stop_event.set()
                thread.join(timeout=5)
                self.assertFalse(thread.is_alive())
                upstream_test.close()
                upstream_proxy.close()


class GuestBridgeForwardTests(unittest.TestCase):
    def test_bridge_constants(self):
        self.assertEqual(guest_bridge.LISTEN_HOST, "127.0.0.1")
        self.assertEqual(guest_bridge.LISTEN_PORT, 3128)
        self.assertEqual(guest_bridge.HOST_CID, 2)
        self.assertEqual(guest_bridge.HOST_PORT, 3128)

    def test_bridge_pumps_both_directions(self):
        client_end, bridge_client = _egress_socket.socketpair()
        host_end, bridge_host = _egress_socket.socketpair()
        client_end.settimeout(5)
        host_end.settimeout(5)
        thread = _egress_threading.Thread(
            target=guest_bridge.handle_client,
            args=(bridge_client, lambda: bridge_host),
            daemon=True,
        )
        thread.start()
        try:
            request = b"CONNECT example.com:443 HTTP/1.1\r\n\r\n"
            client_end.sendall(request)
            self.assertEqual(_recv_exact(host_end, len(request)), request)
            response = b"HTTP/1.1 200 Connection Established\r\n\r\n"
            host_end.sendall(response)
            self.assertEqual(_recv_exact(client_end, len(response)), response)
        finally:
            client_end.close()
            host_end.close()
            thread.join(timeout=5)
        self.assertFalse(thread.is_alive())

    def test_bridge_vsock_failure_closes_client(self):
        client_end, bridge_client = _egress_socket.socketpair()
        client_end.settimeout(5)

        def failing_connect():
            raise OSError(111, "Connection refused")

        try:
            guest_bridge.handle_client(bridge_client, failing_connect)
            self.assertEqual(client_end.recv(1), b"")
        finally:
            client_end.close()


class EgressWiringShapeTests(unittest.TestCase):
    def test_guest_and_launcher_and_schema_wiring(self):
        root = _Path(__file__).resolve().parent.parent
        guest_text = (root / "shared" / "task-guest.nix").read_text(encoding="utf-8")
        launcher_text = (root / "pkgs" / "oikos-run-task.nix").read_text(encoding="utf-8")
        schema = _json.loads(
            (root / "formal" / "runtime-spec.schema.json").read_text(encoding="utf-8")
        )
        self.assertIn("microvm.vsock.cid = 3;", guest_text)
        self.assertIn("oikos-guest-bridge.py", guest_text)
        self.assertIn("oikos-guest-bridge.py", guest_text)
        self.assertIn("pkgs.python3", guest_text)
        self.assertIn("egressAllow", launcher_text)
        self.assertIn("oikos-host-proxy", launcher_text)
        self.assertIn("notify.vsock_3128", launcher_text)
        self.assertIn("egress.log", launcher_text)
        props = schema["$defs"]["runtimeSpec"]["properties"]
        self.assertIn("egressAllow", props)
        self.assertEqual(props["egressAllow"]["type"], "array")
        self.assertEqual(props["egressAllow"]["items"]["type"], "string")
        self.assertNotIn(
            "egressAllow", schema["$defs"]["runtimeSpec"]["required"]
        )


class CiCheckTokenScopeTests(unittest.TestCase):
    def test_check_job_token_only_in_push_steps(self):
        root = _Path(__file__).resolve().parent.parent
        text = (root / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
        start = text.index("\n  check:\n")
        end = text.index("\n  perf:\n", start)
        segment = text[start:end]
        self.assertNotIn("env.CACHIX_AUTH_TOKEN", segment)
        self.assertNotIn("\n    env:\n      CACHIX_AUTH_TOKEN", segment)
        self.assertIn("if: github.event_name == 'push'", segment)
        push_segment = segment[segment.index("- name: Push closures") :]
        self.assertIn("CACHIX_AUTH_TOKEN: ${{ secrets.CACHIX_AUTH_TOKEN }}", push_segment)


if __name__ == "__main__":
    unittest.main()
