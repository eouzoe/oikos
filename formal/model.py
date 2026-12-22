
from __future__ import annotations

import hashlib
import hmac
import os
from collections.abc import Iterable, Mapping
from dataclasses import dataclass
from typing import Protocol

__all__ = [
    "ALLOWED_DESCRIPTOR_FIELDS",
    "BASE_DESCRIPTOR_FIELDS",
    "DESCRIPTOR_VALUE_DOMAINS",
    "PLACEHOLDER_SYMMETRIC_ALGORITHM",
    "PLAINTEXT_CREDENTIAL_FIELDS",
    "PLAINTEXT_CREDENTIAL_VALUES",
    "Capability",
    "CryptoConfig",
    "InvariantViolation",
    "InvalidTransitionError",
    "MigrationMachine",
    "PlaceholderSymmetricCipher",
    "SymmetricCipher",
    "credential_field",
    "descriptor_for",
    "descriptor_values_for",
    "make_symmetric_cipher",
    "payload_field",
    "validate_descriptor",
    "validate_descriptor_fields",
]

BASE_DESCRIPTOR_FIELDS: frozenset[str] = frozenset(
    {"namespace_config", "env_bundle", "version_refs", "capability_set"}
)

PLAINTEXT_CREDENTIAL_FIELDS: frozenset[str] = frozenset(
    {"plaintext_credential", "password_plaintext", "token_plaintext"}
)

PLAINTEXT_CREDENTIAL_VALUES: frozenset[str] = frozenset(
    {"plaintext-credential-value", "token-plaintext-value", "password-plaintext-value"}
)

ALLOWED_DESCRIPTOR_FIELDS: frozenset[str] = BASE_DESCRIPTOR_FIELDS | frozenset(
    {
        "credential_ciphertext_ref",
        "credential_pending_reauth",
        "payload_ciphertext",
        "payload_plaintext_copy",
    }
)

DESCRIPTOR_VALUE_DOMAINS: dict[str, frozenset[str]] = {
    "namespace_config": frozenset({"ns:oikos"}),
    "env_bundle": frozenset({"bundle:v1"}),
    "version_refs": frozenset({"refs:v1"}),
    "capability_set": frozenset({"caps:v1"}),
    "credential_ciphertext_ref": frozenset({"ref:cipher-1", "ref:cipher-2"}),
    "credential_pending_reauth": frozenset({"pending-reauth"}),
    "payload_ciphertext": frozenset({"cipher:payload-1", "cipher:payload-2"}),
    "payload_plaintext_copy": frozenset({"payload-plaintext-copy"}),
}

PLACEHOLDER_SYMMETRIC_ALGORITHM = "placeholder-xor-hmac-sha256"

MAX_CAPABILITIES = 3
MAX_EPOCH = 2

_PHASES_AFTER_SEAL = frozenset(
    {"Sealed", "Transported", "Restored", "Verified", "Resumed", "Failed"}
)


class InvalidTransitionError(RuntimeError):
    pass


class InvariantViolation(AssertionError):
    pass


@dataclass(frozen=True)
class Capability:
    id: str
    epoch: int


@dataclass(frozen=True)
class CryptoConfig:

    kem_algorithm_name: str = "ML-KEM-1024"
    signature_algorithm_name: str = "ML-DSA-87"
    symmetric_algorithm: str = PLACEHOLDER_SYMMETRIC_ALGORITHM

    def __post_init__(self) -> None:
        for name in (
            "kem_algorithm_name",
            "signature_algorithm_name",
            "symmetric_algorithm",
        ):
            value = getattr(self, name)
            if not isinstance(value, str) or not value:
                raise ValueError(f"CryptoConfig.{name} 必須是非空字串")


class SymmetricCipher(Protocol):

    algorithm: str

    def encrypt(self, plaintext: bytes) -> bytes: ...

    def decrypt(self, ciphertext: bytes) -> bytes: ...


class PlaceholderSymmetricCipher:

    algorithm = PLACEHOLDER_SYMMETRIC_ALGORITHM

    def __init__(self, key: bytes) -> None:
        if not isinstance(key, (bytes, bytearray)) or not bytes(key):
            raise ValueError("PlaceholderSymmetricCipher 需要非空 bytes 金鑰")
        self._key = bytes(key)

    def _keystream(self, nonce: bytes, length: int) -> bytes:
        out = bytearray()
        counter = 0
        while len(out) < length:
            block = hashlib.sha256(
                self._key + nonce + counter.to_bytes(8, "big")
            ).digest()
            out.extend(block)
            counter += 1
        return bytes(out[:length])

    def encrypt(self, plaintext: bytes) -> bytes:
        if not isinstance(plaintext, (bytes, bytearray)):
            raise TypeError("encrypt 的輸入必須是 bytes")
        data = bytes(plaintext)
        nonce = os.urandom(16)
        stream = self._keystream(nonce, len(data))
        ciphertext = bytes(a ^ b for a, b in zip(data, stream))
        tag = hmac.new(
            self._key, b"placeholder-v1" + nonce + ciphertext, hashlib.sha256
        ).digest()[:16]
        return nonce + tag + ciphertext

    def decrypt(self, ciphertext: bytes) -> bytes:
        if not isinstance(ciphertext, (bytes, bytearray)):
            raise TypeError("decrypt 的輸入必須是 bytes")
        data = bytes(ciphertext)
        if len(data) < 32:
            raise ValueError("密文長度不足（佔位格式至少 32 bytes）")
        nonce, tag, body = data[:16], data[16:32], data[32:]
        expected = hmac.new(
            self._key, b"placeholder-v1" + nonce + body, hashlib.sha256
        ).digest()[:16]
        if not hmac.compare_digest(tag, expected):
            raise ValueError("佔位密文完整性檢查失敗（完整性標籤不符）")
        stream = self._keystream(nonce, len(body))
        return bytes(a ^ b for a, b in zip(body, stream))


def make_symmetric_cipher(
    config: CryptoConfig | None = None,
    *,
    key: bytes = b"placeholder-only-key-do-not-use-in-production",
) -> SymmetricCipher:
    cfg = config if config is not None else CryptoConfig()
    if cfg.symmetric_algorithm == PLACEHOLDER_SYMMETRIC_ALGORITHM:
        return PlaceholderSymmetricCipher(key)
    raise NotImplementedError(
        f"未實作的對稱演算法參數：{cfg.symmetric_algorithm!r}。"
        f"本模組只提供佔位介面 {PLACEHOLDER_SYMMETRIC_ALGORITHM!r}；"
        "ML-KEM-1024 / ML-DSA-87 僅為參數名，不在此實作。"
    )


def credential_field(credential_mode: str) -> frozenset[str]:
    if credential_mode == "in_bundle_encrypted":
        return frozenset({"credential_ciphertext_ref"})
    if credential_mode == "pending_reauth":
        return frozenset({"credential_pending_reauth"})
    raise ValueError(f"未知 credential_mode：{credential_mode!r}")


def payload_field(ciphertext_only: bool) -> frozenset[str]:
    if type(ciphertext_only) is not bool:
        raise TypeError("ciphertext_only 必須顯式傳入 bool（UNDECIDED-2）")
    if ciphertext_only:
        return frozenset({"payload_ciphertext"})
    return frozenset({"payload_plaintext_copy"})


def validate_descriptor_fields(fields: Iterable[str]) -> frozenset[str]:
    result = frozenset(fields)
    bad = result & PLAINTEXT_CREDENTIAL_FIELDS
    if bad:
        raise InvariantViolation(
            f"描述符不得含明文憑證欄位：{sorted(bad)}"
        )
    return result


def validate_descriptor(descriptor: Mapping[str, object]) -> dict[str, str]:
    if not isinstance(descriptor, Mapping):
        raise TypeError("descriptor 必須是欄位名到欄位值的 Mapping")
    result: dict[str, str] = {}
    for field, value in descriptor.items():
        if not isinstance(field, str) or not isinstance(value, str):
            raise InvariantViolation(
                f"描述符欄位名與值必須皆為字串：{field!r}={value!r}"
            )
        if field in PLAINTEXT_CREDENTIAL_FIELDS:
            raise InvariantViolation(f"描述符不得含明文憑證欄位：{field!r}")
        if field not in ALLOWED_DESCRIPTOR_FIELDS:
            raise InvariantViolation(f"描述符欄位不在白名單內：{field!r}")
        if value in PLAINTEXT_CREDENTIAL_VALUES:
            raise InvariantViolation(
                f"描述符欄位值屬明文憑證值域（明文憑證形狀）：{field}={value!r}"
            )
        if value not in DESCRIPTOR_VALUE_DOMAINS[field]:
            raise InvariantViolation(
                f"描述符欄位值不在該欄位值域內：{field}={value!r}，"
                f"允許值域={sorted(DESCRIPTOR_VALUE_DOMAINS[field])}"
            )
        result[field] = value
    return result


def descriptor_for(
    credential_mode: str, ciphertext_only: bool
) -> frozenset[str]:
    fields = (
        BASE_DESCRIPTOR_FIELDS
        | credential_field(credential_mode)
        | payload_field(ciphertext_only)
    )
    return validate_descriptor_fields(fields)


def descriptor_values_for(
    credential_mode: str, ciphertext_only: bool
) -> dict[str, str]:
    credential_field(credential_mode)
    payload_field(ciphertext_only)
    values: dict[str, str] = {
        "namespace_config": "ns:oikos",
        "env_bundle": "bundle:v1",
        "version_refs": "refs:v1",
        "capability_set": "caps:v1",
    }
    if credential_mode == "in_bundle_encrypted":
        values["credential_ciphertext_ref"] = "ref:cipher-1"
    else:
        values["credential_pending_reauth"] = "pending-reauth"
    if ciphertext_only:
        values["payload_ciphertext"] = "cipher:payload-1"
    else:
        values["payload_plaintext_copy"] = "payload-plaintext-copy"
    return validate_descriptor(values)


class MigrationMachine:

    def __init__(
        self,
        crypto_config: CryptoConfig | None = None,
        *,
        cipher: SymmetricCipher | None = None,
    ) -> None:
        self.crypto_config = crypto_config or CryptoConfig()
        self._cipher = cipher or make_symmetric_cipher(self.crypto_config)

        self.phase: str = "Idle"
        self.verified: bool = False
        self.class_b_failed: bool = False
        self.descriptor_fields: set[str] = set()
        self.sealed_descriptor_fields: set[str] = set()
        self.descriptor_values: dict[str, str] = {}
        self.sealed_descriptor_values: dict[str, str] = {}
        self.current_epoch: int = 0
        self.capabilities: set[Capability] = set()
        self.revoked_cap_ids: set[str] = set()
        self.credential_mode: str = "none"
        self.credential_resolved: bool = False
        self.undecided_credentials_with_bundle: bool | None = None
        self.undecided_ciphertext_only: bool | None = None
        self.expected_version_refs: frozenset[str] | None = None
        self.actual_version_refs: frozenset[str] | None = None
        self.expected_drv_path: str | None = None
        self.actual_drv_path: str | None = None

        self._source_payload: bytes | None = None
        self._payload_stored: bytes | None = None
        self._payload_is_ciphertext: bool = False
        self._credential_ciphertext: bytes | None = None
        self.restored_payload: bytes | None = None
        self.credential_usable: bytes | None = None


    def check_invariants(self) -> None:
        assert self.phase != "Resumed" or (
            self.verified and not self.class_b_failed
        ), "invariant-1 resumeOnlyAfterVerify：Resumed 必須 verified 且非 Class B 失敗"
        assert not (self.descriptor_fields & PLAINTEXT_CREDENTIAL_FIELDS), (
            "invariant-2 noPlaintextCredentialInDescriptor：descriptor_fields 含明文憑證欄位"
        )
        assert not (
            self.sealed_descriptor_fields & PLAINTEXT_CREDENTIAL_FIELDS
        ), "invariant-2 noPlaintextCredentialInDescriptor：sealed_descriptor_fields 含明文憑證欄位"
        validate_descriptor(self.descriptor_values)
        validate_descriptor(self.sealed_descriptor_values)
        assert set(self.descriptor_values) == self.descriptor_fields, (
            "invariant-2 noPlaintextCredentialInDescriptor：descriptor_values 鍵集合與 descriptor_fields 不一致"
        )
        assert set(self.sealed_descriptor_values) == self.sealed_descriptor_fields, (
            "invariant-2 noPlaintextCredentialInDescriptor：sealed_descriptor_values 鍵集合與 sealed_descriptor_fields 不一致"
        )
        assert all(
            c.epoch == self.current_epoch for c in self.capabilities
        ), "invariant-3 activeCapabilitiesCurrentEpochOnly：active 集混入舊 epoch capability"
        assert not self.class_b_failed or (
            self.phase == "Failed" and not self.verified
        ), "invariant-4 classBFailureIsExplicitFailure：class_b_failed 必須鎖存 Failed 且 verified 為假"
        assert self.phase != "Failed" or self.class_b_failed, (
            "invariant-5 failedPhaseOnlyFromClassB：Failed 必須伴隨 class_b_failed"
        )
        if self.phase in _PHASES_AFTER_SEAL:
            assert self.descriptor_fields == self.sealed_descriptor_fields, (
                "invariant-6 descriptorStableAfterSeal：Seal 後描述符被竄改"
            )
            assert self.descriptor_values == self.sealed_descriptor_values, (
                "invariant-6 descriptorStableAfterSeal：Seal 後描述符內容被竄改"
            )
        assert self.phase != "Resumed" or self.credential_resolved, (
            "invariant-7 resumeRequiresUsableCredential：Resumed 必須 credential_resolved"
        )
        assert not self.verified or (
            self.expected_version_refs is not None
            and self.expected_version_refs == self.actual_version_refs
            and self.expected_drv_path is not None
            and self.expected_drv_path == self.actual_drv_path
        ), "invariant-8 verifiedOnlyFromEquality：verified 為真時兩側 refs/drvPath 必須相等"
        assert all(
            c.id not in self.revoked_cap_ids for c in self.capabilities
        ), "invariant-9 revokedCapIdsNeverActive：撤銷清單中的 capId 回到 active 集"


    def _require_phase(self, action: str, *phases: str) -> None:
        if self.phase not in phases:
            raise InvalidTransitionError(
                f"{action} 需要 phase 屬於 {phases}，目前是 {self.phase!r}"
            )

    @staticmethod
    def _require_bool(name: str, value: object) -> bool:
        if type(value) is not bool:
            raise TypeError(f"{name} 必須顯式傳入 bool，不接受其他真值型別")
        return value

    @staticmethod
    def _as_bytes(name: str, value: bytes | bytearray) -> bytes:
        if not isinstance(value, (bytes, bytearray)):
            raise TypeError(f"{name} 必須是 bytes")
        return bytes(value)

    @staticmethod
    def _as_ref_set(name: str, value: Iterable[str]) -> frozenset[str]:
        if isinstance(value, (str, bytes, bytearray)):
            raise TypeError(f"{name} 必須是 refs 的集合，不接受單一字串")
        try:
            refs = frozenset(value)
        except TypeError:
            raise TypeError(f"{name} 必須是可迭代的 refs 集合") from None
        for ref in refs:
            if not isinstance(ref, str):
                raise TypeError(f"{name} 的每個 ref 必須是字串：{ref!r}")
        return refs

    @staticmethod
    def _as_path(name: str, value: str) -> str:
        if not isinstance(value, str):
            raise TypeError(f"{name} 必須是字串路徑")
        return value


    def collect(
        self,
        credentials_with_bundle: bool,
        *,
        payload: bytes = b"payload",
        credentials: bytes | None = b"placeholder-credential",
    ) -> None:
        self.check_invariants()
        self._require_phase("collect", "Idle")
        self._require_bool("credentials_with_bundle", credentials_with_bundle)
        payload_bytes = self._as_bytes("payload", payload)
        if credentials_with_bundle:
            if credentials is None:
                raise ValueError("credentials_with_bundle=True 需要提供憑證來源")
            cred_bytes = self._as_bytes("credentials", credentials)
        else:
            cred_bytes = None

        self.undecided_credentials_with_bundle = credentials_with_bundle
        self.credential_mode = (
            "in_bundle_encrypted" if credentials_with_bundle else "pending_reauth"
        )
        self.credential_resolved = False
        self._source_payload = payload_bytes
        self._credential_ciphertext = (
            self._cipher.encrypt(cred_bytes) if cred_bytes is not None else None
        )
        self.phase = "Collected"
        self.check_invariants()

    def seal(self, ciphertext_only: bool) -> frozenset[str]:
        self.check_invariants()
        self._require_phase("seal", "Collected")
        self._require_bool("ciphertext_only", ciphertext_only)

        descriptor = descriptor_for(self.credential_mode, ciphertext_only)
        values = descriptor_values_for(self.credential_mode, ciphertext_only)
        validate_descriptor(values)
        if set(values) != set(descriptor):
            raise InvariantViolation("描述符欄位名集合與內容鍵集合不一致")
        if self._source_payload is None:
            raise InvariantViolation("seal 前 collect 未留下載荷來源")
        if ciphertext_only:
            self._payload_stored = self._cipher.encrypt(self._source_payload)
            self._payload_is_ciphertext = True
            self._source_payload = None
        else:
            self._payload_stored = self._source_payload
            self._payload_is_ciphertext = False

        self.undecided_ciphertext_only = ciphertext_only
        self.descriptor_fields = set(descriptor)
        self.sealed_descriptor_fields = set(descriptor)
        self.descriptor_values = dict(values)
        self.sealed_descriptor_values = dict(values)
        self.phase = "Sealed"
        self.check_invariants()
        return descriptor

    def transport(self) -> None:
        self.check_invariants()
        self._require_phase("transport", "Sealed")
        self.phase = "Transported"
        self.check_invariants()

    def restore(self) -> None:
        self.check_invariants()
        self._require_phase("restore", "Transported")
        if self._payload_stored is None:
            raise InvariantViolation("restore 前沒有已封存的載荷")
        if self._payload_is_ciphertext:
            self.restored_payload = self._cipher.decrypt(self._payload_stored)
        else:
            self.restored_payload = bytes(self._payload_stored)
        if self.credential_mode == "in_bundle_encrypted":
            if self._credential_ciphertext is None:
                raise InvariantViolation("隨包模式缺少憑證密文")
            self.credential_usable = self._cipher.decrypt(
                self._credential_ciphertext
            )
            self.credential_resolved = True
        else:
            self.credential_resolved = False
        self.phase = "Restored"
        self.check_invariants()

    def verify(
        self,
        expected_version_refs: Iterable[str],
        actual_version_refs: Iterable[str],
        expected_drv_path: str,
        actual_drv_path: str,
    ) -> str:
        self.check_invariants()
        self._require_phase("verify", "Restored")
        expected_refs = self._as_ref_set("expected_version_refs", expected_version_refs)
        actual_refs = self._as_ref_set("actual_version_refs", actual_version_refs)
        expected_drv = self._as_path("expected_drv_path", expected_drv_path)
        actual_drv = self._as_path("actual_drv_path", actual_drv_path)

        computed_pass = expected_refs == actual_refs and expected_drv == actual_drv
        self.expected_version_refs = expected_refs
        self.actual_version_refs = actual_refs
        self.expected_drv_path = expected_drv
        self.actual_drv_path = actual_drv
        self.verified = computed_pass
        self.class_b_failed = not computed_pass
        self.phase = "Verified" if computed_pass else "Failed"
        self.check_invariants()
        return self.phase

    def reauthenticate(self, credentials: bytes | None = None) -> None:
        self.check_invariants()
        self._require_phase("reauthenticate", "Restored", "Verified")
        if self.credential_mode != "pending_reauth" or self.credential_resolved:
            raise InvalidTransitionError(
                "reauthenticate 只適用於 pending 且尚未 resolved 的憑證"
            )
        if credentials is not None:
            self.credential_usable = self._as_bytes("credentials", credentials)
        self.credential_resolved = True
        self.check_invariants()

    def resume(self) -> None:
        self.check_invariants()
        if self.phase != "Verified":
            raise InvalidTransitionError(
                f"resume 需要 phase='Verified'，目前是 {self.phase!r}（verify 未過不得 resume）"
            )
        if not self.verified or self.class_b_failed:
            raise InvalidTransitionError(
                "resume 被拒：verify 未過或 Class B 已失敗"
            )
        if not self.credential_resolved:
            raise InvalidTransitionError(
                "resume 被拒：憑證尚未可用（隨包密文未解或 pending 未重認證）"
            )
        self.phase = "Resumed"
        self.check_invariants()


    def mint_capability(self, cap_id: str) -> Capability:
        self.check_invariants()
        if self.phase != "Collected":
            raise InvalidTransitionError(
                "mint_capability 只許在 collect 後、seal 前（phase='Collected'），"
                f"目前是 {self.phase!r}"
            )
        if not isinstance(cap_id, str) or not cap_id:
            raise ValueError("cap_id 必須是非空字串")
        if cap_id in self.revoked_cap_ids:
            raise InvalidTransitionError(
                f"cap_id 已被撤銷（RotateEpoch 撤銷清單），永不重用：{cap_id!r}"
            )
        if len(self.capabilities) >= MAX_CAPABILITIES:
            raise InvalidTransitionError("capability 數量已達模型上限 3")
        if any(c.id == cap_id for c in self.capabilities):
            raise InvalidTransitionError(f"capability id 重複：{cap_id!r}")
        cap = Capability(id=cap_id, epoch=self.current_epoch)
        self.capabilities.add(cap)
        self.check_invariants()
        return cap

    def rotate_epoch(self) -> int:
        self.check_invariants()
        if self.phase == "Failed":
            raise InvalidTransitionError("Failed 相位不得輪替 epoch")
        if self.current_epoch >= MAX_EPOCH:
            raise InvalidTransitionError("epoch 已達模型上限 2（migration.qnt）")
        self.revoked_cap_ids.update(c.id for c in self.capabilities)
        self.current_epoch += 1
        self.capabilities = set()
        self.check_invariants()
        return self.current_epoch

    def validate_capability(self, cap: Capability) -> bool:
        self.check_invariants()
        return cap in self.capabilities and cap.epoch == self.current_epoch

    def require_capability(self, cap: Capability) -> Capability:
        self.check_invariants()
        if cap not in self.capabilities or cap.epoch != self.current_epoch:
            raise InvariantViolation(
                f"capability 已失效或未簽發：{cap!r}（current_epoch={self.current_epoch}）"
            )
        return cap
