#!/usr/bin/env bash
# extract-nwrt-assets.sh
#
# 从 Nwrt（QSDK 12.1）的红米 AX5 UBI 固件镜像里提取板级参考件：
#   - 设备树（FIT 里 /images/fdt@1 的 data 属性）
#   - 内核 FIT 与 rootfs 卷的原始镜像
#   - sysupgrade / 板级校准相关脚本与固件（需要 PySquashfsImage 才能解开 rootfs）
#
# 用途与口径见 ../files/README.md。本脚本只做读取与提取，不修改任何输入文件。
#
# 用法：
#   scripts/extract-nwrt-assets.sh <UBI 镜像> [输出目录]
# 例：
#   scripts/extract-nwrt-assets.sh backup/Nwrt-ipq6018-redmi_ax5-ap.bin out/nwrt-assets
#
# 依赖：python3（仅标准库，UBI 与 FIT 解析均自带实现）。
# 可选：PySquashfsImage（解开 rootfs 卷里的文件；缺失时只导出 rootfs.squashfs 并给出提示）。

set -euo pipefail

IMG="${1:-}"
OUT="${2:-nwrt-assets}"

if [ -z "$IMG" ] || [ ! -f "$IMG" ]; then
  echo "用法：$0 <UBI 镜像文件> [输出目录]" >&2
  exit 1
fi

mkdir -p "$OUT"

python3 - "$IMG" "$OUT" <<'PY'
import os
import struct
import sys

img_path, out_dir = sys.argv[1], sys.argv[2]
data = open(img_path, 'rb').read()

EC_MAGIC = b'UBI#'
VID_MAGIC = b'UBI!'
FDT_MAGIC = 0xd00dfeed
FDT_BEGIN_NODE = 1
FDT_END_NODE = 2
FDT_PROP = 3
FDT_NOP = 4
FDT_END = 9

if data[:4] != EC_MAGIC:
    sys.exit('不是 UBI 镜像：文件头没有 UBI# 魔数')

# UBI 的布局参数（VID 头偏移与数据偏移）记录在 EC 头里；
# PEB 大小不在头部，按常见取值探测：能整除镜像、且多数 PEB 起点都有 EC 头。
vid_off = struct.unpack('>I', data[16:20])[0]
data_off = struct.unpack('>I', data[20:24])[0]
peb_size = None
cands = []
for cand in (65536, 131072, 262144, 524288):
    if cand <= data_off or len(data) % cand:
        continue
    n = len(data) // cand
    hits = sum(1 for i in range(n) if data[i * cand:i * cand + 4] == EC_MAGIC)
    cands.append((hits == n, hits / n, cand, n, hits))
# 优先取「每个 PEB 起点都有 EC 头」的候选中最小者；没有这样的候选时，
# 取命中比例最高者里最小的一个。
full = [c for c in cands if c[0]]
if full:
    peb_size = min(c[2] for c in full)
    n_blk = [c[3] for c in full if c[2] == peb_size][0]
    n_hit = [c[4] for c in full if c[2] == peb_size][0]
elif cands:
    best_ratio = max(c[1] for c in cands)
    pick = min(c[2] for c in cands if c[1] == best_ratio)
    peb_size = pick
    n_blk = [c[3] for c in cands if c[2] == pick][0]
    n_hit = [c[4] for c in cands if c[2] == pick][0]
if peb_size is None:
    sys.exit('无法推断 PEB 大小（镜像长度不是 64KiB/128KiB/256KiB/512KiB 的整数倍）')

print(f"镜像：{img_path}")
print(f"大小：{len(data)} B；PEB {peb_size} B（{len(data) // peb_size} 块）"
      f"；VID 头偏移 {vid_off}；数据偏移 {data_off}")

# 按 PEB 扫描 VID 头，收集每个卷的 LEB
vols = {}
skipped = 0
for i in range(len(data) // peb_size):
    off = i * peb_size
    if data[off:off + 4] != EC_MAGIC:
        skipped += 1
        continue
    vh = data[off + vid_off:off + vid_off + 64]
    if vh[:4] != VID_MAGIC:
        skipped += 1
        continue
    vol_id = vh[11]
    lnum = struct.unpack('>I', vh[12:16])[0]
    leb = data[off + data_off:off + peb_size]
    vols.setdefault(vol_id, []).append((lnum, leb))
if skipped:
    print(f"注意：{skipped} 个 PEB 没有有效 EC/VID 头，已跳过")

if not vols:
    sys.exit('没有解析出任何卷')

names = {0: 'kernel', 1: 'rootfs', 2: 'rootfs_data'}
for vid_id in sorted(vols):
    les = sorted(vols[vid_id])
    raw = b''.join(x[1] for x in les)
    label = names.get(vid_id, f'vol{vid_id}')
    print(f"卷 vol_id={vid_id}（{label}）：{len(les)} 个 LEB、拼接 {len(raw)} B")
    if vid_id == 1:
        # rootfs 卷装的是 squashfs：按超级块的 bytes_used 截断尾部填充
        if raw[:4] == b'hsqs':
            bytes_used = struct.unpack('<Q', raw[40:48])[0]
            block_size = struct.unpack('<I', raw[12:16])[0]
            comp = struct.unpack('<H', raw[20:22])[0]
            raw = raw[:bytes_used]
            print(f"  squashfs：块 {block_size} B、压缩 id {comp}、实际占用 {bytes_used} B")
        dst = os.path.join(out_dir, 'rootfs.squashfs')
        open(dst, 'wb').write(raw)
        print(f"  已写出 {dst}")
    elif vid_id == 0:
        # kernel 卷装的是 FIT：按 FDT 头的 totalsize 截断
        if struct.unpack('>I', raw[:4])[0] == FDT_MAGIC:
            total = struct.unpack('>I', raw[4:8])[0]
            raw = raw[:total]
            print(f"  FIT：totalsize {total} B")
        dst = os.path.join(out_dir, 'kernel.fit')
        open(dst, 'wb').write(raw)
        print(f"  已写出 {dst}")


def _align4(n):
    return (n + 3) & ~3


def parse_fdt(blob):
    """最小 FDT 解析：返回根节点（含 props 与 children）。"""
    magic, total, off_struct, off_strings, off_rsvmap, version, last_comp, boot_cpuid, size_strings, size_struct = \
        struct.unpack('>10I', blob[:40])
    if magic != FDT_MAGIC:
        raise ValueError('不是 FDT 数据')
    strings = blob[off_strings:off_strings + size_strings]
    root = {'name': '/', 'props': {}, 'children': []}
    stack = [root]
    p = off_struct
    first_node_done = False
    while True:
        tok = struct.unpack('>I', blob[p:p + 4])[0]
        p += 4
        if tok == FDT_BEGIN_NODE:
            end = blob.index(b'\0', p)
            name = blob[p:end].decode('utf-8', 'replace')
            p = _align4(end + 1)
            if not first_node_done:
                # FDT 的第一个 BEGIN_NODE 就是根节点本身，直接拿它当根
                root['name'] = name or '/'
                first_node_done = True
                continue
            node = {'name': name, 'props': {}, 'children': []}
            stack[-1]['children'].append(node)
            stack.append(node)
        elif tok == FDT_END_NODE:
            stack.pop()
        elif tok == FDT_PROP:
            ln, nameoff = struct.unpack('>II', blob[p:p + 8])
            p += 8
            val = blob[p:p + ln]
            p = _align4(p + ln)
            nul = strings.index(b'\0', nameoff)
            name = strings[nameoff:nul].decode('utf-8', 'replace')
            stack[-1]['props'][name] = val
        elif tok == FDT_NOP:
            continue
        elif tok == FDT_END:
            break
        else:
            raise ValueError(f'未知的 FDT token：{tok}')
    return root


def find_child(node, name):
    for ch in node['children']:
        if ch['name'] == name:
            return ch
    return None


def cstr(val):
    return val.split(b'\0')[0].decode('utf-8', 'replace')


fit_path = os.path.join(out_dir, 'kernel.fit')
if os.path.exists(fit_path):
    fit = open(fit_path, 'rb').read()
    root = parse_fdt(fit)
    images = find_child(root, 'images')
    cfgs = find_child(root, 'configurations')
    if cfgs is not None and 'default' in cfgs['props']:
        print(f"FIT default configuration：{cstr(cfgs['props']['default'])}")
    if images is not None:
        fdt_node = find_child(images, 'fdt@1')
        if fdt_node is not None:
            desc = cstr(fdt_node['props'].get('description', b''))
            print(f"FIT /images/fdt@1：{desc}")
        kern = find_child(images, 'kernel@1')
        if kern is not None:
            print(f"FIT /images/kernel@1：{cstr(kern['props'].get('description', b''))}"
                  f"；data {len(kern['props'].get('data', b''))} B")
        if fdt_node is not None and 'data' in fdt_node['props']:
            dst = os.path.join(out_dir, 'ax5-ref.dtb')
            open(dst, 'wb').write(fdt_node['props']['data'])
            print(f"  已写出 {dst}（{len(fdt_node['props']['data'])} B）")
PY

# rootfs 里的文件：需要 PySquashfsImage 才能解开 squashfs
SQFS="$OUT/rootfs.squashfs"
if [ -f "$SQFS" ]; then
  if python3 -c "import PySquashfsImage" >/dev/null 2>&1; then
    for p in /lib/upgrade /lib/read_caldata_to_fs.sh /lib/preinit/81_load_wifi_board_bin /etc/openwrt_release; do
      python3 -m PySquashfsImage extract "$SQFS" -p "$p" -d "$OUT/rootfs" -q || true
    done
    python3 -m PySquashfsImage extract "$SQFS" -p /lib/firmware/IPQ6018 -d "$OUT/rootfs" -q || true
    echo "rootfs 参考件：$OUT/rootfs"
  else
    echo "[提示] 未安装 PySquashfsImage，rootfs 卷已导出为 $SQFS；"
    echo "       安装后可解包：（pip install PySquashfsImage）"
    echo "       python3 -m PySquashfsImage extract $SQFS -p /lib/upgrade -d $OUT/rootfs"
  fi
fi

echo "完成。输出目录：$OUT"
