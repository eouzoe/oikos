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
}
