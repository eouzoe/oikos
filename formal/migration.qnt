module migration {
  type Capability = { id: str, epoch: int }

  pure val BaseDescriptorFields: Set[str] =
    Set("namespace_config", "env_bundle", "version_refs", "capability_set")

  pure val PlaintextCredentialFields: Set[str] =
    Set("plaintext_credential", "password_plaintext", "token_plaintext")

  pure val PlaintextCredentialValues: Set[str] =
    Set("plaintext-credential-value", "token-plaintext-value", "password-plaintext-value")

  pure val AllowedDescriptorFields: Set[str] =
    BaseDescriptorFields.union(Set(
      "credential_ciphertext_ref", "credential_pending_reauth",
      "payload_ciphertext", "payload_plaintext_copy"))

  pure def descriptorValueInDomain(fieldName: str, value: str): bool =
    if (fieldName == "namespace_config") value == "ns:oikos"
    else if (fieldName == "env_bundle") value == "bundle:v1"
    else if (fieldName == "version_refs") value == "refs:v1"
    else if (fieldName == "capability_set") value == "caps:v1"
    else if (fieldName == "credential_ciphertext_ref")
      value == "ref:cipher-1" or value == "ref:cipher-2"
    else if (fieldName == "credential_pending_reauth") value == "pending-reauth"
    else if (fieldName == "payload_ciphertext")
      value == "cipher:payload-1" or value == "cipher:payload-2"
    else if (fieldName == "payload_plaintext_copy") value == "payload-plaintext-copy"
    else false

  pure def descriptorValueOk(fieldName: str, value: str): bool =
    AllowedDescriptorFields.contains(fieldName)
    and not(PlaintextCredentialFields.contains(fieldName))
    and not(PlaintextCredentialValues.contains(value))
    and descriptorValueInDomain(fieldName, value)

  pure def descriptorContentOk(values: str -> str): bool =
    values.keys().forall(f => descriptorValueOk(f, values.get(f)))

  pure def classBPasses(
    expectedRefs: Set[str], actualRefs: Set[str],
    expectedDrvPath: str, actualDrvPath: str
  ): bool =
    expectedRefs == actualRefs and expectedDrvPath == actualDrvPath

  pure val CapabilityIds: Set[str] = Set("cap-a", "cap-b", "cap-c")

  pure def credentialField(credentialMode: str): Set[str] =
    if (credentialMode == "in_bundle_encrypted") Set("credential_ciphertext_ref")
    else Set("credential_pending_reauth")

  pure def payloadField(ciphertextOnly: bool): Set[str] =
    if (ciphertextOnly) Set("payload_ciphertext")
    else Set("payload_plaintext_copy")

  pure def descriptorFor(credentialMode: str, ciphertextOnly: bool): Set[str] =
    BaseDescriptorFields
      .union(credentialField(credentialMode))
      .union(payloadField(ciphertextOnly))

  pure def descriptorValuesFor(credentialMode: str, ciphertextOnly: bool): str -> str =
    if (credentialMode == "in_bundle_encrypted" and ciphertextOnly)
      Map()
        .put("namespace_config", "ns:oikos")
        .put("env_bundle", "bundle:v1")
        .put("version_refs", "refs:v1")
        .put("capability_set", "caps:v1")
        .put("credential_ciphertext_ref", "ref:cipher-1")
        .put("payload_ciphertext", "cipher:payload-1")
    else if (credentialMode == "in_bundle_encrypted" and not(ciphertextOnly))
      Map()
        .put("namespace_config", "ns:oikos")
        .put("env_bundle", "bundle:v1")
        .put("version_refs", "refs:v1")
        .put("capability_set", "caps:v1")
        .put("credential_ciphertext_ref", "ref:cipher-1")
        .put("payload_plaintext_copy", "payload-plaintext-copy")
    else if (credentialMode == "pending_reauth" and ciphertextOnly)
      Map()
        .put("namespace_config", "ns:oikos")
        .put("env_bundle", "bundle:v1")
        .put("version_refs", "refs:v1")
        .put("capability_set", "caps:v1")
        .put("credential_pending_reauth", "pending-reauth")
        .put("payload_ciphertext", "cipher:payload-1")
    else
      Map()
        .put("namespace_config", "ns:oikos")
        .put("env_bundle", "bundle:v1")
        .put("version_refs", "refs:v1")
        .put("capability_set", "caps:v1")
        .put("credential_pending_reauth", "pending-reauth")
        .put("payload_plaintext_copy", "payload-plaintext-copy")

  var phase: str
  var verified: bool
  var classBFailed: bool
  var descriptorFields: Set[str]
  var sealedDescriptorFields: Set[str]
  var descriptorValues: str -> str
  var sealedDescriptorValues: str -> str
  var currentEpoch: int
  var capabilities: Set[Capability]
  var revokedCapIds: Set[str]
  var credentialMode: str
  var credentialResolved: bool
  var undecidedCredentialsWithBundle: bool
  var undecidedCiphertextOnly: bool
  var storedExpectedRefs: Set[str]
  var storedActualRefs: Set[str]
  var storedExpectedDrvPath: str
  var storedActualDrvPath: str

  val resumeOnlyAfterVerify =
    (phase == "Resumed") implies (verified and not(classBFailed))

  val noPlaintextCredentialInDescriptor =
    descriptorContentOk(descriptorValues)
    and descriptorContentOk(sealedDescriptorValues)
    and descriptorFields == descriptorValues.keys()
    and sealedDescriptorFields == sealedDescriptorValues.keys()

  val activeCapabilitiesCurrentEpochOnly =
    capabilities.forall(c => c.epoch == currentEpoch)

  val classBFailureIsExplicitFailure =
    classBFailed implies (phase == "Failed" and not(verified))

  val failedPhaseOnlyFromClassB =
    (phase == "Failed") implies classBFailed

  val descriptorStableAfterSeal =
    (phase == "Transported" or phase == "Restored" or phase == "Verified"
      or phase == "Resumed" or phase == "Failed")
    implies descriptorFields == sealedDescriptorFields
      and descriptorValues == sealedDescriptorValues

  val resumeRequiresUsableCredential =
    (phase == "Resumed") implies credentialResolved

  val verifiedOnlyFromEquality =
    verified implies (storedExpectedRefs == storedActualRefs
      and storedExpectedDrvPath == storedActualDrvPath)

  val revokedCapIdsNeverActive =
    capabilities.forall(c => not(revokedCapIds.contains(c.id)))

  val resumedReachable = phase == "Resumed"

  val failedReachable = phase == "Failed"

  action init = all {
    phase' = "Idle",
    verified' = false,
    classBFailed' = false,
    descriptorFields' = Set(),
    sealedDescriptorFields' = Set(),
    descriptorValues' = Map(),
    sealedDescriptorValues' = Map(),
    currentEpoch' = 0,
    capabilities' = Set(),
    revokedCapIds' = Set(),
    credentialMode' = "none",
    credentialResolved' = false,
    undecidedCredentialsWithBundle' = false,
    undecidedCiphertextOnly' = false,
    storedExpectedRefs' = Set(),
    storedActualRefs' = Set(),
    storedExpectedDrvPath' = "",
    storedActualDrvPath' = "",
  }

  action Collect(credentialsWithBundle: bool): bool = all {
    phase == "Idle",
    phase' = "Collected",
    verified' = verified,
    classBFailed' = classBFailed,
    descriptorFields' = descriptorFields,
    sealedDescriptorFields' = sealedDescriptorFields,
    descriptorValues' = descriptorValues,
    sealedDescriptorValues' = sealedDescriptorValues,
    currentEpoch' = currentEpoch,
    capabilities' = capabilities,
    revokedCapIds' = revokedCapIds,
    credentialMode' = if (credentialsWithBundle) "in_bundle_encrypted" else "pending_reauth",
    credentialResolved' = false,
    undecidedCredentialsWithBundle' = credentialsWithBundle,
    undecidedCiphertextOnly' = undecidedCiphertextOnly,
    storedExpectedRefs' = storedExpectedRefs,
    storedActualRefs' = storedActualRefs,
    storedExpectedDrvPath' = storedExpectedDrvPath,
    storedActualDrvPath' = storedActualDrvPath,
  }

  action Seal(ciphertextOnly: bool): bool = all {
    phase == "Collected",
    descriptorContentOk(descriptorValuesFor(credentialMode, ciphertextOnly)),
    phase' = "Sealed",
    verified' = verified,
    classBFailed' = classBFailed,
    descriptorFields' = descriptorFor(credentialMode, ciphertextOnly),
    sealedDescriptorFields' = descriptorFor(credentialMode, ciphertextOnly),
    descriptorValues' = descriptorValuesFor(credentialMode, ciphertextOnly),
    sealedDescriptorValues' = descriptorValuesFor(credentialMode, ciphertextOnly),
    currentEpoch' = currentEpoch,
    capabilities' = capabilities,
    revokedCapIds' = revokedCapIds,
    credentialMode' = credentialMode,
    credentialResolved' = credentialResolved,
    undecidedCredentialsWithBundle' = undecidedCredentialsWithBundle,
    undecidedCiphertextOnly' = ciphertextOnly,
    storedExpectedRefs' = storedExpectedRefs,
    storedActualRefs' = storedActualRefs,
    storedExpectedDrvPath' = storedExpectedDrvPath,
    storedActualDrvPath' = storedActualDrvPath,
  }

  action Transport: bool = all {
    phase == "Sealed",
    phase' = "Transported",
    verified' = verified,
    classBFailed' = classBFailed,
    descriptorFields' = descriptorFields,
    sealedDescriptorFields' = sealedDescriptorFields,
    descriptorValues' = descriptorValues,
    sealedDescriptorValues' = sealedDescriptorValues,
    currentEpoch' = currentEpoch,
    capabilities' = capabilities,
    revokedCapIds' = revokedCapIds,
    credentialMode' = credentialMode,
    credentialResolved' = credentialResolved,
    undecidedCredentialsWithBundle' = undecidedCredentialsWithBundle,
    undecidedCiphertextOnly' = undecidedCiphertextOnly,
    storedExpectedRefs' = storedExpectedRefs,
    storedActualRefs' = storedActualRefs,
    storedExpectedDrvPath' = storedExpectedDrvPath,
    storedActualDrvPath' = storedActualDrvPath,
  }

  action Restore: bool = all {
    phase == "Transported",
    phase' = "Restored",
    verified' = verified,
    classBFailed' = classBFailed,
    descriptorFields' = descriptorFields,
    sealedDescriptorFields' = sealedDescriptorFields,
    descriptorValues' = descriptorValues,
    sealedDescriptorValues' = sealedDescriptorValues,
    currentEpoch' = currentEpoch,
    capabilities' = capabilities,
    revokedCapIds' = revokedCapIds,
    credentialMode' = credentialMode,
    credentialResolved' = credentialMode == "in_bundle_encrypted",
    undecidedCredentialsWithBundle' = undecidedCredentialsWithBundle,
    undecidedCiphertextOnly' = undecidedCiphertextOnly,
    storedExpectedRefs' = storedExpectedRefs,
    storedActualRefs' = storedActualRefs,
    storedExpectedDrvPath' = storedExpectedDrvPath,
    storedActualDrvPath' = storedActualDrvPath,
  }

  action Verify(
    expectedRefs: Set[str], actualRefs: Set[str],
    expectedDrvPath: str, actualDrvPath: str
  ): bool = all {
    phase == "Restored",
    phase' = if (classBPasses(expectedRefs, actualRefs, expectedDrvPath, actualDrvPath))
      "Verified" else "Failed",
    verified' = classBPasses(expectedRefs, actualRefs, expectedDrvPath, actualDrvPath),
    classBFailed' = not(classBPasses(expectedRefs, actualRefs, expectedDrvPath, actualDrvPath)),
    descriptorFields' = descriptorFields,
    sealedDescriptorFields' = sealedDescriptorFields,
    descriptorValues' = descriptorValues,
    sealedDescriptorValues' = sealedDescriptorValues,
    currentEpoch' = currentEpoch,
    capabilities' = capabilities,
    revokedCapIds' = revokedCapIds,
    credentialMode' = credentialMode,
    credentialResolved' = credentialResolved,
    undecidedCredentialsWithBundle' = undecidedCredentialsWithBundle,
    undecidedCiphertextOnly' = undecidedCiphertextOnly,
    storedExpectedRefs' = expectedRefs,
    storedActualRefs' = actualRefs,
    storedExpectedDrvPath' = expectedDrvPath,
    storedActualDrvPath' = actualDrvPath,
  }

  action Reauthenticate: bool = all {
    phase == "Restored" or phase == "Verified",
    credentialMode == "pending_reauth",
    not(credentialResolved),
    phase' = phase,
    verified' = verified,
    classBFailed' = classBFailed,
    descriptorFields' = descriptorFields,
    sealedDescriptorFields' = sealedDescriptorFields,
    descriptorValues' = descriptorValues,
    sealedDescriptorValues' = sealedDescriptorValues,
    currentEpoch' = currentEpoch,
    capabilities' = capabilities,
    revokedCapIds' = revokedCapIds,
    credentialMode' = credentialMode,
    credentialResolved' = true,
    undecidedCredentialsWithBundle' = undecidedCredentialsWithBundle,
    undecidedCiphertextOnly' = undecidedCiphertextOnly,
    storedExpectedRefs' = storedExpectedRefs,
    storedActualRefs' = storedActualRefs,
    storedExpectedDrvPath' = storedExpectedDrvPath,
    storedActualDrvPath' = storedActualDrvPath,
  }

  action Resume: bool = all {
    phase == "Verified",
    verified,
    credentialResolved,
    not(classBFailed),
    phase' = "Resumed",
    verified' = verified,
    classBFailed' = classBFailed,
    descriptorFields' = descriptorFields,
    sealedDescriptorFields' = sealedDescriptorFields,
    descriptorValues' = descriptorValues,
    sealedDescriptorValues' = sealedDescriptorValues,
    currentEpoch' = currentEpoch,
    capabilities' = capabilities,
    revokedCapIds' = revokedCapIds,
    credentialMode' = credentialMode,
    credentialResolved' = credentialResolved,
    undecidedCredentialsWithBundle' = undecidedCredentialsWithBundle,
    undecidedCiphertextOnly' = undecidedCiphertextOnly,
    storedExpectedRefs' = storedExpectedRefs,
    storedActualRefs' = storedActualRefs,
    storedExpectedDrvPath' = storedExpectedDrvPath,
    storedActualDrvPath' = storedActualDrvPath,
  }

  action MintCapability(capId: str): bool = all {
    phase == "Collected",
    capabilities.size() < 3,
    not(capabilities.exists(c => c.id == capId)),
    not(revokedCapIds.contains(capId)),
    phase' = phase,
    verified' = verified,
    classBFailed' = classBFailed,
    descriptorFields' = descriptorFields,
    sealedDescriptorFields' = sealedDescriptorFields,
    descriptorValues' = descriptorValues,
    sealedDescriptorValues' = sealedDescriptorValues,
    currentEpoch' = currentEpoch,
    capabilities' = capabilities.union(Set({ id: capId, epoch: currentEpoch })),
    revokedCapIds' = revokedCapIds,
    credentialMode' = credentialMode,
    credentialResolved' = credentialResolved,
    undecidedCredentialsWithBundle' = undecidedCredentialsWithBundle,
    undecidedCiphertextOnly' = undecidedCiphertextOnly,
    storedExpectedRefs' = storedExpectedRefs,
    storedActualRefs' = storedActualRefs,
    storedExpectedDrvPath' = storedExpectedDrvPath,
    storedActualDrvPath' = storedActualDrvPath,
  }

  action RotateEpoch: bool = all {
    phase != "Failed",
    currentEpoch < 2,
    phase' = phase,
    verified' = verified,
    classBFailed' = classBFailed,
    descriptorFields' = descriptorFields,
    sealedDescriptorFields' = sealedDescriptorFields,
    descriptorValues' = descriptorValues,
    sealedDescriptorValues' = sealedDescriptorValues,
    currentEpoch' = currentEpoch + 1,
    capabilities' = Set(),
    revokedCapIds' = revokedCapIds.union(capabilities.map(c => c.id)),
    credentialMode' = credentialMode,
    credentialResolved' = credentialResolved,
    undecidedCredentialsWithBundle' = undecidedCredentialsWithBundle,
    undecidedCiphertextOnly' = undecidedCiphertextOnly,
    storedExpectedRefs' = storedExpectedRefs,
    storedActualRefs' = storedActualRefs,
    storedExpectedDrvPath' = storedExpectedDrvPath,
    storedActualDrvPath' = storedActualDrvPath,
  }

  action CollectStep = {
    nondet withBundle = oneOf(Set(true, false))
    Collect(withBundle)
  }

  action SealStep = {
    nondet ciphertextOnly = oneOf(Set(true, false))
    Seal(ciphertextOnly)
  }

  action VerifyStep = {
    nondet expectedRefs = oneOf(Set(Set("ref-a"), Set("ref-b")))
    nondet actualRefs = oneOf(Set(Set("ref-a"), Set("ref-b")))
    nondet expectedDrvPath = oneOf(Set("/drv/a", "/drv/b"))
    nondet actualDrvPath = oneOf(Set("/drv/a", "/drv/b"))
    Verify(expectedRefs, actualRefs, expectedDrvPath, actualDrvPath)
  }

  action MintStep = {
    nondet capId = oneOf(CapabilityIds)
    MintCapability(capId)
  }

  action StutterStep = all {
    phase == "Failed" or phase == "Resumed",
    phase' = phase,
    verified' = verified,
    classBFailed' = classBFailed,
    descriptorFields' = descriptorFields,
    sealedDescriptorFields' = sealedDescriptorFields,
    descriptorValues' = descriptorValues,
    sealedDescriptorValues' = sealedDescriptorValues,
    currentEpoch' = currentEpoch,
    capabilities' = capabilities,
    revokedCapIds' = revokedCapIds,
    credentialMode' = credentialMode,
    credentialResolved' = credentialResolved,
    undecidedCredentialsWithBundle' = undecidedCredentialsWithBundle,
    undecidedCiphertextOnly' = undecidedCiphertextOnly,
    storedExpectedRefs' = storedExpectedRefs,
    storedActualRefs' = storedActualRefs,
    storedExpectedDrvPath' = storedExpectedDrvPath,
    storedActualDrvPath' = storedActualDrvPath,
  }

  action step = any {
    CollectStep,
    SealStep,
    Transport,
    Restore,
    VerifyStep,
    Reauthenticate,
    Resume,
    MintStep,
    RotateEpoch,
    StutterStep,
  }


  run happyPathCiphertextWithEncryptedCredentialTest =
    init
      .then(Collect(true))
      .then(Seal(true))
      .then(Transport)
      .then(Restore)
      .then(Verify(Set("ref-a"), Set("ref-a"), "/drv/a", "/drv/a"))
      .then(Resume)
      .expect(phase == "Resumed" and verified
        and descriptorFields.contains("payload_ciphertext")
        and descriptorFields.contains("credential_ciphertext_ref")
        and descriptorContentOk(descriptorValues))

  run happyPathPlaintextCopyPendingReauthTest =
    init
      .then(Collect(false))
      .then(Seal(false))
      .then(Transport)
      .then(Restore)
      .then(Verify(Set("ref-a"), Set("ref-a"), "/drv/a", "/drv/a"))
      .then(Reauthenticate)
      .then(Resume)
      .expect(phase == "Resumed" and verified
        and descriptorFields.contains("payload_plaintext_copy")
        and descriptorFields.contains("credential_pending_reauth")
        and descriptorContentOk(descriptorValues))

  run resumeBeforeVerifyIsRejectedTest =
    init
      .then(Collect(true))
      .then(Seal(true))
      .then(Transport)
      .then(Restore)
      .then(Resume.fail())

  run classBFailsExplicitlyTest =
    init
      .then(Collect(true))
      .then(Seal(true))
      .then(Transport)
      .then(Restore)
      .then(Verify(Set("ref-a"), Set("ref-b"), "/drv/a", "/drv/a"))
      .expect(phase == "Failed" and classBFailed and not(verified))

  run verifyMismatchBlocksResumeTest =
    init
      .then(Collect(true))
      .then(Seal(true))
      .then(Transport)
      .then(Restore)
      .then(Verify(Set("ref-a"), Set("ref-a"), "/drv/a", "/drv/b"))
      .expect(phase == "Failed" and not(verified))
      .then(Resume.fail())

  run epochRotationDropsOldCapabilitiesTest =
    init
      .then(Collect(true))
      .then(MintCapability("cap-a"))
      .then(RotateEpoch)
      .expect(currentEpoch == 1 and capabilities.size() == 0
        and revokedCapIds.contains("cap-a"))

  run revokedCapIdCannotBeReusedTest =
    init
      .then(Collect(true))
      .then(MintCapability("cap-a"))
      .then(RotateEpoch)
      .then(MintCapability("cap-a").fail())

  run mintAfterSealIsRejectedTest =
    init
      .then(Collect(true))
      .then(Seal(true))
      .then(MintCapability("cap-a").fail())

  run plaintextCredentialShapeIsRejectedTest =
    init
      .expect(not(descriptorValueOk("token_plaintext", "ref:cipher-1"))
        and not(descriptorValueOk("credential_ciphertext_ref", "plaintext-credential-value"))
        and not(descriptorContentOk(Map("credential_ciphertext_ref" -> "plaintext-credential-value")))
        and descriptorValueOk("credential_ciphertext_ref", "ref:cipher-1"))

  pure val undecidedAxes = Set(
    { id: "UNDECIDED-1", subject: "credentialsWithBundle_priority", values: Set("Collect.credentialsWithBundle", "undecidedCredentialsWithBundle", "credentialMode", "in_bundle_encrypted", "credential_ciphertext_ref", "pending_reauth", "credential_pending_reauth") },
    { id: "UNDECIDED-2", subject: "ciphertextOnly_priority", values: Set("Seal.ciphertextOnly", "undecidedCiphertextOnly", "payload_ciphertext", "payload_plaintext_copy") },
    { id: "UNDECIDED-3", subject: "ciphertext_algorithm_key_model", values: Set("payload_ciphertext", "credential_ciphertext_ref", "algorithm", "params", "key_generation", "key_split", "key_revocation") },
    { id: "UNDECIDED-4", subject: "axes_combination_compatibility", values: Set("credentialsWithBundle", "ciphertextOnly", "operator_selected_combination") }
  )

  type CdcScanStateSmall = { done: List[List[int]], cur: List[int] }

  pure val CdcSmallMin: int = 2

  pure val CdcSmallAvg: int = 4

  pure val CdcSmallMax: int = 8

  pure val CdcSmallAlphabet: Set[int] = Set(0, 1, 2)

  pure def cdcSmallGearValue(b: int): int =
    (b * 37 + 11) % 64

  pure def cdcSmallGearStep(h: int, b: int): int =
    ((h * 2) + cdcSmallGearValue(b)) % 64

  pure def cdcSmallPow3(n: int): int =
    if (n == 0) 1
    else if (n == 1) 3
    else if (n == 2) 9
    else if (n == 3) 27
    else if (n == 4) 81
    else if (n == 5) 243
    else if (n == 6) 729
    else if (n == 7) 2187
    else 6561

  pure def cdcSmallGearHashFrom(h: int, xs: List[int]): int =
    xs.foldl(h, (acc, b) => cdcSmallGearStep(acc, b))

  pure def cdcSmallGearExpansion(xs: List[int]): int =
    xs.foldl(0, (acc, b) => 2 * acc + cdcSmallGearValue(b))

  pure def cdcSmallBoundary(cur: List[int]): bool =
    if (cur.length() >= CdcSmallMax) true
    else if (cur.length() >= CdcSmallMin)
      if (cur.length() < CdcSmallAvg) cdcSmallGearHashFrom(0, cur) % 8 == 0
      else cdcSmallGearHashFrom(0, cur) % 2 == 0
    else false

  pure def cdcSmallScanStep(st: CdcScanStateSmall, b: int): CdcScanStateSmall =
    val cur2 = st.cur.append(b)
    if (cdcSmallBoundary(cur2))
      { done: st.done.append(cur2), cur: [] }
    else
      { done: st.done, cur: cur2 }

  pure def cdcSmallScanConsume(st: CdcScanStateSmall, xs: List[int]): CdcScanStateSmall =
    xs.foldl(st, (s, b) => cdcSmallScanStep(s, b))

  pure val cdcSmallInitState: CdcScanStateSmall = { done: [], cur: [] }

  pure def cdcSmallStateAfter(xs: List[int]): CdcScanStateSmall =
    cdcSmallScanConsume(cdcSmallInitState, xs)

  pure def cdcSmallChunksFromState(st: CdcScanStateSmall, xs: List[int]): List[List[int]] =
    val finalState = cdcSmallScanConsume(st, xs)
    if (finalState.cur.length() == 0) finalState.done
    else finalState.done.concat([finalState.cur])

  pure def cdcSmallChunks(xs: List[int]): List[List[int]] =
    cdcSmallChunksFromState(cdcSmallInitState, xs)

  pure def cdcSmallFlatten(chunks: List[List[int]]): List[int] =
    chunks.foldl([], (acc, c) => acc.concat(c))

  pure def cdcSmallTake(xs: List[int], n: int): List[int] =
    xs.slice(0, if (n < xs.length()) n else xs.length())

  pure def cdcSmallDrop(xs: List[int], n: int): List[int] =
    if (n < xs.length()) xs.slice(n, xs.length()) else []

  pure def cdcSmallInsertAt(xs: List[int], k: int, b: int): List[int] =
    cdcSmallTake(xs, k).concat([b]).concat(cdcSmallDrop(xs, k))

  pure def cdcSmallAffectedStart(xs: List[int], k: int): int =
    cdcSmallFlatten(cdcSmallStateAfter(cdcSmallTake(xs, k)).done).length()

  pure def cdcSmallInsertCurLength(xs: List[int], k: int): int =
    cdcSmallStateAfter(cdcSmallTake(xs, k)).cur.length()

  type CdcPickStateSmall = { picked: List[List[int]], pos: int, stopped: bool }

  pure def cdcSmallChunksBefore(chunks: List[List[int]], limit: int, acc: int): List[List[int]] =
    val result = chunks.foldl({ picked: [], pos: acc, stopped: false },
      (s, c) => if (s.stopped) s
        else if (s.pos + c.length() <= limit)
          { picked: s.picked.append(c), pos: s.pos + c.length(), stopped: false }
        else { picked: s.picked, pos: s.pos, stopped: true })
    result.picked

  type CdcDropStateSmall = { rest: List[List[int]], pos: int, dropping: bool }

  pure def cdcSmallChunksAfter(chunks: List[List[int]], pos: int, acc: int): List[List[int]] =
    val result = chunks.foldl({ rest: [], pos: acc, dropping: true },
      (s, c) => if (s.dropping and s.pos + c.length() <= pos)
          { rest: s.rest, pos: s.pos + c.length(), dropping: true }
        else { rest: s.rest.append(c), pos: s.pos + c.length(), dropping: false })
    result.rest

  pure def cdcSmallPrefixOk(xs: List[int], k: int, b: int): bool =
    val cs = cdcSmallAffectedStart(xs, k)
    val beforeOrig = cdcSmallChunksBefore(cdcSmallChunks(xs), cs, 0)
    val beforeIns = cdcSmallChunksBefore(cdcSmallChunks(cdcSmallInsertAt(xs, k, b)), cs, 0)
    beforeOrig == beforeIns and cdcSmallFlatten(beforeOrig) == cdcSmallTake(xs, cs)

  pure def cdcSmallCommonCutAt(xs: List[int], k: int, b: int, p: int): bool =
    p < xs.length()
    and cdcSmallAffectedStart(xs, k) <= p
    and cdcSmallDrop(xs, p) == cdcSmallDrop(cdcSmallInsertAt(xs, k, b), p + 1)
    and cdcSmallStateAfter(cdcSmallTake(xs, p)).cur.length() == 0
    and cdcSmallStateAfter(cdcSmallTake(cdcSmallInsertAt(xs, k, b), p + 1)).cur.length() == 0

  pure def cdcSmallResyncOk(xs: List[int], k: int, b: int): bool =
    (0.to(xs.length())).forall(p =>
      cdcSmallCommonCutAt(xs, k, b, p) implies
        cdcSmallChunksAfter(cdcSmallChunks(xs), p, 0)
          == cdcSmallChunksAfter(cdcSmallChunks(cdcSmallInsertAt(xs, k, b)), p + 1, 0))

  pure def cdcSmallCommonCutExists(xs: List[int], k: int, b: int): bool =
    (0.to(xs.length())).exists(p => cdcSmallCommonCutAt(xs, k, b, p))

  pure def cdcSmallDigitAt(code: int, pos: int): int =
    (code / cdcSmallPow3(pos)) % 3

  pure def cdcSmallStringOfLen(code: int, len: int): List[int] =
    if (len == 0) []
    else if (len == 1) [cdcSmallDigitAt(code, 0)]
    else if (len == 2) [cdcSmallDigitAt(code, 0), cdcSmallDigitAt(code, 1)]
    else if (len == 3) [cdcSmallDigitAt(code, 0), cdcSmallDigitAt(code, 1), cdcSmallDigitAt(code, 2)]
    else if (len == 4) [cdcSmallDigitAt(code, 0), cdcSmallDigitAt(code, 1), cdcSmallDigitAt(code, 2), cdcSmallDigitAt(code, 3)]
    else if (len == 5) [cdcSmallDigitAt(code, 0), cdcSmallDigitAt(code, 1), cdcSmallDigitAt(code, 2), cdcSmallDigitAt(code, 3), cdcSmallDigitAt(code, 4)]
    else if (len == 6) [cdcSmallDigitAt(code, 0), cdcSmallDigitAt(code, 1), cdcSmallDigitAt(code, 2), cdcSmallDigitAt(code, 3), cdcSmallDigitAt(code, 4), cdcSmallDigitAt(code, 5)]
    else if (len == 7) [cdcSmallDigitAt(code, 0), cdcSmallDigitAt(code, 1), cdcSmallDigitAt(code, 2), cdcSmallDigitAt(code, 3), cdcSmallDigitAt(code, 4), cdcSmallDigitAt(code, 5), cdcSmallDigitAt(code, 6)]
    else [cdcSmallDigitAt(code, 0), cdcSmallDigitAt(code, 1), cdcSmallDigitAt(code, 2), cdcSmallDigitAt(code, 3), cdcSmallDigitAt(code, 4), cdcSmallDigitAt(code, 5), cdcSmallDigitAt(code, 6), cdcSmallDigitAt(code, 7)]

  pure def cdcSmallForAllStringsLe8(sel: int): bool =
    (0.to(8)).forall(len =>
      (0.to(6560)).forall(code =>
        (code < cdcSmallPow3(len)) implies cdcSmallCheckOnString(sel, cdcSmallStringOfLen(code, len))))

  pure def cdcSmallInsertPrefixForAllOk(xs: List[int]): bool =
    (0.to(xs.length())).forall(k =>
      CdcSmallAlphabet.forall(b => cdcSmallPrefixOk(xs, k, b)))

  pure def cdcSmallInsertResyncForAllOk(xs: List[int]): bool =
    (0.to(xs.length())).forall(k =>
      CdcSmallAlphabet.forall(b => cdcSmallResyncOk(xs, k, b)))

  pure def cdcSmallGearWindowOk(xs: List[int]): bool =
    (xs.length() >= 6) implies
      cdcSmallGearHashFrom(7, xs)
        == cdcSmallGearHashFrom(0, cdcSmallDrop(xs, xs.length() - 6))
      and cdcSmallGearHashFrom(0, xs)
        == cdcSmallGearHashFrom(0, cdcSmallDrop(xs, xs.length() - 6))

  pure def cdcSmallGearExpansionOk(xs: List[int]): bool =
    cdcSmallGearHashFrom(0, xs) == cdcSmallGearExpansion(xs) % 64

  pure def cdcSmallRoundtripOk(xs: List[int]): bool =
    cdcSmallFlatten(cdcSmallChunks(xs)) == xs

  pure def cdcSmallAllChunksLeMax(chunks: List[List[int]]): bool =
    chunks.foldl(true, (acc, c) => acc and c.length() <= CdcSmallMax)

  type CdcBoundsSmall = { ok: bool, prevSize: int, hasPrev: bool }

  pure def cdcSmallNonFinalChunksBounded(chunks: List[List[int]]): bool =
    val result = chunks.foldl({ ok: true, prevSize: 0, hasPrev: false },
      (s, c) => if (s.hasPrev)
        { ok: s.ok and CdcSmallMin <= s.prevSize and s.prevSize <= CdcSmallMax,
          prevSize: c.length(), hasPrev: true }
      else { ok: s.ok, prevSize: c.length(), hasPrev: true })
    result.ok

  pure def cdcSmallChunkLengthBoundsOk(xs: List[int]): bool =
    cdcSmallAllChunksLeMax(cdcSmallChunks(xs))
    and cdcSmallNonFinalChunksBounded(cdcSmallChunks(xs))

  pure def cdcSmallInsertInMinZone(xs: List[int], k: int): bool =
    cdcSmallInsertCurLength(xs, k) < CdcSmallMin

  pure def cdcSmallInsertInStrictZone(xs: List[int], k: int): bool =
    CdcSmallMin <= cdcSmallInsertCurLength(xs, k)
    and cdcSmallInsertCurLength(xs, k) < CdcSmallAvg

  pure def cdcSmallInsertInLooseZone(xs: List[int], k: int): bool =
    CdcSmallAvg <= cdcSmallInsertCurLength(xs, k)
    and cdcSmallInsertCurLength(xs, k) < CdcSmallMax

  pure def cdcSmallInsertBeforeForcedMaxByte(xs: List[int], k: int): bool =
    cdcSmallInsertCurLength(xs, k) + 1 == CdcSmallMax

  pure def cdcSmallBoundaryPrefixOk(xs: List[int], k: int, b: int): bool =
    cdcSmallAffectedStart(xs, k) == k
    and cdcSmallChunksBefore(cdcSmallChunks(xs), k, 0)
      == cdcSmallChunksBefore(cdcSmallChunks(cdcSmallInsertAt(xs, k, b)), k, 0)
    and cdcSmallFlatten(cdcSmallChunksBefore(cdcSmallChunks(xs), k, 0))
      == cdcSmallTake(xs, k)

  pure def cdcSmallInsertAtForcedMaxBoundary(xs: List[int], k: int): bool =
    val done = cdcSmallStateAfter(cdcSmallTake(xs, k)).done
    if (cdcSmallInsertCurLength(xs, k) == 0 and done.length() > 0)
      done.slice(done.length() - 1, done.length()).head().length() == CdcSmallMax
    else false

  pure def cdcSmallInsertInFinalTail(xs: List[int], k: int): bool =
    cdcSmallStateAfter(xs).done
      == cdcSmallStateAfter(cdcSmallTake(xs, cdcSmallAffectedStart(xs, k))).done
    and xs.length() - cdcSmallAffectedStart(xs, k) > 0

  pure def cdcSmallFinalTailOk(xs: List[int], k: int, b: int): bool =
    cdcSmallPrefixOk(xs, k, b)
    and cdcSmallChunksAfter(cdcSmallChunks(xs), cdcSmallAffectedStart(xs, k), 0).length() <= 1

  pure def cdcSmallInsertInMinZoneForAllOk(xs: List[int]): bool =
    (0.to(xs.length())).forall(k =>
      CdcSmallAlphabet.forall(b =>
        cdcSmallInsertInMinZone(xs, k) implies cdcSmallPrefixOk(xs, k, b)))

  pure def cdcSmallInsertInStrictZoneForAllOk(xs: List[int]): bool =
    (0.to(xs.length())).forall(k =>
      CdcSmallAlphabet.forall(b =>
        cdcSmallInsertInStrictZone(xs, k) implies cdcSmallPrefixOk(xs, k, b)))

  pure def cdcSmallInsertInLooseZoneForAllOk(xs: List[int]): bool =
    (0.to(xs.length())).forall(k =>
      CdcSmallAlphabet.forall(b =>
        cdcSmallInsertInLooseZone(xs, k) implies cdcSmallPrefixOk(xs, k, b)))

  pure def cdcSmallInsertBeforeForcedMaxByteForAllOk(xs: List[int]): bool =
    (0.to(xs.length())).forall(k =>
      CdcSmallAlphabet.forall(b =>
        cdcSmallInsertBeforeForcedMaxByte(xs, k) implies cdcSmallPrefixOk(xs, k, b)))

  pure def cdcSmallInsertAtExistingBoundaryForAllOk(xs: List[int]): bool =
    (0.to(xs.length())).forall(k =>
      CdcSmallAlphabet.forall(b =>
        (cdcSmallInsertCurLength(xs, k) == 0) implies cdcSmallBoundaryPrefixOk(xs, k, b)))

  pure def cdcSmallInsertAtForcedMaxBoundaryForAllOk(xs: List[int]): bool =
    (0.to(xs.length())).forall(k =>
      CdcSmallAlphabet.forall(b =>
        cdcSmallInsertAtForcedMaxBoundary(xs, k) implies cdcSmallBoundaryPrefixOk(xs, k, b)))

  pure def cdcSmallInsertInFinalTailForAllOk(xs: List[int]): bool =
    (0.to(xs.length())).forall(k =>
      CdcSmallAlphabet.forall(b =>
        cdcSmallInsertInFinalTail(xs, k) implies cdcSmallFinalTailOk(xs, k, b)))

  pure def cdcSmallInsertInOddFinalTailForAllOk(xs: List[int]): bool =
    (0.to(xs.length())).forall(k =>
      CdcSmallAlphabet.forall(b =>
        (cdcSmallInsertInFinalTail(xs, k)
          and (xs.length() - cdcSmallAffectedStart(xs, k)) % 2 == 1)
        implies cdcSmallFinalTailOk(xs, k, b)
          and cdcSmallFlatten(cdcSmallChunksAfter(cdcSmallChunks(xs), cdcSmallAffectedStart(xs, k), 0)).length() % 2 == 1))

  pure def cdcSmallInsertAtHeadForAllOk(xs: List[int]): bool =
    CdcSmallAlphabet.forall(b =>
      cdcSmallAffectedStart(xs, 0) == 0
      and cdcSmallFlatten(cdcSmallChunks(cdcSmallInsertAt(xs, 0, b)))
        == cdcSmallInsertAt(xs, 0, b))

  pure def cdcSmallInsertAtEndForAllOk(xs: List[int]): bool =
    CdcSmallAlphabet.forall(b =>
      cdcSmallInsertAt(xs, xs.length(), b) == xs.concat([b])
      and cdcSmallPrefixOk(xs, xs.length(), b)
      and cdcSmallFlatten(cdcSmallChunks(cdcSmallInsertAt(xs, xs.length(), b)))
        == cdcSmallInsertAt(xs, xs.length(), b))

  pure def cdcSmallInsertBeyondEndForAllOk(xs: List[int]): bool =
    CdcSmallAlphabet.forall(b =>
      cdcSmallInsertAt(xs, xs.length() + 2, b) == xs.concat([b]))

  pure def cdcSmallCheckOnString(sel: int, xs: List[int]): bool =
    if (sel == 0) cdcSmallGearExpansionOk(xs)
    else if (sel == 1) cdcSmallGearWindowOk(xs)
    else if (sel == 2) cdcSmallRoundtripOk(xs)
    else if (sel == 3) cdcSmallChunkLengthBoundsOk(xs)
    else if (sel == 4) cdcSmallInsertPrefixForAllOk(xs)
    else if (sel == 5) cdcSmallInsertResyncForAllOk(xs)
    else if (sel == 6) cdcSmallInsertInMinZoneForAllOk(xs)
    else if (sel == 7) cdcSmallInsertInStrictZoneForAllOk(xs)
    else if (sel == 8) cdcSmallInsertInLooseZoneForAllOk(xs)
    else if (sel == 9) cdcSmallInsertBeforeForcedMaxByteForAllOk(xs)
    else if (sel == 10) cdcSmallInsertAtExistingBoundaryForAllOk(xs)
    else if (sel == 11) cdcSmallInsertAtForcedMaxBoundaryForAllOk(xs)
    else if (sel == 12) cdcSmallInsertInFinalTailForAllOk(xs)
    else if (sel == 13) cdcSmallInsertInOddFinalTailForAllOk(xs)
    else if (sel == 14) cdcSmallInsertAtHeadForAllOk(xs)
    else if (sel == 15) cdcSmallInsertAtEndForAllOk(xs)
    else cdcSmallInsertBeyondEndForAllOk(xs)

  run cdcGearExpansionSmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(0))

  run cdcGearWindowSmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(1))

  run cdcRoundtripSmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(2))

  run cdcChunkLengthBoundsSmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(3))

  run cdcInsertPrefixLocalitySmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(4))

  run cdcInsertResyncSuffixSmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(5))

  run cdcInsertInMinZoneSmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(6))

  run cdcInsertInStrictZoneSmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(7))

  run cdcInsertInLooseZoneSmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(8))

  run cdcInsertBeforeForcedMaxByteSmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(9))

  run cdcInsertAtExistingBoundarySmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(10))

  run cdcInsertAtForcedMaxBoundarySmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(11))

  run cdcInsertInFinalTailSmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(12))

  run cdcInsertInOddFinalTailSmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(13))

  run cdcInsertIntoEmptySmallExhaustiveTest =
    init.expect(CdcSmallAlphabet.forall(b =>
      cdcSmallChunks(cdcSmallInsertAt([], 0, b)) == [[b]]))

  run cdcInsertIntoSingletonSmallExhaustiveTest =
    init.expect(CdcSmallAlphabet.forall(x =>
      CdcSmallAlphabet.forall(b =>
        cdcSmallChunks([x]) == [[x]]
        and cdcSmallPrefixOk([x], 0, b)
        and cdcSmallPrefixOk([x], 1, b))))

  run cdcInsertAtHeadSmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(14))

  run cdcInsertAtEndSmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(15))

  run cdcInsertBeyondEndSmallExhaustiveTest =
    init.expect(cdcSmallForAllStringsLe8(16))

  run cdcInsertNoResyncSmallConcreteTest =
    init.expect(not(cdcSmallCommonCutExists([0, 0, 0, 0, 1, 0], 3, 1))
      and cdcSmallAffectedStart([0, 0, 0, 0, 1, 0], 3) == 0
      and cdcSmallChunks([0, 0, 0, 0, 1, 0]) == [[0, 0, 0, 0, 1], [0]]
      and cdcSmallChunks(cdcSmallInsertAt([0, 0, 0, 0, 1, 0], 3, 1))
        == [[0, 0, 0, 1], [0, 1, 0]]
      and cdcSmallFlatten(cdcSmallChunks([0, 0, 0, 0, 1, 0]))
        == [0, 0, 0, 0, 1, 0])
}
