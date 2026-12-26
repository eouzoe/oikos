import sys
import unittest
from collections import Counter
from dataclasses import dataclass, replace
from pathlib import Path

SPEC_VERSION = "v1.2"
SPEC_URL = "https://slsa.dev/spec/v1.2/"
BUILD_REQUIREMENTS_URL = "https://slsa.dev/spec/v1.2/build-requirements"
SOURCE_REQUIREMENTS_URL = "https://slsa.dev/spec/v1.2/source-requirements"
BUILD_BASICS_URL = "https://slsa.dev/spec/v1.2/build-track-basics"
LEGACY_REQUIREMENTS_URL = "https://slsa.dev/spec/v0.1/requirements"
LEGACY_FUTURE_URL = "https://slsa.dev/spec/v1.2/future-directions"
OFFICIAL_BUILD_COUNT = 8
OFFICIAL_SOURCE_COUNT = 14
OFFICIAL_SOURCE_L1_L2_COUNT = 11
OFFICIAL_LEGACY_L4_COUNT = 4
OFFICIAL_TOTAL_COUNT = OFFICIAL_BUILD_COUNT + OFFICIAL_SOURCE_COUNT + OFFICIAL_LEGACY_L4_COUNT
UNRESOLVED_TERMS = ("CDI",)
SATISFIED = "已滿足"
PARTIAL = "部分"
UNSATISFIED = "未滿足"


@dataclass(frozen=True)
class Requirement:
    requirement_id: str
    track: str
    excerpt: str
    evidence: str
    status: str
    gap_path: str
    checks: tuple = ()


REQUIREMENTS = (
    Requirement(
        "B-P01",
        "Build L1-L3",
        "Producer MUST select a build platform capable of reaching the desired SLSA Build Level",
        ".github/workflows/ci.yml:31 為 ubuntu-latest hosted runner，:36 checkout 已釘版，:55 以 nix-build 建 systems；惟無能自產 L2/L3 signed provenance 的 builder，且 bootstrap.sh:169 允許本機 nix-build homes",
        PARTIAL,
        "僅以能自產 signed provenance 的 hosted builder 作為發布建置路徑，本機建置不得作為發布產物來源",
        ((".github/workflows/ci.yml", 31, "runs-on: ubuntu-latest"), ("bootstrap.sh", 169, "nix-build")),
    ),
    Requirement(
        "B-P02",
        "Build L1-L3",
        "Producer MUST build in a consistent manner such that verifiers can form expectations about the build process",
        "devenv.nix:71 systems 定義與 devenv.nix 內 runTasks 定義皆在版本庫；.github/workflows/ci.yml 以固定 devenv build 命令建 systems、rollouts、vms；查證 rg -n 'devenv build outputs.systems' .github/workflows/ci.yml",
        SATISFIED,
        "已滿足，維持 devenv.nix outputs 與 CI 命令為單一建置定義",
        (("devenv.nix", 71, 'name = "systems-${name}"'), (".github/workflows/ci.yml", 63, "devenv build outputs.systems-agent-001")),
    ),
    Requirement(
        "B-P03",
        "Build L1-L3",
        "Producer MUST distribute provenance to artifact consumers",
        ".github/workflows/ci.yml:69 僅 cachix push systems 產物，:260 至 :261 上傳 activation pointer；:258 明示 MINISIGN_SECRET_KEY 缺席時發布 unsigned activation pointer；無 SLSA provenance 隨產物分發",
        UNSATISFIED,
        "在 CI 產生並隨產物或發布頁分發 provenance，每項發布產物皆附可驗證的 provenance",
        ((".github/workflows/ci.yml", 69, "cachix push"), (".github/workflows/ci.yml", 258, "publishing unsigned activation pointer")),
    ),
    Requirement(
        "B-E01",
        "Build L1-L3",
        "Build process MUST generate provenance that unambiguously identifies the output package by cryptographic digest and describes how it was produced",
        "pkgs/oikos-run-task.nix:445 record.json 含 env_digest 與 outputHash 等執行記錄，crates/oikos-bundle/src/main.rs:1206 manifest 含 version_refs；惟 systems 與 homes 等發布產物無對應 build provenance 檔",
        PARTIAL,
        "為每項發布產物產生含產物 digest、builder 身分、buildDefinition 與 resolvedDependencies 的 provenance",
        (("crates/oikos-bundle/src/main.rs", 1206, "version_refs: refs,"), ("pkgs/oikos-run-task.nix", 445, "env_digest: $env_digest")),
    ),
    Requirement(
        "B-E02",
        "Build L1-L3",
        "Consumers MUST be able to validate authenticity by verifying the digital signature of the provenance attestation",
        ".github/workflows/ci.yml:253 minisign 僅在 MINISIGN_SECRET_KEY 存在時簽 activation pointer，:258 缺席即 unsigned；crates/oikos-bundle/src/main.rs:1231 bundle crypto mode 為明文，無 provenance 簽章",
        UNSATISFIED,
        "以 builder 控制平面私鑰或透明度日誌機制簽署每份 provenance，消費者端強制驗章",
        ((".github/workflows/ci.yml", 258, "publishing unsigned activation pointer"), ("crates/oikos-bundle/src/main.rs", 1231, 'mode: "plaintext"')),
    ),
    Requirement(
        "B-E03",
        "Build L1-L3",
        "Provenance MUST be strongly resistant to forgery by tenants; signing secret MUST NOT be accessible to user-defined build steps",
        "無 provenance 簽署私鑰的隔離設計；.github/workflows/ci.yml:249 至 :253 簽章金鑰由 secret 檔寫入同一 publish job 後執行 minisign，與建置步驟同屬一個 job 環境",
        UNSATISFIED,
        "簽署改由獨立控制平面服務執行，金鑰不得進入使用者建置步驟環境，並記錄至 provenance",
        ((".github/workflows/ci.yml", 249, "MINISIGN_SECRET_KEY"),),
    ),
    Requirement(
        "B-I01",
        "Build L1-L3",
        "All build steps ran using a hosted build platform, not on an individual workstation",
        ".github/workflows/ci.yml:31 的發布與檢查 job 為 hosted runner；惟 pkgs/oikos-push-cache.nix:18 可在本機 nix-build systems 後推 cache，bootstrap.sh:169 亦在本機建置 homes，發布路徑未強制僅 hosted",
        PARTIAL,
        "發布產物僅接受 hosted builder 產出，停用或標記本機建置的發布路徑",
        ((".github/workflows/ci.yml", 31, "runs-on: ubuntu-latest"), ("pkgs/oikos-push-cache.nix", 18, "nix-build --no-out-link -A systems.")),
    ),
    Requirement(
        "B-I02",
        "Build L1-L3",
        "Build steps ran in an isolated ephemeral environment; builds MUST NOT influence one another or persist into subsequent builds",
        "shared/task-guest.nix:55 hypervisor 為 firecracker，:56 microvm.interfaces 為空，pkgs/oikos-run-task.nix:159 每次執行先 rm -rf instance_dir，屬任務執行隔離證據；惟 Build 平台本身的隔離、cache poisoning 防護與 externalParameters 記錄無自有證據，CI 並使用 .github/workflows/ci.yml:23 magic cache",
        PARTIAL,
        "記錄 builder 的 ephemeral 與 cache 隔離機制至 provenance，並證明 cache 產出與不使用 cache 相同",
        (("shared/task-guest.nix", 56, "microvm.interfaces = [ ]"), ("pkgs/oikos-run-task.nix", 159, 'rm -rf "$imported_dir" "$instance_dir"'), (".github/workflows/ci.yml", 23, "magic-nix-cache-action")),
    ),
    Requirement(
        "S-O01",
        "Source L1-L4",
        "Organization MUST select an SCS capable of reaching their desired SLSA Source Level",
        "gh repo view --json nameWithOwner,url 回 eouzoe/oikos 與 https://github.com/eouzoe/oikos；.github/workflows/ci.yml:3 至 :4 以 push 與 pull_request 觸發，惟 rulesets 為空陣列，SCS 組態未登錄於版本庫",
        PARTIAL,
        "以版本庫內組態或可查 SCS 設定證明所選 SCS 能達目標 Source 等級",
        ((".github/workflows/ci.yml", 4, "pull_request:"),),
    ),
    Requirement(
        "S-O02",
        "Source L1-L4",
        "Organization MUST configure access controls and enforce history; tags MUST NOT be moved or deleted",
        "查證 gh api repos/eouzoe/oikos/branches/master/protection 回 allow_force_pushes=false 與 allow_deletions=false，惟 enforce_admins=false、required_signatures.enabled=false；tags 保護無 gh api 證據",
        PARTIAL,
        "啟用管理員強制適用與簽章要求，另加 tag 保護規則並留存查證輸出",
        (),
    ),
    Requirement(
        "S-O03",
        "Source L1-L4",
        "Expunging content MUST be only for legal or privacy compliance, with a documented Safe Expunging Process",
        "查證 rg -n -i expung . 回無結果，版本庫無安全 expunge 文件、觸發者或 log 政策",
        UNSATISFIED,
        "文件化 expunge 流程，限定法律與隱私事由，觸發需 Administrator 加另一 trusted person 並留 log",
        (),
    ),
    Requirement(
        "S-O04",
        "Source L1-L4",
        "Organization MUST provide evidence of continuous enforcement via technical controls and document their meaning",
        "查證 gh api protection 回 required_status_checks strict=true 且 contexts 為 check 與 perf，.github/workflows/ci.yml:44 執行 formal 單元測試；惟 density、egress、migrate 等 job 非 required，且無控制意涵文件與 VSA",
        PARTIAL,
        "將必要技術控制列為 required，並文件化控制意涵、出處與 provenance 中的證據位置",
        ((".github/workflows/ci.yml", 44, "unittest discover -s formal"),),
    ),
    Requirement(
        "S-C01",
        "Source L1-L4",
        "Repository ID MUST be uniquely identifiable within the SCS with a stable locator such as a URI",
        "README.md:27 git clone https://github.com/eouzoe/oikos；查證 gh repo view 回 url 為 https://github.com/eouzoe/oikos",
        SATISFIED,
        "已滿足，維持 repo URI 為穩定識別",
        (("README.md", 27, "https://github.com/eouzoe/oikos"),),
    ),
    Requirement(
        "S-C02",
        "Source L1-L4",
        "Revision ID MUST be uniquely identifiable; a content digest such as a git commit needs nothing more",
        "bootstrap.sh:16 OIKOS_REPO_COMMIT 釘版 commit 雜湊，:135 以該 commit 下載 archive；查證 git rev-parse HEAD 回完整 commit SHA",
        SATISFIED,
        "已滿足，維持以 git commit SHA 為 revision 識別",
        (("bootstrap.sh", 16, "OIKOS_REPO_COMMIT="),),
    ),
    Requirement(
        "S-C03",
        "Source L1-L4",
        "SCS MUST provide tooling to display changes in human readable form such as diffs",
        ".github/workflows/ci.yml:4 pull_request 觸發代表 SCS 側有 PR 介面，惟版本庫內無 diff 展示或審查介面證據，GitHub 外部能力未以查證命令留存",
        PARTIAL,
        "以 gh pr diff 或 SCS API 查證輸出證明任一變更皆可讀取完整 diff",
        ((".github/workflows/ci.yml", 4, "pull_request:"),),
    ),
    Requirement(
        "S-C04",
        "Source L1-L4",
        "SCS MUST generate a Source Verification Summary Attestation for any revision at Level 1 or above",
        "查證 rg -n verification_summary 與 SLSA_SOURCE 回無結果，CI 亦無 Source VSA 產生步驟",
        UNSATISFIED,
        "由 SCS 或授權發行者為每項 revision 發行 Source VSA 並供消費者取得",
        (),
    ),
    Requirement(
        "S-C05",
        "Source L1-L4",
        "SCS MUST record all changes to Named References; a branch may only move to a descendant revision",
        "查證 gh api protection 回 allow_force_pushes=false，GitHub 記錄分支異動；惟 enforce_admins=false，管理員仍可繞過，且無 ancestor-only 的 oikos 自有執行證據",
        PARTIAL,
        "啟用 enforce_admins 並以 SCS 規則禁止 force push，留存 Named Reference 異動紀錄",
        (),
    ),
    Requirement(
        "S-C06",
        "Source L1-L4",
        "For each claimed control, continuity MUST be established and tracked from a specific start revision",
        "查證 gh api protection 僅顯示目前 required checks 為 check 與 perf，無控制起始 revision、連續性中斷或重新建立的紀錄，亦無 Source VSA",
        UNSATISFIED,
        "為每項聲稱控制登錄起始 revision 並追蹤連續性，中斷時自新 revision 重新建立",
        (),
    ),
    Requirement(
        "S-C07",
        "Source L1-L4",
        "SCS MUST provide identity management; activities SHOULD be attributed to authenticated identities",
        "查證 gh api protection 回 required_signatures.enabled=false 與 enforce_admins=false，版本庫無 CODEOWNERS；GitHub 身分存在但未強制完整歸屬",
        PARTIAL,
        "強制簽章與管理員適用，藉 SCS 身分管理歸屬每項敏感動作至已驗證身分",
        (),
    ),
    Requirement(
        "S-C08",
        "Source L1-L4",
        "SCS MUST document Source Provenance format and intent, created contemporaneously with the branch update",
        "查證 rg -n Source Provenance 回無結果；無 oikos 自訂 Source Provenance 格式文件或同時產生的 attestations",
        UNSATISFIED,
        "文件化 Source Provenance 格式與用途，並於分支更新同時產生且供授權消費者取得",
        (),
    ),
    Requirement(
        "S-C09",
        "Source L1-L4",
        "SCS MUST provide Protected Named References and record enforced controls in contemporaneous attestations",
        "查證 gh api protection 有 master 的 required checks，惟 gh api repos/eouzoe/oikos/rulesets 回空陣列，無以 ruleset 登錄的技術控制，亦無 attestation 記錄控制",
        PARTIAL,
        "以 ruleset 明確保護分支與 tags，並將強制控制記錄於對應 revision 的 attestations",
        (),
    ),
    Requirement(
        "S-C10",
        "Source L1-L4",
        "Changes in protected branches MUST be agreed to by two or more trusted persons prior to submission",
        "查證 gh api protection 與 rulesets：protection 無 required_pull_request_reviews 欄位，rulesets 為空陣列，enforce_admins=false，CODEOWNERS 不存在；兩人審查未被 SCS 強制",
        UNSATISFIED,
        "於 ruleset 要求不同 trusted person 的審查批准，final revision 批准後才可合併，並啟用 enforce_admins",
        (),
    ),
    Requirement(
        "L-B01",
        "Legacy Build L4",
        "Pinned dependencies guarantee each build runs on exactly the same set of inputs",
        "npins/sources.json:12 與 :25 釘版 revision，:34 釘版 nixpkgs hash，CI actions 皆為完整 SHA；惟 .github/workflows/ci.yml:253 nix run nixpkgs 的 minisign 未在本庫釘版，屬未釘版輸入",
        PARTIAL,
        "所有外部輸入皆改用本庫釘版來源，消除未釘版的 nixpkgs 解析",
        (("npins/sources.json", 12, "9119e111003c5f7bacaf5c51e554f93d8c32f1f1"), (".github/workflows/ci.yml", 253, "nix run nixpkgs")),
    ),
    Requirement(
        "L-B02",
        "Legacy Build L4",
        "Hermetic builds guarantee no extraneous dependencies are used; build steps run with no network access",
        "npins/sources.json:34 以 hash 釘版 nixpkgs，nix derivation 宣告輸入；惟 .github/workflows/ci.yml:23 與 :46 使用 magic cache 自行 substitution，bootstrap.sh:43 以 curl 下載 nix-portable，CI 建置步驟亦未證明無網路",
        PARTIAL,
        "建置步驟禁網且所有 artifact 於受信控制平面預先以 immutable reference 取得並驗 hash",
        (("npins/sources.json", 34, "sha256-OOOk"), ("bootstrap.sh", 43, "curl -fsSL"), (".github/workflows/ci.yml", 23, "magic-nix-cache-action")),
    ),
    Requirement(
        "L-B03",
        "Legacy Build L4",
        "All dependencies listed in the provenance enable downstream verifiers to recursively apply SLSA",
        "crates/oikos-bundle/src/main.rs:1245 manifest 列 chunks，lib.nix:46 以排序後 closure store-paths 計算 env_digest；惟發布產物 provenance 未列全部 build 依賴與 resolvedDependencies",
        PARTIAL,
        "於 build provenance 完整列入所有 build 依賴的 digest 與來源，可供遞迴驗證",
        (("crates/oikos-bundle/src/main.rs", 1245, "chunks: chunk_infos,"), ("lib.nix", 46, "closureInfo}/store-paths")),
    ),
    Requirement(
        "L-B04",
        "Legacy Build L4",
        "Reproducible builds enable other build platforms to corroborate the provenance",
        ".github/workflows/ci.yml:152 對 seed.bundle 執行 verify，:170 至 :173 以樹雜湊比對跨機 restore 結果；Apeiron README.md:69 主張五次相同輸入產生相同 hash，惟 :97 亦承認 kernel 未 content-address 化；oikos 系統產物無雙建置 bit-for-bit 比對證據",
        PARTIAL,
        "對 systems 與 homes 執行獨立雙建置比對並將結果與證明寫入 provenance",
        ((".github/workflows/ci.yml", 152, "verify seed-bundle"),),
    ),
)


def repo_root():
    return Path(__file__).resolve().parent.parent


def row_check_failures(row, root):
    failures = []
    for relative_path, line_number, needle in row.checks:
        target = root / relative_path
        if not target.is_file():
            failures.append(relative_path + " 不存在")
            continue
        lines = target.read_text(encoding="utf-8").splitlines()
        if line_number < 1 or line_number > len(lines):
            failures.append(relative_path + ":" + str(line_number) + " 超出檔案範圍")
            continue
        if needle not in lines[line_number - 1]:
            failures.append(relative_path + ":" + str(line_number) + " 未含查證字串")
    return tuple(failures)


def evaluate(rows, root):
    evaluated = []
    for row in rows:
        if row.status != SATISFIED:
            evaluated.append(row)
            continue
        failures = row_check_failures(row, root)
        if not failures:
            evaluated.append(row)
            continue
        evaluated.append(
            replace(
                row,
                status=PARTIAL,
                evidence=row.evidence + "；查證失敗已降級：" + "；".join(failures),
                gap_path=row.gap_path + "；原已滿足主張因查證失敗降級，須修復證據後再評級",
            )
        )
    return tuple(evaluated)


def clean_cell(value):
    return str(value).replace("|", "/").replace("\n", " ").replace("\r", " ")


def render(rows):
    counts = Counter(row.status for row in rows)
    lines = [
        "SLSA 規範版本：" + SPEC_VERSION + "（current，Approved）",
        "規範入口：" + SPEC_URL,
        "Build 要求：" + BUILD_REQUIREMENTS_URL,
        "Source 要求：" + SOURCE_REQUIREMENTS_URL,
        "Build 概覽：" + BUILD_BASICS_URL,
        "Legacy L4 依據：" + LEGACY_REQUIREMENTS_URL + " 與 " + LEGACY_FUTURE_URL,
        "未檢出縮寫：" + "、".join(UNRESOLVED_TERMS) + "（slsa.dev v1.2 Build 與 Source 要求表及 v0.1 要求表均無此條目，未計入官方條數）",
        "計數規則：Build " + str(OFFICIAL_BUILD_COUNT) + " 條加 Source " + str(OFFICIAL_SOURCE_COUNT) + " 條加 Legacy Build L4 候補 " + str(OFFICIAL_LEGACY_L4_COUNT) + " 條，共 " + str(OFFICIAL_TOTAL_COUNT) + " 條",
        "Source 子集說明：Source 14 條含 L1 至 L2 適用 " + str(OFFICIAL_SOURCE_L1_L2_COUNT) + " 條，另含 L3 與 L4 的 Continuous technical controls、Protected Named References、Two-party review 三條",
        "統計：總數 " + str(len(rows)) + "，已滿足 " + str(counts[SATISFIED]) + "，部分 " + str(counts[PARTIAL]) + "，未滿足 " + str(counts[UNSATISFIED]),
        "| requirement_id | 軌道 | 官方原文要點 | oikos 現況證據 | 差距等級 | 補齊路徑 |",
        "|---|---|---|---|---|---|",
    ]
    for row in rows:
        lines.append(
            "| "
            + " | ".join(
                clean_cell(value)
                for value in (
                    row.requirement_id,
                    row.track,
                    row.excerpt,
                    row.evidence,
                    row.status,
                    row.gap_path,
                )
            )
            + " |"
        )
    return "\n".join(lines)


class OfficialCountTests(unittest.TestCase):
    def test_official_counts_sum_to_total(self):
        self.assertEqual(OFFICIAL_BUILD_COUNT, 8)
        self.assertEqual(OFFICIAL_SOURCE_COUNT, 14)
        self.assertEqual(OFFICIAL_SOURCE_L1_L2_COUNT, 11)
        self.assertEqual(OFFICIAL_LEGACY_L4_COUNT, 4)
        self.assertEqual(OFFICIAL_TOTAL_COUNT, 26)
        self.assertEqual(OFFICIAL_BUILD_COUNT + OFFICIAL_SOURCE_COUNT + OFFICIAL_LEGACY_L4_COUNT, OFFICIAL_TOTAL_COUNT)

    def test_requirement_list_matches_official_counts_by_track(self):
        self.assertEqual(len(REQUIREMENTS), OFFICIAL_TOTAL_COUNT)
        self.assertEqual(len([row for row in REQUIREMENTS if row.track.startswith("Build")]), OFFICIAL_BUILD_COUNT)
        self.assertEqual(len([row for row in REQUIREMENTS if row.track.startswith("Source")]), OFFICIAL_SOURCE_COUNT)
        self.assertEqual(len([row for row in REQUIREMENTS if row.track.startswith("Legacy")]), OFFICIAL_LEGACY_L4_COUNT)

    def test_requirement_ids_are_unique(self):
        ids = [row.requirement_id for row in REQUIREMENTS]
        self.assertEqual(len(ids), len(set(ids)))

    def test_named_official_items_are_present(self):
        excerpts = " ".join(row.excerpt for row in REQUIREMENTS)
        for needle in ("Hermetic", "isolated ephemeral", "digital signature", "two or more trusted persons", "Pinned dependencies", "Reproducible builds"):
            self.assertIn(needle, excerpts)


class EvidenceTests(unittest.TestCase):
    def test_every_row_has_excerpt_evidence_status_and_gap_path(self):
        for row in REQUIREMENTS:
            with self.subTest(row_id=row.requirement_id):
                self.assertTrue(row.excerpt.strip())
                self.assertTrue(row.evidence.strip())
                self.assertTrue(row.gap_path.strip())
                self.assertIn(row.status, (SATISFIED, PARTIAL, UNSATISFIED))

    def test_status_counts_sum_to_official_total(self):
        counts = Counter(row.status for row in REQUIREMENTS)
        self.assertEqual(sum(counts.values()), OFFICIAL_TOTAL_COUNT)
        self.assertEqual(counts[SATISFIED], 3)
        self.assertEqual(counts[PARTIAL], 15)
        self.assertEqual(counts[UNSATISFIED], 8)

    def test_satisfied_rows_have_resolvable_checks_in_repo(self):
        root = repo_root()
        for row in REQUIREMENTS:
            if row.status != SATISFIED:
                continue
            with self.subTest(row_id=row.requirement_id):
                self.assertTrue(row.checks)
                self.assertEqual(row_check_failures(row, root), ())

    def test_all_declared_file_checks_resolve_in_repo(self):
        root = repo_root()
        for row in REQUIREMENTS:
            with self.subTest(row_id=row.requirement_id):
                self.assertEqual(row_check_failures(row, root), ())

    def test_satisfied_row_without_evidence_is_downgraded(self):
        fake = Requirement("X-01", "Build L1-L3", "MUST example", "evidence", SATISFIED, "gap", (("missing-file.nix", 1, "needle"),))
        evaluated = evaluate((fake,), repo_root())
        self.assertEqual(evaluated[0].status, PARTIAL)
        self.assertIn("查證失敗已降級", evaluated[0].evidence)

    def test_render_contains_version_counts_and_every_row(self):
        rows = evaluate(REQUIREMENTS, repo_root())
        rendered = render(rows)
        self.assertIn(SPEC_VERSION, rendered)
        self.assertIn(SPEC_URL, rendered)
        self.assertIn("總數 26", rendered)
        self.assertIn("已滿足 3", rendered)
        self.assertIn("部分 15", rendered)
        self.assertIn("未滿足 8", rendered)
        for row in rows:
            self.assertIn(row.requirement_id, rendered)


class SourceHygieneTests(unittest.TestCase):
    def test_script_has_no_comment_lines(self):
        marker = chr(35)
        for line in Path(__file__).resolve().read_text(encoding="utf-8").splitlines():
            self.assertFalse(line.lstrip().startswith(marker), line)

    def test_unresolved_term_is_not_counted_as_official(self):
        self.assertEqual(UNRESOLVED_TERMS, ("CDI",))
        rendered = render(REQUIREMENTS)
        self.assertIn("CDI", rendered)
        self.assertIn("未計入官方條數", rendered)


def run_self_tests():
    suite = unittest.TestLoader().loadTestsFromModule(sys.modules[__name__])
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    return 0 if result.wasSuccessful() else 1


def main(argv=None):
    args = list(sys.argv[1:] if argv is None else argv)
    if "--self-test" in args:
        return run_self_tests()
    rows = evaluate(REQUIREMENTS, repo_root())
    print(render(rows))
    return 0


if __name__ == "__main__":
    sys.exit(main())
