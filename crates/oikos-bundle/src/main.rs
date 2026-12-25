use fastcdc::v2020::{
    StreamCDC, AVERAGE_MAX, AVERAGE_MIN, MAXIMUM_MAX, MAXIMUM_MIN, MINIMUM_MAX, MINIMUM_MIN,
};
use rayon::iter::{IntoParallelRefIterator, ParallelIterator};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeSet, HashMap};
use std::fmt;
use std::fs::{self, File};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::path::{Component, Path, PathBuf};
use zstd_safe::{CCtx, CParameter};


#[cfg(unix)]
fn entry_mode(md: &fs::Metadata) -> u32 {
    std::os::unix::fs::MetadataExt::mode(md) & 0o7777
}
#[cfg(not(unix))]
fn entry_mode(_md: &fs::Metadata) -> u32 {
    0o644
}
fn sanitize_restore_mode(mode: u32) -> u32 {
    mode & 0o755
}
#[cfg(unix)]
fn apply_mode(path: impl AsRef<Path>, mode: u32) -> io::Result<()> {
    use std::os::unix::fs::PermissionsExt;
    fs::set_permissions(
        path.as_ref(),
        fs::Permissions::from_mode(sanitize_restore_mode(mode)),
    )
}
#[cfg(not(unix))]
fn apply_mode(_path: impl AsRef<Path>, _mode: u32) -> io::Result<()> {
    Ok(())
}
#[cfg(unix)]
fn read_at_offset(file: &File, buf: &mut [u8], offset: u64) -> io::Result<usize> {
    use std::os::unix::fs::FileExt;
    let mut done = 0;
    while done < buf.len() {
        let n = file.read_at(&mut buf[done..], offset + done as u64)?;
        if n == 0 {
            break;
        }
        done += n;
    }
    Ok(done)
}
#[cfg(not(unix))]
fn read_at_offset(file: &File, buf: &mut [u8], offset: u64) -> io::Result<usize> {
    let mut f = file.try_clone()?;
    f.seek(SeekFrom::Start(offset))?;
    let mut done = 0;
    while done < buf.len() {
        let n = f.read(&mut buf[done..])?;
        if n == 0 {
            break;
        }
        done += n;
    }
    Ok(done)
}
#[cfg(unix)]
fn make_symlink(target: impl AsRef<Path>, path: impl AsRef<Path>) -> io::Result<()> {
    std::os::unix::fs::symlink(target.as_ref(), path.as_ref())
}
#[cfg(windows)]
fn make_symlink(target: impl AsRef<Path>, path: impl AsRef<Path>) -> io::Result<()> {
    std::os::windows::fs::symlink_file(target.as_ref(), path.as_ref())
}
#[cfg(not(any(unix, windows)))]
fn make_symlink(_target: impl AsRef<Path>, _path: impl AsRef<Path>) -> io::Result<()> {
    Ok(())
}

const DEFAULT_AVG_CHUNK: i64 = 64 * 1024;
const DEFAULT_ZSTD_LEVEL: i64 = 3;
const DEFAULT_WORKERS: i64 = 1;
const THREAD_MIN_BYTES: u64 = 128 * 1024;
const MIN_CHUNK_FLOOR: usize = 4 * 1024;
const SKIPPABLE_MAGIC: u32 = 0x184D2A5E;
const SEEKABLE_MAGIC: u32 = 0x8F92EAB1;
const PACK_NAME: &str = "pack.zst";
const MANIFEST_NAME: &str = "manifest.json";
const MAX_SEEK_FRAMES: u64 = 4_194_304;
const MAX_FRAME_BYTES: u64 = 256 * 1024 * 1024;
const MAX_CHUNK_BYTES: u64 = 256 * 1024 * 1024;
const RESTORE_BATCH_BYTES: u64 = 16 * 1024 * 1024;
const RESTORE_BATCH_CHUNKS: usize = 64;
const FORMAT: &str = "oikos-bundle/1";
const TOP_USAGE: &str = "usage: oikos-bundle [-h] {seal,restore,verify} ...\n\noikos bundle seal/restore（BLAKE3 + Gear CDC + zstd seekable）\n\npositional arguments:\n  {seal,restore,verify}\n\noptions:\n  -h, --help  show this help message and exit\n";
const SEAL_USAGE: &str = "usage: oikos-bundle seal [-h] [--version-ref VERSION_REF] [--capability CAPABILITY] [--avg-chunk AVG_CHUNK] [--zstd-level ZSTD_LEVEL] [--workers WORKERS] [--drv-path DRV_PATH] [--ciphertext-only] [--credentials-with-bundle] src bundle\n\npositional arguments:\n  src\n  bundle\n\noptions:\n  -h, --help              show this help message and exit\n  --version-ref VERSION_REF\n                        version_refs 元素（可重複）\n  --capability CAPABILITY\n                        capability_set 元素（可重複）\n  --avg-chunk AVG_CHUNK\n  --zstd-level ZSTD_LEVEL\n  --workers WORKERS\n  --drv-path DRV_PATH\n  --ciphertext-only       密文分支介面（拒絕執行）\n  --credentials-with-bundle\n                        憑證隨包密文介面（拒絕執行）\n";
const RESTORE_USAGE: &str = "usage: oikos-bundle restore [-h] [--expected-version-ref EXPECTED_VERSION_REF] [--expected-drv-path EXPECTED_DRV_PATH] [--workers WORKERS] [--local-pack-dir LOCAL_PACK_DIR] bundle dest\n\npositional arguments:\n  bundle\n  dest\n\noptions:\n  -h, --help            show this help message and exit\n  --expected-version-ref EXPECTED_VERSION_REF\n  --expected-drv-path EXPECTED_DRV_PATH\n  --workers WORKERS\n  --local-pack-dir LOCAL_PACK_DIR\n";
const VERIFY_USAGE: &str = "usage: oikos-bundle verify [-h] [--expected-version-ref EXPECTED_VERSION_REF] [--expected-drv-path EXPECTED_DRV_PATH] bundle\n\npositional arguments:\n  bundle\n\noptions:\n  -h, --help            show this help message and exit\n  --expected-version-ref EXPECTED_VERSION_REF\n  --expected-drv-path EXPECTED_DRV_PATH\n";

#[derive(Debug)]
enum AppError {
    Bundle(String),
    Verify(String),
    NotImplemented(String),
    Integrity(String),
}

impl fmt::Display for AppError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            AppError::Bundle(s)
            | AppError::Verify(s)
            | AppError::NotImplemented(s)
            | AppError::Integrity(s) => f.write_str(s),
        }
    }
}

type Res<T> = Result<T, AppError>;

fn berr(msg: impl Into<String>) -> AppError {
    AppError::Bundle(msg.into())
}

impl From<io::Error> for AppError {
    fn from(e: io::Error) -> Self {
        AppError::Bundle(e.to_string())
    }
}

impl From<serde_json::Error> for AppError {
    fn from(e: serde_json::Error) -> Self {
        AppError::Bundle(e.to_string())
    }
}

fn zerr(code: usize) -> AppError {
    AppError::Bundle(zstd_safe::get_error_name(code).to_string())
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct Algo {
    #[serde(default)]
    hash: String,
    #[serde(default)]
    hash_output_bits: u32,
    #[serde(default)]
    thread_min_bytes: u64,
    #[serde(default)]
    cdc: String,
    #[serde(default)]
    avg_chunk_target: usize,
    #[serde(default)]
    min_chunk: usize,
    #[serde(default)]
    max_chunk: usize,
    #[serde(default)]
    compression: String,
    #[serde(default)]
    zstd_level: i32,
    #[serde(default)]
    frame_per_chunk: bool,
    #[serde(default)]
    seekable_magic: String,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct Crypto {
    #[serde(default)]
    mode: String,
    #[serde(default)]
    credentials_with_bundle: bool,
    #[serde(default)]
    ciphertext_only: bool,
    #[serde(default)]
    kem_algorithm_name: String,
    #[serde(default)]
    signature_algorithm_name: String,
    #[serde(default)]
    note: String,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct PackInfo {
    #[serde(default)]
    filename: String,
    #[serde(default)]
    frame_count: Option<usize>,
    #[serde(default)]
    pack_blake3: String,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct ChunkInfo {
    #[serde(default)]
    hash: String,
    #[serde(default)]
    frame_index: usize,
    #[serde(default)]
    size: usize,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct Stats {
    #[serde(default)]
    file_count: usize,
    #[serde(default)]
    chunk_refs: usize,
    #[serde(default)]
    unique_chunks: usize,
    #[serde(default)]
    plaintext_bytes: u64,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct FileEntryOut {
    #[serde(default)]
    path: String,
    #[serde(default, rename = "type")]
    entry_type: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    target: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    mode: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    size: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    blake3: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    chunks: Option<Vec<String>>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct IdentityRemintPolicy {
    #[serde(default)]
    mode: String,
    #[serde(default)]
    machine_id_policy: String,
    #[serde(default)]
    hostname_policy: String,
    #[serde(default)]
    credential_policy: String,
    #[serde(default)]
    random_seed_policy: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    vmgenid_policy: String,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct Manifest {
    #[serde(default)]
    format: String,
    #[serde(default)]
    namespace_config: String,
    #[serde(default)]
    env_bundle: String,
    #[serde(default)]
    version_refs: Vec<String>,
    #[serde(default)]
    capability_set: Vec<String>,
    #[serde(default)]
    drv_path: Option<String>,
    #[serde(default)]
    algo: Algo,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    identity_remint: Option<IdentityRemintPolicy>,
    #[serde(default)]
    crypto: Crypto,
    #[serde(default)]
    pack: PackInfo,
    #[serde(default)]
    chunks: Vec<ChunkInfo>,
    #[serde(default)]
    files: Vec<FileEntryOut>,
    #[serde(default)]
    excluded_credentials: Vec<String>,
    #[serde(default)]
    stats: Stats,
}

#[derive(Clone, Debug)]
enum TreeKind {
    Dir,
    File,
    Symlink,
}

#[derive(Clone, Debug)]
struct TreeEntry {
    path: String,
    kind: TreeKind,
    mode: u32,
    full: PathBuf,
    target: String,
    nlink: u64,
}

fn contains_suspected_credential(data: &[u8]) -> bool {
    const MARKERS: &[&[u8]] = &[b"-----BEGIN OPENSSH PRIVATE KEY-----", b"-----BEGIN RSA PRIVATE KEY-----", b"-----BEGIN EC PRIVATE KEY-----", b"-----BEGIN PRIVATE KEY-----", b"-----BEGIN PGP PRIVATE KEY BLOCK-----", b"github_pat_", b"ghp_", b"gho_", b"xoxb-", b"xoxp-", b"AKIA"];
    MARKERS.iter().any(|m| data.windows(m.len()).any(|w| w == *m))
}

#[cfg(unix)]
fn entry_nlink(md: &fs::Metadata) -> u64 { std::os::unix::fs::MetadataExt::nlink(md) }
#[cfg(not(unix))]
fn entry_nlink(_md: &fs::Metadata) -> u64 { 1 }

fn check_workers(workers: i64) -> Res<usize> {
    if workers < 1 {
        return Err(berr("workers 必須是 >=1 的整數"));
    }
    usize::try_from(workers).map_err(|_| berr("workers 必須是 >=1 的整數"))
}

fn check_chunk_params(avg_chunk: i64) -> Res<(usize, usize, usize)> {
    if avg_chunk < MIN_CHUNK_FLOOR as i64 {
        return Err(berr("avg_chunk 必須是 >=4KiB 的 2 的次方"));
    }
    let avg = avg_chunk as usize;
    if !avg.is_power_of_two() {
        return Err(berr("avg_chunk 必須是 >=4KiB 的 2 的次方"));
    }
    if avg > 64 * 1024 * 1024 {
        return Err(berr("avg_chunk 不得超過 64MiB"));
    }
    let lo = avg / 4;
    let hi = avg * 4;
    if lo < MIN_CHUNK_FLOOR {
        return Err(berr("min_chunk 不得小於 4KiB（frame 避免 <1KB 指引下限）"));
    }
    if !(lo < avg && avg <= hi) {
        return Err(berr("chunk 範圍須滿足 min<=avg<=max 且 min>=4KiB"));
    }
    if !(MINIMUM_MIN..=MINIMUM_MAX).contains(&lo)
        || !(AVERAGE_MIN..=AVERAGE_MAX).contains(&avg)
        || !(MAXIMUM_MIN..=MAXIMUM_MAX).contains(&hi)
    {
        return Err(berr(format!("avg_chunk={} 超出 FastCDC 範圍", avg)));
    }
    Ok((avg, lo, hi))
}

fn sorted_unique(values: &[String], name: &str) -> Res<Vec<String>> {
    let set: BTreeSet<&String> = values.iter().collect();
    for v in &set {
        if v.is_empty() {
            return Err(berr(format!("{} 的每個元素必須是非空字串", name)));
        }
    }
    Ok(set.into_iter().cloned().collect())
}

fn refs_equal(expected: &[String], actual: &[String]) -> bool {
    let a: BTreeSet<&String> = expected.iter().collect();
    let b: BTreeSet<&String> = actual.iter().collect();
    a == b
}

fn hash_bytes(data: &[u8], workers: usize) -> String {
    if workers > 1 && (data.len() as u64) >= THREAD_MIN_BYTES {
        let mut hasher = blake3::Hasher::new();
        hasher.update_rayon(data);
        hasher.finalize().to_string()
    } else {
        blake3::hash(data).to_string()
    }
}

fn short_hash(digest: &str) -> &str {
    digest.get(..12).unwrap_or(digest)
}

fn resolve_path(path: &Path) -> PathBuf {
    if let Ok(c) = fs::canonicalize(path) {
        return c;
    }
    let abs = if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir()
            .map(|d| d.join(path))
            .unwrap_or_else(|_| path.to_path_buf())
    };
    let mut anc: &Path = &abs;
    loop {
        if let Ok(c) = fs::canonicalize(anc) {
            let rest = abs.strip_prefix(anc).unwrap_or(Path::new(""));
            let mut out = c;
            for comp in rest.components() {
                match comp {
                    Component::Normal(os) => out.push(os),
                    Component::CurDir => {}
                    Component::ParentDir => {
                        out.pop();
                    }
                    Component::RootDir | Component::Prefix(_) => {}
                }
            }
            return out;
        }
        match anc.parent() {
            Some(parent) => anc = parent,
            None => return abs,
        }
    }
}

fn paths_overlap(a: &Path, b: &Path) -> bool {
    a == b || a.starts_with(b) || b.starts_with(a)
}

fn is_windows_drive_segment(segment: &str) -> bool {
    let bytes = segment.as_bytes();
    bytes.len() >= 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':'
}

fn validate_relative_path(path: &str) -> Res<()> {
    if path.is_empty() || path.contains('\\') || path.contains('\0') {
        return Err(berr(format!("manifest 路徑不合法：{}", path)));
    }
    let parsed = Path::new(path);
    if parsed.is_absolute() {
        return Err(berr(format!("manifest 路徑不合法：{}", path)));
    }
    let mut any = false;
    for comp in parsed.components() {
        match comp {
            Component::Normal(os) => {
                any = true;
                if is_windows_drive_segment(&os.to_string_lossy()) {
                    return Err(berr(format!("manifest 路徑不合法：{}", path)));
                }
            }
            _ => return Err(berr(format!("manifest 路徑不合法：{}", path))),
        }
    }
    if !any {
        return Err(berr(format!("manifest 路徑不合法：{}", path)));
    }
    Ok(())
}

fn validate_symlink_target(
    entry_path: &str,
    target: &str,
    absolute_root: Option<&Path>,
) -> Res<()> {
    if target.is_empty()
        || target.contains('\\')
        || target.contains('\0')
        || is_windows_drive_segment(target)
    {
        return Err(berr(format!(
            "manifest symlink 目標不合法：{} -> {}",
            entry_path, target
        )));
    }
    let parsed = Path::new(target);
    if parsed.is_absolute() {
        let root = match absolute_root {
            Some(r) => r,
            None => {
                return Err(berr(format!(
                    "manifest symlink 目標逃逸：{} -> {}",
                    entry_path, target
                )))
            }
        };
        let resolved = resolve_path(parsed);
        let resolved_root = resolve_path(root);
        if !resolved.starts_with(&resolved_root) {
            return Err(berr(format!(
                "manifest symlink 目標逃逸：{} -> {}",
                entry_path, target
            )));
        }
        return Ok(());
    }
    let mut stack: Vec<String> = Vec::new();
    if let Some(parent) = Path::new(entry_path).parent() {
        for comp in parent.components() {
            if let Component::Normal(os) = comp {
                stack.push(os.to_string_lossy().into_owned());
            }
        }
    }
    for comp in parsed.components() {
        match comp {
            Component::Normal(os) => {
                let text = os.to_string_lossy().into_owned();
                if is_windows_drive_segment(&text) {
                    return Err(berr(format!(
                        "manifest symlink 目標不合法：{} -> {}",
                        entry_path, target
                    )));
                }
                stack.push(text);
            }
            Component::CurDir => {}
            Component::ParentDir => {
                if stack.pop().is_none() {
                    return Err(berr(format!(
                        "manifest symlink 目標逃逸：{} -> {}",
                        entry_path, target
                    )));
                }
            }
            Component::RootDir | Component::Prefix(_) => {
                return Err(berr(format!(
                    "manifest symlink 目標不合法：{} -> {}",
                    entry_path, target
                )))
            }
        }
    }
    Ok(())
}

fn validate_manifest_paths(manifest: &Manifest, absolute_root: Option<&Path>) -> Res<()> {
    let mut seen: BTreeSet<String> = BTreeSet::new();
    let mut symlink_paths: BTreeSet<String> = BTreeSet::new();
    for entry in &manifest.files {
        validate_relative_path(&entry.path)?;
        if !seen.insert(entry.path.clone()) {
            return Err(berr(format!("manifest 路徑重複：{}", entry.path)));
        }
        match entry.entry_type.as_str() {
            "file" | "dir" | "symlink" => {}
            _ => {
                return Err(berr(format!(
                    "manifest 條目型別不合法：{}",
                    entry.path
                )))
            }
        }
        if entry.entry_type == "symlink" {
            symlink_paths.insert(entry.path.clone());
        }
    }
    for entry in &manifest.files {
        let mut parts: Vec<&str> = entry.path.split('/').collect();
        parts.pop();
        let mut prefix = String::new();
        for part in parts {
            if !prefix.is_empty() {
                prefix.push('/');
            }
            prefix.push_str(part);
            if symlink_paths.contains(&prefix) {
                return Err(berr(format!(
                    "manifest 路徑位於 symlink 之下：{}",
                    entry.path
                )));
            }
        }
    }
    for entry in &manifest.files {
        if entry.entry_type != "symlink" {
            continue;
        }
        let target = entry.target.as_ref().ok_or_else(|| {
            berr(format!("manifest 缺 symlink target：{}", entry.path))
        })?;
        validate_symlink_target(&entry.path, target, absolute_root)?;
    }
    validate_symlink_chains(manifest, absolute_root)?;
    Ok(())
}

fn logical_parts(entry_path: &str, target: &str, absolute_root: Option<&Path>) -> Res<Vec<String>> {
    if Path::new(target).is_absolute() {
        let root = absolute_root.ok_or_else(|| berr("manifest symlink chain escapes root"))?;
        let rel = resolve_path(Path::new(target)).strip_prefix(resolve_path(root)).map_err(|_| berr("manifest symlink chain escapes root"))?.to_path_buf();
        return Ok(rel.components().filter_map(|c| if let Component::Normal(os) = c { Some(os.to_string_lossy().into_owned()) } else { None }).collect());
    }
    let mut stack: Vec<String> = Path::new(entry_path).parent().map(|p| p.components().filter_map(|c| if let Component::Normal(os) = c { Some(os.to_string_lossy().into_owned()) } else { None }).collect()).unwrap_or_default();
    for comp in Path::new(target).components() {
        match comp {
            Component::Normal(os) => stack.push(os.to_string_lossy().into_owned()),
            Component::CurDir => {}
            Component::ParentDir => { if stack.pop().is_none() { return Err(berr("manifest symlink chain escapes root")); } }
            _ => return Err(berr("manifest symlink target invalid")),
        }
    }
    Ok(stack)
}

fn validate_symlink_chains(manifest: &Manifest, absolute_root: Option<&Path>) -> Res<()> {
    let mut targets: HashMap<String, String> = HashMap::new();
    for e in &manifest.files { if e.entry_type == "symlink" { targets.insert(e.path.clone(), e.target.clone().unwrap_or_default()); } }
    for e in &manifest.files {
        if e.entry_type != "symlink" { continue; }
        let mut current = logical_parts(&e.path, e.target.as_deref().unwrap_or(""), absolute_root)?;
        let mut visited: BTreeSet<String> = BTreeSet::new();
        for _ in 0..40 {
            let mut expanded = false;
            for i in 1..=current.len() {
                let prefix = current[..i].join("/");
                if let Some(t) = targets.get(&prefix) {
                    if prefix == e.path && i == current.len() { continue; }
                    if !visited.insert(prefix.clone()) { return Err(berr(format!("manifest symlink chain cycle: {}", e.path))); }
                    let mut next = logical_parts(&prefix, t, absolute_root)?;
                    next.extend_from_slice(&current[i..]);
                    current = next;
                    expanded = true;
                    break;
                }
            }
            if !expanded { break; }
        }
    }
    Ok(())
}

fn validate_pack_filename(name: &str) -> Res<()> {
    if name.is_empty() {
        return Ok(());
    }
    if name.contains('/')
        || name.contains('\\')
        || name.contains('\0')
        || name == "."
        || name == ".."
        || is_windows_drive_segment(name)
        || Path::new(name).is_absolute()
    {
        return Err(berr(format!("manifest pack.filename 不合法：{}", name)));
    }
    let mut count = 0usize;
    for comp in Path::new(name).components() {
        match comp {
            Component::Normal(_) => count += 1,
            _ => return Err(berr(format!("manifest pack.filename 不合法：{}", name))),
        }
    }
    if count != 1 {
        return Err(berr(format!("manifest pack.filename 不合法：{}", name)));
    }
    Ok(())
}

fn validate_manifest_chunks(manifest: &Manifest, entries_len: Option<usize>) -> Res<()> {
    let algo_limit = if manifest.algo.max_chunk > 0 {
        (manifest.algo.max_chunk as u64).min(MAX_CHUNK_BYTES)
    } else {
        MAX_CHUNK_BYTES
    };
    let mut seen: BTreeSet<String> = BTreeSet::new();
    for chunk in &manifest.chunks {
        if chunk.size as u64 > MAX_CHUNK_BYTES || chunk.size as u64 > algo_limit {
            return Err(berr(format!(
                "manifest chunk 大小超過上限：{}",
                short_hash(&chunk.hash)
            )));
        }
        if !seen.insert(chunk.hash.clone()) {
            return Err(berr(format!(
                "manifest chunk 重複：{}",
                short_hash(&chunk.hash)
            )));
        }
        if let Some(len) = entries_len {
            if chunk.frame_index >= len {
                return Err(berr("manifest chunk frame_index 超出範圍"));
            }
        }
    }
    Ok(())
}

fn is_excluded_credential_entry(entry: &TreeEntry, excluded_dirs: &[String]) -> bool {
    let parts: Vec<&str> = entry.path.split('/').collect();
    for part in &parts {
        if part.eq_ignore_ascii_case("creds") {
            return true;
        }
    }
    for dir in excluded_dirs {
        if entry.path == *dir || entry.path.starts_with(&format!("{}/", dir)) {
            return true;
        }
    }
    let base = parts.last().copied().unwrap_or("");
    if is_credential_basename(base) || is_ssh_host_key_basename(base) {
        return true;
    }
    if let TreeKind::Symlink = entry.kind {
        let target_parts: Vec<&str> = entry.target.split('/').collect();
        for part in &target_parts {
            if part.eq_ignore_ascii_case("creds") {
                return true;
            }
        }
        let target_base = target_parts.last().copied().unwrap_or("");
        if is_credential_basename(target_base) || is_ssh_host_key_basename(target_base) {
            return true;
        }
    }
    false
}

fn ensure_parent_inside(root: &Path, path: &Path) -> Res<()> {
    if let Some(parent) = path.parent() {
        if !resolve_path(parent).starts_with(resolve_path(root)) {
            return Err(berr(format!(
                "目標路徑逃逸根目錄：{}",
                path.display()
            )));
        }
    }
    Ok(())
}

fn walk_tree(current: &Path, prefix: &str, out: &mut Vec<TreeEntry>, root: &Path) -> Res<()> {
    let mut entries: Vec<_> = fs::read_dir(current)?.collect::<Result<Vec<_>, _>>()?;
    entries.sort_by_key(|e| e.file_name());
    for entry in entries {
        let name = entry.file_name().to_string_lossy().into_owned();
        let rel = if prefix.is_empty() {
            name
        } else {
            format!("{}/{}", prefix, name)
        };
        let ft = entry.file_type()?;
        let full = entry.path();
        if ft.is_symlink() {
            let target_path = fs::read_link(&full)?;
            let target = target_path.to_string_lossy().into_owned();
            validate_symlink_target(&rel, &target, Some(root))?;
            out.push(TreeEntry { path: rel, kind: TreeKind::Symlink, mode: 0, full, target, nlink: 1 });
        } else if ft.is_dir() {
            let mode = entry_mode(&entry.metadata()?);
            out.push(TreeEntry { path: rel.clone(), kind: TreeKind::Dir, mode, full: full.clone(), target: String::new(), nlink: 1 });
            walk_tree(&full, &rel, out, root)?;
        } else if ft.is_file() {
            let md = entry.metadata()?;
            out.push(TreeEntry { path: rel, kind: TreeKind::File, mode: entry_mode(&md), full, target: String::new(), nlink: entry_nlink(&md) });
        }
    }
    Ok(())
}

fn tree_entries(src: &Path) -> Res<Vec<TreeEntry>> {
    let mut out = Vec::new();
    walk_tree(src, "", &mut out, src)?;
    out.sort_by(|a, b| a.path.cmp(&b.path));
    Ok(out)
}

fn make_cctx(level: i32) -> Res<CCtx<'static>> {
    let mut ctx = CCtx::create();
    ctx.set_parameter(CParameter::CompressionLevel(level))
        .map_err(zerr)?;
    ctx.set_parameter(CParameter::ContentSizeFlag(true))
        .map_err(zerr)?;
    ctx.set_parameter(CParameter::ChecksumFlag(true))
        .map_err(zerr)?;
    Ok(ctx)
}

struct CompressedChunk {
    digest: String,
    frame: Vec<u8>,
}

fn compress_one(
    ctx: &mut CCtx<'_>,
    chunk: &[u8],
    level: i32,
    workers: usize,
) -> Res<CompressedChunk> {
    let _ = level;
    let digest = hash_bytes(chunk, workers);
    let cap = zstd_safe::compress_bound(chunk.len());
    let mut dst = Vec::with_capacity(cap);
    ctx.compress2(&mut dst, chunk).map_err(zerr)?;
    Ok(CompressedChunk { digest, frame: dst })
}

fn compress_chunks(
    chunks: &[Vec<u8>],
    level: i32,
    workers: usize,
    file_size: u64,
) -> Res<Vec<CompressedChunk>> {
    if workers > 1 && file_size >= THREAD_MIN_BYTES && chunks.len() > 1 {
        let pool = rayon::ThreadPoolBuilder::new()
            .num_threads(workers)
            .build()
            .map_err(|e| berr(e.to_string()))?;
        let results: Vec<Res<CompressedChunk>> = pool.install(|| {
            chunks
                .par_iter()
                .map_init(
                    || {
                        let mut ctx = CCtx::create();
                        ctx.set_parameter(CParameter::CompressionLevel(level))
                            .expect("zstd compression level");
                        ctx.set_parameter(CParameter::ContentSizeFlag(true))
                            .expect("zstd content size flag");
                        ctx.set_parameter(CParameter::ChecksumFlag(true))
                            .expect("zstd checksum flag");
                        ctx
                    },
                    |ctx, chunk| compress_one(ctx, chunk, level, workers),
                )
                .collect()
        });
        let mut out = Vec::with_capacity(results.len());
        for r in results {
            out.push(r?);
        }
        Ok(out)
    } else {
        let mut ctx = make_cctx(level)?;
        let mut out = Vec::with_capacity(chunks.len());
        for chunk in chunks {
            out.push(compress_one(&mut ctx, chunk, level, workers)?);
        }
        Ok(out)
    }
}

fn decompress_verify(digest: &str, frame: &[u8], dsize: usize) -> Res<Vec<u8>> {
    if dsize as u64 > MAX_CHUNK_BYTES {
        return Err(AppError::Integrity(format!(
            "chunk {} 解壓大小超過上限",
            short_hash(digest)
        )));
    }
    let mut out = Vec::with_capacity(dsize);
    let written = zstd_safe::decompress(&mut out, frame).map_err(|code| {
        AppError::Integrity(format!(
            "chunk {} zstd 解壓失敗：{}",
            short_hash(digest),
            zstd_safe::get_error_name(code)
        ))
    })?;
    out.truncate(written);
    if out.len() != dsize {
        return Err(AppError::Integrity(format!(
            "chunk {} 解壓長度不符",
            short_hash(digest)
        )));
    }
    if hash_bytes(&out, 1) != digest {
        return Err(AppError::Integrity(format!(
            "chunk {} BLAKE3 不符（資料損壞）",
            short_hash(digest)
        )));
    }
    Ok(out)
}

fn write_seekable_pack(path: &Path, frames: &[(Vec<u8>, usize)]) -> Res<()> {
    let mut file = io::BufWriter::new(File::create(path)?);
    for (frame, _) in frames {
        file.write_all(frame)?;
    }
    let num_frames =
        u32::try_from(frames.len()).map_err(|_| berr("frame 數超過 seek table 上限"))?;
    let body_len = frames
        .len()
        .checked_mul(8)
        .ok_or_else(|| berr("frame 數超過 seek table 上限"))?;
    let table_payload_len = body_len
        .checked_add(9)
        .ok_or_else(|| berr("frame 數超過 seek table 上限"))?;
    let table_payload_size =
        u32::try_from(table_payload_len).map_err(|_| berr("seek table 超出檔案範圍"))?;
    let cap = table_payload_len
        .checked_add(8)
        .ok_or_else(|| berr("frame 數超過 seek table 上限"))?;
    let mut table = Vec::<u8>::with_capacity(cap);
    table.extend_from_slice(&SKIPPABLE_MAGIC.to_le_bytes());
    table.extend_from_slice(&table_payload_size.to_le_bytes());
    for (frame, raw_len) in frames {
        let csize =
            u32::try_from(frame.len()).map_err(|_| berr("frame 長度超過 seek table 上限"))?;
        let dsize = u32::try_from(*raw_len).map_err(|_| berr("chunk 長度超過 seek table 上限"))?;
        table.extend_from_slice(&csize.to_le_bytes());
        table.extend_from_slice(&dsize.to_le_bytes());
    }
    table.extend_from_slice(&num_frames.to_le_bytes());
    table.push(0);
    table.extend_from_slice(&SEEKABLE_MAGIC.to_le_bytes());
    file.write_all(&table)?;
    file.flush()?;
    Ok(())
}

fn read_seek_table(path: &Path) -> Res<Vec<(u64, u32, u32)>> {
    let size = fs::metadata(path)?.len();
    if size < 17 {
        return Err(berr("pack 檔案太小，不是 seekable 格式"));
    }
    let mut file = File::open(path)?;
    file.seek(SeekFrom::Start(size - 9))?;
    let mut footer = [0u8; 9];
    file.read_exact(&mut footer)?;
    let num_frames = u32::from_le_bytes([footer[0], footer[1], footer[2], footer[3]]);
    let descriptor = footer[4];
    let magic = u32::from_le_bytes([footer[5], footer[6], footer[7], footer[8]]);
    if magic != SEEKABLE_MAGIC {
        return Err(berr("seekable magic 不符（尾端 footer 損壞）"));
    }
    if num_frames as u64 > MAX_SEEK_FRAMES {
        return Err(berr("seek table 條目數超過上限"));
    }
    let entry_size: u64 = if descriptor & 0x80 != 0 { 12 } else { 8 };
    let table_total = 8u64
        .checked_add(
            entry_size
                .checked_mul(num_frames as u64)
                .ok_or_else(|| berr("seek table 超出檔案範圍"))?,
        )
        .and_then(|v| v.checked_add(9))
        .ok_or_else(|| berr("seek table 超出檔案範圍"))?;
    if table_total > size {
        return Err(berr("seek table 超出檔案範圍"));
    }
    let seek_start = size - table_total;
    file.seek(SeekFrom::Start(seek_start))?;
    let mut head = [0u8; 8];
    file.read_exact(&mut head)?;
    let sk_magic = u32::from_le_bytes([head[0], head[1], head[2], head[3]]);
    let sk_size = u32::from_le_bytes([head[4], head[5], head[6], head[7]]);
    if sk_magic != SKIPPABLE_MAGIC || sk_size as u64 != table_total - 8 {
        return Err(berr("seek table skippable frame 標頭不符"));
    }
    let mut entries = Vec::new();
    let mut offset: u64 = 0;
    for _ in 0..num_frames {
        let mut buf = vec![0u8; entry_size as usize];
        file.read_exact(&mut buf)?;
        let csize = u32::from_le_bytes([buf[0], buf[1], buf[2], buf[3]]);
        let dsize = u32::from_le_bytes([buf[4], buf[5], buf[6], buf[7]]);
        if csize as u64 > MAX_FRAME_BYTES || dsize as u64 > MAX_FRAME_BYTES {
            return Err(berr("seek table frame 大小超過上限"));
        }
        entries.push((offset, csize, dsize));
        offset = offset
            .checked_add(csize as u64)
            .ok_or_else(|| berr("seek table frame 累計長度溢位"))?;
    }
    if offset != seek_start {
        return Err(berr("frame 累計長度與 seek table 起點不一致"));
    }
    Ok(entries)
}

fn read_frame(path: &Path, entry: (u64, u32, u32)) -> Res<Vec<u8>> {
    let file = File::open(path)?;
    let (offset, csize, _) = entry;
    if csize as u64 > MAX_FRAME_BYTES {
        return Err(berr("frame 大小超過上限"));
    }
    let file_len = file.metadata()?.len();
    match offset.checked_add(csize as u64) {
        Some(end) if end <= file_len => {}
        _ => return Err(berr("frame 超出檔案範圍")),
    }
    let mut data = vec![0u8; csize as usize];
    let mut done = 0usize;
    while done < data.len() {
        let n = read_at_offset(&file, &mut data[done..], offset + done as u64)?;
        if n == 0 {
            return Err(berr("讀取 frame 時檔案提前結束"));
        }
        done += n;
    }
    Ok(data)
}

fn load_manifest(bundle_dir: &Path) -> Res<Manifest> {
    let mpath = bundle_dir.join(MANIFEST_NAME);
    if !mpath.is_file() {
        return Err(berr(format!("找不到 manifest.json：{}", mpath.display())));
    }
    let text = fs::read_to_string(&mpath)?;
    let value: serde_json::Value = serde_json::from_str(&text)?;
    let obj = value
        .as_object()
        .ok_or_else(|| berr("manifest 必須是 JSON object"))?;
    for field in ["namespace_config", "version_refs", "capability_set", "algo"] {
        if !obj.contains_key(field) {
            return Err(berr(format!("manifest 缺欄位：{}", field)));
        }
    }
    let manifest: Manifest = serde_json::from_value(value)?;
    validate_pack_filename(&manifest.pack.filename)?;
    Ok(manifest)
}

fn verify_manifest(
    bundle_dir: &Path,
    expected_refs: &[String],
    expected_drv_path: Option<&str>,
) -> Res<Manifest> {
    let manifest = load_manifest(bundle_dir)?;
    if !refs_equal(expected_refs, &manifest.version_refs) {
        return Err(AppError::Verify(
            "version_refs 兩側不等，拒絕驗證通過".to_string(),
        ));
    }
    if let Some(expected) = expected_drv_path {
        if manifest.drv_path.as_deref() != Some(expected) {
            return Err(AppError::Verify(
                "drv_path 兩側不等，拒絕驗證通過".to_string(),
            ));
        }
    }
    validate_manifest_paths(&manifest, None)?;
    let pack_name = if manifest.pack.filename.is_empty() {
        PACK_NAME.to_string()
    } else {
        manifest.pack.filename.clone()
    };
    let pack_path = bundle_dir.join(&pack_name);
    if !pack_path.is_file() {
        return Err(berr(format!("找不到 pack 檔案：{}", pack_path.display())));
    }
    if manifest.pack.pack_blake3.is_empty() {
        return Err(AppError::Integrity("manifest 缺 pack_blake3".to_string()));
    }
    let pack_hash = hash_pack_file(&pack_path, 1)?;
    if pack_hash != manifest.pack.pack_blake3 {
        return Err(AppError::Integrity(format!(
            "pack BLAKE3 不符：{} != {}",
            short_hash(&pack_hash),
            short_hash(&manifest.pack.pack_blake3)
        )));
    }
    let entries = read_seek_table(&pack_path)?;
    if let Some(expected_count) = manifest.pack.frame_count {
        if entries.len() != expected_count {
            return Err(berr("pack frame 數與 manifest 不符"));
        }
    }
    validate_manifest_chunks(&manifest, Some(entries.len()))?;
    let mut chunk_map: HashMap<String, ChunkInfo> = HashMap::new();
    for c in &manifest.chunks {
        let seek = entries
            .get(c.frame_index)
            .ok_or_else(|| berr("frame_index 超出範圍"))?;
        if seek.2 as usize != c.size {
            return Err(AppError::Integrity(format!(
                "chunk {} seek table 大小不符",
                short_hash(&c.hash)
            )));
        }
        chunk_map.insert(c.hash.clone(), c.clone());
    }
    for entry in &manifest.files {
        if entry.entry_type != "file" {
            continue;
        }
        let chunk_hashes = entry.chunks.clone().unwrap_or_default();
        let mut hasher = blake3::Hasher::new();
        let mut total: u64 = 0;
        for digest in &chunk_hashes {
            let cinfo = chunk_map
                .get(digest)
                .ok_or_else(|| berr(format!("manifest 引用未知 chunk：{}", short_hash(digest))))?;
            let seek = entries
                .get(cinfo.frame_index)
                .ok_or_else(|| berr("frame_index 超出範圍"))?;
            let frame = read_frame(&pack_path, *seek)?;
            let raw = decompress_verify(digest, &frame, cinfo.size)?;
            hasher.update(&raw);
            total += raw.len() as u64;
        }
        match entry.size {
            Some(s) if s == total => {}
            _ => {
                return Err(AppError::Integrity(format!(
                    "檔案長度不符：{}",
                    entry.path
                )))
            }
        }
        let expected_digest = match &entry.blake3 {
            Some(d) => d,
            None => {
                return Err(AppError::Integrity(format!(
                    "檔案缺 BLAKE3：{}",
                    entry.path
                )))
            }
        };
        if hasher.finalize().to_string() != *expected_digest {
            return Err(AppError::Integrity(format!(
                "檔案 BLAKE3 不符：{}",
                entry.path
            )));
        }
    }
    Ok(manifest)
}

fn hash_pack_file(path: &Path, workers: usize) -> Res<String> {
    let size = fs::metadata(path)?.len();
    if workers > 1 && size >= THREAD_MIN_BYTES {
        let pool = rayon::ThreadPoolBuilder::new()
            .num_threads(workers)
            .build()
            .map_err(|e| berr(e.to_string()))?;
        pool.install(|| {
            let mut hasher = blake3::Hasher::new();
            hasher.update_mmap_rayon(path).map_err(AppError::from)?;
            Ok::<String, AppError>(hasher.finalize().to_string())
        })
    } else {
        let mut hasher = blake3::Hasher::new();
        hasher
            .update_reader(File::open(path)?)
            .map_err(AppError::from)?;
        Ok(hasher.finalize().to_string())
    }
}

struct SealArgsFull {
    src: String,
    bundle: String,
    version_refs: Vec<String>,
    capability_set: Vec<String>,
    avg_chunk: i64,
    zstd_level: i64,
    workers: i64,
    drv_path: Option<String>,
    ciphertext_only: bool,
    credentials_with_bundle: bool,
}

fn seal_cmd(args: &SealArgsFull) -> Res<Manifest> {
    if args.ciphertext_only || args.credentials_with_bundle {
        return Err(AppError::NotImplemented("密文分支僅留介面：本實作不實作 ML-KEM/ML-DSA，金鑰與憑證保護形狀未決（UNDECIDED）；請以明文分支（credentials_with_bundle=False, ciphertext_only=False）封存。".to_string()));
    }
    let workers = check_workers(args.workers)?;
    let (avg, lo, hi) = check_chunk_params(args.avg_chunk)?;
    if !(1..=22).contains(&args.zstd_level) {
        return Err(berr("zstd_level 必須是 1..22 的整數"));
    }
    let level = args.zstd_level as i32;
    let src = resolve_path(Path::new(&args.src));
    let bundle = resolve_path(Path::new(&args.bundle));
    if !src.is_dir() {
        return Err(berr(format!("來源目錄不存在：{}", src.display())));
    }
    if paths_overlap(&src, &bundle) {
        return Err(berr("bundle 目錄不得與來源目錄重疊"));
    }
    let refs = sorted_unique(&args.version_refs, "version_refs")?;
    let caps = sorted_unique(&args.capability_set, "capability_set")?;
    let entries = tree_entries(&src)?;
    let mut registry: HashMap<String, (usize, usize)> = HashMap::new();
    let mut frames: Vec<(Vec<u8>, usize)> = Vec::new();
    let mut file_entries: Vec<FileEntryOut> = Vec::new();
    let mut total_refs: usize = 0;
    let mut total_plain: u64 = 0;
    let mut file_count: usize = 0;
    let mut excluded_credentials: Vec<String> = Vec::new();
    let mut excluded_dirs: Vec<String> = Vec::new();
    for entry in &entries {
        if is_excluded_credential_entry(entry, &excluded_dirs) {
            if let TreeKind::Dir = entry.kind {
                excluded_dirs.push(entry.path.clone());
            }
            excluded_credentials.push(entry.path.clone());
            continue;
        }
        match entry.kind {
            TreeKind::Dir => {
                file_entries.push(FileEntryOut {
                    path: entry.path.clone(),
                    entry_type: "dir".to_string(),
                    target: None,
                    mode: Some(entry.mode),
                    size: None,
                    blake3: None,
                    chunks: None,
                });
            }
            TreeKind::Symlink => {
                file_entries.push(FileEntryOut {
                    path: entry.path.clone(),
                    entry_type: "symlink".to_string(),
                    target: Some(entry.target.clone()),
                    mode: None,
                    size: None,
                    blake3: None,
                    chunks: None,
                });
            }
            TreeKind::File => {
                if entry.nlink > 1 { return Err(berr(format!("拒絕密封硬連結檔案：{}", entry.path))); }
                file_count += 1;
                let file = File::open(&entry.full)?;
                let data_len = file.metadata()?.len();
                let chunker = StreamCDC::new(file, lo, avg, hi);
                let mut raw_chunks: Vec<Vec<u8>> = Vec::new();
                for item in chunker {
                    let cd = item.map_err(|e| berr(e.to_string()))?;
                    raw_chunks.push(cd.data);
                }
                for chunk in &raw_chunks { if contains_suspected_credential(chunk) { return Err(berr(format!("拒絕密封疑似憑證內容：{}", entry.path))); } }
                let compressed = compress_chunks(&raw_chunks, level, workers, data_len)?;
                let mut hasher = blake3::Hasher::new();
                let mut hashes: Vec<String> = Vec::with_capacity(raw_chunks.len());
                for (chunk, comp) in raw_chunks.iter().zip(compressed) {
                    hasher.update(chunk);
                    hashes.push(comp.digest.clone());
                    total_refs += 1;
                    if !registry.contains_key(&comp.digest) {
                        let idx = frames.len();
                        registry.insert(comp.digest.clone(), (idx, chunk.len()));
                        frames.push((comp.frame, chunk.len()));
                    }
                }
                total_plain += data_len;
                file_entries.push(FileEntryOut {
                    path: entry.path.clone(),
                    entry_type: "file".to_string(),
                    target: None,
                    mode: Some(entry.mode),
                    size: Some(data_len),
                    blake3: Some(hasher.finalize().to_string()),
                    chunks: Some(hashes),
                });
            }
        }
    }
    fs::create_dir_all(&bundle)?;
    let pack_path = bundle.join(PACK_NAME);
    write_seekable_pack(&pack_path, &frames)?;
    let pack_hash = hash_pack_file(&pack_path, workers)?;
    let mut chunk_infos: Vec<ChunkInfo> = registry
        .iter()
        .map(|(h, (idx, size))| ChunkInfo {
            hash: h.clone(),
            frame_index: *idx,
            size: *size,
        })
        .collect();
    chunk_infos.sort_by_key(|c| c.frame_index);
    let manifest = Manifest {
        format: FORMAT.to_string(),
        namespace_config: "ns:oikos".to_string(),
        env_bundle: "bundle:v1".to_string(),
        version_refs: refs,
        capability_set: caps,
        drv_path: args.drv_path.clone(),
        algo: Algo {
            hash: "blake3".to_string(),
            hash_output_bits: 256,
            thread_min_bytes: THREAD_MIN_BYTES,
            cdc: "gear-nc".to_string(),
            avg_chunk_target: avg,
            min_chunk: lo,
            max_chunk: hi,
            compression: "zstd-seekable".to_string(),
            zstd_level: level,
            frame_per_chunk: true,
            seekable_magic: "0x8f92eab1".to_string(),
        },
        identity_remint: Some(IdentityRemintPolicy {
            mode: "host-remint-on-restore-v1".to_string(),
            machine_id_policy: "new-uuid-per-restore".to_string(),
            hostname_policy: "derived-from-run-id".to_string(),
            credential_policy: "pending-reauth".to_string(),
            random_seed_policy: "new-seed-per-restore-guest-init-overwrite".to_string(),
            vmgenid_policy: "unsupported-firecracker-guest-init-overwrites-var-lib-systemd-random-seed".to_string(),
        }),
        crypto: Crypto {
            mode: "plaintext".to_string(),
            credentials_with_bundle: false,
            ciphertext_only: false,
            kem_algorithm_name: "ML-KEM-1024".to_string(),
            signature_algorithm_name: "ML-DSA-87".to_string(),
            note:
                "ML-KEM-1024 與 ML-DSA-87 僅為參數名稱字串；密文分支未實作，本 bundle 為明文載荷。"
                    .to_string(),
        },
        pack: PackInfo {
            filename: PACK_NAME.to_string(),
            frame_count: Some(frames.len()),
            pack_blake3: pack_hash,
        },
        chunks: chunk_infos,
        files: file_entries,
        excluded_credentials,
        stats: Stats {
            file_count,
            chunk_refs: total_refs,
            unique_chunks: frames.len(),
            plaintext_bytes: total_plain,
        },
    };
    let value = serde_json::to_value(&manifest)?;
    let mut text = serde_json::to_string_pretty(&value)?;
    text.push('\n');
    fs::write(bundle.join(MANIFEST_NAME), text)?;
    Ok(manifest)
}

struct RestoreArgsFull {
    bundle: String,
    dest: String,
    expected_version_refs: Option<Vec<String>>,
    expected_drv_path: Option<String>,
    workers: Option<i64>,
    local_pack_dir: Option<String>,
}

fn resolve_restore_workers(workers: Option<i64>) -> Res<usize> {
    match workers {
        Some(n) => check_workers(n),
        None => Ok(std::thread::available_parallelism()
            .map(|n| n.get())
            .unwrap_or(1)
            .max(1)),
    }
}

fn make_staging_dir(dest: &Path) -> Res<PathBuf> {
    let parent = match dest.parent() {
        Some(p) => p.to_path_buf(),
        None => return Err(berr("還原目標缺少父目錄")),
    };
    let name = dest
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| "dest".to_string());
    let pid = std::process::id();
    for attempt in 0..1000 {
        let candidate = parent.join(format!(".{}-staging-{}-{}", name, pid, attempt));
        match fs::create_dir(&candidate) {
            Ok(()) => return Ok(candidate),
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(AppError::from(e)),
        }
    }
    Err(berr("暫存目錄名稱衝突"))
}

#[derive(Clone, Debug)]
struct FrameTask {
    digest: String,
    local: bool,
    entry: (u64, u32, u32),
    size: usize,
}

fn load_and_decompress(
    task: &FrameTask,
    pack_file: &Path,
    local_file: Option<&Path>,
) -> Res<Vec<u8>> {
    let source = if task.local {
        match local_file {
            Some(f) => f,
            None => return Err(berr("本地 pack 未開啟")),
        }
    } else {
        pack_file
    };
    let frame = read_frame(source, task.entry)?;
    decompress_verify(&task.digest, &frame, task.size)
}

fn restore_one_file(
    entry: &FileEntryOut,
    root: &Path,
    chunk_map: &HashMap<String, ChunkInfo>,
    pack_file: &Path,
    pack_entries: &[(u64, u32, u32)],
    local_file: Option<&Path>,
    local_entries: &[(u64, u32, u32)],
    local_map: &HashMap<String, usize>,
    pool: Option<&rayon::ThreadPool>,
    parallel_chunks: bool,
) -> Res<()> {
    let target = root.join(&entry.path);
    if let Some(parent) = target.parent() {
        fs::create_dir_all(parent)?;
    }
    let chunk_hashes = entry.chunks.clone().unwrap_or_default();
    let mut tasks: Vec<FrameTask> = Vec::with_capacity(chunk_hashes.len());
    for digest in &chunk_hashes {
        let cinfo = chunk_map
            .get(digest)
            .ok_or_else(|| berr(format!("manifest 引用未知 chunk：{}", short_hash(digest))))?;
        if let (Some(idx), Some(_)) = (local_map.get(digest), local_file) {
            let le = local_entries
                .get(*idx)
                .ok_or_else(|| berr("frame_index 超出範圍"))?;
            tasks.push(FrameTask {
                digest: digest.clone(),
                local: true,
                entry: *le,
                size: cinfo.size,
            });
        } else {
            let pe = pack_entries
                .get(cinfo.frame_index)
                .ok_or_else(|| berr("frame_index 超出範圍"))?;
            tasks.push(FrameTask {
                digest: digest.clone(),
                local: false,
                entry: *pe,
                size: cinfo.size,
            });
        }
    }
    let file_size = entry.size.unwrap_or(0);
    let use_parallel = parallel_chunks && file_size >= THREAD_MIN_BYTES && tasks.len() > 1;
    let mut expected_total: u64 = 0;
    for task in &tasks {
        expected_total = expected_total
            .checked_add(task.size as u64)
            .ok_or_else(|| AppError::Integrity(format!("檔案長度不符：{}", entry.path)))?;
    }
    if entry.size != Some(expected_total) {
        return Err(AppError::Integrity(format!(
            "檔案長度不符：{}",
            entry.path
        )));
    }
    let mut batches: Vec<Vec<FrameTask>> = Vec::new();
    let mut batch: Vec<FrameTask> = Vec::new();
    let mut batch_bytes: u64 = 0;
    for task in tasks {
        let task_bytes = task.size as u64;
        if !batch.is_empty()
            && (batch.len() >= RESTORE_BATCH_CHUNKS
                || batch_bytes + task_bytes > RESTORE_BATCH_BYTES)
        {
            batches.push(std::mem::take(&mut batch));
            batch_bytes = 0;
        }
        batch_bytes += task_bytes;
        batch.push(task);
    }
    if !batch.is_empty() {
        batches.push(batch);
    }
    if !target.starts_with(root) {
        return Err(berr(format!("還原目標逃逸：{}", entry.path)));
    }
    let mut out = File::create(&target)?;
    let mut hasher = blake3::Hasher::new();
    let mut total: u64 = 0;
    let stream_res: Res<String> = (|| {
        for batch in &batches {
            let results: Vec<Res<Vec<u8>>> = if use_parallel && batch.len() > 1 {
                match pool {
                    Some(p) => p.install(|| {
                        batch
                            .par_iter()
                            .map(|t| load_and_decompress(t, pack_file, local_file))
                            .collect()
                    }),
                    None => batch
                        .iter()
                        .map(|t| load_and_decompress(t, pack_file, local_file))
                        .collect(),
                }
            } else {
                batch
                    .iter()
                    .map(|t| load_and_decompress(t, pack_file, local_file))
                    .collect()
            };
            for r in results {
                let part = r?;
                out.write_all(&part)?;
                hasher.update(&part);
                total += part.len() as u64;
            }
        }
        out.flush()?;
        Ok(hasher.finalize().to_string())
    })();
    match stream_res {
        Ok(digest) if total == expected_total && entry.blake3.as_deref() == Some(digest.as_str()) => {
            drop(out);
            let mode = entry.mode.unwrap_or(0o644);
            apply_mode(&target, mode)?;
            Ok(())
        }
        Ok(_) => {
            drop(out);
            let _ = fs::remove_file(&target);
            Err(AppError::Integrity(format!(
                "檔案 BLAKE3 不符：{}",
                entry.path
            )))
        }
        Err(e) => {
            drop(out);
            let _ = fs::remove_file(&target);
            Err(e)
        }
    }
}

fn restore_into_staging(
    manifest: &Manifest,
    root: &Path,
    dest_root: &Path,
    chunk_map: &HashMap<String, ChunkInfo>,
    pack_file: &Path,
    pack_entries: &[(u64, u32, u32)],
    local_file: Option<&Path>,
    local_entries: &[(u64, u32, u32)],
    local_map: &HashMap<String, usize>,
    workers: usize,
) -> Res<()> {
    validate_manifest_paths(manifest, Some(dest_root))?;
    validate_manifest_chunks(manifest, Some(pack_entries.len()))?;
    for entry in &manifest.files {
        if entry.entry_type == "dir" {
            fs::create_dir_all(root.join(&entry.path))?;
        }
    }
    let file_entries: Vec<&FileEntryOut> = manifest
        .files
        .iter()
        .filter(|e| e.entry_type == "file")
        .collect();
    let largest = file_entries.iter().filter_map(|e| e.size).max().unwrap_or(0);
    let file_parallel = workers > 1 && file_entries.len() >= workers && largest <= 64 * 1024 * 1024;
    let any_chunk_parallel = workers > 1
        && file_entries.iter().any(|e| {
            e.size.unwrap_or(0) >= THREAD_MIN_BYTES
                && e.chunks.as_ref().map(|c| c.len() > 1).unwrap_or(false)
        });
    let pool = if workers > 1 && (file_parallel || any_chunk_parallel) {
        Some(
            rayon::ThreadPoolBuilder::new()
                .num_threads(workers)
                .build()
                .map_err(|e| berr(e.to_string()))?,
        )
    } else {
        None
    };
    if file_parallel {
        match pool.as_ref() {
            Some(p) => {
                let results: Vec<Res<()>> = p.install(|| {
                    file_entries
                        .par_iter()
                        .map(|entry| {
                            restore_one_file(
                                entry,
                                root,
                                chunk_map,
                                pack_file,
                                pack_entries,
                                local_file,
                                local_entries,
                                local_map,
                                None,
                                false,
                            )
                        })
                        .collect()
                });
                for r in results {
                    r?;
                }
            }
            None => {
                for entry in &file_entries {
                    restore_one_file(
                        entry,
                        root,
                        chunk_map,
                        pack_file,
                        pack_entries,
                        local_file,
                        local_entries,
                        local_map,
                        None,
                        false,
                    )?;
                }
            }
        }
    } else {
        for entry in &file_entries {
            restore_one_file(
                entry,
                root,
                chunk_map,
                pack_file,
                pack_entries,
                local_file,
                local_entries,
                local_map,
                pool.as_ref(),
                workers > 1,
            )?;
        }
    }
    for entry in &manifest.files {
        if entry.entry_type != "symlink" {
            continue;
        }
        let target = root.join(&entry.path);
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent)?;
        }
        if target.is_symlink() || target.exists() {
            fs::remove_file(&target)?;
        }
        let link_target = entry
            .target
            .clone()
            .ok_or_else(|| berr(format!("manifest 缺 symlink target：{}", entry.path)))?;
        make_symlink(&link_target, &target)?;
    }
    let mut dirs: Vec<&FileEntryOut> = manifest
        .files
        .iter()
        .filter(|e| e.entry_type == "dir")
        .collect();
    dirs.sort_by_key(|e| std::cmp::Reverse(e.path.matches('/').count()));
    for entry in dirs {
        let target = root.join(&entry.path);
        let mode = entry.mode.unwrap_or(0o755);
        apply_mode(&target, mode)?;
    }
    Ok(())
}

struct InstanceIdentity {
    run_id: String,
    machine_id: String,
    hostname: String,
    random_seed: Vec<u8>,
    random_seed_hex: String,
}

struct RemintOutcome {
    deleted_paths: Vec<String>,
    extra_paths: Vec<String>,
}

fn read_urandom(n: usize) -> Res<Vec<u8>> {
    let mut buf = vec![0u8; n];
    #[cfg(unix)]
    {
        let mut f = File::open("/dev/urandom")?;
        f.read_exact(&mut buf)?;
    }
    #[cfg(not(unix))]
    {
        getrandom::fill(&mut buf).map_err(|e| berr(format!("getrandom failed: {e}")))?;
    }
    Ok(buf)
}

fn uuid_text(raw: &[u8]) -> Res<String> {
    if raw.len() < 16 {
        return Err(berr("隨機種子長度不足"));
    }
    let mut b = [0u8; 16];
    b.copy_from_slice(&raw[..16]);
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    let hex = hex_text(&b);
    Ok(format!(
        "{}-{}-{}-{}-{}",
        &hex[0..8],
        &hex[8..12],
        &hex[12..16],
        &hex[16..20],
        &hex[20..32]
    ))
}

fn hex_text(raw: &[u8]) -> String {
    raw.iter().map(|x| format!("{:02x}", x)).collect()
}

fn new_instance_identity() -> Res<InstanceIdentity> {
    let run_id = uuid_text(&read_urandom(16)?)?;
    let stripped = run_id.replace('-', "");
    let mut machine_id = hex_text(&read_urandom(16)?);
    while machine_id == stripped {
        machine_id = hex_text(&read_urandom(16)?);
    }
    let random_seed = read_urandom(256)?;
    let random_seed_hex = hex_text(&random_seed);
    let hostname = format!("oikos-{}", &stripped[..8]);
    Ok(InstanceIdentity {
        run_id,
        machine_id,
        hostname,
        random_seed,
        random_seed_hex,
    })
}

fn is_credential_basename(name: &str) -> bool {
    let low = name.to_ascii_lowercase();
    if low == "pending-reauth.json" || low == "identity-remint.json" {
        return false;
    }
    if low.contains("credential") {
        return true;
    }
    if matches!(
        low.as_str(),
        "session-token"
            | "session_token"
            | "session-token.json"
            | "session_token.json"
            | "token.json"
            | "auth-token"
            | "auth_token"
            | "auth-token.json"
            | "auth_token.json"
    ) {
        return true;
    }
    low.ends_with(".token")
}

fn is_ssh_host_key_basename(name: &str) -> bool {
    name.starts_with("ssh_host_") && name.contains("_key")
}

fn remint_staging(root: &Path, identity: &InstanceIdentity) -> Res<RemintOutcome> {
    let mut reminted: Vec<String> = Vec::new();
    let mut deleted: Vec<String> = Vec::new();
    let mut stack: Vec<PathBuf> = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        let mut entries: Vec<_> = fs::read_dir(&dir)?.collect::<Result<Vec<_>, _>>()?;
        entries.sort_by_key(|e| e.file_name());
        for entry in entries {
            let full = entry.path();
            let rel = full
                .strip_prefix(root)
                .map(|p| p.to_string_lossy().replace('\\', "/"))
                .unwrap_or_default();
            let base = entry.file_name().to_string_lossy().into_owned();
            let ft = entry.file_type()?;
            if ft.is_symlink() {
                if is_credential_basename(&base) || is_ssh_host_key_basename(&base) {
                    fs::remove_file(&full)?;
                    reminted.push(rel.clone());
                    deleted.push(rel);
                }
                continue;
            }
            if ft.is_dir() {
                stack.push(full);
                continue;
            }
            if !ft.is_file() {
                continue;
            }
            if is_credential_basename(&base) || is_ssh_host_key_basename(&base) {
                fs::remove_file(&full)?;
                reminted.push(rel.clone());
                deleted.push(rel);
                continue;
            }
            if rel == "etc/machine-id" || rel == "var/lib/dbus/machine-id" {
                fs::write(&full, format!("{}\n", identity.machine_id))?;
                apply_mode(&full, 0o444)?;
                reminted.push(rel);
                continue;
            }
            if rel == "etc/hostname" {
                fs::write(&full, format!("{}\n", identity.hostname))?;
                apply_mode(&full, 0o644)?;
                reminted.push(rel);
                continue;
            }
            if matches!(base.as_str(), "random-seed" | "urandom-seed" | "random_seed") {
                fs::write(&full, &identity.random_seed)?;
                apply_mode(&full, 0o600)?;
                reminted.push(rel);
                continue;
            }
            if base == ".oikos-state.json" || base == "runtime-spec.json" {
                let text = fs::read_to_string(&full)?;
                let mut value: serde_json::Value = serde_json::from_str(&text)?;
                if let Some(obj) = value.as_object_mut() {
                    let prior = obj
                        .get("run_id")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string());
                    if base == ".oikos-state.json" || obj.contains_key("run_id") {
                        obj.insert(
                            "run_id".to_string(),
                            serde_json::Value::String(identity.run_id.clone()),
                        );
                    }
                    if base == ".oikos-state.json" {
                        if let Some(p) = prior {
                            if !p.is_empty() && p != identity.run_id {
                                obj.insert(
                                    "resumed_from_run_id".to_string(),
                                    serde_json::Value::String(p),
                                );
                            }
                        }
                    }
                }
                let mut out = serde_json::to_string_pretty(&value)?;
                out.push('\n');
                fs::write(&full, out)?;
                reminted.push(rel);
                continue;
            }
        }
    }
    reminted.sort();
    let creds = root.join("creds");
    fs::create_dir_all(&creds)?;
    let pending = creds.join("pending-reauth.json");
    fs::write(
        &pending,
        "{\"credential_mode\":\"pending_reauth\",\"state\":\"pending-reauth\"}\n",
    )?;
    apply_mode(&pending, 0o600)?;
    let record = serde_json::json!({
        "credential_mode": "pending_reauth",
        "credential_state": "pending-reauth",
        "format": "oikos-identity-remint/1",
        "hostname": identity.hostname,
        "machine_id": identity.machine_id,
        "random_seed_hex": identity.random_seed_hex,
        "reminted_paths": reminted,
        "run_id": identity.run_id,
        "seed_policy": "host-urandom-seed-guest-init-overwrite-systemd-random-seed",
        "ssh_host_key_mode": "removed-pending-regeneration",
        "vmgenid": "unsupported-firecracker-guest-init-seed-overwrite"
    });
    let identity_path = root.join("identity-remint.json");
    let mut text = serde_json::to_string_pretty(&record)?;
    text.push('\n');
    fs::write(&identity_path, text)?;
    apply_mode(&identity_path, 0o600)?;
    Ok(RemintOutcome {
        deleted_paths: deleted,
        extra_paths: vec![
            "creds/pending-reauth.json".to_string(),
            "identity-remint.json".to_string(),
        ],
    })
}

fn commit_staging(staging: &Path, dest: &Path, manifest: &Manifest, remint: &RemintOutcome) -> Res<()> {
    validate_manifest_paths(manifest, Some(dest))?;
    if !dest.exists() {
        fs::rename(staging, dest)?;
        return Ok(());
    }
    for entry in &manifest.files {
        let target = dest.join(&entry.path);
        let conflict = match entry.entry_type.as_str() {
            "dir" => target.is_symlink() || (target.exists() && !target.is_dir()),
            "file" | "symlink" => target.is_dir() && !target.is_symlink(),
            _ => false,
        };
        if conflict {
            return Err(berr(format!("還原目標路徑衝突：{}", entry.path)));
        }
    }
    for entry in &manifest.files {
        if entry.entry_type == "dir" {
            let target = dest.join(&entry.path);
            ensure_parent_inside(dest, &target)?;
            fs::create_dir_all(&target)?;
        }
    }
    for entry in &manifest.files {
        if entry.entry_type != "file" {
            continue;
        }
        let from = staging.join(&entry.path);
        let to = dest.join(&entry.path);
        ensure_parent_inside(dest, &to)?;
        if let Some(parent) = to.parent() {
            fs::create_dir_all(parent)?;
        }
        ensure_parent_inside(dest, &to)?;
        fs::rename(&from, &to)?;
    }
    for entry in &manifest.files {
        if entry.entry_type != "symlink" {
            continue;
        }
        let from = staging.join(&entry.path);
        let to = dest.join(&entry.path);
        ensure_parent_inside(dest, &to)?;
        if let Some(parent) = to.parent() {
            fs::create_dir_all(parent)?;
        }
        ensure_parent_inside(dest, &to)?;
        if to.is_symlink() || to.exists() {
            fs::remove_file(&to)?;
        }
        fs::rename(&from, &to)?;
    }
    for rel in &remint.extra_paths {
        let from = staging.join(rel);
        if !from.exists() {
            continue;
        }
        let to = dest.join(rel);
        ensure_parent_inside(dest, &to)?;
        if let Some(parent) = to.parent() {
            fs::create_dir_all(parent)?;
        }
        ensure_parent_inside(dest, &to)?;
        if to.is_symlink() || to.exists() {
            if to.is_dir() && !to.is_symlink() {
                return Err(berr(format!("還原目標路徑衝突：{}", rel)));
            }
            fs::remove_file(&to)?;
        }
        fs::rename(&from, &to)?;
    }
    for rel in &remint.deleted_paths {
        let target = dest.join(rel);
        ensure_parent_inside(dest, &target)?;
        if target.is_symlink() || target.is_file() {
            fs::remove_file(&target)?;
        }
    }
    let mut dirs: Vec<&FileEntryOut> = manifest
        .files
        .iter()
        .filter(|e| e.entry_type == "dir")
        .collect();
    dirs.sort_by_key(|e| std::cmp::Reverse(e.path.matches('/').count()));
    for entry in dirs {
        let target = dest.join(&entry.path);
        ensure_parent_inside(dest, &target)?;
        if target.is_symlink() {
            return Err(berr(format!("還原目標路徑衝突：{}", entry.path)));
        }
        let mode = entry.mode.unwrap_or(0o755);
        apply_mode(&target, mode)?;
    }
    Ok(())
}

fn restore_cmd(args: &RestoreArgsFull) -> Res<Manifest> {
    let workers = resolve_restore_workers(args.workers)?;
    let bundle = resolve_path(Path::new(&args.bundle));
    let dest = resolve_path(Path::new(&args.dest));
    if paths_overlap(&bundle, &dest) {
        return Err(berr("還原目標不得與 bundle 目錄重疊"));
    }
    let manifest = load_manifest(&bundle)?;
    if let Some(expected) = &args.expected_version_refs {
        if !refs_equal(expected, &manifest.version_refs) {
            return Err(AppError::Verify(
                "version_refs 兩側不等，拒絕還原（Class B）".to_string(),
            ));
        }
    }
    if let Some(expected) = &args.expected_drv_path {
        if manifest.drv_path.as_deref() != Some(expected.as_str()) {
            return Err(AppError::Verify(
                "drv_path 兩側不等，拒絕還原（Class B）".to_string(),
            ));
        }
    }
    if manifest.algo.hash != "blake3" || manifest.algo.compression != "zstd-seekable" {
        let algo_json = serde_json::to_string(&manifest.algo).unwrap_or_else(|_| "{}".to_string());
        return Err(berr(format!("不支援的 algo 標識：{}", algo_json)));
    }
    validate_manifest_paths(&manifest, Some(&dest))?;
    let mut chunk_map: HashMap<String, ChunkInfo> = HashMap::new();
    for c in &manifest.chunks {
        chunk_map.insert(c.hash.clone(), c.clone());
    }
    let pack_name = if manifest.pack.filename.is_empty() {
        PACK_NAME.to_string()
    } else {
        manifest.pack.filename.clone()
    };
    let pack_path = bundle.join(&pack_name);
    if !pack_path.is_file() {
        return Err(berr(format!("找不到 pack 檔案：{}", pack_path.display())));
    }
    if manifest.pack.pack_blake3.is_empty() {
        return Err(AppError::Integrity("manifest 缺 pack_blake3".to_string()));
    }
    let pack_hash = hash_pack_file(&pack_path, workers)?;
    if pack_hash != manifest.pack.pack_blake3 {
        return Err(AppError::Integrity(format!(
            "pack BLAKE3 不符：{} != {}",
            short_hash(&pack_hash),
            short_hash(&manifest.pack.pack_blake3)
        )));
    }
    let entries = read_seek_table(&pack_path)?;
    if let Some(expected_count) = manifest.pack.frame_count {
        if entries.len() != expected_count {
            return Err(berr("pack frame 數與 manifest 不符"));
        }
    }
    validate_manifest_chunks(&manifest, Some(entries.len()))?;
    for c in &manifest.chunks {
        let seek = entries
            .get(c.frame_index)
            .ok_or_else(|| berr("frame_index 超出範圍"))?;
        if seek.2 as usize != c.size {
            return Err(AppError::Integrity(format!(
                "chunk {} seek table 大小不符",
                short_hash(&c.hash)
            )));
        }
    }
    let mut local_path: Option<PathBuf> = None;
    let mut local_entries: Vec<(u64, u32, u32)> = Vec::new();
    let mut local_map: HashMap<String, usize> = HashMap::new();
    if let Some(local_dir) = &args.local_pack_dir {
        let local_bundle = resolve_path(Path::new(local_dir));
        let local_manifest = load_manifest(&local_bundle)?;
        let local_name = if local_manifest.pack.filename.is_empty() {
            PACK_NAME.to_string()
        } else {
            local_manifest.pack.filename.clone()
        };
        let lp = local_bundle.join(&local_name);
        if !lp.is_file() {
            return Err(berr(format!("找不到 pack 檔案：{}", lp.display())));
        }
        if local_manifest.pack.pack_blake3.is_empty() {
            return Err(AppError::Integrity("manifest 缺 pack_blake3".to_string()));
        }
        let local_pack_hash = hash_pack_file(&lp, workers)?;
        if local_pack_hash != local_manifest.pack.pack_blake3 {
            return Err(AppError::Integrity(format!(
                "pack BLAKE3 不符：{} != {}",
                short_hash(&local_pack_hash),
                short_hash(&local_manifest.pack.pack_blake3)
            )));
        }
        local_entries = read_seek_table(&lp)?;
        validate_manifest_chunks(&local_manifest, Some(local_entries.len()))?;
        for c in &local_manifest.chunks {
            local_map.insert(c.hash.clone(), c.frame_index);
        }
        local_path = Some(lp);
    }
    if dest.exists() && !dest.is_dir() {
        return Err(berr(format!(
            "還原目標不是目錄：{}",
            dest.display()
        )));
    }
    let dest_parent = match dest.parent() {
        Some(p) if !p.as_os_str().is_empty() => p.to_path_buf(),
        _ => PathBuf::from("."),
    };
    fs::create_dir_all(&dest_parent)?;
    let pack_file = pack_path.clone();
    let local_file: Option<PathBuf> = match &local_path {
        Some(p) => Some(p.clone()),
        None => None,
    };
    let identity = new_instance_identity()?;
    let staging = make_staging_dir(&dest)?;
    let outcome = restore_into_staging(
        &manifest,
        &staging,
        &dest,
        &chunk_map,
        &pack_file,
        &entries,
        local_file.as_deref(),
        &local_entries,
        &local_map,
        workers,
    )
    .and_then(|()| remint_staging(&staging, &identity))
    .and_then(|remint| commit_staging(&staging, &dest, &manifest, &remint));
    if let Err(e) = outcome {
        let _ = fs::remove_dir_all(&staging);
        return Err(e);
    }
    if staging.exists() {
        let _ = fs::remove_dir_all(&staging);
    }
    Ok(manifest)
}

enum Command {
    Seal(SealArgsFull),
    Restore(RestoreArgsFull),
    Verify {
        bundle: String,
        expected_version_refs: Vec<String>,
        expected_drv_path: Option<String>,
    },
}

enum ParseOutcome {
    Run(Command),
    Exit(i32),
}

fn usage_exit(usage: &str, code: i32) -> ParseOutcome {
    if code == 0 {
        print!("{}", usage);
    } else {
        eprint!("{}", usage);
    }
    ParseOutcome::Exit(code)
}

fn parse_int_value(raw: &str, usage: &str) -> Result<i64, ParseOutcome> {
    raw.parse::<i64>().map_err(|_| usage_exit(usage, 2))
}

fn split_flag(token: &str) -> (&str, Option<String>) {
    match token.split_once('=') {
        Some((name, value)) => (name, Some(value.to_string())),
        None => (token, None),
    }
}

fn take_value(
    tokens: &mut std::iter::Peekable<std::vec::IntoIter<String>>,
    inline: Option<String>,
    usage: &str,
) -> Result<String, ParseOutcome> {
    if let Some(v) = inline {
        if v.is_empty() {
            return Err(usage_exit(usage, 2));
        }
        return Ok(v);
    }
    match tokens.next() {
        Some(v) => Ok(v),
        None => Err(usage_exit(usage, 2)),
    }
}

fn parse_seal(tokens: Vec<String>) -> ParseOutcome {
    let usage = SEAL_USAGE;
    let mut it = tokens.into_iter().peekable();
    let mut positionals: Vec<String> = Vec::new();
    let mut version_refs: Vec<String> = Vec::new();
    let mut capability: Vec<String> = Vec::new();
    let mut avg_chunk: i64 = DEFAULT_AVG_CHUNK;
    let mut zstd_level: i64 = DEFAULT_ZSTD_LEVEL;
    let mut workers: i64 = DEFAULT_WORKERS;
    let mut drv_path: Option<String> = None;
    let mut ciphertext_only = false;
    let mut credentials_with_bundle = false;
    while let Some(token) = it.next() {
        if token == "-h" || token == "--help" {
            return usage_exit(usage, 0);
        } else if let Some(rest) = token.strip_prefix("--") {
            let (name, inline) = split_flag(rest);
            match name {
                "version-ref" => match take_value(&mut it, inline, usage) {
                    Ok(v) => version_refs.push(v),
                    Err(e) => return e,
                },
                "capability" => match take_value(&mut it, inline, usage) {
                    Ok(v) => capability.push(v),
                    Err(e) => return e,
                },
                "avg-chunk" => match take_value(&mut it, inline, usage) {
                    Ok(v) => match parse_int_value(&v, usage) {
                        Ok(n) => avg_chunk = n,
                        Err(e) => return e,
                    },
                    Err(e) => return e,
                },
                "zstd-level" => match take_value(&mut it, inline, usage) {
                    Ok(v) => match parse_int_value(&v, usage) {
                        Ok(n) => zstd_level = n,
                        Err(e) => return e,
                    },
                    Err(e) => return e,
                },
                "workers" => match take_value(&mut it, inline, usage) {
                    Ok(v) => match parse_int_value(&v, usage) {
                        Ok(n) => workers = n,
                        Err(e) => return e,
                    },
                    Err(e) => return e,
                },
                "drv-path" => match take_value(&mut it, inline, usage) {
                    Ok(v) => drv_path = Some(v),
                    Err(e) => return e,
                },
                "ciphertext-only" => {
                    if inline.is_some() {
                        return usage_exit(usage, 2);
                    }
                    ciphertext_only = true;
                }
                "credentials-with-bundle" => {
                    if inline.is_some() {
                        return usage_exit(usage, 2);
                    }
                    credentials_with_bundle = true;
                }
                _ => return usage_exit(usage, 2),
            }
        } else if token.starts_with('-') && token.len() > 1 {
            return usage_exit(usage, 2);
        } else {
            positionals.push(token);
        }
    }
    if positionals.len() != 2 {
        return usage_exit(usage, 2);
    }
    let caps = if capability.is_empty() {
        vec!["caps:v1".to_string()]
    } else {
        capability
    };
    ParseOutcome::Run(Command::Seal(SealArgsFull {
        src: positionals.remove(0),
        bundle: positionals.remove(0),
        version_refs,
        capability_set: caps,
        avg_chunk,
        zstd_level,
        workers,
        drv_path,
        ciphertext_only,
        credentials_with_bundle,
    }))
}

fn parse_restore(tokens: Vec<String>) -> ParseOutcome {
    let usage = RESTORE_USAGE;
    let mut it = tokens.into_iter().peekable();
    let mut positionals: Vec<String> = Vec::new();
    let mut expected: Option<Vec<String>> = None;
    let mut expected_drv_path: Option<String> = None;
    let mut workers: Option<i64> = None;
    let mut local_pack_dir: Option<String> = None;
    while let Some(token) = it.next() {
        if token == "-h" || token == "--help" {
            return usage_exit(usage, 0);
        } else if let Some(rest) = token.strip_prefix("--") {
            let (name, inline) = split_flag(rest);
            match name {
                "expected-version-ref" => match take_value(&mut it, inline, usage) {
                    Ok(v) => {
                        expected.get_or_insert_with(Vec::new).push(v);
                    }
                    Err(e) => return e,
                },
                "expected-drv-path" => match take_value(&mut it, inline, usage) {
                    Ok(v) => expected_drv_path = Some(v),
                    Err(e) => return e,
                },
                "workers" => match take_value(&mut it, inline, usage) {
                    Ok(v) => match parse_int_value(&v, usage) {
                        Ok(n) => workers = Some(n),
                        Err(e) => return e,
                    },
                    Err(e) => return e,
                },
                "local-pack-dir" => match take_value(&mut it, inline, usage) {
                    Ok(v) => local_pack_dir = Some(v),
                    Err(e) => return e,
                },
                _ => return usage_exit(usage, 2),
            }
        } else if token.starts_with('-') && token.len() > 1 {
            return usage_exit(usage, 2);
        } else {
            positionals.push(token);
        }
    }
    if positionals.len() != 2 {
        return usage_exit(usage, 2);
    }
    ParseOutcome::Run(Command::Restore(RestoreArgsFull {
        bundle: positionals.remove(0),
        dest: positionals.remove(0),
        expected_version_refs: expected,
        expected_drv_path,
        workers,
        local_pack_dir,
    }))
}

fn parse_verify(tokens: Vec<String>) -> ParseOutcome {
    let usage = VERIFY_USAGE;
    let mut it = tokens.into_iter().peekable();
    let mut positionals: Vec<String> = Vec::new();
    let mut expected: Vec<String> = Vec::new();
    let mut expected_drv_path: Option<String> = None;
    while let Some(token) = it.next() {
        if token == "-h" || token == "--help" {
            return usage_exit(usage, 0);
        } else if let Some(rest) = token.strip_prefix("--") {
            let (name, inline) = split_flag(rest);
            match name {
                "expected-version-ref" => match take_value(&mut it, inline, usage) {
                    Ok(v) => expected.push(v),
                    Err(e) => return e,
                },
                "expected-drv-path" => match take_value(&mut it, inline, usage) {
                    Ok(v) => expected_drv_path = Some(v),
                    Err(e) => return e,
                },
                _ => return usage_exit(usage, 2),
            }
        } else if token.starts_with('-') && token.len() > 1 {
            return usage_exit(usage, 2);
        } else {
            positionals.push(token);
        }
    }
    if positionals.len() != 1 {
        return usage_exit(usage, 2);
    }
    ParseOutcome::Run(Command::Verify {
        bundle: positionals.remove(0),
        expected_version_refs: expected,
        expected_drv_path,
    })
}

fn parse_args(args: Vec<String>) -> ParseOutcome {
    let mut it = args.into_iter();
    let first = match it.next() {
        Some(a) => a,
        None => return usage_exit(TOP_USAGE, 2),
    };
    if first == "-h" || first == "--help" {
        return usage_exit(TOP_USAGE, 0);
    }
    let rest: Vec<String> = it.collect();
    match first.as_str() {
        "seal" => parse_seal(rest),
        "restore" => parse_restore(rest),
        "verify" => parse_verify(rest),
        _ => usage_exit(TOP_USAGE, 2),
    }
}

fn error_exit(err: AppError) -> i32 {
    match err {
        AppError::Verify(msg) => {
            eprintln!("verify 拒絕：{}", msg);
            3
        }
        AppError::NotImplemented(msg) => {
            eprintln!("未實作：{}", msg);
            4
        }
        AppError::Bundle(msg) => {
            eprintln!("錯誤：{}", msg);
            1
        }
        AppError::Integrity(msg) => {
            eprintln!("錯誤：{}", msg);
            1
        }
    }
}

fn run() -> i32 {
    let argv: Vec<String> = std::env::args_os()
        .skip(1)
        .map(|a| a.to_string_lossy().into_owned())
        .collect();
    match parse_args(argv) {
        ParseOutcome::Exit(code) => code,
        ParseOutcome::Run(Command::Seal(args)) => match seal_cmd(&args) {
            Ok(manifest) => {
                let out = serde_json::json!({"cmd": "seal", "stats": manifest.stats, "pack": manifest.pack});
                println!("{}", out);
                0
            }
            Err(e) => error_exit(e),
        },
        ParseOutcome::Run(Command::Restore(args)) => match restore_cmd(&args) {
            Ok(manifest) => {
                let out = serde_json::json!({"cmd": "restore", "stats": manifest.stats});
                println!("{}", out);
                0
            }
            Err(e) => error_exit(e),
        },
        ParseOutcome::Run(Command::Verify {
            bundle,
            expected_version_refs,
            expected_drv_path,
        }) => match verify_manifest(
            Path::new(&bundle),
            &expected_version_refs,
            expected_drv_path.as_deref(),
        ) {
            Ok(_) => {
                println!("{}", serde_json::json!({"cmd": "verify", "result": "pass"}));
                0
            }
            Err(e) => error_exit(e),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn file_entry(path: &str, entry_type: &str, target: Option<&str>) -> FileEntryOut {
        FileEntryOut {
            path: path.to_string(),
            entry_type: entry_type.to_string(),
            target: target.map(|s| s.to_string()),
            mode: Some(0o644),
            size: Some(0),
            blake3: Some(String::new()),
            chunks: Some(Vec::new()),
        }
    }

    #[test]
    fn sanitize_mode_clears_setuid_setgid_and_writes() {
        assert_eq!(sanitize_restore_mode(0o4777), 0o755);
        assert_eq!(sanitize_restore_mode(0o7777), 0o755);
        assert_eq!(sanitize_restore_mode(0o640), 0o640);
        assert_eq!(sanitize_restore_mode(0o600), 0o600);
    }

    #[test]
    fn relative_path_rejects_traversal() {
        assert!(validate_relative_path("a/b.txt").is_ok());
        assert!(validate_relative_path("../evil").is_err());
        assert!(validate_relative_path("a/../evil").is_err());
        assert!(validate_relative_path("/abs/evil").is_err());
        assert!(validate_relative_path("a\\evil").is_err());
        assert!(validate_relative_path("").is_err());
        assert!(validate_relative_path("./a").is_err());
    }

    #[test]
    fn pack_filename_must_be_basename() {
        assert!(validate_pack_filename("pack.zst").is_ok());
        assert!(validate_pack_filename("").is_ok());
        assert!(validate_pack_filename("../pack.zst").is_err());
        assert!(validate_pack_filename("sub/pack.zst").is_err());
        assert!(validate_pack_filename("/pack.zst").is_err());
        assert!(validate_pack_filename("..").is_err());
        assert!(validate_pack_filename("a\\pack.zst").is_err());
    }

    #[test]
    fn symlink_target_must_stay_inside() {
        let root = Path::new("/tmp/oikos-dest-check");
        assert!(validate_symlink_target("sub/link", "../a.txt", Some(root)).is_ok());
        assert!(validate_symlink_target("sub/link", "../../evil", Some(root)).is_err());
        assert!(validate_symlink_target("link", "/tmp/oikos-dest-check/a.txt", Some(root)).is_ok());
        assert!(validate_symlink_target("link", "/etc/passwd", Some(root)).is_err());
        assert!(validate_symlink_target("link", "/etc/passwd", None).is_err());
    }

    #[test]
    fn manifest_rejects_file_under_symlink() {
        let manifest = Manifest {
            files: vec![
                file_entry("link", "symlink", Some("a.txt")),
                file_entry("link/evil", "file", None),
            ],
            ..Default::default()
        };
        assert!(validate_manifest_paths(&manifest, None).is_err());
    }

    #[test]
    fn content_detection_rejects_private_key_and_token_markers() {
        assert!(contains_suspected_credential(b"-----BEGIN OPENSSH PRIVATE KEY-----\nabc"));
        assert!(contains_suspected_credential(b"token ghp_1234567890abcdef"));
        assert!(!contains_suspected_credential(b"ordinary payload\n"));
    }

    #[test]
    fn symlink_chain_escaping_root_is_rejected() {
        let manifest = Manifest { files: vec![file_entry("a", "symlink", Some("b")), file_entry("b", "symlink", Some("../outside"))], ..Default::default() };
        assert!(validate_manifest_paths(&manifest, None).is_err());
    }

    #[test]
    fn decompress_rejects_oversized_claim_before_alloc() {
        let digest = "0".repeat(64);
        assert!(decompress_verify(&digest, &[], (MAX_CHUNK_BYTES + 1) as usize).is_err());
    }
}

fn main() {
    std::process::exit(run());
}
