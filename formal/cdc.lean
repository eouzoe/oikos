namespace CdcSeal

def gearRawFrom (gear : UInt8 -> UInt64) (h : Nat) : List UInt8 -> Nat
  | [] => h
  | b :: xs => gearRawFrom gear (2 * h + (gear b).toNat) xs

def gearExpansion (gear : UInt8 -> UInt64) : List UInt8 -> Nat
  | [] => 0
  | b :: xs => (gear b).toNat * 2 ^ xs.length + gearExpansion gear xs

theorem gearExpansion_cons (gear : UInt8 -> UInt64) (b : UInt8) (xs : List UInt8) :
    gearExpansion gear (b :: xs) =
      (gear b).toNat * 2 ^ xs.length + gearExpansion gear xs :=
  rfl

theorem gearRawFrom_eq_add_expansion (gear : UInt8 -> UInt64) (h : Nat)
    (xs : List UInt8) :
    gearRawFrom gear h xs = h * 2 ^ xs.length + gearExpansion gear xs := by
  induction xs generalizing h with
  | nil => simp [gearRawFrom, gearExpansion]
  | cons b xs ih =>
      show gearRawFrom gear (2 * h + (gear b).toNat) xs =
        h * 2 ^ (xs.length + 1) +
          ((gear b).toNat * 2 ^ xs.length + gearExpansion gear xs)
      rw [ih, Nat.pow_succ]
      simp only [Nat.mul_add, Nat.add_mul]
      ac_rfl

theorem gearRawFrom_append (gear : UInt8 -> UInt64) (h : Nat)
    (xs ys : List UInt8) :
    gearRawFrom gear h (xs ++ ys) =
      gearRawFrom gear (gearRawFrom gear h xs) ys := by
  induction xs generalizing h with
  | nil => simp [gearRawFrom]
  | cons b xs ih =>
      show gearRawFrom gear (2 * h + (gear b).toNat) (xs ++ ys) =
        gearRawFrom gear (gearRawFrom gear (2 * h + (gear b).toNat) xs) ys
      exact ih _

def gearHashFrom (gear : UInt8 -> UInt64) (h : Nat) (xs : List UInt8) : Nat :=
  gearRawFrom gear h xs % 2 ^ 64

theorem gearHashFrom_congr_initial_mod (gear : UInt8 -> UInt64) (h₁ h₂ : Nat)
    (xs : List UInt8) (hmod : h₁ % 2 ^ 64 = h₂ % 2 ^ 64) :
    gearHashFrom gear h₁ xs = gearHashFrom gear h₂ xs := by
  simp [gearHashFrom, gearRawFrom_eq_add_expansion, Nat.mul_mod, Nat.add_mod, hmod]

def gearStepU64 (gear : UInt8 -> UInt64) (h : UInt64) (b : UInt8) : UInt64 :=
  (h <<< 1) + gear b

def gearHashU64From (gear : UInt8 -> UInt64) (h : UInt64)
    (xs : List UInt8) : UInt64 :=
  xs.foldl (gearStepU64 gear) h

theorem gearStepU64_toNat (gear : UInt8 -> UInt64) (h : UInt64) (b : UInt8) :
    (gearStepU64 gear h b).toNat =
      (2 * h.toNat + (gear b).toNat) % 2 ^ 64 := by
  simp only [gearStepU64, UInt64.toNat_add, UInt64.toNat_shiftLeft,
    UInt64.toNat_one, Nat.shiftLeft_eq]
  simp only [show (1 % 64 : Nat) = 1 from rfl,
    show (2 : Nat) ^ 1 = 2 from rfl]
  omega

theorem gearHashU64From_toNat_eq (gear : UInt8 -> UInt64) (h : UInt64)
    (xs : List UInt8) :
    (gearHashU64From gear h xs).toNat = gearHashFrom gear h.toNat xs := by
  induction xs generalizing h with
  | nil =>
      simp [gearHashU64From, gearHashFrom, gearRawFrom,
        Nat.mod_eq_of_lt (UInt64.toNat_lt h)]
  | cons b xs ih =>
      have hstepfold :
          gearHashU64From gear h (b :: xs) =
            gearHashU64From gear (gearStepU64 gear h b) xs :=
        rfl
      rw [hstepfold, ih, gearStepU64_toNat]
      have hcons :
          gearHashFrom gear h.toNat (b :: xs) =
            gearHashFrom gear (2 * h.toNat + (gear b).toNat) xs :=
        rfl
      rw [hcons]
      apply gearHashFrom_congr_initial_mod
      simp

def window64 (xs : List UInt8) : List UInt8 :=
  xs.drop (xs.length - 64)

theorem window64_length_of_length_ge (xs : List UInt8)
    (hx : 64 ≤ xs.length) :
    (window64 xs).length = 64 := by
  simp only [window64, List.length_drop]
  omega

theorem gearHashFrom_eq_expansion_window64_of_length_ge
    (gear : UInt8 -> UInt64) (h : Nat) (xs : List UInt8)
    (hx : 64 ≤ xs.length) :
    gearHashFrom gear h xs = gearExpansion gear (window64 xs) % 2 ^ 64 := by
  have hwinlen : (window64 xs).length = 64 :=
    window64_length_of_length_ge xs hx
  have hsplit :
      gearRawFrom gear h xs =
        gearRawFrom gear
          (gearRawFrom gear h (xs.take (xs.length - 64))) (window64 xs) := by
    calc gearRawFrom gear h xs =
          gearRawFrom gear h
            (xs.take (xs.length - 64) ++ window64 xs) := by
          simp only [window64]
          rw [List.take_append_drop]
      _ = gearRawFrom gear
            (gearRawFrom gear h (xs.take (xs.length - 64)))
            (window64 xs) :=
          gearRawFrom_append gear h _ _
  unfold gearHashFrom
  rw [hsplit, gearRawFrom_eq_add_expansion gear _ (window64 xs), hwinlen,
    Nat.add_comm _ (gearExpansion gear (window64 xs))]
  exact Nat.add_mul_mod_self_right _ _ _

theorem window64_window64_of_length_ge (xs : List UInt8)
    (hx : 64 ≤ xs.length) :
    window64 (window64 xs) = window64 xs := by
  have hlen : (window64 xs).length = 64 :=
    window64_length_of_length_ge xs hx
  have hdrop :
      window64 (window64 xs) =
        (window64 xs).drop ((window64 xs).length - 64) :=
    rfl
  rw [hdrop, hlen]
  simp

theorem gearHashFrom_zero_window64 (gear : UInt8 -> UInt64)
    (xs : List UInt8) :
    gearHashFrom gear 0 xs = gearHashFrom gear 0 (window64 xs) := by
  by_cases hx : 64 ≤ xs.length
  · rw [gearHashFrom_eq_expansion_window64_of_length_ge gear 0 xs hx,
      gearHashFrom_eq_expansion_window64_of_length_ge gear 0 (window64 xs)
        (by
          have hw := window64_length_of_length_ge xs hx
          omega),
      window64_window64_of_length_ge xs hx]
  · have h0 : xs.length - 64 = 0 := by omega
    simp [window64, h0]

theorem gearHashFrom_independent_initial_of_length_ge_64
    (gear : UInt8 -> UInt64) (h₁ h₂ : Nat) (xs : List UInt8)
    (hx : 64 ≤ xs.length) :
    gearHashFrom gear h₁ xs = gearHashFrom gear h₂ xs := by
  rw [gearHashFrom_eq_expansion_window64_of_length_ge gear h₁ xs hx,
    gearHashFrom_eq_expansion_window64_of_length_ge gear h₂ xs hx]

def gearHashAt (gear : UInt8 -> UInt64) (xs : List UInt8) (i : Nat) : Nat :=
  gearHashFrom gear 0 (xs.take (i + 1))

def gearWindowAt (xs : List UInt8) (i : Nat) : List UInt8 :=
  window64 (xs.take (i + 1))

theorem gearHashAt_eq_of_gearWindowAt_eq (gear : UInt8 -> UInt64)
    (xs ys : List UInt8) (i : Nat)
    (h : gearWindowAt xs i = gearWindowAt ys i) :
    gearHashAt gear xs i = gearHashAt gear ys i := by
  simp only [gearHashAt, gearWindowAt] at h ⊢
  rw [gearHashFrom_zero_window64 gear (xs.take (i + 1)),
    gearHashFrom_zero_window64 gear (ys.take (i + 1)), h]

theorem gearHashAt_eq_gearExpansion_window_mod (gear : UInt8 -> UInt64)
    (xs : List UInt8) (i : Nat) :
    gearHashAt gear xs i =
      gearExpansion gear (gearWindowAt xs i) % 2 ^ 64 := by
  simp only [gearHashAt, gearWindowAt]
  rw [gearHashFrom_zero_window64]
  simp [gearHashFrom, gearRawFrom_eq_add_expansion]

structure CdcParams where
  minChunk : Nat
  avgChunk : Nat
  maxChunk : Nat
  strictMod : Nat
  looseMod : Nat

def CdcParams.Valid (p : CdcParams) : Prop :=
  0 < p.minChunk ∧ p.minChunk ≤ p.avgChunk ∧ p.avgChunk ≤ p.maxChunk ∧
    0 < p.strictMod ∧ 0 < p.looseMod

def cdcBoundaryHit (p : CdcParams) (gear : UInt8 -> UInt64)
    (cur : List UInt8) : Bool :=
  if cur.length ≥ p.maxChunk then true
  else if cur.length ≥ p.minChunk then
    (gearHashFrom gear 0 cur %
      (if cur.length < p.avgChunk then p.strictMod else p.looseMod) == 0)
  else false

structure ScanState where
  done : List (List UInt8)
  cur : List UInt8

def scanStep (p : CdcParams) (gear : UInt8 -> UInt64) (st : ScanState)
    (b : UInt8) : ScanState :=
  if cdcBoundaryHit p gear (st.cur ++ [b]) then
    { done := (st.cur ++ [b]) :: st.done, cur := [] }
  else
    { done := st.done, cur := st.cur ++ [b] }

def scanConsume (p : CdcParams) (gear : UInt8 -> UInt64) (st : ScanState)
    (xs : List UInt8) : ScanState :=
  xs.foldl (scanStep p gear) st

def initScanState : ScanState := { done := [], cur := [] }

def scanStateAfter (p : CdcParams) (gear : UInt8 -> UInt64)
    (xs : List UInt8) : ScanState :=
  scanConsume p gear initScanState xs

def chunksFromState (p : CdcParams) (gear : UInt8 -> UInt64)
    (st : ScanState) (xs : List UInt8) : List (List UInt8) :=
  (scanConsume p gear st xs).done.reverse ++
    (if (scanConsume p gear st xs).cur = [] then []
     else [(scanConsume p gear st xs).cur])

def chunksContinuing (p : CdcParams) (gear : UInt8 -> UInt64)
    (cur : List UInt8) (xs : List UInt8) : List (List UInt8) :=
  chunksFromState p gear { done := [], cur := cur } xs

def cdcChunks (p : CdcParams) (gear : UInt8 -> UInt64)
    (xs : List UInt8) : List (List UInt8) :=
  chunksFromState p gear initScanState xs

theorem scanConsume_nil (p : CdcParams) (gear : UInt8 -> UInt64)
    (st : ScanState) :
    scanConsume p gear st [] = st :=
  rfl

theorem scanConsume_cons (p : CdcParams) (gear : UInt8 -> UInt64)
    (st : ScanState) (b : UInt8) (xs : List UInt8) :
    scanConsume p gear st (b :: xs) =
      scanConsume p gear (scanStep p gear st b) xs :=
  rfl

theorem scanConsume_append (p : CdcParams) (gear : UInt8 -> UInt64)
    (st : ScanState) (xs ys : List UInt8) :
    scanConsume p gear st (xs ++ ys) =
      scanConsume p gear (scanConsume p gear st xs) ys := by
  simp [scanConsume, List.foldl_append]

theorem scanConsume_done_eq_append (p : CdcParams)
    (gear : UInt8 -> UInt64) (st : ScanState) (xs : List UInt8) :
    (scanConsume p gear st xs).done =
      (scanConsume p gear { done := [], cur := st.cur } xs).done ++
        st.done := by
  induction xs generalizing st with
  | nil => simp [scanConsume]
  | cons b xs ih =>
      simp only [scanConsume_cons]
      rw [ih (st := scanStep p gear st b),
        ih (st := scanStep p gear { done := [], cur := st.cur } b)]
      by_cases hb : cdcBoundaryHit p gear (st.cur ++ [b]) = true
      · simp [scanStep, hb, List.append_assoc]
      · simp [scanStep, hb, List.append_assoc]

theorem scanConsume_cur_eq_ignore_done (p : CdcParams)
    (gear : UInt8 -> UInt64) (st : ScanState) (xs : List UInt8) :
    (scanConsume p gear st xs).cur =
      (scanConsume p gear { done := [], cur := st.cur } xs).cur := by
  induction xs generalizing st with
  | nil => simp [scanConsume]
  | cons b xs ih =>
      simp only [scanConsume_cons]
      rw [ih (st := scanStep p gear st b),
        ih (st := scanStep p gear { done := [], cur := st.cur } b)]
      by_cases hb : cdcBoundaryHit p gear (st.cur ++ [b]) = true
      · simp [scanStep, hb]
      · simp [scanStep, hb]

theorem chunksFromState_eq_doneReverse_append_chunksContinuing
    (p : CdcParams) (gear : UInt8 -> UInt64) (st : ScanState)
    (xs : List UInt8) :
    chunksFromState p gear st xs =
      st.done.reverse ++ chunksContinuing p gear st.cur xs := by
  simp only [chunksFromState, chunksContinuing]
  rw [scanConsume_done_eq_append p gear st xs,
    scanConsume_cur_eq_ignore_done p gear st xs, List.reverse_append,
    List.append_assoc]

theorem cdcChunks_split (p : CdcParams) (gear : UInt8 -> UInt64)
    (xs pre suf : List UInt8) (h : xs = pre ++ suf) :
    cdcChunks p gear xs =
      (scanStateAfter p gear pre).done.reverse ++
        chunksContinuing p gear (scanStateAfter p gear pre).cur suf := by
  rw [h]
  have h1 :
      chunksFromState p gear initScanState (pre ++ suf) =
        chunksFromState p gear (scanConsume p gear initScanState pre) suf := by
    simp [chunksFromState, scanConsume_append]
  rw [cdcChunks, h1,
    chunksFromState_eq_doneReverse_append_chunksContinuing]
  rfl

theorem scanConsume_flatten (p : CdcParams) (gear : UInt8 -> UInt64)
    (st : ScanState) (xs : List UInt8) :
    (scanConsume p gear st xs).done.reverse.flatten ++
        (scanConsume p gear st xs).cur =
      st.done.reverse.flatten ++ st.cur ++ xs := by
  induction xs generalizing st with
  | nil => simp [scanConsume]
  | cons b xs ih =>
      rw [scanConsume_cons, ih]
      by_cases hb : cdcBoundaryHit p gear (st.cur ++ [b]) = true
      · simp [scanStep, hb, List.flatten_append, List.append_assoc]
      · simp [scanStep, hb, List.append_assoc]

theorem chunksContinuing_flatten (p : CdcParams)
    (gear : UInt8 -> UInt64) (cur xs : List UInt8) :
    (chunksContinuing p gear cur xs).flatten = cur ++ xs := by
  have h := scanConsume_flatten p gear { done := [], cur := cur } xs
  simp only [List.reverse_nil, List.flatten_nil, List.nil_append] at h
  by_cases hc :
      (scanConsume p gear { done := [], cur := cur } xs).cur = []
  · simpa [chunksContinuing, chunksFromState, hc] using h
  · simpa [chunksContinuing, chunksFromState, hc, List.flatten_append] using h

theorem cdcChunks_flatten (p : CdcParams) (gear : UInt8 -> UInt64)
    (xs : List UInt8) :
    (cdcChunks p gear xs).flatten = xs := by
  have h := scanConsume_flatten p gear initScanState xs
  simp only [initScanState, List.reverse_nil, List.flatten_nil,
    List.nil_append] at h
  by_cases hc : (scanConsume p gear initScanState xs).cur = []
  · simp only [initScanState] at hc
    simpa [cdcChunks, chunksFromState, initScanState, hc] using h
  · simp only [initScanState] at hc
    simpa [cdcChunks, chunksFromState, initScanState, hc,
      List.flatten_append] using h

theorem scanConsume_cur_length_lt_max (p : CdcParams)
    (gear : UInt8 -> UInt64) (hp : p.Valid) (st : ScanState)
    (xs : List UInt8) (hst : st.cur.length < p.maxChunk) :
    (scanConsume p gear st xs).cur.length < p.maxChunk := by
  have hp0 := hp
  obtain ⟨hmin, hminavg, havgmax, -, -⟩ := hp0
  have hmaxpos : 0 < p.maxChunk := by omega
  induction xs generalizing st with
  | nil =>
      simpa [scanConsume] using hst
  | cons b xs ih =>
      rw [scanConsume_cons]
      by_cases hb : cdcBoundaryHit p gear (st.cur ++ [b]) = true
      · refine ih (st := scanStep p gear st b) ?_
        simp [scanStep, hb, hmaxpos]
      · have hnotmax : ¬ (st.cur ++ [b]).length ≥ p.maxChunk := by
          intro hge
          apply hb
          simp only [cdcBoundaryHit, if_pos hge]
        refine ih (st := scanStep p gear st b) ?_
        have hbf : cdcBoundaryHit p gear (st.cur ++ [b]) = false := by
          cases hbb : cdcBoundaryHit p gear (st.cur ++ [b]) with
          | false => rfl
          | true => exact absurd hbb hb
        have hnotmax' : st.cur.length + 1 < p.maxChunk := by
          have h1 := hnotmax
          simp only [List.length_append, List.length_singleton] at h1
          omega
        simpa [scanStep, hbf] using hnotmax'

theorem scanConsume_done_length_bounds (p : CdcParams)
    (gear : UInt8 -> UInt64) (hp : p.Valid) (st : ScanState)
    (xs : List UInt8) (hst : st.cur.length < p.maxChunk)
    (c : List UInt8) (hc : c ∈ (scanConsume p gear st xs).done) :
    c ∈ st.done ∨
      (p.minChunk ≤ c.length ∧ c.length ≤ p.maxChunk) := by
  have hp0 := hp
  obtain ⟨hmin, hminavg, havgmax, -, -⟩ := hp0
  have hmaxpos : 0 < p.maxChunk := by omega
  induction xs generalizing st with
  | nil =>
      left
      simpa [scanConsume] using hc
  | cons b xs ih =>
      rw [scanConsume_cons] at hc
      have hcur'len : (st.cur ++ [b]).length = st.cur.length + 1 := by
        simp [List.length_append]
      have hcur'le : (st.cur ++ [b]).length ≤ p.maxChunk := by
        rw [hcur'len]
        omega
      by_cases hb : cdcBoundaryHit p gear (st.cur ++ [b]) = true
      · have hbnd :
            p.maxChunk ≤ (st.cur ++ [b]).length ∨
              p.minChunk ≤ (st.cur ++ [b]).length := by
          by_cases hge : (st.cur ++ [b]).length ≥ p.maxChunk
          · exact Or.inl hge
          · right
            by_cases hlt : (st.cur ++ [b]).length < p.minChunk
            · exfalso
              have hnotmin :
                  ¬ (st.cur ++ [b]).length ≥ p.minChunk := by omega
              have hbf :
                  cdcBoundaryHit p gear (st.cur ++ [b]) = false := by
                simp only [cdcBoundaryHit, if_neg hge, if_neg hnotmin]
              rw [hbf] at hb
              simp at hb
            · omega
        have hstepcur :
            (scanStep p gear st b).cur.length < p.maxChunk := by
          simp [scanStep, hb, hmaxpos]
        rcases ih (scanStep p gear st b) hstepcur hc with hc2 | hc2
        · have hc2' : c = st.cur ++ [b] ∨ c ∈ st.done := by
            simpa [scanStep, hb] using hc2
          rcases hc2' with rfl | hcdone
          · right
            rcases hbnd with h1 | h1 <;> omega
          · exact Or.inl hcdone
        · exact Or.inr hc2
      · have hnotmax : ¬ (st.cur ++ [b]).length ≥ p.maxChunk := by
          intro hge
          apply hb
          simp only [cdcBoundaryHit, if_pos hge]
        have hbf : cdcBoundaryHit p gear (st.cur ++ [b]) = false := by
          cases hbb : cdcBoundaryHit p gear (st.cur ++ [b]) with
          | false => rfl
          | true => exact absurd hbb hb
        have hnotmax' : st.cur.length + 1 < p.maxChunk := by
          have h1 := hnotmax
          simp only [List.length_append, List.length_singleton] at h1
          omega
        have hstepcur :
            (scanStep p gear st b).cur.length < p.maxChunk := by
          simpa [scanStep, hbf] using hnotmax'
        rcases ih (scanStep p gear st b) hstepcur hc with hc2 | hc2
        · have hc2' : c ∈ st.done := by
            simpa [scanStep, hbf] using hc2
          exact Or.inl hc2'
        · exact Or.inr hc2

theorem cdcChunks_completedChunk_length_between_min_and_max
    (p : CdcParams) (gear : UInt8 -> UInt64) (hp : p.Valid)
    (xs : List UInt8) (c : List UInt8)
    (hc : c ∈ (scanStateAfter p gear xs).done.reverse) :
    p.minChunk ≤ c.length ∧ c.length ≤ p.maxChunk := by
  have hp0 := hp
  obtain ⟨hmin, hminavg, havgmax, -, -⟩ := hp0
  have hmaxpos : 0 < p.maxChunk := by omega
  have hdone := scanConsume_done_length_bounds p gear hp initScanState xs
    (by simp [initScanState, hmaxpos]) c
  have hc' : c ∈ (scanConsume p gear initScanState xs).done :=
    List.mem_reverse.mp hc
  rcases hdone hc' with hmem | hbnd
  · simp [initScanState] at hmem
  · exact hbnd

theorem cdcChunks_allChunk_length_le_max (p : CdcParams)
    (gear : UInt8 -> UInt64) (hp : p.Valid) (xs : List UInt8)
    (c : List UInt8) (hc : c ∈ cdcChunks p gear xs) :
    c.length ≤ p.maxChunk := by
  have hp0 := hp
  obtain ⟨hmin, hminavg, havgmax, -, -⟩ := hp0
  have hmaxpos : 0 < p.maxChunk := by omega
  have hcurlt := scanConsume_cur_length_lt_max p gear hp initScanState xs
    (by simp [initScanState, hmaxpos])
  simp only [cdcChunks, chunksFromState] at hc
  rw [List.mem_append] at hc
  rcases hc with hc | hc
  · exact (cdcChunks_completedChunk_length_between_min_and_max
      p gear hp xs c hc).2
  · by_cases hcur0 : (scanConsume p gear initScanState xs).cur = []
    · simp [hcur0] at hc
    · simp [hcur0] at hc
      rw [hc]
      omega

theorem scanStateAfter_cur_length_lt_max_of_valid (p : CdcParams)
    (gear : UInt8 -> UInt64) (hp : p.Valid) (xs : List UInt8) :
    (scanStateAfter p gear xs).cur.length < p.maxChunk := by
  have hp0 := hp
  obtain ⟨hmin, hminavg, havgmax, -, -⟩ := hp0
  have hmaxpos : 0 < p.maxChunk := by omega
  exact scanConsume_cur_length_lt_max p gear hp initScanState xs
    (by simp [initScanState, hmaxpos])

def insertAt (xs : List UInt8) (k : Nat) (b : UInt8) : List UInt8 :=
  xs.take k ++ b :: xs.drop k

theorem insertAt_length_of_le (xs : List UInt8) (k : Nat) (b : UInt8)
    (hk : k ≤ xs.length) :
    (insertAt xs k b).length = xs.length + 1 := by
  simp only [insertAt, List.length_append, List.length_cons,
    List.length_take, List.length_drop]
  omega

theorem take_insertAt_of_le (xs : List UInt8) (k : Nat) (b : UInt8)
    (cs : Nat) (hcs : cs ≤ k) (hk : k ≤ xs.length) :
    (insertAt xs k b).take cs = xs.take cs := by
  have hle : cs ≤ (xs.take k).length := by
    simpa [List.length_take, Nat.min_eq_left hk] using hcs
  simp only [insertAt]
  rw [List.take_append_of_le_length hle, List.take_take,
    Nat.min_eq_left hcs]

theorem insertAt_of_length_le (xs : List UInt8) (k : Nat) (b : UInt8)
    (hk : xs.length ≤ k) :
    insertAt xs k b = xs ++ [b] := by
  simp [insertAt, List.take_of_length_le hk, List.drop_of_length_le hk]

theorem insertAt_zero (xs : List UInt8) (b : UInt8) :
    insertAt xs 0 b = b :: xs := by
  simp [insertAt]

theorem insertAt_empty (k : Nat) (b : UInt8) :
    insertAt [] k b = [b] := by
  simp [insertAt]

def affectedChunkStart (p : CdcParams) (gear : UInt8 -> UInt64)
    (xs : List UInt8) (k : Nat) : Nat :=
  (scanStateAfter p gear (xs.take k)).done.reverse.flatten.length

theorem affectedChunkStart_le (p : CdcParams) (gear : UInt8 -> UInt64)
    (xs : List UInt8) (k : Nat) (hk : k ≤ xs.length) :
    affectedChunkStart p gear xs k ≤ k := by
  have h := scanConsume_flatten p gear initScanState (xs.take k)
  simp only [initScanState, List.reverse_nil, List.flatten_nil,
    List.nil_append] at h
  have hlen := congrArg List.length h
  simp only [List.length_append, List.length_take,
    Nat.min_eq_left hk] at hlen
  simp only [affectedChunkStart, scanStateAfter, initScanState]
  omega

theorem scanStateAfter_take_insertAt_affectedChunkStart
    (p : CdcParams) (gear : UInt8 -> UInt64) (xs : List UInt8)
    (k : Nat) (b : UInt8) (hk : k ≤ xs.length) :
    scanStateAfter p gear
        ((insertAt xs k b).take (affectedChunkStart p gear xs k)) =
      scanStateAfter p gear
        (xs.take (affectedChunkStart p gear xs k)) := by
  simp only [scanStateAfter]
  rw [take_insertAt_of_le xs k b _ (affectedChunkStart_le p gear xs k hk) hk]

theorem scanStep_initScanState_flatten_eq_and_append_eq
    (p : CdcParams) (gear : UInt8 -> UInt64) (st : ScanState) (b : UInt8)
    (hflat : scanConsume p gear initScanState st.done.reverse.flatten =
      { done := st.done, cur := [] })
    (happ : scanConsume p gear initScanState
        (st.done.reverse.flatten ++ st.cur) = st) :
    scanConsume p gear initScanState
        (scanStep p gear st b).done.reverse.flatten =
      { done := (scanStep p gear st b).done, cur := [] } ∧
    scanConsume p gear initScanState
        ((scanStep p gear st b).done.reverse.flatten ++
          (scanStep p gear st b).cur) =
      scanStep p gear st b := by
  by_cases hb : cdcBoundaryHit p gear (st.cur ++ [b]) = true
  · have hstep : scanStep p gear st b =
        { done := (st.cur ++ [b]) :: st.done, cur := [] } := by
      simp [scanStep, hb]
    have hflatstep :
        (scanStep p gear st b).done.reverse.flatten =
          (st.done.reverse.flatten ++ st.cur) ++ [b] := by
      rw [hstep]
      simp [List.reverse_cons, List.flatten_append, List.append_assoc]
    have hscan : scanConsume p gear initScanState
          (scanStep p gear st b).done.reverse.flatten =
        scanStep p gear st b := by
      rw [hflatstep, scanConsume_append, happ]
      rfl
    constructor
    · rw [hscan, hstep]
    · rw [hstep] at hscan ⊢
      simpa using hscan
  · have hbf : cdcBoundaryHit p gear (st.cur ++ [b]) = false := by
      cases hbb : cdcBoundaryHit p gear (st.cur ++ [b]) with
      | false => rfl
      | true => exact absurd hbb hb
    have hstep : scanStep p gear st b =
        { done := st.done, cur := st.cur ++ [b] } := by
      simp [scanStep, hbf]
    constructor
    · rw [hstep]
      exact hflat
    · have hscan : scanConsume p gear initScanState
            ((scanStep p gear st b).done.reverse.flatten ++
              (scanStep p gear st b).cur) =
          scanStep p gear st b := by
        rw [hstep, ← List.append_assoc, scanConsume_append, happ]
        simp [scanConsume, scanStep, hbf]
      exact hscan

theorem scanConsume_initScanState_flatten_eq_and_append_eq
    (p : CdcParams) (gear : UInt8 -> UInt64) (st : ScanState)
    (xs : List UInt8)
    (hflat : scanConsume p gear initScanState st.done.reverse.flatten =
      { done := st.done, cur := [] })
    (happ : scanConsume p gear initScanState
        (st.done.reverse.flatten ++ st.cur) = st) :
    scanConsume p gear initScanState
        (scanConsume p gear st xs).done.reverse.flatten =
      { done := (scanConsume p gear st xs).done, cur := [] } ∧
    scanConsume p gear initScanState
        ((scanConsume p gear st xs).done.reverse.flatten ++
          (scanConsume p gear st xs).cur) =
      scanConsume p gear st xs := by
  induction xs generalizing st with
  | nil =>
      simp only [scanConsume_nil]
      exact ⟨hflat, happ⟩
  | cons b xs ih =>
      rw [scanConsume_cons]
      obtain ⟨hflat', happ'⟩ :=
        scanStep_initScanState_flatten_eq_and_append_eq
          p gear st b hflat happ
      exact ih (st := scanStep p gear st b) hflat' happ'

theorem scanStateAfter_take_affectedChunkStart_cur_eq_nil
    (p : CdcParams) (gear : UInt8 -> UInt64) (xs : List UInt8)
    (k : Nat) (hk : k ≤ xs.length) :
    (scanStateAfter p gear
      (xs.take (affectedChunkStart p gear xs k))).cur = [] := by
  have hinitflat : scanConsume p gear initScanState
        initScanState.done.reverse.flatten =
      { done := initScanState.done, cur := [] } := by
    simp [scanConsume, initScanState]
  have hinitapp : scanConsume p gear initScanState
        (initScanState.done.reverse.flatten ++ initScanState.cur) =
      initScanState := by
    simp [scanConsume, initScanState]
  obtain ⟨hflat, -⟩ :=
    scanConsume_initScanState_flatten_eq_and_append_eq
      p gear initScanState (xs.take k) hinitflat hinitapp
  have h : (scanConsume p gear initScanState (xs.take k)).done.reverse.flatten ++
        (scanConsume p gear initScanState (xs.take k)).cur =
      xs.take k := by
    simpa [initScanState] using
      scanConsume_flatten p gear initScanState (xs.take k)
  have hle : affectedChunkStart p gear xs k ≤ k :=
    affectedChunkStart_le p gear xs k hk
  have htake : xs.take (affectedChunkStart p gear xs k) =
      (scanConsume p gear initScanState (xs.take k)).done.reverse.flatten := by
    calc xs.take (affectedChunkStart p gear xs k) =
          (xs.take k).take (affectedChunkStart p gear xs k) := by
          rw [List.take_take, Nat.min_eq_left hle]
      _ = ((scanConsume p gear initScanState (xs.take k)).done.reverse.flatten ++
            (scanConsume p gear initScanState (xs.take k)).cur).take
            (affectedChunkStart p gear xs k) :=
          congrArg (fun l : List UInt8 =>
            l.take (affectedChunkStart p gear xs k)) h.symm
      _ = (scanConsume p gear initScanState (xs.take k)).done.reverse.flatten := by
          show ((scanConsume p gear initScanState (xs.take k)).done.reverse.flatten ++
              (scanConsume p gear initScanState (xs.take k)).cur).take
              (scanConsume p gear initScanState (xs.take k)).done.reverse.flatten.length =
            (scanConsume p gear initScanState (xs.take k)).done.reverse.flatten
          rw [List.take_append_of_le_length (Nat.le_refl _),
            List.take_of_length_le (Nat.le_refl _)]
  have hcur : (scanConsume p gear initScanState
        (xs.take (affectedChunkStart p gear xs k))).cur = [] := by
    rw [htake, hflat]
  exact hcur

theorem affectedChunkStart_flatten_done_eq_take (p : CdcParams)
    (gear : UInt8 -> UInt64) (xs : List UInt8) (k : Nat)
    (hk : k ≤ xs.length) :
    (scanStateAfter p gear
      (xs.take (affectedChunkStart p gear xs k))).done.reverse.flatten =
      xs.take (affectedChunkStart p gear xs k) := by
  have h := scanConsume_flatten p gear initScanState
    (xs.take (affectedChunkStart p gear xs k))
  simp only [initScanState, List.reverse_nil, List.flatten_nil,
    List.nil_append] at h
  have hcur := scanStateAfter_take_affectedChunkStart_cur_eq_nil
    p gear xs k hk
  simp only [scanStateAfter, initScanState] at hcur
  rw [hcur] at h
  simpa [scanStateAfter, initScanState] using h

theorem cdcInsert_prefix_decomposition (p : CdcParams)
    (gear : UInt8 -> UInt64) (xs : List UInt8) (k : Nat) (b : UInt8)
    (hk : k ≤ xs.length) :
    cdcChunks p gear xs =
        (scanStateAfter p gear
          (xs.take (affectedChunkStart p gear xs k))).done.reverse ++
        chunksContinuing p gear
          (scanStateAfter p gear
            (xs.take (affectedChunkStart p gear xs k))).cur
          (xs.drop (affectedChunkStart p gear xs k)) ∧
      cdcChunks p gear (insertAt xs k b) =
        (scanStateAfter p gear
          (xs.take (affectedChunkStart p gear xs k))).done.reverse ++
        chunksContinuing p gear
          (scanStateAfter p gear
            (xs.take (affectedChunkStart p gear xs k))).cur
          ((insertAt xs k b).drop
            (affectedChunkStart p gear xs k)) := by
  constructor
  · exact cdcChunks_split p gear xs _ _
      (List.take_append_drop _ _).symm
  · have h := cdcChunks_split p gear (insertAt xs k b)
      ((insertAt xs k b).take (affectedChunkStart p gear xs k))
      ((insertAt xs k b).drop (affectedChunkStart p gear xs k))
      (List.take_append_drop _ _).symm
    rwa [take_insertAt_of_le xs k b _
      (affectedChunkStart_le p gear xs k hk) hk] at h

theorem cdcInsert_prefix_eq (p : CdcParams) (gear : UInt8 -> UInt64)
    (xs : List UInt8) (k : Nat) (b : UInt8) (hk : k ≤ xs.length) :
    ∃ preChunks tailOrig tailIns,
      cdcChunks p gear xs = preChunks ++ tailOrig ∧
      cdcChunks p gear (insertAt xs k b) = preChunks ++ tailIns ∧
      preChunks.flatten =
        xs.take (affectedChunkStart p gear xs k) := by
  obtain ⟨h1, h2⟩ := cdcInsert_prefix_decomposition p gear xs k b hk
  exact ⟨_, _, _, h1, h2,
    affectedChunkStart_flatten_done_eq_take p gear xs k hk⟩

theorem cdcChunks_eq_append_of_commonCut (p : CdcParams)
    (gear : UInt8 -> UInt64) (xs ys origPre insPre suf : List UInt8)
    (hxs : xs = origPre ++ suf) (hys : ys = insPre ++ suf)
    (horigCur : (scanStateAfter p gear origPre).cur = [])
    (hinsCur : (scanStateAfter p gear insPre).cur = []) :
    cdcChunks p gear xs =
        (scanStateAfter p gear origPre).done.reverse ++
          cdcChunks p gear suf ∧
      cdcChunks p gear ys =
        (scanStateAfter p gear insPre).done.reverse ++
          cdcChunks p gear suf := by
  constructor
  · rw [cdcChunks_split p gear xs origPre suf hxs, horigCur]
    simp only [chunksContinuing, cdcChunks, initScanState]
  · rw [cdcChunks_split p gear ys insPre suf hys, hinsCur]
    simp only [chunksContinuing, cdcChunks, initScanState]

theorem cdcInsert_locality_of_commonCut (p : CdcParams)
    (gear : UInt8 -> UInt64) (xs : List UInt8) (k : Nat) (b : UInt8)
    (hk : k ≤ xs.length) (origPre insPre suf : List UInt8)
    (hxs : xs = origPre ++ suf)
    (hins : insertAt xs k b = insPre ++ suf)
    (horigCur : (scanStateAfter p gear origPre).cur = [])
    (hinsCur : (scanStateAfter p gear insPre).cur = [])
    (hcsOrig : affectedChunkStart p gear xs k ≤ origPre.length)
    (hcsIns : affectedChunkStart p gear xs k ≤ insPre.length)
    (hshift : insPre.length = origPre.length + 1) :
    ∃ preChunks midOrig midIns,
      cdcChunks p gear xs =
        preChunks ++ midOrig ++ cdcChunks p gear suf ∧
      cdcChunks p gear (insertAt xs k b) =
        preChunks ++ midIns ++ cdcChunks p gear suf ∧
      preChunks.flatten =
        xs.take (affectedChunkStart p gear xs k) := by
  have htakeOrig :
      origPre.take (affectedChunkStart p gear xs k) =
        xs.take (affectedChunkStart p gear xs k) := by
    have h1 :
        (origPre ++ suf).take (affectedChunkStart p gear xs k) =
          origPre.take (affectedChunkStart p gear xs k) :=
      List.take_append_of_le_length hcsOrig
    rw [← hxs] at h1
    exact h1.symm
  have htakeIns :
      insPre.take (affectedChunkStart p gear xs k) =
        xs.take (affectedChunkStart p gear xs k) := by
    have h1 : (insertAt xs k b).take
        (affectedChunkStart p gear xs k) =
        insPre.take (affectedChunkStart p gear xs k) := by
      rw [hins, List.take_append_of_le_length hcsIns]
    rw [← h1]
    exact take_insertAt_of_le xs k b _
      (affectedChunkStart_le p gear xs k hk) hk
  have hsplitOrig :
      origPre = xs.take (affectedChunkStart p gear xs k) ++
        origPre.drop (affectedChunkStart p gear xs k) := by
    rw [← htakeOrig]
    exact (List.take_append_drop _ _).symm
  have hsplitIns :
      insPre = xs.take (affectedChunkStart p gear xs k) ++
        insPre.drop (affectedChunkStart p gear xs k) := by
    rw [← htakeIns]
    exact (List.take_append_drop _ _).symm
  have hstateOrig :
      scanStateAfter p gear origPre =
        scanConsume p gear
          (scanStateAfter p gear
            (xs.take (affectedChunkStart p gear xs k)))
          (origPre.drop (affectedChunkStart p gear xs k)) := by
    calc scanStateAfter p gear origPre =
          scanConsume p gear initScanState
            (xs.take (affectedChunkStart p gear xs k) ++
              origPre.drop (affectedChunkStart p gear xs k)) :=
          congrArg (scanConsume p gear initScanState) hsplitOrig
      _ = scanConsume p gear
            (scanConsume p gear initScanState
              (xs.take (affectedChunkStart p gear xs k)))
            (origPre.drop (affectedChunkStart p gear xs k)) :=
          scanConsume_append p gear initScanState _ _
      _ = scanConsume p gear
            (scanStateAfter p gear
              (xs.take (affectedChunkStart p gear xs k)))
            (origPre.drop (affectedChunkStart p gear xs k)) :=
          rfl
  have hstateIns :
      scanStateAfter p gear insPre =
        scanConsume p gear
          (scanStateAfter p gear
            (xs.take (affectedChunkStart p gear xs k)))
          (insPre.drop (affectedChunkStart p gear xs k)) := by
    calc scanStateAfter p gear insPre =
          scanConsume p gear initScanState
            (xs.take (affectedChunkStart p gear xs k) ++
              insPre.drop (affectedChunkStart p gear xs k)) :=
          congrArg (scanConsume p gear initScanState) hsplitIns
      _ = scanConsume p gear
            (scanConsume p gear initScanState
              (xs.take (affectedChunkStart p gear xs k)))
            (insPre.drop (affectedChunkStart p gear xs k)) :=
          scanConsume_append p gear initScanState _ _
      _ = scanConsume p gear
            (scanStateAfter p gear
              (xs.take (affectedChunkStart p gear xs k)))
            (insPre.drop (affectedChunkStart p gear xs k)) :=
          rfl
  have hdoneOrig :
      (scanStateAfter p gear origPre).done.reverse =
        (scanStateAfter p gear
          (xs.take (affectedChunkStart p gear xs k))).done.reverse ++
        (scanConsume p gear
          { done := [],
            cur := (scanStateAfter p gear
              (xs.take (affectedChunkStart p gear xs k))).cur }
          (origPre.drop (affectedChunkStart p gear xs k))).done.reverse := by
    rw [hstateOrig, scanConsume_done_eq_append, List.reverse_append]
  have hdoneIns :
      (scanStateAfter p gear insPre).done.reverse =
        (scanStateAfter p gear
          (xs.take (affectedChunkStart p gear xs k))).done.reverse ++
        (scanConsume p gear
          { done := [],
            cur := (scanStateAfter p gear
              (xs.take (affectedChunkStart p gear xs k))).cur }
          (insPre.drop (affectedChunkStart p gear xs k))).done.reverse := by
    rw [hstateIns, scanConsume_done_eq_append, List.reverse_append]
  obtain ⟨hchunkOrig, hchunkIns⟩ :=
    cdcChunks_eq_append_of_commonCut p gear xs (insertAt xs k b)
      origPre insPre suf hxs hins horigCur hinsCur
  refine ⟨(scanStateAfter p gear
      (xs.take (affectedChunkStart p gear xs k))).done.reverse,
    (scanConsume p gear
      { done := [],
        cur := (scanStateAfter p gear
          (xs.take (affectedChunkStart p gear xs k))).cur }
      (origPre.drop (affectedChunkStart p gear xs k))).done.reverse,
    (scanConsume p gear
      { done := [],
        cur := (scanStateAfter p gear
          (xs.take (affectedChunkStart p gear xs k))).cur }
      (insPre.drop (affectedChunkStart p gear xs k))).done.reverse,
    ?_, ?_,
    affectedChunkStart_flatten_done_eq_take p gear xs k hk⟩
  · rw [hchunkOrig, hdoneOrig, List.append_assoc]
  · rw [hchunkIns, hdoneIns, List.append_assoc]

theorem cdcInsert_chunkHashes_local_of_commonCut (p : CdcParams)
    (gear : UInt8 -> UInt64) (digest : List UInt8 -> Nat)
    (xs : List UInt8) (k : Nat) (b : UInt8)
    (hk : k ≤ xs.length) (origPre insPre suf : List UInt8)
    (hxs : xs = origPre ++ suf)
    (hins : insertAt xs k b = insPre ++ suf)
    (horigCur : (scanStateAfter p gear origPre).cur = [])
    (hinsCur : (scanStateAfter p gear insPre).cur = [])
    (hcsOrig : affectedChunkStart p gear xs k ≤ origPre.length)
    (hcsIns : affectedChunkStart p gear xs k ≤ insPre.length)
    (hshift : insPre.length = origPre.length + 1) :
    ∃ (preChunks midOrig midIns : List (List UInt8)),
      (cdcChunks p gear xs).map digest =
        preChunks.map digest ++ midOrig.map digest ++
          (cdcChunks p gear suf).map digest ∧
      (cdcChunks p gear (insertAt xs k b)).map digest =
        preChunks.map digest ++ midIns.map digest ++
          (cdcChunks p gear suf).map digest ∧
      preChunks.flatten =
        xs.take (affectedChunkStart p gear xs k) := by
  obtain ⟨preChunks, midOrig, midIns, h1, h2, hflat⟩ :=
    cdcInsert_locality_of_commonCut p gear xs k b hk origPre insPre suf
      hxs hins horigCur hinsCur hcsOrig hcsIns hshift
  refine ⟨preChunks, midOrig, midIns, ?_, ?_, hflat⟩
  · rw [h1]
    simp [List.map_append, List.append_assoc]
  · rw [h2]
    simp [List.map_append, List.append_assoc]

def insertCurLength (p : CdcParams) (gear : UInt8 -> UInt64)
    (xs : List UInt8) (k : Nat) : Nat :=
  (scanStateAfter p gear (xs.take k)).cur.length

def InsertInMinZone (p : CdcParams) (gear : UInt8 -> UInt64)
    (xs : List UInt8) (k : Nat) : Prop :=
  insertCurLength p gear xs k < p.minChunk

def InsertInStrictZone (p : CdcParams) (gear : UInt8 -> UInt64)
    (xs : List UInt8) (k : Nat) : Prop :=
  p.minChunk ≤ insertCurLength p gear xs k ∧
    insertCurLength p gear xs k < p.avgChunk

def InsertInLooseZone (p : CdcParams) (gear : UInt8 -> UInt64)
    (xs : List UInt8) (k : Nat) : Prop :=
  p.avgChunk ≤ insertCurLength p gear xs k ∧
    insertCurLength p gear xs k < p.maxChunk

def InsertAtExistingBoundary (p : CdcParams) (gear : UInt8 -> UInt64)
    (xs : List UInt8) (k : Nat) : Prop :=
  (scanStateAfter p gear (xs.take k)).cur = []

def InsertBeforeForcedMaxByte (p : CdcParams) (gear : UInt8 -> UInt64)
    (xs : List UInt8) (k : Nat) : Prop :=
  insertCurLength p gear xs k + 1 = p.maxChunk

def InsertAtForcedMaxBoundary (p : CdcParams) (gear : UInt8 -> UInt64)
    (xs : List UInt8) (k : Nat) : Prop :=
  InsertAtExistingBoundary p gear xs k ∧
    ((scanStateAfter p gear (xs.take k)).done.reverse.getLast?).map
        List.length =
      some p.maxChunk

def InsertInFinalTail (p : CdcParams) (gear : UInt8 -> UInt64)
    (xs : List UInt8) (k : Nat) : Prop :=
  (scanConsume p gear
      (scanStateAfter p gear
        (xs.take (affectedChunkStart p gear xs k)))
      (xs.drop (affectedChunkStart p gear xs k))).done =
    (scanStateAfter p gear
      (xs.take (affectedChunkStart p gear xs k))).done ∧
    xs.drop (affectedChunkStart p gear xs k) ≠ []

def OddNat (n : Nat) : Prop :=
  ∃ m : Nat, n = 2 * m + 1

def InsertInOddFinalTail (p : CdcParams) (gear : UInt8 -> UInt64)
    (xs : List UInt8) (k : Nat) : Prop :=
  InsertInFinalTail p gear xs k ∧
    OddNat (xs.drop (affectedChunkStart p gear xs k)).length

theorem cdcInsert_inMinZone_prefix_eq (p : CdcParams)
    (gear : UInt8 -> UInt64) (xs : List UInt8) (k : Nat) (b : UInt8)
    (hk : k ≤ xs.length) (hz : InsertInMinZone p gear xs k) :
    ∃ preChunks tailOrig tailIns,
      cdcChunks p gear xs = preChunks ++ tailOrig ∧
      cdcChunks p gear (insertAt xs k b) = preChunks ++ tailIns ∧
      preChunks.flatten =
        xs.take (affectedChunkStart p gear xs k) :=
  cdcInsert_prefix_eq p gear xs k b hk

theorem cdcInsert_inStrictZone_prefix_eq (p : CdcParams)
    (gear : UInt8 -> UInt64) (xs : List UInt8) (k : Nat) (b : UInt8)
    (hk : k ≤ xs.length) (hz : InsertInStrictZone p gear xs k) :
    ∃ preChunks tailOrig tailIns,
      cdcChunks p gear xs = preChunks ++ tailOrig ∧
      cdcChunks p gear (insertAt xs k b) = preChunks ++ tailIns ∧
      preChunks.flatten =
        xs.take (affectedChunkStart p gear xs k) :=
  cdcInsert_prefix_eq p gear xs k b hk

theorem cdcInsert_inLooseZone_prefix_eq (p : CdcParams)
    (gear : UInt8 -> UInt64) (xs : List UInt8) (k : Nat) (b : UInt8)
    (hk : k ≤ xs.length) (hz : InsertInLooseZone p gear xs k) :
    ∃ preChunks tailOrig tailIns,
      cdcChunks p gear xs = preChunks ++ tailOrig ∧
      cdcChunks p gear (insertAt xs k b) = preChunks ++ tailIns ∧
      preChunks.flatten =
        xs.take (affectedChunkStart p gear xs k) :=
  cdcInsert_prefix_eq p gear xs k b hk

theorem cdcInsert_beforeForcedMaxByte_prefix_eq (p : CdcParams)
    (gear : UInt8 -> UInt64) (xs : List UInt8) (k : Nat) (b : UInt8)
    (hk : k ≤ xs.length) (hz : InsertBeforeForcedMaxByte p gear xs k) :
    ∃ preChunks tailOrig tailIns,
      cdcChunks p gear xs = preChunks ++ tailOrig ∧
      cdcChunks p gear (insertAt xs k b) = preChunks ++ tailIns ∧
      preChunks.flatten =
        xs.take (affectedChunkStart p gear xs k) :=
  cdcInsert_prefix_eq p gear xs k b hk

theorem affectedChunkStart_eq_of_insertAtExistingBoundary
    (p : CdcParams) (gear : UInt8 -> UInt64) (xs : List UInt8)
    (k : Nat) (hk : k ≤ xs.length)
    (hz : InsertAtExistingBoundary p gear xs k) :
    affectedChunkStart p gear xs k = k := by
  have h := scanConsume_flatten p gear initScanState (xs.take k)
  simp only [initScanState, List.reverse_nil, List.flatten_nil,
    List.nil_append] at h
  have hlen := congrArg List.length h
  simp only [List.length_append, List.length_take,
    Nat.min_eq_left hk] at hlen
  have hcur : (scanConsume p gear initScanState (xs.take k)).cur = [] := hz
  simp only [initScanState] at hcur
  rw [hcur] at hlen
  simp only [affectedChunkStart, scanStateAfter, initScanState]
  omega

theorem cdcInsert_atExistingBoundary_prefix_eq (p : CdcParams)
    (gear : UInt8 -> UInt64) (xs : List UInt8) (k : Nat) (b : UInt8)
    (hk : k ≤ xs.length) (hz : InsertAtExistingBoundary p gear xs k) :
    ∃ preChunks tailOrig tailIns,
      cdcChunks p gear xs = preChunks ++ tailOrig ∧
      cdcChunks p gear (insertAt xs k b) = preChunks ++ tailIns ∧
      preChunks.flatten = xs.take k := by
  obtain ⟨preChunks, tailOrig, tailIns, h1, h2, hflat⟩ :=
    cdcInsert_prefix_eq p gear xs k b hk
  rw [affectedChunkStart_eq_of_insertAtExistingBoundary
    p gear xs k hk hz] at hflat
  exact ⟨preChunks, tailOrig, tailIns, h1, h2, hflat⟩

theorem cdcInsert_atForcedMaxBoundary_prefix_eq (p : CdcParams)
    (gear : UInt8 -> UInt64) (xs : List UInt8) (k : Nat) (b : UInt8)
    (hk : k ≤ xs.length) (hz : InsertAtForcedMaxBoundary p gear xs k) :
    ∃ preChunks tailOrig tailIns,
      cdcChunks p gear xs = preChunks ++ tailOrig ∧
      cdcChunks p gear (insertAt xs k b) = preChunks ++ tailIns ∧
      preChunks.flatten = xs.take k ∧
      ((scanStateAfter p gear (xs.take k)).done.reverse.getLast?).map
          List.length =
        some p.maxChunk :=
  let h := cdcInsert_atExistingBoundary_prefix_eq p gear xs k b hk hz.1
  let h2 := hz.2
  match h with
  | ⟨preChunks, tailOrig, tailIns, h1, h2', hflat⟩ =>
      ⟨preChunks, tailOrig, tailIns, h1, h2', hflat, h2⟩

theorem eq_nil_of_length_eq_zero_listChunks
    (l : List (List UInt8)) (hl : l.length = 0) :
    l = [] := by
  cases l with
  | nil => rfl
  | cons y ys => simp at hl

theorem cdcInsert_inFinalTail_prefix_eq (p : CdcParams)
    (gear : UInt8 -> UInt64) (xs : List UInt8) (k : Nat) (b : UInt8)
    (hk : k ≤ xs.length) (hz : InsertInFinalTail p gear xs k) :
    ∃ preChunks tailOrig tailIns,
      cdcChunks p gear xs = preChunks ++ tailOrig ∧
      cdcChunks p gear (insertAt xs k b) = preChunks ++ tailIns ∧
      preChunks.flatten =
        xs.take (affectedChunkStart p gear xs k) ∧
      tailOrig.flatten =
        xs.drop (affectedChunkStart p gear xs k) ∧
      tailOrig.length ≤ 1 := by
  obtain ⟨hdec1, hdec2⟩ :=
    cdcInsert_prefix_decomposition p gear xs k b hk
  have hcurCs :
      (scanStateAfter p gear
        (xs.take (affectedChunkStart p gear xs k))).cur = [] :=
    scanStateAfter_take_affectedChunkStart_cur_eq_nil p gear xs k hk
  have hdoneDuring :
      (scanConsume p gear
        { done := [],
          cur := (scanStateAfter p gear
            (xs.take (affectedChunkStart p gear xs k))).cur }
        (xs.drop (affectedChunkStart p gear xs k))).done = [] := by
    have hdone := scanConsume_done_eq_append p gear
      (scanStateAfter p gear
        (xs.take (affectedChunkStart p gear xs k)))
      (xs.drop (affectedChunkStart p gear xs k))
    rw [hz.1] at hdone
    have hlen := congrArg List.length hdone
    simp only [List.length_append] at hlen
    have hzero :
        (scanConsume p gear
          { done := [],
            cur := (scanStateAfter p gear
              (xs.take (affectedChunkStart p gear xs k))).cur }
          (xs.drop (affectedChunkStart p gear xs k))).done.length = 0 := by
      omega
    exact eq_nil_of_length_eq_zero_listChunks _ hzero
  have htailLen :
      (chunksContinuing p gear
        (scanStateAfter p gear
          (xs.take (affectedChunkStart p gear xs k))).cur
        (xs.drop (affectedChunkStart p gear xs k))).length ≤ 1 := by
    simp only [chunksContinuing, chunksFromState, hdoneDuring,
      List.reverse_nil, List.nil_append]
    by_cases hc :
        (scanConsume p gear
          { done := [],
            cur := (scanStateAfter p gear
              (xs.take (affectedChunkStart p gear xs k))).cur }
          (xs.drop (affectedChunkStart p gear xs k))).cur = []
    · simp [hc]
    · simp [hc]
  have htailFlat :
      (chunksContinuing p gear
        (scanStateAfter p gear
          (xs.take (affectedChunkStart p gear xs k))).cur
        (xs.drop (affectedChunkStart p gear xs k))).flatten =
      xs.drop (affectedChunkStart p gear xs k) := by
    rw [chunksContinuing_flatten, hcurCs]
    simp
  exact ⟨(scanStateAfter p gear
      (xs.take (affectedChunkStart p gear xs k))).done.reverse,
    chunksContinuing p gear
      (scanStateAfter p gear
        (xs.take (affectedChunkStart p gear xs k))).cur
      (xs.drop (affectedChunkStart p gear xs k)),
    chunksContinuing p gear
      (scanStateAfter p gear
        (xs.take (affectedChunkStart p gear xs k))).cur
      ((insertAt xs k b).drop (affectedChunkStart p gear xs k)),
    hdec1, hdec2,
    affectedChunkStart_flatten_done_eq_take p gear xs k hk,
    htailFlat, htailLen⟩

theorem cdcInsert_inOddFinalTail_prefix_eq (p : CdcParams)
    (gear : UInt8 -> UInt64) (xs : List UInt8) (k : Nat) (b : UInt8)
    (hk : k ≤ xs.length) (hz : InsertInOddFinalTail p gear xs k) :
    ∃ preChunks tailOrig tailIns,
      cdcChunks p gear xs = preChunks ++ tailOrig ∧
      cdcChunks p gear (insertAt xs k b) = preChunks ++ tailIns ∧
      preChunks.flatten =
        xs.take (affectedChunkStart p gear xs k) ∧
      OddNat tailOrig.flatten.length ∧
      tailOrig.length ≤ 1 := by
  obtain ⟨preChunks, tailOrig, tailIns, h1, h2, hflat, htailFlat, htailLen⟩ :=
    cdcInsert_inFinalTail_prefix_eq p gear xs k b hk hz.1
  refine ⟨preChunks, tailOrig, tailIns, h1, h2, hflat, ?_, htailLen⟩
  rw [htailFlat]
  exact hz.2

theorem cdcChunks_singleton (p : CdcParams) (gear : UInt8 -> UInt64)
    (b : UInt8) :
    cdcChunks p gear [b] = [[b]] := by
  by_cases hb : cdcBoundaryHit p gear [b] = true
  · simp [cdcChunks, chunksFromState, scanConsume, scanStep,
      initScanState, hb]
  · simp [cdcChunks, chunksFromState, scanConsume, scanStep,
      initScanState, hb]

theorem cdcInsert_into_empty (p : CdcParams) (gear : UInt8 -> UInt64)
    (k : Nat) (b : UInt8) :
    insertAt [] k b = [b] ∧ cdcChunks p gear (insertAt [] k b) = [[b]] := by
  rw [insertAt_empty, cdcChunks_singleton]
  exact ⟨rfl, rfl⟩

theorem cdcInsert_into_singleton_at_head (p : CdcParams)
    (gear : UInt8 -> UInt64) (x b : UInt8) :
    insertAt [x] 0 b = [b, x] ∧
      cdcChunks p gear [x] = [[x]] ∧
      ∃ preChunks tailOrig tailIns,
        cdcChunks p gear [x] = preChunks ++ tailOrig ∧
        cdcChunks p gear (insertAt [x] 0 b) =
          preChunks ++ tailIns ∧
        preChunks.flatten =
          [x].take (affectedChunkStart p gear [x] 0) := by
  refine ⟨rfl, cdcChunks_singleton p gear x, ?_⟩
  exact cdcInsert_prefix_eq p gear [x] 0 b (by simp)

theorem cdcInsert_into_singleton_at_end (p : CdcParams)
    (gear : UInt8 -> UInt64) (x b : UInt8) :
    insertAt [x] 1 b = [x, b] ∧
      cdcChunks p gear [x] = [[x]] ∧
      ∃ preChunks tailOrig tailIns,
        cdcChunks p gear [x] = preChunks ++ tailOrig ∧
        cdcChunks p gear (insertAt [x] 1 b) =
          preChunks ++ tailIns ∧
        preChunks.flatten =
          [x].take (affectedChunkStart p gear [x] 1) := by
  refine ⟨rfl, cdcChunks_singleton p gear x, ?_⟩
  exact cdcInsert_prefix_eq p gear [x] 1 b (by simp)

theorem cdcInsert_at_end_onlyFinalChunkAffected (p : CdcParams)
    (gear : UInt8 -> UInt64) (xs : List UInt8) (b : UInt8) :
    insertAt xs xs.length b = xs ++ [b] ∧
      ∃ preChunks tailOrig tailIns,
        cdcChunks p gear xs = preChunks ++ tailOrig ∧
        cdcChunks p gear (insertAt xs xs.length b) =
          preChunks ++ tailIns ∧
        preChunks.flatten =
          xs.take (affectedChunkStart p gear xs xs.length) := by
  refine ⟨insertAt_of_length_le xs _ b (Nat.le_refl _), ?_⟩
  exact cdcInsert_prefix_eq p gear xs xs.length b (Nat.le_refl _)

theorem cdcInsert_beyond_length_eq_append (xs : List UInt8) (k : Nat)
    (b : UInt8) (hk : xs.length ≤ k) :
    insertAt xs k b = xs ++ [b] :=
  insertAt_of_length_le xs k b hk

theorem cdcInsert_noCommonCut_counterexample_exists :
    ∃ (p : CdcParams) (gear : UInt8 -> UInt64) (xs : List UInt8)
        (b : UInt8) (k : Nat),
      p.Valid ∧ k ≤ xs.length ∧
      xs.drop (affectedChunkStart p gear xs k) ≠ [] ∧
      ∀ origPre insPre suf : List UInt8,
        xs = origPre ++ suf → insertAt xs k b = insPre ++ suf →
        affectedChunkStart p gear xs k ≤ origPre.length →
        origPre.length < xs.length →
        (scanStateAfter p gear origPre).cur = [] →
        ¬ (scanStateAfter p gear insPre).cur = [] := by
  refine ⟨{ minChunk := 2, avgChunk := 2, maxChunk := 4, strictMod := 1,
            looseMod := 1 },
    fun _ => 0, [0, 0], 1, 0, by simp [CdcParams.Valid], by decide, by decide, ?_⟩
  intro origPre insPre suf hxs hins _ha hlt horig
  have hlenOrig : origPre.length + suf.length = 2 := by
    have h := congrArg List.length hxs
    simp at h
    omega
  have hlenIns : insPre.length + suf.length = 3 := by
    have h := congrArg List.length hins
    simp [insertAt] at h
    omega
  have hinsLen : insPre.length = origPre.length + 1 := by omega
  have horigEq : origPre = ([0, 0] : List UInt8).take origPre.length := by
    have h1 : (origPre ++ suf).take origPre.length = origPre := by
      rw [List.take_append_of_le_length (Nat.le_refl _),
        List.take_of_length_le (Nat.le_refl _)]
    rw [← hxs] at h1
    exact h1.symm
  have hinsEq : insPre = (insertAt [0, 0] 0 1).take insPre.length := by
    have h1 : (insPre ++ suf).take insPre.length = insPre := by
      rw [List.take_append_of_le_length (Nat.le_refl _),
        List.take_of_length_le (Nat.le_refl _)]
    rw [← hins] at h1
    exact h1.symm
  by_cases h0 : origPre.length = 0
  · have hinsEq1 : insPre = [1] := by
      have hl : insPre.length = 1 := by omega
      rw [hinsEq, hl]
      simp [insertAt]
    rw [hinsEq1]
    decide
  · have h1len : origPre.length = 1 := by
      have hlt2 : origPre.length < 2 := by
        simpa using hlt
      omega
    exfalso
    have horigEq1 : origPre = [0] := by
      calc origPre = ([0, 0] : List UInt8).take origPre.length := horigEq
        _ = ([0, 0] : List UInt8).take 1 :=
            congrArg (fun n : Nat => ([0, 0] : List UInt8).take n) h1len
        _ = [0] := rfl
    rw [horigEq1] at horig
    have hcur : (scanStateAfter
          { minChunk := 2, avgChunk := 2, maxChunk := 4, strictMod := 1,
            looseMod := 1 }
          (fun _ => 0) [0]).cur = [0] := by
      decide
    rw [hcur] at horig
    simp at horig

def encodeNat32LE (n : Nat) : List UInt8 :=
  [UInt8.ofNat (n % 256), UInt8.ofNat ((n / 256) % 256),
    UInt8.ofNat ((n / 65536) % 256), UInt8.ofNat ((n / 16777216) % 256)]

def decodeNat32LE : List UInt8 -> Nat
  | b0 :: b1 :: b2 :: b3 :: _ =>
      b0.toNat + b1.toNat * 256 + b2.toNat * 256 ^ 2 +
        b3.toNat * 256 ^ 3
  | _ => 0

theorem decodeNat32LE_encodeNat32LE (n : Nat) (hn : n < 2 ^ 32) :
    decodeNat32LE (encodeNat32LE n) = n := by
  simp [decodeNat32LE, encodeNat32LE, UInt8.toNat_ofNat]
  omega

def encodeFrame (chunk : List UInt8) : List UInt8 :=
  encodeNat32LE chunk.length ++ chunk

def decodeFrames : List UInt8 -> Option (List (List UInt8))
  | [] => some []
  | b0 :: b1 :: b2 :: b3 :: rest =>
      if rest.length < decodeNat32LE [b0, b1, b2, b3] then none
      else (decodeFrames (rest.drop (decodeNat32LE [b0, b1, b2, b3]))).map
        (fun chunks => (rest.take (decodeNat32LE [b0, b1, b2, b3])) ::
          chunks)
  | _ => none
termination_by bs => bs.length
decreasing_by
  simp only [List.length_drop, List.length_cons]
  omega

theorem decodeFrames_cons4 (b0 b1 b2 b3 : UInt8) (rest : List UInt8) :
    decodeFrames (b0 :: b1 :: b2 :: b3 :: rest) =
      if rest.length < decodeNat32LE [b0, b1, b2, b3] then none
      else (decodeFrames
          (rest.drop (decodeNat32LE [b0, b1, b2, b3]))).map
        (fun chunks => (rest.take (decodeNat32LE [b0, b1, b2, b3])) ::
          chunks) := by
  simp only [decodeFrames]

theorem decodeFrames_nil :
    decodeFrames ([] : List UInt8) = some [] := by
  simp only [decodeFrames]

theorem decodeFrames_encodeFrames (chunks : List (List UInt8))
    (h : ∀ c ∈ chunks, c.length < 2 ^ 32) :
    decodeFrames (chunks.flatMap encodeFrame) = some chunks := by
  induction chunks with
  | nil =>
      show decodeFrames ([] : List UInt8) = some []
      exact decodeFrames_nil
  | cons c cs ih =>
      have hc : c.length < 2 ^ 32 := h c (by simp)
      have hcs : decodeFrames (cs.flatMap encodeFrame) = some cs :=
        ih (fun x hx => h x (List.mem_cons_of_mem c hx))
      have hdec :
          decodeNat32LE
              [UInt8.ofNat (c.length % 256),
                UInt8.ofNat ((c.length / 256) % 256),
                UInt8.ofNat ((c.length / 65536) % 256),
                UInt8.ofNat ((c.length / 16777216) % 256)] =
            c.length :=
        decodeNat32LE_encodeNat32LE c.length hc
      simp only [List.flatMap_cons, encodeFrame, encodeNat32LE,
        List.append_assoc, List.cons_append]
      rw [decodeFrames_cons4, hdec]
      have hnotlt : ¬ (c ++ cs.flatMap encodeFrame).length < c.length := by
        simp [List.length_append]
      have htake :
          (c ++ cs.flatMap encodeFrame).take c.length = c := by
        simp
      have hdrop :
          (c ++ cs.flatMap encodeFrame).drop c.length =
            cs.flatMap encodeFrame := by
        simp
      simp [hnotlt, htake, hdrop, hcs]

theorem decodeFrames_encodeFrame (c : List UInt8)
    (hc : c.length < 2 ^ 32) :
    decodeFrames (encodeFrame c) = some [c] := by
  have h := decodeFrames_encodeFrames [c] (by simp [hc])
  simpa using h

theorem sealRestore_frameCodec_roundtrip_of_maxChunk_lt (p : CdcParams)
    (gear : UInt8 -> UInt64) (hp : p.Valid) (hmax : p.maxChunk < 2 ^ 32)
    (xs : List UInt8) :
    (decodeFrames ((cdcChunks p gear xs).flatMap encodeFrame)).map
        List.flatten =
      some xs := by
  have hbound : ∀ c ∈ cdcChunks p gear xs, c.length < 2 ^ 32 := by
    intro c hc
    have hle := cdcChunks_allChunk_length_le_max p gear hp xs c hc
    omega
  rw [decodeFrames_encodeFrames _ hbound]
  simp [cdcChunks_flatten]

def CollisionResistant (securityBits : Nat)
    (digest : List UInt8 -> Nat) : Prop :=
  (∀ chunk, digest chunk < 2 ^ securityBits) ∧ Function.Injective digest

theorem dedup_chunkHash_eq_imp_content_eq (securityBits : Nat)
    (digest : List UInt8 -> Nat)
    (hCR : CollisionResistant securityBits digest)
    (x y : List UInt8) (h : digest x = digest y) :
    x = y :=
  hCR.2 h

theorem dedup_content_eq_imp_chunkHash_eq (digest : List UInt8 -> Nat)
    (x y : List UInt8) (h : x = y) :
    digest x = digest y := by
  rw [h]

theorem blake3Dedup_hashEq_imp_contentEq (blake3Digest : List UInt8 -> Nat)
    (h256 : CollisionResistant 256 blake3Digest)
    (x y : List UInt8) (h : blake3Digest x = blake3Digest y) :
    x = y :=
  dedup_chunkHash_eq_imp_content_eq 256 blake3Digest h256 x y h

theorem blake3Digest_lt_two_pow_256 (blake3Digest : List UInt8 -> Nat)
    (h256 : CollisionResistant 256 blake3Digest)
    (chunk : List UInt8) :
    blake3Digest chunk < 2 ^ 256 :=
  h256.1 chunk

def verifyChunk (digest : List UInt8 -> Nat) (expected : Nat)
    (chunk : List UInt8) : Bool :=
  digest chunk == expected

theorem verifyChunk_eq_true_iff (digest : List UInt8 -> Nat)
    (expected : Nat) (chunk : List UInt8) :
    verifyChunk digest expected chunk = true ↔
      digest chunk = expected := by
  simp [verifyChunk]

theorem verifyChunk_rejects_of_digest_ne (digest : List UInt8 -> Nat)
    (expected : Nat) (chunk : List UInt8)
    (h : digest chunk ≠ expected) :
    verifyChunk digest expected chunk = false := by
  simp [verifyChunk, h]

theorem verifyChunk_rejects_any_difference_of_collisionResistant
    (securityBits : Nat) (digest : List UInt8 -> Nat)
    (hCR : CollisionResistant securityBits digest)
    (chunk tampered : List UInt8) (hne : tampered ≠ chunk) :
    verifyChunk digest (digest chunk) tampered = false :=
  verifyChunk_rejects_of_digest_ne digest (digest chunk) tampered
    (fun heq => hne (hCR.2 heq))

def withByte : List UInt8 -> Nat -> UInt8 -> List UInt8
  | [], _, _ => []
  | _ :: xs, 0, b => b :: xs
  | x :: xs, n + 1, b => x :: withByte xs n b

theorem withByte_length (xs : List UInt8) (i : Nat) (b : UInt8) :
    (withByte xs i b).length = xs.length := by
  induction xs generalizing i with
  | nil => rfl
  | cons x xs ih =>
      cases i with
      | zero => rfl
      | succ n =>
          show (x :: withByte xs n b).length = (x :: xs).length
          simp [ih]

theorem withByte_lookup_eq (xs : List UInt8) (i : Nat) (b : UInt8)
    (hi : i < xs.length) :
    (withByte xs i b)[i]? = some b := by
  induction xs generalizing i with
  | nil =>
      simp at hi
  | cons x xs ih =>
      cases i with
      | zero => rfl
      | succ n =>
          have hi' : n < xs.length := by
            simpa using hi
          show (x :: withByte xs n b)[n + 1]? = some b
          simp [ih n hi']

theorem withByte_ne_of_byte_ne (xs : List UInt8) (i : Nat)
    (b orig : UInt8) (hi : i < xs.length)
    (hget : xs[i]? = some orig) (hb : b ≠ orig) :
    withByte xs i b ≠ xs := by
  intro heq
  have h1 := congrArg (fun l : List UInt8 => l[i]?) heq
  rw [withByte_lookup_eq xs i b hi, hget] at h1
  exact hb (Option.some.inj h1)

theorem verifyChunk_rejects_singleByteTamper_of_collisionResistant
    (securityBits : Nat) (digest : List UInt8 -> Nat)
    (hCR : CollisionResistant securityBits digest)
    (xs : List UInt8) (i : Nat) (b orig : UInt8)
    (hi : i < xs.length) (hget : xs[i]? = some orig)
    (hb : b ≠ orig) :
    verifyChunk digest (digest xs) (withByte xs i b) = false :=
  verifyChunk_rejects_any_difference_of_collisionResistant
    securityBits digest hCR xs (withByte xs i b)
    (withByte_ne_of_byte_ne xs i b orig hi hget hb)

end CdcSeal
