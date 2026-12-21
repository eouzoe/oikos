"""migration.qnt 不變量的可執行證據測試（unittest）。

每條不變量（qnt invariant 1-9）至少一個正例（守規路徑通過並保持不變量）
與一個反例（違反時 resume 守衛 / check_invariants 斷言 / require_capability
必須擋下）。UNDECIDED 兩軸各走一側，並額外跑四種組合。

真謂詞三例（TruePredicateTests）：refs 不等→verify 失敗→resume 被擋、
明文憑證值→描述符驗證拒絕、Mint 時機錯誤（非 Collected）被擋。

版控路徑註明：本檔於 2026-12-22 自 docs-local/formal/test_model.py 移入 formal/
（docs-local 為 .gitignore 忽略目錄，不進版控）；docs-local 副本已刪除，此處為準。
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


if __name__ == "__main__":
    unittest.main()
