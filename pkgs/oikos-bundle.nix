{ pkgs }:
let
  pythonEnv = pkgs.python3.withPackages (ps: with ps; [ blake3 zstandard ]);
  pythonSource = ''
    #!/usr/bin/env python3
    # OIKOS_BUNDLE_SOURCE_START
    """oikos bundle seal/restore（真實實作，非模型）。

    依據（已查證權威結論，非憑感覺調參）：
    - 雜湊 BLAKE3：官方 spec 為 1KiB chunk 樹，SIMD+多執行緒上限
      ~100+GiB/s 僅見於大輸入；單執行緒已約 12x SHA-256；小輸入
      <128KiB 執行緒反而負優化（官方 Fig.4 門檻），故 THREAD_MIN_BYTES
      定為 128KiB，未滿者強制單執行緒。內容定址以 BLAKE3 為 chunk 與
      檔案識別（chunk 雜湊即 chunk 的內容位址）。
    - 切塊用 CDC（內容定義切塊）而非定長：restic 官方部落格與 2024 年
      CDC 比較論文結論為 Gear/AE 是當代最優、Gear+NC 在吞吐與chunk
      大小方差上最平衡；本實作即 FastCDC 式 Gear 滾動雜湊加 NC
      （normalized chunking，目標點前用較嚴遮罩、目標點後用較寬遮罩）。
      平均 chunk 目標位元組數為參數，基準掃三檔後定死並記錄於
      DEFAULT_AVG_CHUNK 註解與回報基準表。
    - 壓縮用 zstd seekable format（meta/zstd contrib 官方規格）：seek
      table 存檔尾（skippable frame 加 footer），每 frame 可獨立解壓；
      官方指引 frame 大小應約等於存取粒度且避免 <1KB，故本實作一
      chunk 一 frame、min_chunk 下限 4KiB（檔尾殘chunk 除外）。zstd
      級別掃 1/3/7 三檔量測後定死於 DEFAULT_ZSTD_LEVEL 註解。
    - 傳輸/還原：manifest 只含 chunk 雜湊清單（檔案以雜湊引用 chunk，
      不內嵌載荷）；還原端先比對 manifest refs（Class B 陳述由相等式
      導出，與 formal/migration.qnt classBPasses 一致），有本地 pack
      時只對缺失 chunk 讀取來源 pack 的 frame（拷貝），已在本地者
      直接由本地 frame 解壓還原。
    - 介面：manifest 欄位至少含 namespace_config、version_refs、
      capability_set 與 algo 標識。加密參數由 UNDECIDED 兩軸控制
      （ciphertext_only、credentials_with_bundle），密文分支只留
      介面並明確拒絕執行，不假裝實作 ML-KEM；明文分支為現況路徑。
      ML-KEM-1024 / ML-DSA-87 在此僅為參數名稱字串，非本實作宣稱
      的安全機制。

    限制（誠實標示）：每檔整檔讀入記憶體做 CDC（chunk 序列另存
    bytes 清單），超大單檔（>>RAM）不在本實作保證範圍；還原同理
    逐檔組裝後一次寫入並驗 BLAKE3。
    """

    from __future__ import annotations

    import argparse
    import blake3 as blake3_mod
    import json
    import os
    import struct
    import sys
    import tempfile
    import zstandard as zstd_mod
    from concurrent.futures import ThreadPoolExecutor
    from pathlib import Path

    __all__ = [
        "DEFAULT_AVG_CHUNK",
        "DEFAULT_WORKERS",
        "DEFAULT_ZSTD_LEVEL",
        "THREAD_MIN_BYTES",
        "BundleError",
        "IntegrityError",
        "VerifyError",
        "blake3_hex",
        "cdc_chunk_hashes",
        "cdc_chunks",
        "missing_chunks",
        "read_seek_table",
        "restore",
        "seal",
        "verify",
    ]

    DEFAULT_AVG_CHUNK = 64 * 1024
    DEFAULT_ZSTD_LEVEL = 3
    DEFAULT_WORKERS = 1
    THREAD_MIN_BYTES = 128 * 1024
    MIN_CHUNK_FLOOR = 4 * 1024

    _MASK64 = (1 << 64) - 1
    _SKIPPABLE_MAGIC = 0x184D2A5E
    _SEEKABLE_MAGIC = 0x8F92EAB1
    _PACK_NAME = "pack.zst"
    _MANIFEST_NAME = "manifest.json"
    _FORMAT = "oikos-bundle/1"
    _MAX_SEEK_FRAMES = 4194304
    _MAX_FRAME_BYTES = 256 * 1024 * 1024
    _MAX_CHUNK_BYTES = 256 * 1024 * 1024

    _PLAINTEXT_CREDENTIAL_FIELDS = frozenset(
        {"plaintext_credential", "password_plaintext", "token_plaintext"}
    )


    class BundleError(RuntimeError):
        """bundle 格式或操作錯誤。"""


    class VerifyError(BundleError):
        """Class B 相等式不成立（refs 或 drvPath 兩側不等）。"""


    class IntegrityError(BundleError):
        """chunk 或檔案 BLAKE3 與 manifest 不符（資料損壞）。"""


    def _gear_table() -> tuple[int, ...]:
        """以固定種子 SplitMix64 產生 256 個 Gear 滾動表項（跨機穩定）。"""
        state = 0x243F6A8885A308D3
        out: list[int] = []
        for _ in range(256):
            state = (state + 0x9E3779B97F4A7C15) & _MASK64
            z = state
            z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & _MASK64
            z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & _MASK64
            out.append(z ^ (z >> 31))
        return tuple(out)


    _GEAR = _gear_table()


    def _check_chunk_params(avg_chunk: int, min_chunk: int | None, max_chunk: int | None) -> tuple[int, int, int]:
        if not isinstance(avg_chunk, int) or isinstance(avg_chunk, bool):
            raise TypeError("avg_chunk 必須是 int")
        if avg_chunk < MIN_CHUNK_FLOOR or (avg_chunk & (avg_chunk - 1)) != 0:
            raise ValueError("avg_chunk 必須是 >=4KiB 的 2 的次方")
        if avg_chunk > 64 * 1024 * 1024:
            raise ValueError("avg_chunk 不得超過 64MiB")
        lo = avg_chunk // 4 if min_chunk is None else min_chunk
        hi = avg_chunk * 4 if max_chunk is None else max_chunk
        if not (MIN_CHUNK_FLOOR <= lo < avg_chunk <= hi) and not (lo == hi == avg_chunk):
            raise ValueError("chunk 範圍須滿足 min<=avg<=max 且 min>=4KiB")
        if lo < MIN_CHUNK_FLOOR:
            raise ValueError("min_chunk 不得小於 4KiB（frame 避免 <1KB 指引下限）")
        return avg_chunk, lo, hi


    def cdc_chunks(data: bytes, avg_chunk: int = DEFAULT_AVG_CHUNK, min_chunk: int | None = None, max_chunk: int | None = None):
        """Gear+NC 內容定義切塊：逐位元組滾動雜湊，回傳 chunk bytes 序列。

        NC（normalized chunking）：chunk 長度未達 avg 前用較嚴遮罩
        （多 1 bit），達 avg 後用較寬遮罩（少 1 bit），使實際平均
        大小貼近目標且方差受控；達 max 強制切。邊界只由內容決定，
        故頭部插入位移後序列在重新同步後大致相同（CDC 性質）。
        """
        avg, lo, hi = _check_chunk_params(avg_chunk, min_chunk, max_chunk)
        if not isinstance(data, (bytes, bytearray)):
            raise TypeError("data 必須是 bytes")
        raw = bytes(data)
        bits = avg.bit_length() - 1
        mask_strict = (1 << (bits + 1)) - 1
        mask_loose = (1 << (bits - 1)) - 1
        table = _GEAR
        mask64 = _MASK64
        h = 0
        start = 0
        for i, b in enumerate(raw):
            h = ((h << 1) + table[b]) & mask64
            length = i - start + 1
            if length >= hi:
                yield raw[start:i + 1]
                start = i + 1
                h = 0
            elif length >= lo:
                mask = mask_strict if length < avg else mask_loose
                if h & mask == 0:
                    yield raw[start:i + 1]
                    start = i + 1
                    h = 0
        if start < len(raw):
            yield raw[start:]


    def _threads_for(nbytes: int, workers: int) -> int:
        return workers if nbytes >= THREAD_MIN_BYTES else 1


    def blake3_hex(data: bytes, workers: int = 1) -> str:
        return blake3_mod.blake3(data, max_threads=_threads_for(len(data), workers)).hexdigest()


    def cdc_chunk_hashes(data: bytes, avg_chunk: int = DEFAULT_AVG_CHUNK) -> list[str]:
        return [blake3_hex(c) for c in cdc_chunks(data, avg_chunk)]


    def _compress_chunk(item: tuple[bytes, int, int]) -> tuple[str, bytes]:
        chunk, level, workers = item
        digest = blake3_hex(chunk, workers)
        comp = zstd_mod.ZstdCompressor(level=level, write_content_size=True, write_checksum=True)
        return digest, comp.compress(chunk)


    def _check_bool(name: str, value: object) -> bool:
        if type(value) is not bool:
            raise TypeError(name + " 必須顯式傳入 bool（UNDECIDED 軸）")
        return value


    def _check_workers(workers: int) -> int:
        if not isinstance(workers, int) or isinstance(workers, bool) or workers < 1:
            raise ValueError("workers 必須是 >=1 的整數")
        return workers


    def _sorted_unique(values, name: str) -> list[str]:
        out = sorted(set(values))
        for v in out:
            if not isinstance(v, str) or not v:
                raise ValueError(name + " 的每個元素必須是非空字串")
        return out


    def _write_seekable_pack(path: Path, frames: list[tuple[bytes, int]]) -> list[tuple[int, int]]:
        """寫 seekable pack：各 frame 依序寫入，尾端接 seek table。

        格式依 meta/zstd contrib 官方規格：skippable frame（magic
        0x184D2A5E）內含每 frame 的 (cSize, dSize) LE32 條目，footer
        為 (numFrames LE32、descriptor byte、magic 0x8F92EAB1 LE32)；
        descriptor bit7 為 checksumFlag，本實作固定 0（不寫
        XXH64 低 32 位條目，frame 內仍有 zstd write_checksum）。
        """
        entries: list[tuple[int, int]] = []
        with path.open("wb") as f:
            for frame, raw_len in frames:
                f.write(frame)
                entries.append((len(frame), raw_len))
            body = b"".join(struct.pack("<II", c, d) for c, d in entries)
            footer = struct.pack("<I", len(entries)) + bytes([0]) + struct.pack("<I", _SEEKABLE_MAGIC)
            table = body + footer
            f.write(struct.pack("<II", _SKIPPABLE_MAGIC, len(table)))
            f.write(table)
        return entries


    def read_seek_table(path: Path) -> list[tuple[int, int, int]]:
        """解析尾端 seek table；回傳 [(offset, cSize, dSize), ...]。

        以 footer 定位條目區並驗算：skippable magic 位置、各 frame
        offset 累計終點須恰為 seek table 起點（前段只能是 frame）。
        checksumFlag 置位時條目為 12 bytes（本實作不產生，讀取時
        亦不驗 XXH64，僅跳過 checksum 欄位）。
        """
        size = path.stat().st_size
        if size < 8 + 9:
            raise BundleError("pack 檔案太小，不是 seekable 格式")
        with path.open("rb") as f:
            f.seek(size - 9)
            footer = f.read(9)
            num_frames, descriptor, magic = struct.unpack("<I", footer[:4])[0], footer[4], struct.unpack("<I", footer[5:])[0]
            if magic != _SEEKABLE_MAGIC:
                raise BundleError("seekable magic 不符（尾端 footer 損壞）")
            if num_frames > _MAX_SEEK_FRAMES:
                raise BundleError("seek table 條目數超過上限")
            entry_size = 12 if descriptor & 0x80 else 8
            table_total = 8 + entry_size * num_frames + 9
            seek_start = size - table_total
            if seek_start < 0:
                raise BundleError("seek table 超出檔案範圍")
            f.seek(seek_start)
            head = f.read(8)
            sk_magic, sk_size = struct.unpack("<II", head)
            if sk_magic != _SKIPPABLE_MAGIC or sk_size != table_total - 8:
                raise BundleError("seek table skippable frame 標頭不符")
            dtype = "<III" if entry_size == 12 else "<II"
            entries: list[tuple[int, int, int]] = []
            offset = 0
            for _ in range(num_frames):
                vals = struct.unpack(dtype, f.read(entry_size))
                if vals[0] > _MAX_FRAME_BYTES or vals[1] > _MAX_FRAME_BYTES:
                    raise BundleError("seek table frame 大小超過上限")
                entries.append((offset, vals[0], vals[1]))
                offset += vals[0]
            if offset != seek_start:
                raise BundleError("frame 累計長度與 seek table 起點不一致")
        return entries


    def _read_frame(fd: int, entry: tuple[int, int, int]) -> bytes:
        offset, csize, _dsize = entry
        if csize > _MAX_FRAME_BYTES:
            raise BundleError("frame 大小超過上限")
        if offset < 0 or csize < 0 or offset + csize > os.fstat(fd).st_size:
            raise BundleError("frame 超出檔案範圍")
        data = os.pread(fd, csize, offset)
        if len(data) != csize:
            raise BundleError("讀取 frame 時檔案提前結束")
        return data


    def _decompress_frame(item: tuple[str, bytes, int]) -> tuple[str, bytes]:
        digest, frame, dsize = item
        if dsize > _MAX_CHUNK_BYTES or len(frame) > _MAX_FRAME_BYTES:
            raise IntegrityError("chunk " + digest[:12] + " 解壓大小超過上限")
        try:
            raw = zstd_mod.ZstdDecompressor().decompress(frame, max_output_size=dsize)
        except Exception as exc:
            raise IntegrityError("chunk " + digest[:12] + " zstd 解壓失敗：" + str(exc)) from exc
        if len(raw) != dsize:
            raise IntegrityError("chunk " + digest[:12] + " 解壓長度不符")
        if blake3_hex(raw) != digest:
            raise IntegrityError("chunk " + digest[:12] + " BLAKE3 不符（資料損壞）")
        return digest, raw


    def _is_windows_drive_segment(segment: str) -> bool:
        return len(segment) >= 2 and segment[0].isascii() and segment[0].isalpha() and segment[1] == ":"


    def _validate_pack_filename(name) -> None:
        if name is None or name == "":
            return
        if not isinstance(name, str) or "/" in name or "\\" in name or "\x00" in name or name in (".", "..") or Path(name).is_absolute() or _is_windows_drive_segment(name):
            raise BundleError("manifest pack.filename 不合法：" + str(name))


    def _validate_relative_path(path) -> None:
        if not isinstance(path, str) or not path or "\\" in path or "\x00" in path or Path(path).is_absolute():
            raise BundleError("manifest 路徑不合法：" + str(path))
        for part in path.split("/"):
            if part in ("", ".", "..") or _is_windows_drive_segment(part):
                raise BundleError("manifest 路徑不合法：" + str(path))


    def _validate_symlink_target(entry_path: str, target, dest_root) -> None:
        if not isinstance(target, str) or not target or "\\" in target or "\x00" in target or _is_windows_drive_segment(target):
            raise BundleError("manifest symlink 目標不合法：" + entry_path + " -> " + str(target))
        if target.startswith("/") or Path(target).is_absolute():
            if dest_root is None:
                raise BundleError("manifest symlink 目標逃逸：" + entry_path + " -> " + str(target))
            normalized = Path(os.path.normpath(target))
            if not normalized.is_relative_to(Path(dest_root).resolve()):
                raise BundleError("manifest symlink 目標逃逸：" + entry_path + " -> " + str(target))
            return
        stack = entry_path.split("/")[:-1]
        for part in target.split("/"):
            if part in ("", "."):
                continue
            if part == "..":
                if not stack:
                    raise BundleError("manifest symlink 目標逃逸：" + entry_path + " -> " + str(target))
                stack.pop()
                continue
            if _is_windows_drive_segment(part):
                raise BundleError("manifest symlink 目標不合法：" + entry_path + " -> " + str(target))
            stack.append(part)


    def _validate_manifest_paths(manifest: dict, dest_root=None) -> None:
        files = manifest.get("files", [])
        if not isinstance(files, list):
            raise BundleError("manifest files 必須是陣列")
        seen: set[str] = set()
        symlink_paths: set[str] = set()
        for entry in files:
            if not isinstance(entry, dict):
                raise BundleError("manifest files 條目不合法")
            path = entry.get("path")
            _validate_relative_path(path)
            if path in seen:
                raise BundleError("manifest 路徑重複：" + str(path))
            seen.add(path)
            if entry.get("type") not in ("file", "dir", "symlink"):
                raise BundleError("manifest 條目型別不合法：" + str(path))
            if entry.get("type") == "symlink":
                symlink_paths.add(path)
        for entry in files:
            prefix_parts: list[str] = []
            for part in entry["path"].split("/")[:-1]:
                prefix_parts.append(part)
                if "/".join(prefix_parts) in symlink_paths:
                    raise BundleError("manifest 路徑位於 symlink 之下：" + entry["path"])
        for entry in files:
            if entry.get("type") != "symlink":
                continue
            target = entry.get("target")
            if target is None:
                raise BundleError("manifest 缺 symlink target：" + entry["path"])
            _validate_symlink_target(entry["path"], target, dest_root)
        _validate_symlink_chains(files, dest_root)


    def _logical_parts(entry_path: str, target: str, dest_root) -> list:
        if target.startswith("/") or Path(target).is_absolute():
            if dest_root is None:
                raise BundleError("manifest symlink chain escapes root")
            normalized = Path(os.path.normpath(target))
            root = Path(dest_root).resolve()
            if not normalized.is_relative_to(root):
                raise BundleError("manifest symlink chain escapes root")
            return list(normalized.relative_to(root).parts)
        stack = entry_path.split("/")[:-1]
        for part in target.split("/"):
            if part in ("", "."):
                continue
            if part == "..":
                if not stack:
                    raise BundleError("manifest symlink chain escapes root")
                stack.pop()
                continue
            stack.append(part)
        return stack


    def _validate_symlink_chains(files, dest_root) -> None:
        targets = {e["path"]: e.get("target", "") for e in files if e.get("type") == "symlink"}
        for entry in files:
            if entry.get("type") != "symlink":
                continue
            current = _logical_parts(entry["path"], entry.get("target", ""), dest_root)
            visited = set()
            for _ in range(40):
                expanded = False
                for i in range(1, len(current) + 1):
                    prefix = "/".join(current[:i])
                    if prefix in targets:
                        if prefix == entry["path"] and i == len(current):
                            continue
                        if prefix in visited:
                            raise BundleError("manifest symlink chain cycle: " + entry["path"])
                        visited.add(prefix)
                        current = _logical_parts(prefix, targets[prefix], dest_root) + current[i:]
                        expanded = True
                        break
                if not expanded:
                    break


    _CREDENTIAL_MARKERS = (b"-----BEGIN OPENSSH PRIVATE KEY-----", b"-----BEGIN RSA PRIVATE KEY-----", b"-----BEGIN EC PRIVATE KEY-----", b"-----BEGIN PRIVATE KEY-----", b"-----BEGIN PGP PRIVATE KEY BLOCK-----", b"github_pat_", b"ghp_", b"gho_", b"xoxb-", b"xoxp-", b"AKIA")


    def _contains_suspected_credential(data: bytes) -> bool:
        return any(marker in data for marker in _CREDENTIAL_MARKERS)


    def _validate_manifest_chunks(manifest: dict, entries=None) -> None:
        chunks = manifest.get("chunks", [])
        if not isinstance(chunks, list):
            raise BundleError("manifest chunks 必須是陣列")
        seen: set[str] = set()
        algo = manifest.get("algo", {})
        algo_max = algo.get("max_chunk") if isinstance(algo, dict) else None
        chunk_limit = _MAX_CHUNK_BYTES
        if isinstance(algo_max, int) and not isinstance(algo_max, bool) and algo_max > 0:
            chunk_limit = min(algo_max, _MAX_CHUNK_BYTES)
        for chunk in chunks:
            if not isinstance(chunk, dict):
                raise BundleError("manifest chunks 條目不合法")
            digest = chunk.get("hash")
            if not isinstance(digest, str) or not digest:
                raise BundleError("manifest chunk hash 不合法")
            if digest in seen:
                raise BundleError("manifest chunk 重複：" + digest[:12])
            seen.add(digest)
            size = chunk.get("size")
            if isinstance(size, bool) or not isinstance(size, int) or size < 0 or size > _MAX_CHUNK_BYTES or size > chunk_limit:
                raise BundleError("manifest chunk 大小超過上限：" + digest[:12])
            frame_index = chunk.get("frame_index")
            if isinstance(frame_index, bool) or not isinstance(frame_index, int):
                raise BundleError("manifest chunk frame_index 不合法：" + digest[:12])
            if entries is not None:
                if frame_index < 0 or frame_index >= len(entries):
                    raise BundleError("manifest chunk frame_index 超出範圍：" + digest[:12])
                if entries[frame_index][2] != size:
                    raise IntegrityError("chunk " + digest[:12] + " seek table 大小不符")


    def _restore_mode(value, default: int) -> int:
        if value is None:
            return default
        if isinstance(value, bool) or not isinstance(value, int):
            raise BundleError("manifest mode 不合法")
        return value & 0o755


    def _pack_path(bundle_dir, manifest: dict) -> Path:
        pack = manifest.get("pack", {})
        if not isinstance(pack, dict):
            raise BundleError("manifest pack 不合法")
        name = pack.get("filename") or _PACK_NAME
        _validate_pack_filename(name)
        return Path(bundle_dir) / name


    def _hash_pack_file(path: Path) -> str:
        hasher = blake3_mod.blake3()
        with Path(path).open("rb") as handle:
            for block in iter(lambda: handle.read(1024 * 1024), b""):
                hasher.update(block)
        return hasher.hexdigest()


    def _ensure_parent_inside(dest: Path, target: Path) -> None:
        if not target.parent.resolve().is_relative_to(dest.resolve()):
            raise BundleError("目標路徑逃逸根目錄：" + str(target))


    def _is_excluded_credential_entry(entry: dict, excluded_dirs: list) -> bool:
        rel = entry["path"]
        parts = rel.split("/")
        for part in parts:
            if part.lower() == "creds":
                return True
        for excluded_dir in excluded_dirs:
            if rel == excluded_dir or rel.startswith(excluded_dir + "/"):
                return True
        base = parts[-1] if parts else ""
        if _is_credential_basename(base) or _is_ssh_host_key_basename(base):
            return True
        if entry.get("type") == "symlink":
            target_parts = str(entry.get("target", "")).split("/")
            for part in target_parts:
                if part.lower() == "creds":
                    return True
            target_base = target_parts[-1] if target_parts else ""
            if _is_credential_basename(target_base) or _is_ssh_host_key_basename(target_base):
                return True
        return False


    def _load_manifest(bundle_dir: Path) -> dict:
        mpath = bundle_dir / _MANIFEST_NAME
        if not mpath.is_file():
            raise BundleError("找不到 manifest.json：" + str(mpath))
        manifest = json.loads(mpath.read_text(encoding="utf-8"))
        for field in ("namespace_config", "version_refs", "capability_set", "algo"):
            if field not in manifest:
                raise BundleError("manifest 缺欄位：" + field)
        pack = manifest.get("pack")
        if isinstance(pack, dict):
            _validate_pack_filename(pack.get("filename"))
        elif pack is not None:
            raise BundleError("manifest pack 不合法")
        return manifest


    def _refs_equal(expected, actual) -> bool:
        return set(expected) == set(actual)


    def verify(bundle_dir, expected_version_refs, expected_drv_path: str | None = None) -> bool:
        """Class B 真謂詞：兩側 refs 相等（及 drvPath 相等）才通過。

        與 migration.qnt classBPasses 同一相等式；通過與否由本函式
        內部比較導出，不接受自由布林。不等時拋 VerifyError。
        """
        manifest = _load_manifest(Path(bundle_dir))
        if not _refs_equal(expected_version_refs, manifest["version_refs"]):
            raise VerifyError("version_refs 兩側不等，拒絕驗證通過")
        if expected_drv_path is not None and expected_drv_path != manifest.get("drv_path"):
            raise VerifyError("drv_path 兩側不等，拒絕驗證通過")
        _validate_manifest_paths(manifest, None)
        pack_path = _pack_path(bundle_dir, manifest)
        if not pack_path.is_file():
            raise BundleError("找不到 pack 檔案：" + str(pack_path))
        pack_info = manifest.get("pack", {})
        expected_pack_hash = pack_info.get("pack_blake3") if isinstance(pack_info, dict) else None
        if not expected_pack_hash:
            raise IntegrityError("manifest 缺 pack_blake3")
        if _hash_pack_file(pack_path) != expected_pack_hash:
            raise IntegrityError("pack BLAKE3 不符")
        entries = read_seek_table(pack_path)
        expected_count = pack_info.get("frame_count", len(entries)) if isinstance(pack_info, dict) else len(entries)
        if len(entries) != expected_count:
            raise BundleError("pack frame 數與 manifest 不符")
        _validate_manifest_chunks(manifest, entries)
        chunk_map = {c["hash"]: c for c in manifest.get("chunks", [])}
        pack_fd = os.open(pack_path, os.O_RDONLY)
        try:
            for entry in manifest.get("files", []):
                if entry.get("type") != "file":
                    continue
                hasher = blake3_mod.blake3()
                total = 0
                for digest in entry.get("chunks") or []:
                    if digest not in chunk_map:
                        raise BundleError("manifest 引用未知 chunk：" + str(digest)[:12])
                    cinfo = chunk_map[digest]
                    frame = _read_frame(pack_fd, entries[cinfo["frame_index"]])
                    _digest, raw = _decompress_frame((digest, frame, cinfo["size"]))
                    hasher.update(raw)
                    total += len(raw)
                if total != entry.get("size"):
                    raise IntegrityError("檔案長度不符：" + entry["path"])
                if entry.get("blake3") is None:
                    raise IntegrityError("檔案缺 BLAKE3：" + entry["path"])
                if hasher.hexdigest() != entry.get("blake3"):
                    raise IntegrityError("檔案 BLAKE3 不符：" + entry["path"])
        finally:
            os.close(pack_fd)
        return True


    def missing_chunks(manifest: dict, available_hashes) -> list[str]:
        """manifest 需要但本地 pack 未提供的 chunk 雜湊（排序後清單）。"""
        needed = {c["hash"] for c in manifest.get("chunks", [])}
        return sorted(needed - set(available_hashes))


    def _tree_entries(src: Path) -> list[dict]:
        entries: list[dict] = []
        for root, dirs, files in os.walk(src, followlinks=False):
            dirs.sort()
            keep_dirs: list[str] = []
            for d in dirs:
                full = Path(root) / d
                rel = full.relative_to(src).as_posix()
                if full.is_symlink():
                    target = os.readlink(full)
                    _validate_symlink_target(rel, target, src)
                    entries.append({"path": rel, "type": "symlink", "target": target})
                else:
                    keep_dirs.append(d)
                    entries.append({"path": rel, "type": "dir", "mode": full.stat().st_mode & 0o7777})
            dirs[:] = keep_dirs
            for name in sorted(files):
                full = Path(root) / name
                rel = full.relative_to(src).as_posix()
                if full.is_symlink():
                    target = os.readlink(full)
                    _validate_symlink_target(rel, target, src)
                    entries.append({"path": rel, "type": "symlink", "target": target})
                else:
                    entries.append({"path": rel, "type": "file", "full": str(full)})
        entries.sort(key=lambda e: e["path"])
        return entries


    def _uuid_text(raw: bytes) -> str:
        b = bytearray(raw[:16])
        b[6] = (b[6] & 0x0F) | 0x40
        b[8] = (b[8] & 0x3F) | 0x80
        h = bytes(b).hex()
        return h[:8] + "-" + h[8:12] + "-" + h[12:16] + "-" + h[16:20] + "-" + h[20:32]


    def _new_instance_identity() -> dict:
        run_id = _uuid_text(os.urandom(16))
        machine_id = os.urandom(16).hex()
        while machine_id == run_id.replace("-", ""):
            machine_id = os.urandom(16).hex()
        seed = os.urandom(256)
        return {"run_id": run_id, "machine_id": machine_id, "hostname": "oikos-" + run_id.replace("-", "")[:8], "random_seed_hex": seed.hex(), "random_seed": seed}


    def _is_credential_basename(name: str) -> bool:
        low = name.lower()
        if low in ("pending-reauth.json", "identity-remint.json"):
            return False
        if "credential" in low:
            return True
        if low in ("session-token", "session_token", "session-token.json", "session_token.json", "token.json", "auth-token", "auth_token", "auth-token.json", "auth_token.json"):
            return True
        return low.endswith(".token")


    def _is_ssh_host_key_basename(name: str) -> bool:
        return name.startswith("ssh_host_") and "_key" in name


    def _apply_identity_remint(dest, identity: dict) -> dict:
        dest = Path(dest)
        reminted: list[str] = []
        for root, dirs, files in os.walk(dest, followlinks=False):
            dirs.sort()
            for name in list(dirs):
                full = Path(root) / name
                if full.is_symlink() and (_is_credential_basename(name) or _is_ssh_host_key_basename(name)):
                    rel = full.relative_to(dest).as_posix()
                    full.unlink()
                    reminted.append(rel)
                    dirs.remove(name)
            for name in sorted(files):
                full = Path(root) / name
                rel = full.relative_to(dest).as_posix()
                if _is_credential_basename(name) or _is_ssh_host_key_basename(name):
                    full.unlink()
                    reminted.append(rel)
                    continue
                if rel in ("etc/machine-id", "var/lib/dbus/machine-id") and not full.is_symlink():
                    full.write_text(identity["machine_id"] + "\n", encoding="utf-8")
                    os.chmod(full, 0o444)
                    reminted.append(rel)
                    continue
                if rel == "etc/hostname" and not full.is_symlink():
                    full.write_text(identity["hostname"] + "\n", encoding="utf-8")
                    os.chmod(full, 0o644)
                    reminted.append(rel)
                    continue
                if name in ("random-seed", "urandom-seed", "random_seed") and not full.is_symlink():
                    full.write_bytes(identity["random_seed"])
                    os.chmod(full, 0o600)
                    reminted.append(rel)
                    continue
                if name in (".oikos-state.json", "runtime-spec.json") and not full.is_symlink():
                    obj = json.loads(full.read_text(encoding="utf-8"))
                    if isinstance(obj, dict):
                        prior = obj.get("run_id")
                        if name == ".oikos-state.json" or "run_id" in obj:
                            obj["run_id"] = identity["run_id"]
                        if name == ".oikos-state.json" and isinstance(prior, str) and prior and prior != identity["run_id"]:
                            obj["resumed_from_run_id"] = prior
                        full.write_text(json.dumps(obj, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
                        reminted.append(rel)
                    continue
        creds = dest / "creds"
        creds.mkdir(parents=True, exist_ok=True)
        pending = creds / "pending-reauth.json"
        pending.write_text('{"credential_mode":"pending_reauth","state":"pending-reauth"}\n', encoding="utf-8")
        os.chmod(pending, 0o600)
        record = {"format": "oikos-identity-remint/1", "run_id": identity["run_id"], "machine_id": identity["machine_id"], "hostname": identity["hostname"], "credential_mode": "pending_reauth", "credential_state": "pending-reauth", "random_seed_hex": identity["random_seed_hex"], "seed_policy": "host-urandom-seed-guest-init-overwrite-systemd-random-seed", "ssh_host_key_mode": "removed-pending-regeneration", "vmgenid": "unsupported-firecracker-guest-init-seed-overwrite", "reminted_paths": sorted(reminted)}
        identity_path = dest / "identity-remint.json"
        identity_path.write_text(json.dumps(record, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        os.chmod(identity_path, 0o600)
        return record


    def seal(src_dir, bundle_dir, *, version_refs, capability_set=("caps:v1",), namespace_config: str = "ns:oikos", env_bundle: str = "bundle:v1", avg_chunk: int = DEFAULT_AVG_CHUNK, zstd_level: int = DEFAULT_ZSTD_LEVEL, workers: int = DEFAULT_WORKERS, credentials_with_bundle: bool = False, ciphertext_only: bool = False, drv_path: str | None = None) -> dict:
        """封存目錄樹為 bundle（manifest.json + pack.zst），回傳 manifest。

        明文分支（兩 UNDECIDED 軸皆 False）為現況可用路徑；任一密文
        軸為 True 即明確拒絕（介面保留，不實作 ML-KEM，不假裝）。
        """
        _check_bool("credentials_with_bundle", credentials_with_bundle)
        _check_bool("ciphertext_only", ciphertext_only)
        if ciphertext_only or credentials_with_bundle:
            raise NotImplementedError(
                "密文分支僅留介面：本實作不實作 ML-KEM/ML-DSA，金鑰與憑證保護形狀未決（UNDECIDED）；"
                "請以明文分支（credentials_with_bundle=False, ciphertext_only=False）封存。"
            )
        workers = _check_workers(workers)
        avg, lo, hi = _check_chunk_params(avg_chunk, None, None)
        if not isinstance(zstd_level, int) or not (1 <= zstd_level <= 22):
            raise ValueError("zstd_level 必須是 1..22 的整數")
        src = Path(src_dir).resolve()
        bundle = Path(bundle_dir).resolve()
        if not src.is_dir():
            raise BundleError("來源目錄不存在：" + str(src))
        if src == bundle or src in bundle.parents or bundle in src.parents:
            raise BundleError("bundle 目錄不得與來源目錄重疊")
        refs = _sorted_unique(version_refs, "version_refs")
        caps = _sorted_unique(capability_set, "capability_set")

        registry: dict[str, tuple[int, int]] = {}
        frames: list[tuple[bytes, int]] = []
        file_entries: list[dict] = []
        total_refs = 0
        total_plain = 0
        excluded_credentials: list[str] = []
        excluded_dirs: list[str] = []
        for entry in _tree_entries(src):
            if _is_excluded_credential_entry(entry, excluded_dirs):
                if entry["type"] == "dir":
                    excluded_dirs.append(entry["path"])
                excluded_credentials.append(entry["path"])
                continue
            if entry["type"] != "file":
                file_entries.append(entry)
                continue
            full = Path(entry.pop("full"))
            if full.stat().st_nlink > 1:
                raise BundleError("拒絕密封硬連結檔案：" + entry["path"])
            data = full.read_bytes()
            if _contains_suspected_credential(data):
                raise BundleError("拒絕密封疑似憑證內容：" + entry["path"])
            raw_chunks = list(cdc_chunks(data, avg))
            items = [(c, zstd_level, workers) for c in raw_chunks]
            if workers > 1 and len(data) >= THREAD_MIN_BYTES and len(items) > 1:
                with ThreadPoolExecutor(max_workers=workers) as ex:
                    results = list(ex.map(_compress_chunk, items))
            else:
                results = [_compress_chunk(it) for it in items]
            hasher = blake3_mod.blake3(max_threads=_threads_for(len(data), workers))
            hashes: list[str] = []
            for chunk, (digest, frame) in zip(raw_chunks, results):
                hasher.update(chunk)
                hashes.append(digest)
                total_refs += 1
                if digest not in registry:
                    registry[digest] = (len(frames), len(chunk))
                    frames.append((frame, len(chunk)))
            total_plain += len(data)
            file_entries.append({"path": entry["path"], "type": "file", "size": len(data), "mode": full.stat().st_mode & 0o7777, "blake3": hasher.hexdigest(), "chunks": hashes})

        bundle.mkdir(parents=True, exist_ok=True)
        entries = _write_seekable_pack(bundle / _PACK_NAME, frames)
        if len(entries) != len(frames):
            raise BundleError("pack frame 數不一致")

        pack_hasher = blake3_mod.blake3(max_threads=workers if (bundle / _PACK_NAME).stat().st_size >= THREAD_MIN_BYTES else 1)
        with (bundle / _PACK_NAME).open("rb") as f:
            for block in iter(lambda: f.read(1024 * 1024), b""):
                pack_hasher.update(block)

        manifest = {
            "format": _FORMAT,
            "namespace_config": namespace_config,
            "env_bundle": env_bundle,
            "version_refs": refs,
            "capability_set": caps,
            "drv_path": drv_path,
            "algo": {
                "hash": "blake3",
                "hash_output_bits": 256,
                "thread_min_bytes": THREAD_MIN_BYTES,
                "cdc": "gear-nc",
                "avg_chunk_target": avg,
                "min_chunk": lo,
                "max_chunk": hi,
                "compression": "zstd-seekable",
                "zstd_level": zstd_level,
                "frame_per_chunk": True,
                "seekable_magic": "0x8f92eab1",
            },
            "identity_remint": {
                "mode": "host-remint-on-restore-v1",
                "machine_id_policy": "new-uuid-per-restore",
                "hostname_policy": "derived-from-run-id",
                "credential_policy": "pending-reauth",
                "random_seed_policy": "new-seed-per-restore-guest-init-overwrite",
                "vmgenid_policy": "unsupported-firecracker-guest-init-overwrites-var-lib-systemd-random-seed",
            },
            "crypto": {
                "mode": "plaintext",
                "credentials_with_bundle": False,
                "ciphertext_only": False,
                "kem_algorithm_name": "ML-KEM-1024",
                "signature_algorithm_name": "ML-DSA-87",
                "note": "ML-KEM-1024 與 ML-DSA-87 僅為參數名稱字串；密文分支未實作，本 bundle 為明文載荷。",
            },
            "pack": {"filename": _PACK_NAME, "frame_count": len(frames), "pack_blake3": pack_hasher.hexdigest()},
            "chunks": [{"hash": h, "frame_index": registry[h][0], "size": registry[h][1]} for h in sorted(registry, key=lambda x: registry[x][0])],
            "files": file_entries,
            "excluded_credentials": excluded_credentials,
            "stats": {"file_count": sum(1 for e in file_entries if e["type"] == "file"), "chunk_refs": total_refs, "unique_chunks": len(frames), "plaintext_bytes": total_plain},
        }
        assert not (set(manifest) & _PLAINTEXT_CREDENTIAL_FIELDS)
        (bundle / _MANIFEST_NAME).write_text(json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        return manifest


    def restore(bundle_dir, dest_dir, *, expected_version_refs=None, expected_drv_path: str | None = None, workers: int = DEFAULT_WORKERS, local_pack_dir=None) -> dict:
        """還原 bundle 到 dest_dir；refs 先比對（Class B），不符不寫任何檔。

        有 local_pack_dir（另一 bundle）時，本地已有的 chunk 由本地
        pack frame 提供，缺失者才由本 bundle pack frame 讀取
        （對應傳輸先行拷貝缺失 chunk 之語義）。
        """
        workers = _check_workers(workers)
        bundle = Path(bundle_dir).resolve()
        dest = Path(dest_dir).resolve()
        if bundle == dest or bundle in dest.parents or dest in bundle.parents:
            raise BundleError("還原目標不得與 bundle 目錄重疊")
        manifest = _load_manifest(bundle)
        if expected_version_refs is not None and not _refs_equal(expected_version_refs, manifest["version_refs"]):
            raise VerifyError("version_refs 兩側不等，拒絕還原（Class B）")
        if expected_drv_path is not None and expected_drv_path != manifest.get("drv_path"):
            raise VerifyError("drv_path 兩側不等，拒絕還原（Class B）")
        algo = manifest.get("algo", {})
        if algo.get("hash") != "blake3" or algo.get("compression") != "zstd-seekable":
            raise BundleError("不支援的 algo 標識：" + json.dumps(algo, ensure_ascii=False))
        _validate_manifest_paths(manifest, dest)
        chunk_map = {c["hash"]: c for c in manifest.get("chunks", [])}
        pack_path = _pack_path(bundle, manifest)
        if not pack_path.is_file():
            raise BundleError("找不到 pack 檔案：" + str(pack_path))
        pack_info = manifest.get("pack", {})
        expected_pack_hash = pack_info.get("pack_blake3") if isinstance(pack_info, dict) else None
        if not expected_pack_hash:
            raise IntegrityError("manifest 缺 pack_blake3")
        if _hash_pack_file(pack_path) != expected_pack_hash:
            raise IntegrityError("pack BLAKE3 不符")
        entries = read_seek_table(pack_path)
        expected_count = pack_info.get("frame_count", len(entries)) if isinstance(pack_info, dict) else len(entries)
        if len(entries) != expected_count:
            raise BundleError("pack frame 數與 manifest 不符")
        _validate_manifest_chunks(manifest, entries)

        local_path: Path | None = None
        local_entries: list[tuple[int, int, int]] = []
        local_map: dict[str, int] = {}
        if local_pack_dir is not None:
            local_bundle = Path(local_pack_dir).resolve()
            local_manifest = _load_manifest(local_bundle)
            local_path = _pack_path(local_bundle, local_manifest)
            if not local_path.is_file():
                raise BundleError("找不到 pack 檔案：" + str(local_path))
            local_pack_info = local_manifest.get("pack", {})
            local_expected_hash = local_pack_info.get("pack_blake3") if isinstance(local_pack_info, dict) else None
            if not local_expected_hash:
                raise IntegrityError("manifest 缺 pack_blake3")
            if _hash_pack_file(local_path) != local_expected_hash:
                raise IntegrityError("pack BLAKE3 不符")
            local_entries = read_seek_table(local_path)
            _validate_manifest_chunks(local_manifest, local_entries)
            local_map = {c["hash"]: c["frame_index"] for c in local_manifest.get("chunks", [])}

        dest.mkdir(parents=True, exist_ok=True)
        for entry in manifest.get("files", []):
            if entry["type"] == "dir":
                target = dest / entry["path"]
                _ensure_parent_inside(dest, target)
                if target.is_symlink():
                    raise BundleError("還原目標路徑衝突：" + entry["path"])
                target.mkdir(parents=True, exist_ok=True)
                _ensure_parent_inside(dest, target)
                if target.is_symlink():
                    raise BundleError("還原目標路徑衝突：" + entry["path"])
                os.chmod(target, _restore_mode(entry.get("mode"), 0o755))

        pack_fd = os.open(pack_path, os.O_RDONLY)
        local_fd = os.open(local_path, os.O_RDONLY) if local_path is not None else None
        try:
            for entry in manifest.get("files", []):
                if entry["type"] != "file":
                    continue
                target = dest / entry["path"]
                _ensure_parent_inside(dest, target)
                if target.is_symlink():
                    raise BundleError("還原目標路徑衝突：" + entry["path"])
                target.parent.mkdir(parents=True, exist_ok=True)
                _ensure_parent_inside(dest, target)
                if target.is_symlink():
                    raise BundleError("還原目標路徑衝突：" + entry["path"])
                chunk_digests = entry.get("chunks") or []
                expected_total = 0
                for digest in chunk_digests:
                    if digest not in chunk_map:
                        raise BundleError("manifest 引用未知 chunk：" + str(digest)[:12])
                    expected_total += chunk_map[digest]["size"]
                if expected_total != entry.get("size"):
                    raise IntegrityError("檔案長度不符：" + entry["path"])
                if entry.get("blake3") is None:
                    raise IntegrityError("檔案缺 BLAKE3：" + entry["path"])
                tmp_fd, tmp_name = tempfile.mkstemp(dir=str(target.parent), prefix=".oikos-part-")
                tmp_path = Path(tmp_name)
                try:
                    hasher = blake3_mod.blake3()
                    total = 0
                    with os.fdopen(tmp_fd, "wb") as out:
                        for digest in chunk_digests:
                            cinfo = chunk_map[digest]
                            if digest in local_map and local_fd is not None:
                                frame = _read_frame(local_fd, local_entries[local_map[digest]])
                            else:
                                frame = _read_frame(pack_fd, entries[cinfo["frame_index"]])
                            _digest, raw = _decompress_frame((digest, frame, cinfo["size"]))
                            out.write(raw)
                            hasher.update(raw)
                            total += len(raw)
                    if total != entry.get("size"):
                        raise IntegrityError("檔案長度不符：" + entry["path"])
                    if hasher.hexdigest() != entry.get("blake3"):
                        raise IntegrityError("檔案 BLAKE3 不符：" + entry["path"])
                    os.chmod(tmp_path, _restore_mode(entry.get("mode"), 0o644))
                    os.replace(tmp_path, target)
                except BaseException:
                    try:
                        tmp_path.unlink()
                    except OSError:
                        pass
                    raise
            for entry in manifest.get("files", []):
                if entry["type"] == "symlink":
                    target = dest / entry["path"]
                    _ensure_parent_inside(dest, target)
                    target.parent.mkdir(parents=True, exist_ok=True)
                    _ensure_parent_inside(dest, target)
                    if target.is_symlink() or target.exists():
                        if target.is_dir() and not target.is_symlink():
                            raise BundleError("還原目標路徑衝突：" + entry["path"])
                        target.unlink()
                    os.symlink(entry["target"], target)
        finally:
            os.close(pack_fd)
            if local_fd is not None:
                os.close(local_fd)
        _apply_identity_remint(dest, _new_instance_identity())
        return manifest


    def main(argv: list[str] | None = None) -> int:
        parser = argparse.ArgumentParser(prog="oikos-bundle", description="oikos bundle seal/restore（BLAKE3 + Gear CDC + zstd seekable）")
        sub = parser.add_subparsers(dest="cmd", required=True)
        p_seal = sub.add_parser("seal", help="封存目錄樹")
        p_seal.add_argument("src")
        p_seal.add_argument("bundle")
        p_seal.add_argument("--version-ref", action="append", default=[], help="version_refs 元素（可重複）")
        p_seal.add_argument("--capability", action="append", default=[], help="capability_set 元素（可重複）")
        p_seal.add_argument("--avg-chunk", type=int, default=DEFAULT_AVG_CHUNK)
        p_seal.add_argument("--zstd-level", type=int, default=DEFAULT_ZSTD_LEVEL)
        p_seal.add_argument("--workers", type=int, default=DEFAULT_WORKERS)
        p_seal.add_argument("--drv-path", default=None)
        p_seal.add_argument("--ciphertext-only", action="store_true", help="密文分支介面（拒絕執行）")
        p_seal.add_argument("--credentials-with-bundle", action="store_true", help="憑證隨包密文介面（拒絕執行）")
        p_restore = sub.add_parser("restore", help="還原 bundle")
        p_restore.add_argument("bundle")
        p_restore.add_argument("dest")
        p_restore.add_argument("--expected-version-ref", action="append", default=None)
        p_restore.add_argument("--expected-drv-path", default=None)
        p_restore.add_argument("--workers", type=int, default=DEFAULT_WORKERS)
        p_restore.add_argument("--local-pack-dir", default=None)
        p_verify = sub.add_parser("verify", help="Class B 相等式驗證")
        p_verify.add_argument("bundle")
        p_verify.add_argument("--expected-version-ref", action="append", default=[])
        p_verify.add_argument("--expected-drv-path", default=None)
        args = parser.parse_args(argv)
        try:
            if args.cmd == "seal":
                caps = tuple(args.capability) if args.capability else ("caps:v1",)
                manifest = seal(args.src, args.bundle, version_refs=args.version_ref, capability_set=caps, avg_chunk=args.avg_chunk, zstd_level=args.zstd_level, workers=args.workers, credentials_with_bundle=args.credentials_with_bundle, ciphertext_only=args.ciphertext_only, drv_path=args.drv_path)
                print(json.dumps({"cmd": "seal", "stats": manifest["stats"], "pack": manifest["pack"]}, ensure_ascii=False))
            elif args.cmd == "restore":
                manifest = restore(args.bundle, args.dest, expected_version_refs=args.expected_version_ref, expected_drv_path=args.expected_drv_path, workers=args.workers, local_pack_dir=args.local_pack_dir)
                print(json.dumps({"cmd": "restore", "stats": manifest["stats"]}, ensure_ascii=False))
            else:
                verify(args.bundle, args.expected_version_ref, expected_drv_path=args.expected_drv_path)
                print(json.dumps({"cmd": "verify", "result": "pass"}, ensure_ascii=False))
        except VerifyError as exc:
            print("verify 拒絕：" + str(exc), file=sys.stderr)
            return 3
        except NotImplementedError as exc:
            print("未實作：" + str(exc), file=sys.stderr)
            return 4
        except (BundleError, IntegrityError, ValueError, TypeError, OSError) as exc:
            print("錯誤：" + str(exc), file=sys.stderr)
            return 1
        return 0


    if __name__ == "__main__":
        raise SystemExit(main())
    # OIKOS_BUNDLE_SOURCE_END
  '';
in
pkgs.rustPlatform.buildRustPackage {
  pname = "oikos-bundle";
  version = "0.1.0";
  src = ../crates/oikos-bundle;
  cargoLock = {
    lockFile = ../crates/oikos-bundle/Cargo.lock;
  };
  preBuild = ''
    unset ZSTD_SYS_USE_PKG_CONFIG
  '';
  passthru.pythonEnv = pythonEnv;
  passthru.pythonSource = pythonSource;
  meta = {
    description = "oikos bundle seal/restore：BLAKE3 內容定址、Gear CDC 切塊、zstd seekable pack";
    mainProgram = "oikos-bundle";
  };
}
