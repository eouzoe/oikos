"""migration.qnt 不變量的可執行證據測試（unittest）。

每條不變量（qnt invariant 1-9）至少一個正例（守規路徑通過並保持不變量）
與一個反例（違反時 resume 守衛 / check_invariants 斷言 / require_capability
必須擋下）。UNDECIDED 兩軸各走一側，並額外跑四種組合。

真謂詞三例（TruePredicateTests）：refs 不等→verify 失敗→resume 被擋、
明文憑證值→描述符驗證拒絕、Mint 時機錯誤（非 Collected）被擋。

版控路徑註明：本檔於 2026-12-22 自 docs-local/formal/test_model.py 移入 formal/
（docs-local 為 .gitignore 忽略目錄，不進版控）；docs-local 副本已刪除，此處為準。

依賴分層：core 純測試（Invariant*/Undecided*/Crypto*/Explicit*/TruePredicate*/
GuestImportHelper）只用 stdlib；bundle 整合測試（Bundle*）需要第三方
blake3/zstandard（pkgs/oikos-bundle.nix 內嵌源碼的 imports），缺依賴時以
skipUnless 明確 skip（unittest 輸出標示 skipped 數），整套 discover 在無依賴
系統 python3 下亦全綠；CI/本地以 nix 釘版環境提供依賴全跑（指令見下方
bundle 段註解與 pkgs/oikos-bundle.nix 的 passthru.pythonEnv）。
"""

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

# Verify 真謂詞的兩側輸入：相等才通過，不相等由模型內部比較導出（無自由布林）。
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
        machine.phase = "Resumed"  # verified 仍為 False，直接竄改狀態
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
        machine = collected_machine()  # Mint 只許在 Collected 相位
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
            machine.mint_capability("cap-a")  # 撤銷清單中的 capId 永不重用
        # 未撤銷的新 capId 在 Collected 相位仍可簽發（epoch 已遞增）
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
        machine.check_invariants()  # 明確失敗狀態本身滿足不變量 4、5

    def test_positive_class_b_pass_is_not_failed(self):
        machine = drive_to_verified(True, True)
        self.assertFalse(machine.class_b_failed)
        self.assertTrue(machine.verified)

    def test_negative_failure_state_tampered_back_to_restored_fails_invariant(self):
        machine = drive_to_restored(True, True)
        verify_refs_mismatch(machine)
        machine.phase = "Restored"  # class_b_failed 仍鎖存，偽裝成未失敗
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
        machine.phase = "Failed"  # class_b_failed 為 False，違反不變量 5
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
        # drive_to_restored 已 transport；改在 Transported 後下一個動作 restore 前竄改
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
        machine = drive_to_verified(False, True)  # pending，未重認證
        self.assertEqual(machine.phase, "Verified")
        self.assertFalse(machine.credential_resolved)
        with self.assertRaises(InvalidTransitionError):
            machine.resume()
        self.assertEqual(machine.phase, "Verified")

    def test_negative_tampered_resumed_without_resolved_credential_fails_invariant(self):
        machine = drive_to_verified(False, True)
        machine.phase = "Resumed"  # verified 為真但 credential_resolved 為假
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
        # 機器上只留密文，不留明文憑證來源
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
        self.assertIsNone(machine._source_payload)  # 封存後不保留明文來源
        machine.transport()
        machine.restore()
        self.assertEqual(machine.restored_payload, PAYLOAD)  # 佔位解密還原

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
                    # pending 側在 verify 後補重認證（qnt 第二條見證路徑）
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
            machine.seal("yes")  # type: ignore[arg-type]
        machine.seal(True)
        machine.transport()
        machine.restore()
        with self.assertRaises(TypeError):
            # verify 已無布林參數：單一字串也不是 refs 集合
            machine.verify("ref-a", MATCHING_REFS, DRV_PATH, DRV_PATH)  # type: ignore[arg-type]
        with self.assertRaises(TypeError):
            machine.verify(MATCHING_REFS, MATCHING_REFS, 1, DRV_PATH)  # type: ignore[arg-type]

    def test_out_of_order_actions_blocked(self):
        machine = MigrationMachine()
        with self.assertRaises(InvalidTransitionError):
            machine.seal(True)
        with self.assertRaises(InvalidTransitionError):
            machine.transport()
        with self.assertRaises(InvalidTransitionError):
            machine.resume()


class TruePredicateTests(unittest.TestCase):
    """真謂詞三例：verify 由相等計算、描述符值域檢查、Mint 相位守衛。"""

    def test_refs_mismatch_verify_fails_and_resume_blocked(self):
        # 例一：兩側 refs 不等 → verify 內部計算為失敗 → 明確 Failed 且 resume 被擋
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

        # drvPath 不等對稱地失敗（相等式另一側），refs 相等亦不放行
        machine = drive_to_restored(True, True)
        phase = machine.verify(
            MATCHING_REFS, MATCHING_REFS, DRV_PATH, OTHER_DRV_PATH
        )
        self.assertEqual(phase, "Failed")
        self.assertFalse(machine.verified)
        with self.assertRaises(InvalidTransitionError):
            machine.resume()

        # 兩側皆相等才通過（對照正例由相等計算導出，非外給布林）
        machine = drive_to_restored(True, True)
        self.assertEqual(verify_pass(machine), "Verified")
        self.assertTrue(machine.verified)
        self.assertEqual(machine.expected_drv_path, machine.actual_drv_path)

    def test_plaintext_credential_value_rejected_by_descriptor_validation(self):
        # 例二：明文憑證值（即使欄位名合法）→ validate_descriptor 拒絕
        for bad_value in sorted(PLAINTEXT_CREDENTIAL_VALUES):
            with self.subTest(bad_value=bad_value):
                with self.assertRaises(InvariantViolation):
                    validate_descriptor(
                        {
                            "namespace_config": "ns:oikos",
                            "credential_ciphertext_ref": bad_value,
                        }
                    )
        # 明文憑證欄位名（即使值合法）亦拒絕；值不在欄位值域內亦拒絕
        with self.assertRaises(InvariantViolation):
            validate_descriptor({"token_plaintext": "ref:cipher-1"})
        with self.assertRaises(InvariantViolation):
            validate_descriptor({"credential_ciphertext_ref": "not-a-cipher-ref"})
        # 合法內容通過，且由 descriptor_values_for 組裝的四種組合皆通過
        self.assertEqual(
            validate_descriptor({"credential_ciphertext_ref": "ref:cipher-1"}),
            {"credential_ciphertext_ref": "ref:cipher-1"},
        )
        for cwb_mode in ("in_bundle_encrypted", "pending_reauth"):
            for co in (True, False):
                with self.subTest(credential_mode=cwb_mode, ciphertext_only=co):
                    values = descriptor_values_for(cwb_mode, co)
                    self.assertEqual(validate_descriptor(values), values)
        # 竄改已封存描述符的值為明文憑證值，下一個動作入口即被擋下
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
        # 例三：Mint 時機錯誤被擋——collect 前與 seal 後皆不可，Collected 才可
        idle = MigrationMachine()
        with self.assertRaises(InvalidTransitionError):
            idle.mint_capability("cap-a")

        machine = collected_machine()
        cap = machine.mint_capability("cap-a")  # collect 後、seal 前：允許
        self.assertTrue(machine.validate_capability(cap))
        machine.seal(True)
        with self.assertRaises(InvalidTransitionError):
            machine.mint_capability("cap-b")  # seal 後：時機錯誤，被擋
        machine.transport()
        machine.restore()
        with self.assertRaises(InvalidTransitionError):
            machine.mint_capability("cap-b")  # Restored 後：同樣被擋


# === guest 匯入 helper 整合測試（core，僅 stdlib）===
# 被測源碼位於 pkgs/oikos-run-task.nix 的 OIKOS_IMPORT_HELPER 標記間
# （launcher 在 host 側以 O_NOFOLLOW 匯入 guest 寫回檔案）；本段於執行期
# 抽取並以 exec 載入。證據對應安全修復 1/3：symlink 指向假敏感檔時拒絕
# 且不複製內容；regular 輸出超 byte 上界時截斷。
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


try:
    import_helper = _load_import_helper_module()
except ValueError:
    import_helper = None


@unittest.skipUnless(import_helper is not None, "import helper markers not present in this tree")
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


# === bundle 整合測試（pkgs/oikos-bundle.nix 內嵌 Python 源碼；需 blake3/zstandard）===
# 實作源碼位於 pkgs/oikos-bundle.nix 的 OIKOS_BUNDLE_SOURCE 標記間
# （圍欄允許檔集內之實作落點）；本段在執行期抽取並以 exec 載入，
# 與 migration.qnt 不變量的對應見各測試方法名與回報對照表。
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
    # 標記行本身與首行 shebang 一併略過（dedent 後首行為標記註解，無害）。
    module = _types.ModuleType("oikos_bundle_under_test")
    module.__file__ = str(nix_path)
    exec(compile(source, str(nix_path), "exec"), module.__dict__)
    return module


# 依賴守衛：bundle 源碼在載入期 import blake3/zstandard。無依賴環境不得在
# 模組載入期崩潰拖垮全部 core 測試——先探測依賴，缺失時 bundle=None 且
# Bundle* 類別以 skipUnless 明確 skip（輸出標示 skipped 數）。
# nix 釘版齊依賴環境（CI formal 步驟與本地驗證）：
#   PY_ENV="$(nix-build --no-out-link -E '(import ./default.nix {}).bundle.passthru.pythonEnv')"
#   "$PY_ENV/bin/python3" -m unittest discover -s formal -v
# （屬性名已查證：python3Packages.blake3 1.0.8 與 python3Packages.zstandard
# 0.25.0；python3Packages.zstd 是另一套件，import 名為 zstd 非 zstandard，勿用。）
try:
    import blake3 as _blake3_probe  # noqa: F401
    import zstandard as _zstandard_probe  # noqa: F401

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
            _shutil.rmtree(src)  # 清空來源，證明還原不依賴原樹存活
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
            # 不變量 2 對應：manifest 不得含明文憑證欄位名或值域值。
            self.assertFalse(set(manifest) & PLAINTEXT_CREDENTIAL_FIELDS)
            self.assertFalse(
                set(manifest["crypto"]) & PLAINTEXT_CREDENTIAL_FIELDS
            )
            blob = _json.dumps(manifest, ensure_ascii=False)
            for bad in PLAINTEXT_CREDENTIAL_VALUES:
                self.assertNotIn(bad, blob)
            # manifest 只含 chunk 雜湊清單：files 的 chunk 欄只含雜湊字串。
            for entry in manifest["files"]:
                if entry["type"] == "file":
                    for digest in entry["chunks"]:
                        self.assertEqual(len(digest), 64)
                        int(digest, 16)  # 必須為 hex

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
        # CDC 性質：頭部插入 1 byte 後，重新同步後的後續 chunk 雜湊多數不變。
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
        # 不變量 8 對應：verified 只能由相等式導出，refs 不等即拒絕。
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
class BundleCryptoInterfaceTests(unittest.TestCase):
    def test_ciphertext_branch_refuses_instead_of_faking_mlkem(self):
        # UNDECIDED-2 密文分支：只留介面，明確拒絕，不假裝實作。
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
                    src, base / "b3", version_refs=["ref-a"], ciphertext_only="yes"  # type: ignore[arg-type]
                )


if __name__ == "__main__":
    unittest.main()
