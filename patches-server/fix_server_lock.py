#!/usr/bin/env python3
"""Split ed25519's signature requirement to 1.6.4 in rustdesk-server's Cargo.lock.

rustdesk-server does not commit Cargo.lock. Fresh resolution merges ed25519 1.5.x
(signature >=1.3.1) with ecdsa 0.16.9 (signature ^2.0,<2.3) into signature 2.2.0,
which breaks `cannot find trait Signature in crate signature`. Official client
Cargo.lock keeps signature 1.6.4 for ed25519 and 2.2.0 for ecdsa side by side.
"""
import pathlib
import re
import subprocess
import sys

SIG_1_6_4 = '''[[package]]
name = "signature"
version = "1.6.4"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "74233d3b3b2f6d4b006dc19dee745e73e2a6bfb6f93607cd3b02bd5b00797d7c"
'''


def main() -> int:
    if len(sys.argv) != 2:
        print("用法: fix_server_lock.py <rustdesk-server目录>", file=sys.stderr)
        return 2
    root = pathlib.Path(sys.argv[1]).resolve()
    lock_path = root / "Cargo.lock"
    if not lock_path.exists():
        print("未找到 Cargo.lock，执行 cargo generate-lockfile ...")
        subprocess.run(["cargo", "generate-lockfile"], cwd=str(root), check=True)

    text = lock_path.read_text()
    blocks = text.split("[[package]]")
    # blocks[0] is header (version = 3 etc.)
    header = blocks[0]
    pkgs = ["[[package]]" + b for b in blocks[1:]]

    sig_versions = []
    for p in pkgs:
        m = re.search(r'^name = "signature"\nversion = "([^"]+)"', p, re.M)
        if m:
            sig_versions.append(m.group(1))

    ed_idx = None
    for i, p in enumerate(pkgs):
        if re.search(r'^name = "ed25519"', p, re.M):
            ed_idx = i
            break
    if ed_idx is None:
        print("Cargo.lock 中未找到 ed25519 包块（可能依赖树已变化），无需修改或请检查日志。")
        return 0

    if "signature 1.6.4" in pkgs[ed_idx]:
        print("Cargo.lock 已为 ed25519 使用 signature 1.6.4，无需重复修改。")
        return 0

    has_1_6_4 = "1.6.4" in sig_versions
    has_2_x = any(v.startswith("2.") for v in sig_versions)
    if not has_1_6_4:
        pkgs.append(SIG_1_6_4)
    if not has_2_x:
        # Let Cargo fill in 2.x entry if somehow missing; ed25519 alone pinned to 1.6.4
        # will still force Cargo to disambiguate the remaining one.
        pass

    new_pkgs = []
    for i, p in enumerate(pkgs):
        if i == ed_idx:
            p = p.replace('"signature 2.2.0"', '"signature 1.6.4"')
            p = re.sub(r'"signature"(?! )', '"signature 1.6.4"', p)
            p = p.replace('"signature 1.6.4"', '"signature 1.6.4"')
        elif "signature 1.6.4" not in p and 'name = "signature"' not in p:
            p = p.replace('"signature",', '"signature 2.2.0",')
        new_pkgs.append(p)

    lock_path.write_text(header + "".join(new_pkgs))
    print("已修复 Cargo.lock：ed25519 -> signature 1.6.4，其余 -> signature 2.x。")
    print("编译 hbbs 时建议加 --locked 参数防止 Cargo 重新合并版本。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
