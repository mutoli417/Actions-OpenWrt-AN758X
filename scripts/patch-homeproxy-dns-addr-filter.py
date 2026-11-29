#!/usr/bin/env python3
"""Apply the DNS GeoIP address-filter migration to one generate_client.uc file."""

import pathlib
import re
import sys


def main() -> int:
    if len(sys.argv) != 2:
        print("::error::用法: patch-homeproxy-dns-addr-filter.py <generate_client.uc>")
        return 1

    path = pathlib.Path(sys.argv[1])
    lines = path.read_text(encoding="utf-8").splitlines(keepends=True)

    targets = []
    for i, line in enumerate(lines):
        if line.strip() != "type: 'logical',":
            continue
        end = i
        while end < len(lines) and "});" not in lines[end]:
            end += 1
        block = lines[i:end + 1]
        has_noncn = any(
            "rule_set: 'geosite-noncn'" in block[j]
            and j + 1 < len(block)
            and "invert: true" in block[j + 1]
            for j in range(len(block))
        )
        has_geo = any("rule_set: 'geoip-cn'" in x for x in block)
        if has_noncn and has_geo:
            targets.append((i, end))

    if len(targets) != 1:
        print(f"::error::DNS GeoIP logical 锚点命中 {len(targets)} 处（应为 1），保持原样")
        return 1

    start, end = targets[0]
    geo_idx = next(
        i for i in range(start, end + 1) if "rule_set: 'geoip-cn'" in lines[i]
    )
    if "match_response:" in lines[geo_idx]:
        print("::error::目标 GeoIP 子规则已带 match_response，但迁移 marker 缺失，保持原样")
        return 1

    push_idx = start - 1
    while push_idx >= 0 and "push(config.dns.rules, {" not in lines[push_idx]:
        push_idx -= 1
    if push_idx < 0:
        print("::error::未找到目标 logical 所属 push 规则行，保持原样")
        return 1

    indent_match = re.match(r"^(\s*)", lines[geo_idx])
    indent = indent_match.group(1) if indent_match else "\t\t\t\t\t"

    probe = [
        "\t\t/* addr-filter-migration: cn-ip-probe evaluate response; GeoIP matches matched response */\n",
        "\t\tpush(config.dns.rules, {\n",
        "\t\t\taction: 'evaluate',\n",
        "\t\t\tserver: 'china-dns',\n",
        "\t\t\ttag: 'cn-ip-probe'\n",
        "\t\t});\n",
    ]

    replaced = lines[:geo_idx]
    bare = lines[geo_idx].rstrip("\n")
    if bare.rstrip(",").endswith("rule_set: 'geoip-cn'"):
        replaced.append(f"{indent}rule_set: 'geoip-cn',\n")
        replaced.append(f"{indent}match_response: 'cn-ip-probe'\n")
    else:
        print("::error::目标 GeoIP 行结构未识别，保持原样")
        return 1
    replaced.extend(lines[geo_idx + 1:])

    out = []
    for idx, line in enumerate(replaced):
        if idx == push_idx:
            out.extend(probe)
        out.append(line)

    text = "".join(out)
    if text.count("addr-filter-migration: cn-ip-probe") != 1:
        print("::error::迁移 marker 计数不符")
        return 1
    if text.count("match_response: 'cn-ip-probe'") != 1:
        print("::error::cn-ip-probe match_response 计数不符")
        return 1

    path.write_text(text, encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
