#!/bin/bash
# SPDX-License-Identifier: MIT
# universal-hidpi.sh: Universal One-Key macOS HiDPI configurator ("Larger Text ... More Space"
# native Apple Retina chiclet UI in System Settings > Displays) for ALL macOS / Hackintosh GPUs:
#   - WhateverGreen (Intel UHD/Iris AppleIntelFramebuffer, AMD Radeon ATY/AMDFramebuffer)
#   - IntelXeFB (Arc BMG & Lunar Lake Arc 130V/140V)
#   - Real Macs & generic IOFramebuffer / AppleDisplay / AppleBacklightDisplay setups (laptops & desktops)
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH

OVR=/Library/Displays/Contents/Resources/Overrides
WS=/Library/Preferences/com.apple.windowserver
BK="/Library/Application Support/universal-hidpi"
MARK=UniversalHiDPI
COMPAT_MARKS=(UniversalHiDPI IntelXeHiDPI IntelXeExternalHiDPI)

PYTHON=""
IOREG_CACHE=""

cleanup() {
    [ -n "${IOREG_CACHE:-}" ] && rm -f "$IOREG_CACHE" 2>/dev/null || true
}
trap cleanup EXIT

usage() {
    cat <<'EOF'
universal-hidpi.sh — Universal One-Key macOS HiDPI Configurator (Laptop & Desktop)
Supports WhateverGreen (Intel/AMD), IntelXeFB (Arc BMG/LNL), and generic IOFramebuffer Macs.

Usage:
  bash universal-hidpi.sh                         Show connected displays and HiDPI status (read-only)
  bash universal-hidpi.sh --status                Machine-readable key=value status
  sudo bash universal-hidpi.sh --menu             Interactive one-key menu (pick all or specific displays)
  sudo bash universal-hidpi.sh --on [options]     Enable Retina HiDPI on all or selected displays
  sudo bash universal-hidpi.sh --off [options]    Remove UniversalHiDPI overrides on all or selected displays

Options for --on / --off:
  --head <spec>                                   Target displays (default: all):
                                                    all            all connected displays
                                                    0              single display by index (#0)
                                                    0,2            multiple displays by comma-separated indices
                                                    internal       built-in laptop display(s) only
                                                    external       external / desktop display(s) only
  --internal / --external                         Shorthand for --head internal / --head external
  --custom "W1xH1,W2xH2,..."                      Custom HiDPI logical sizes (e.g. "1920x1080,1706x960,1440x810,1152x648")
  --max-backing WxH                               Cap 2x backing size (e.g. "3200x1800" for low-DVMT Intel iGPU)
  --force                                         Back up and replace pre-existing third-party overrides
  --no-edid-patch                                 Keep raw EDID untouched (use if monitor HDMI audio is needed)
  -h, --help                                      Show this help
EOF
}

find_python() {
    if [ -n "$PYTHON" ]; then return 0; fi
    local cand
    for cand in \
        /opt/homebrew/bin/python3 \
        /usr/local/bin/python3 \
        /Library/Frameworks/Python.framework/Versions/Current/bin/python3 \
        /Library/Developer/CommandLineTools/usr/bin/python3; do
        if [ -x "$cand" ]; then
            PYTHON="$cand"
            return 0
        fi
    done
    if [ -x /usr/bin/python3 ] && xcode-select -p >/dev/null 2>&1; then
        PYTHON=/usr/bin/python3
        return 0
    fi
    if command -v python3 >/dev/null 2>&1; then
        cand=$(command -v python3)
        if [ "$cand" != "/usr/bin/python3" ]; then
            PYTHON="$cand"
            return 0
        fi
    fi
    echo "ERROR: python3 is required, but Xcode Command Line Tools / Python 3 is not installed." >&2
    echo "错误：未检测到可用的 python3。请先运行 'xcode-select --install' 或安装 Python 3 后重试。" >&2
    exit 1
}

get_ioreg_cache() {
    if [ -z "${IOREG_CACHE:-}" ] || [ ! -f "$IOREG_CACHE" ]; then
        IOREG_CACHE=$(mktemp -t uhidpi_ioreg)
        ioreg -lw0 -r -c IOFramebuffer -d 6 >"$IOREG_CACHE" 2>/dev/null || true
    fi
    printf '%s' "$IOREG_CACHE"
}

has_intelxefb() {
    grep -qa "intelxefb-hidpi" /Library/Extensions/IntelXeFB.kext/Contents/MacOS/IntelXeFB 2>/dev/null
}

ovr_path() { printf '%s/DisplayVendorID-%x/DisplayProductID-%x' "$OVR" "$1" "$2"; }

is_our_override() {
    local f="$1" m
    [ -f "$f" ] || return 1
    for m in "${COMPAT_MARKS[@]}"; do
        /usr/libexec/PlistBuddy -c "Print :$m" "$f" >/dev/null 2>&1 && return 0
    done
    return 1
}

# Enumerate all connected displays generically across WhateverGreen (Intel/AMD), IntelXeFB, and real Macs.
# Prints TSV lines:
#   idx  kind(internal|external)  vid  pid  native_w  native_h  max_w  max_h  phys_mm  scaler_on  cta_tv  max_pclk_khz  driver  name
enumerate_displays() {
    find_python
    local cache
    cache=$(get_ioreg_cache)
    "$PYTHON" - "$cache" <<'PYEOF'
import ctypes, os, re, struct, sys

cache_path = sys.argv[1]
try:
    with open(cache_path, "r", encoding="utf-8", errors="ignore") as fp:
        fb_text = fp.read()
except Exception:
    fb_text = ""

# Query CoreGraphics active display modes + CGDisplayIsBuiltin for accurate laptop vs desktop detection
cg_native = {}   # (vid, pid) -> (max_w, max_h)
cg_builtin = {}  # (vid, pid) -> bool
try:
    cg = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
    cf = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
    cg.CGGetOnlineDisplayList.argtypes = [ctypes.c_uint32, ctypes.POINTER(ctypes.c_uint32), ctypes.POINTER(ctypes.c_uint32)]
    cg.CGDisplayVendorNumber.argtypes = [ctypes.c_uint32]; cg.CGDisplayVendorNumber.restype = ctypes.c_uint32
    cg.CGDisplayModelNumber.argtypes = [ctypes.c_uint32]; cg.CGDisplayModelNumber.restype = ctypes.c_uint32
    cg.CGDisplayIsBuiltin.argtypes = [ctypes.c_uint32]; cg.CGDisplayIsBuiltin.restype = ctypes.c_uint32
    cg.CGDisplayCopyAllDisplayModes.argtypes = [ctypes.c_uint32, ctypes.c_void_p]; cg.CGDisplayCopyAllDisplayModes.restype = ctypes.c_void_p
    cg.CGDisplayModeGetPixelWidth.argtypes = [ctypes.c_void_p]; cg.CGDisplayModeGetPixelWidth.restype = ctypes.c_size_t
    cg.CGDisplayModeGetPixelHeight.argtypes = [ctypes.c_void_p]; cg.CGDisplayModeGetPixelHeight.restype = ctypes.c_size_t
    cg.CGDisplayModeGetWidth.argtypes = [ctypes.c_void_p]; cg.CGDisplayModeGetWidth.restype = ctypes.c_size_t
    cg.CGDisplayModeGetHeight.argtypes = [ctypes.c_void_p]; cg.CGDisplayModeGetHeight.restype = ctypes.c_size_t
    cg.CGDisplayModeGetIOFlags.argtypes = [ctypes.c_void_p]; cg.CGDisplayModeGetIOFlags.restype = ctypes.c_uint32
    cf.CFArrayGetCount.argtypes = [ctypes.c_void_p]; cf.CFArrayGetCount.restype = ctypes.c_long
    cf.CFArrayGetValueAtIndex.argtypes = [ctypes.c_void_p, ctypes.c_long]; cf.CFArrayGetValueAtIndex.restype = ctypes.c_void_p
    cf.CFRelease.argtypes = [ctypes.c_void_p]

    dids = (ctypes.c_uint32 * 16)()
    cnt = ctypes.c_uint32(0)
    if cg.CGGetOnlineDisplayList(16, dids, ctypes.byref(cnt)) == 0:
        for i in range(cnt.value):
            did = dids[i]
            vid = cg.CGDisplayVendorNumber(did)
            pid = cg.CGDisplayModelNumber(did)
            if cg.CGDisplayIsBuiltin(did):
                cg_builtin[(vid, pid)] = True
            elif (vid, pid) not in cg_builtin:
                cg_builtin[(vid, pid)] = False
            arr = cg.CGDisplayCopyAllDisplayModes(did, None)
            if not arr:
                continue
            best_nat = (0, 0)
            best_1x = (0, 0)
            for j in range(cf.CFArrayGetCount(arr)):
                m = cf.CFArrayGetValueAtIndex(arr, j)
                pw, ph = cg.CGDisplayModeGetPixelWidth(m), cg.CGDisplayModeGetPixelHeight(m)
                lw, lh = cg.CGDisplayModeGetWidth(m), cg.CGDisplayModeGetHeight(m)
                flags = cg.CGDisplayModeGetIOFlags(m)
                if (flags & 0x02000000) and pw * ph > best_nat[0] * best_nat[1]:  # kDisplayModeNativeFlag
                    best_nat = (pw, ph)
                if pw == lw and ph == lh and pw * ph > best_1x[0] * best_1x[1]:
                    best_1x = (pw, ph)
            cf.CFRelease(arr)
            cand = best_nat if best_nat[0] else best_1x
            if cand[0]:
                cg_native[(vid, pid)] = cand
except Exception:
    pass

def parse_edid_meta(eb):
    phys_mm = 0
    name = ""
    cta_tv = 0
    dtd_w = dtd_h = 0
    if not eb or len(eb) < 128:
        return phys_mm, name, cta_tv, dtd_w, dtd_h
    if eb[21] > 0:
        phys_mm = eb[21] * 10
    p0 = eb[54] | (eb[55] << 8)
    if p0 > 0:
        ha = eb[56] | ((eb[58] & 0xF0) << 4)
        va = eb[59] | ((eb[61] & 0xF0) << 4)
        if 640 <= ha <= 10240 and 400 <= va <= 6000:
            dtd_w, dtd_h = ha, va
    for off in (54, 72, 90, 108):
        if off + 18 <= len(eb) and eb[off] == 0 and eb[off+1] == 0 and eb[off+3] == 0xFC:
            name = eb[off+5:off+18].split(b"\n")[0].decode("ascii", "ignore").strip()
            break
    if len(eb) >= 256 and eb[126] >= 1 and eb[128] == 0x02:
        cta = eb[128:256]
        dtd_off = max(4, min(127, cta[2]))
        if (cta[3] & 0xF0) != 0 or b"\x03\x0c\x00" in cta[4:dtd_off]:
            cta_tv = 1
    return phys_mm, name, cta_tv, dtd_w, dtd_h

def extract_hex(pattern, text):
    m = re.search(pattern, text)
    if not m:
        return b""
    h = re.sub(r'\s+', '', m.group(1))
    try:
        return bytes.fromhex(h)
    except Exception:
        return b""

blocks = re.split(r'(?m)(?=^\+-o\s+)', fb_text)
displays = []

for blk in blocks:
    m_hdr = re.match(r'^\+-o\s+(.+?)\s+<class\s+([^,>]+),', blk)
    if not m_hdr:
        continue
    fb_name = m_hdr.group(1).strip()
    cls = m_hdr.group(2).strip()

    # Skip disconnected IntelXe secondary pipe
    m_conn = re.search(r'"IntelXeFBConnected"\s*=\s*(Yes|No)', blk)
    if cls == "IntelXeFramebufferPipe" and m_conn and m_conn.group(1) == "No":
        continue
    # Only process framebuffers that actually have an attached display child
    if "AppleDisplay" not in blk and "AppleBacklightDisplay" not in blk and "IODisplayConnect" not in blk:
        continue
    m_vid = re.search(r'"DisplayVendorID"\s*=\s*(\d+)', blk)
    m_pid = re.search(r'"DisplayProductID"\s*=\s*(\d+)', blk)
    if not m_vid or not m_pid:
        continue
    vid = int(m_vid.group(1))
    pid = int(m_pid.group(1))

    # Raw EDID (prefer IODisplayEDIDOriginal when an override is already active)
    eb = extract_hex(r'"IODisplayEDIDOriginal"\s*=\s*<([0-9a-fA-F\s]+)>', blk)
    if not eb:
        eb = extract_hex(r'"IODisplayEDID"\s*=\s*<([0-9a-fA-F\s]+)>', blk)
    phys_mm, ed_name, cta_tv, dtd_w, dtd_h = parse_edid_meta(eb)

    # Native width/height: IntelXeFBModes > EDID DTD #0 > NVRMTiming > CoreGraphics native
    nw = nh = 0
    m_modes = re.search(r'"IntelXeFBModes"\s*=\s*"(\d+)x(\d+)', blk)
    if m_modes:
        nw, nh = int(m_modes.group(1)), int(m_modes.group(2))
    elif dtd_w and dtd_h:
        nw, nh = dtd_w, dtd_h
    else:
        tb = extract_hex(r'"NVRMTiming"\s*=\s*<([0-9a-fA-F\s]+)>', blk)
        if len(tb) >= 32:
            nw = int.from_bytes(tb[8:12], "little")
            nh = int.from_bytes(tb[24:28], "little")
    if (not nw or not nh) and (vid, pid) in cg_native:
        nw, nh = cg_native[(vid, pid)]
    if not nw or not nh:
        continue

    # Scaler limits from IOFBScalerInfo (bytes 20..24 = maxW, 24..28 = maxH), else driver-appropriate defaults
    scaler_on = 0
    if cls == "IntelXeFramebuffer":
        max_w, max_h = 4096, 2400
    elif cls == "IntelXeFramebufferPipe":
        max_w, max_h = 5120, 2880
    elif "Intel" in cls:
        # WhateverGreen AppleIntelFramebuffer: 4096x2304 is universally safe for Skylake..CometLake iGPUs
        max_w, max_h = max(4096, nw), max(2304, nh)
    else:
        # AMD Radeon (ATY / AMDFramebuffer) & generic dGPUs
        max_w, max_h = max(5120, nw), max(2880, nh)

    sb = extract_hex(r'"IOFBScalerInfo"\s*=\s*<([0-9a-fA-F\s]+)>', blk)
    if len(sb) >= 28:
        sw = int.from_bytes(sb[20:24], "little")
        sh = int.from_bytes(sb[24:28], "little")
        if sw >= 1024 and sh >= 768:
            max_w, max_h = sw, sh
            scaler_on = 1

    # Link max pixel clock from IOFBTimingRange (bytes 40..48 = maxPixelClock Hz)
    max_pclk_khz = 600000
    trb = extract_hex(r'"IOFBTimingRange"\s*=\s*<([0-9a-fA-F\s]+)>', blk)
    if len(trb) >= 48:
        pclk_hz = struct.unpack("<Q", trb[40:48])[0]
        if pclk_hz >= 100000000:
            max_pclk_khz = pclk_hz // 1000

    # Determine internal vs external without misclassifying desktop monitors:
    # - AppleBacklightDisplay (laptop eDP/LVDS)
    # - LVDS/eDP connector-type <02000000>
    # - IntelXeFramebuffer integrated eDP (IOFBIntegrated = Yes and IntelXeFBEdidAux = "A")
    # - CoreGraphics CGDisplayIsBuiltin
    is_internal = (
        "AppleBacklightDisplay" in blk
        or re.search(r'"connector-type"\s*=\s*<02000000>', blk) is not None
        or (
            cls == "IntelXeFramebuffer"
            and re.search(r'"IOFBIntegrated"\s*=\s*Yes', blk) is not None
            and re.search(r'"IntelXeFBEdidAux"\s*=\s*"A"', blk) is not None
        )
        or cg_builtin.get((vid, pid), False)
    )
    kind = "internal" if is_internal else "external"
    if not phys_mm:
        phys_mm = 300 if is_internal else 600
    if is_internal:
        name = ed_name if ed_name else "Built-in Display"
    else:
        name = ed_name if ed_name else f"External Display ({nw}x{nh})"
    # Sanitize separator characters so TSV/pipe fields never split unexpectedly
    name = name.replace("\t", " ").replace("|", "/")

    m_idx = re.search(r'"IOFBDependentIndex"\s*=\s*(\d+)', blk)
    dep_idx = int(m_idx.group(1)) if m_idx else len(displays)
    sort_key = (0 if is_internal else 1, dep_idx, fb_name)
    displays.append((sort_key, kind, vid, pid, nw, nh, max_w, max_h, phys_mm, scaler_on, cta_tv, max_pclk_khz, cls, name))

displays.sort(key=lambda x: x[0])
for idx, d in enumerate(displays):
    _, kind, vid, pid, nw, nh, max_w, max_h, phys_mm, scaler_on, cta_tv, max_pclk_khz, cls, name = d
    print("\t".join(str(x) for x in (idx, kind, vid, pid, nw, nh, max_w, max_h, phys_mm, scaler_on, cta_tv, max_pclk_khz, cls, name)))
PYEOF
}

# Build a Display Override plist for a single display (universal macOS CoreDisplay + MonitorPanel rules).
build_override_plist() {
    find_python
    local head_idx="$1" kind="$2" vid="$3" pid="$4" nw="$5" nh="$6" max_w="$7" max_h="$8" phys_mm="$9"
    local max_pclk_khz="${10}" name="${11}" custom_sizes="${12}" no_edid_patch="${13}" max_backing="${14}" existing_ovr="${15}" out_file="${16}"
    local cache
    cache=$(get_ioreg_cache)

    "$PYTHON" - "$cache" "$head_idx" "$kind" "$vid" "$pid" "$nw" "$nh" "$max_w" "$max_h" "$phys_mm" \
        "$max_pclk_khz" "$name" "$custom_sizes" "$no_edid_patch" "$max_backing" "$existing_ovr" "$out_file" <<'PYEOF'
import os, plistlib, re, struct, sys

(cache_path, head_idx, kind, vid, pid, nw, nh, max_w, max_h, phys_mm, max_pclk_khz,
 name, custom_sizes, no_edid_patch, max_backing, existing_ovr, out_file) = sys.argv[1:]
head_idx = int(head_idx); vid = int(vid); pid = int(pid)
nw = int(nw); nh = int(nh); max_w = int(max_w); max_h = int(max_h)
phys_mm = max(100, int(phys_mm)); max_pclk_khz = int(max_pclk_khz)
no_edid_patch = (no_edid_patch == "1")

if max_backing:
    m_mb = re.match(r'^(\d+)[xX](\d+)$', max_backing.strip())
    if m_mb:
        max_w = min(max_w, int(m_mb.group(1)))
        max_h = min(max_h, int(m_mb.group(2)))

def select_looks():
    if custom_sizes:
        out = []
        for tok in re.split(r'[,\s]+', custom_sizes.strip()):
            m = re.match(r'^(\d+)[xX](\d+)$', tok)
            if not m:
                continue
            lw, lh = int(m.group(1)) & ~1, int(m.group(2)) & ~1
            if lw >= 640 and lh >= 400 and 2 * lw <= max_w and 2 * lh <= max_h:
                if (lw, lh) not in out:
                    out.append((lw, lh))
        if not out:
            sys.stderr.write(f"ERROR: no custom sizes fit within max backing {max_w}x{max_h}\n")
            sys.exit(1)
        return out, out[len(out) // 2][0]

    looks = []
    # 16:10 panels (e.g. 2880x1800, 2560x1600, 1920x1200)
    if abs(nw * 10 - nh * 16) <= 32:
        cands = [(2048, 1280), (1920, 1200), (1800, 1124), (1680, 1050), (1440, 900), (1280, 800), (1024, 640)]
        max_lw = nw if nw < 2560 else nw - 1
        for lw, lh in cands:
            if 1024 <= lw <= max_lw and lh >= 640 and 2 * lw <= max_w and 2 * lh <= max_h:
                looks.append((lw, lh))
        if kind == "internal" and nw >= 2560:
            def_lw = (nw // 2) & ~1
        elif nw >= 2560:
            def_lw = 1680 if (2 * 1680 <= max_w and 2 * 1050 <= max_h) else ((nw // 2) & ~1)
        else:
            def_lw = nw if (2 * nw <= max_w and 2 * nh <= max_h) else (looks[0][0] if looks else 1440)
    # 16:9 panels (5K 5120x2880, 4K 3840x2160, QHD 2560x1440, FHD 1920x1080)
    elif abs(nw * 9 - nh * 16) <= 32:
        if nw < 2560:
            # 1080p / FHD panels: MPDisplay::bucketizeDisplayModes uses step = 1080/6 = 180px down to
            # minHeight = 640px. 1920x1080 -> 1706x960 -> 1440x810 -> 1152x648 (+ 1280x720 in full list)
            # avoids the 1080->900->720->540(<640) 3-bucket trap and unlocks native Apple Retina chiclets
            # across all 13"-32" 1080p displays.
            cands = [(1920, 1080), (1706, 960), (1440, 810), (1280, 720), (1152, 648)]
            for lw, lh in cands:
                if lw <= nw and lh >= 640 and 2 * lw <= max_w and 2 * lh <= max_h:
                    looks.append((lw, lh))
            def_lw = nw if (2 * nw <= max_w and 2 * nh <= max_h) else (looks[0][0] if looks else 1600)
        else:
            cands = [(2560, 1440), (2304, 1296), (2048, 1152), (1920, 1080), (1706, 960),
                     (1600, 900), (1440, 810), (1280, 720)]
            max_lw = 2048 if nw == 2560 else nw - 1
            for lw, lh in cands:
                if 1280 <= lw <= max_lw and 2 * lw <= max_w and 2 * lh <= max_h and lw < nw:
                    looks.append((lw, lh))
            def_lw = 1920 if (2 * 1920 <= max_w and 2 * 1080 <= max_h) else (looks[0][0] if looks else 1600)
    # 21:9 ultrawide (3840x1600, 3440x1440, 2560x1080) & generic ratios (3:2 3000x2000 / 2160x1440, 4:3, etc.)
    else:
        top_lw = min((nw - 2) if nw >= 2560 else nw, max_w // 2)
        top_lh = int(round(top_lw * nh / float(nw))) & ~1
        if 2 * top_lh > max_h:
            top_lh = (max_h // 2) & ~1
            top_lw = int(round(top_lh * nw / float(nh))) & ~1
        min_lh = 648 if nh >= 1080 else 480
        for frac in (1.00, 0.89, 0.78, 0.67, 0.56, 0.50):
            lh = int(round(min_lh + (top_lh - min_lh) * (frac - 0.50) / 0.50)) & ~1
            if lh < min_lh:
                lh = min_lh
            lw = int(round(lh * nw / float(nh))) & ~1
            if lw >= 640 and lh >= 400 and 2 * lw <= max_w and 2 * lh <= max_h and (lw, lh) not in looks:
                looks.append((lw, lh))
        half_w, half_h = (nw // 2) & ~1, (nh // 2) & ~1
        if half_h >= 640 and 2 * half_w <= max_w and 2 * half_h <= max_h:
            if (half_w, half_h) not in looks:
                looks.append((half_w, half_h))
        looks.sort(key=lambda p: -p[0])
        if (nw * 10 > nh * 22) and nw >= 3000 and len(looks) >= 2:
            def_lw = looks[1][0]
        elif half_h >= 640 and 2 * half_w <= max_w and 2 * half_h <= max_h:
            def_lw = half_w
        else:
            def_lw = looks[min(1, len(looks) - 1)][0] if looks else (nw // 2)

    if not looks:
        for num, den in ((3, 4), (2, 3), (1, 2)):
            lw = (nw * num // den) & ~1
            lh = (nh * num // den) & ~1
            if lw >= 640 and lh >= 400 and 2 * lw <= max_w and 2 * lh <= max_h:
                looks.append((lw, lh))
        def_lw = looks[0][0] if looks else (nw // 2)
    return looks, def_lw

looks, def_lw = select_looks()
ppmm = round((2.0 * def_lw) / float(phys_mm), 7)
if kind == "internal" and nw == 2880 and nh == 1800:
    ppmm = 10.0699301

# Extract raw EDID for this display to check for CTA-861 HDMI-TV / YCbCr flags
patched_edid = None
edid_status = "clean"
if not no_edid_patch:
    try:
        with open(cache_path, "r", encoding="utf-8", errors="ignore") as fp:
            fb_text = fp.read()
    except Exception:
        fb_text = ""
    raw_edid = None
    for blk in re.split(r'(?m)(?=^\+-o\s+)', fb_text):
        m_v = re.search(r'"DisplayVendorID"\s*=\s*(\d+)', blk)
        m_p = re.search(r'"DisplayProductID"\s*=\s*(\d+)', blk)
        if not m_v or not m_p or int(m_v.group(1)) != vid or int(m_p.group(1)) != pid:
            continue
        m_orig = re.search(r'"IODisplayEDIDOriginal"\s*=\s*<([0-9a-fA-F\s]+)>', blk)
        m_cur = re.search(r'"IODisplayEDID"\s*=\s*<([0-9a-fA-F\s]+)>', blk)
        if m_orig:
            raw_edid = bytes.fromhex(re.sub(r'\s+', '', m_orig.group(1)))
        elif m_cur:
            raw_edid = bytes.fromhex(re.sub(r'\s+', '', m_cur.group(1)))
        break

    if raw_edid and len(raw_edid) >= 256 and raw_edid[126] >= 1 and raw_edid[128] == 0x02:
        cta = raw_edid[128:256]
        dtd_off = max(4, min(127, cta[2]))
        if (cta[3] & 0xF0) != 0 or b"\x03\x0c\x00" in cta[4:dtd_off]:
            base = bytearray(raw_edid[:128])
            base[24] &= ~0x18  # RGB 4:4:4 only
            p0 = base[54] | (base[55] << 8)
            w0 = base[56] | ((base[58] & 0xF0) << 4)
            h0 = base[59] | ((base[61] & 0xF0) << 4)
            best_dtd = None
            best_pclk = p0 * 10
            pos = cta[2]
            while pos >= 4 and pos + 18 <= 127:
                d = cta[pos:pos+18]
                p = d[0] | (d[1] << 8)
                if p == 0:
                    break
                ha = d[2] | ((d[4] & 0xF0) << 4)
                va = d[5] | ((d[7] & 0xF0) << 4)
                if ha == w0 and va == h0 and best_pclk < p * 10 <= max_pclk_khz:
                    best_pclk = p * 10
                    best_dtd = d
                pos += 18
            if best_dtd is not None:
                slot = None
                for tag in (0x10, 0xFF, 0xFE):
                    for off in (72, 90, 108):
                        if base[off] == 0 and base[off+1] == 0 and base[off+3] == tag:
                            slot = off
                            break
                    if slot is not None:
                        break
                if slot is not None:
                    base[slot:slot+18] = best_dtd
            base[126] = 0
            base[127] = (256 - (sum(base[:127]) & 0xFF)) & 0xFF
            assert (sum(base) & 0xFF) == 0
            patched_edid = bytes(base)
            edid_status = "patched"
    elif existing_ovr and os.path.isfile(existing_ovr):
        try:
            with open(existing_ovr, "rb") as fp:
                prev = plistlib.load(fp)
            if any(prev.get(k) for k in ("UniversalHiDPI", "IntelXeHiDPI", "IntelXeExternalHiDPI")) and isinstance(prev.get("IODisplayEDID"), bytes):
                patched_edid = prev["IODisplayEDID"]
                edid_status = "preserved"
        except Exception:
            pass
else:
    edid_status = "skipped"

def pack_words(*words):
    return struct.pack(">" + "I" * len(words), *words)

scale_entries = []
seen = set()
def add_entry(blob):
    if blob not in seen:
        seen.add(blob)
        scale_entries.append(blob)

for lw, lh in looks:
    bw, bh = 2 * lw, 2 * lh
    add_entry(pack_words(bw, bh, 9, 0x00A00000))
    add_entry(pack_words(bw, bh, 1, 0x00200000))
    add_entry(pack_words(bw, bh, 1))
    add_entry(pack_words(bw, bh))
    if lw <= nw and lh <= nh:
        add_entry(pack_words(lw, lh, 1))
        add_entry(pack_words(lw, lh))

plist = {
    "DisplayProductName": name,
    "DisplayVendorID": vid,
    "DisplayProductID": pid,
    "IOGFlags": 4,
    "UniversalHiDPI": True,
    "target-default-ppmm": float(ppmm),
    "scale-resolutions": scale_entries,
}
if patched_edid is not None:
    plist["IODisplayEDID"] = patched_edid
    plist["UniversalHiDPIEdidPatched"] = True

with open(out_file, "wb") as fp:
    plistlib.dump(plist, fp, fmt=plistlib.FMT_XML)

sizes_str = " ".join(f"{lw}x{lh}" for lw, lh in looks)
print(f"{edid_status}|{ppmm}|{sizes_str}")
PYEOF
}

status() {
    local ws lines count=0
    ws=$(defaults read "$WS" DisplayResolutionEnabled 2>/dev/null || echo 0)
    lines=$(enumerate_displays || true)
    local extra=()
    while IFS=$'\t' read -r idx kind vid pid nw nh maxw maxh pmm scon ctatv pclk drv name; do
        [ -n "${vid:-}" ] || continue
        local f ovr="none" edp="0"
        f=$(ovr_path "$vid" "$pid")
        if [ -f "$f" ]; then
            if is_our_override "$f"; then
                ovr="ours"
                if /usr/libexec/PlistBuddy -c "Print :IODisplayEDID" "$f" >/dev/null 2>&1; then
                    edp="1"
                fi
            else
                ovr="other"
            fi
        fi
        extra+=("display_${count}=#${idx}|${kind}|$(printf '%04x:%04x' "$vid" "$pid")|${nw}x${nh}|max=${maxw}x${maxh}(${scon})|cta_tv=${ctatv}|edid_patched=${edp}|override=${ovr}|${drv}|${name}")
        count=$((count + 1))
    done <<< "$lines"

    echo "hidpi_windowserver=$ws"
    echo "intelxefb_detected=$(has_intelxefb && echo 1 || echo 0)"
    echo "display_count=$count"
    local e
    for e in "${extra[@]+"${extra[@]}"}"; do echo "$e"; done
}

human() {
    local s; s=$(status)
    get() { sed -n "s/^$1=//p" <<<"$s"; }
    echo "============================================================"
    echo "  Universal macOS One-Key HiDPI Status (WG / AMD / IntelXe)"
    echo "============================================================"
    echo "  DisplayResolutionEnabled    $(get hidpi_windowserver)"
    echo "  IntelXeFB detected          $( [ "$(get intelxefb_detected)" = 1 ] && echo yes || echo no )"
    echo "  Connected displays          $(get display_count)"
    local n; n=$(get display_count)
    local i=0
    while [ "$i" -lt "${n:-0}" ]; do
        local row; row=$(get "display_${i}")
        IFS='|' read -r hd kind id nat sc tv ep ov drv nm <<<"$row"
        echo "  ----------------------------------------------------------"
        echo "  [$i] $nm ($kind, $drv)"
        echo "      Vendor:Product   $id"
        echo "      Native / Max2x   $nat  ($sc)"
        echo "      EDID CTA-TV      $( [ "$tv" = "cta_tv=1" ] && echo 'YES (will patch to RGB-only unless --no-edid-patch)' || echo 'no (RGB clean)' )  [$ep]"
        echo "      Override         ${ov#override=}"
        i=$((i + 1))
    done
    echo "============================================================"
}

# Match a target specification against a display (idx, kind).
# Supported target specs:
#   all / ""           -> every display
#   internal           -> built-in laptop panel(s)
#   external           -> external / desktop monitor(s)
#   0 / 1 / 0,2 / 0 2  -> one or more display indices (comma or space separated; can also combine tokens)
match_target() {
    local target="$1" idx="$2" kind="$3"
    local norm tok
    norm=$(printf '%s' "$target" | tr '，,;+' '    ')
    [ -n "$norm" ] || return 0
    for tok in $norm; do
        case "$tok" in
            all)      return 0 ;;
            internal) [ "$kind" = "internal" ] && return 0 ;;
            external) [ "$kind" = "external" ] && return 0 ;;
            *)
                if [[ "$tok" =~ ^[0-9]+$ ]] && [ "$idx" = "$tok" ]; then
                    return 0
                fi
                ;;
        esac
    done
    return 1
}

on() {
    local target="${1:-all}" custom="${2:-}" force="${3:-0}" no_edid="${4:-0}" max_backing="${5:-}"
    [ "$(id -u)" = 0 ] || { echo "--on needs root: sudo bash $0 --on"; exit 1; }
    local lines; lines=$(enumerate_displays || true)
    [ -n "$lines" ] || { echo "ERROR: no connected displays found"; exit 1; }

    local applied=0 skipped=0 done_vps=" "
    mkdir -p "$BK/backups"
    while IFS=$'\t' read -r idx kind vid pid nw nh maxw maxh pmm scon ctatv pclk drv name; do
        [ -n "${vid:-}" ] || continue
        match_target "$target" "$idx" "$kind" || continue
        local vp_key="${vid}:${pid}"
        local f tmp res ed_st ppmm_out sizes_out
        f=$(ovr_path "$vid" "$pid")
        if [[ "$done_vps" == *" $vp_key "* ]]; then
            echo "  ok    [#$idx / $kind / $drv] $name ($(printf '%04x:%04x' "$vid" "$pid")) shares override $f"
            applied=$((applied + 1))
            continue
        fi
        if [ -f "$f" ] && ! is_our_override "$f"; then
            if [ "$force" = 1 ]; then
                local bak="$BK/backups/DisplayVendorID-$(printf '%x' "$vid")-ProductID-$(printf '%x' "$pid")-$(date +%Y%m%d-%H%M%S).bak"
                cp -p "$f" "$bak"
                echo "  bak   $f -> $bak"
            else
                echo "  skip  $f exists and was not written by this script (pass --force to back up & replace)"
                skipped=$((skipped + 1))
                continue
            fi
        fi
        tmp=$(mktemp -t uhidpi)
        res=$(build_override_plist "$idx" "$kind" "$vid" "$pid" "$nw" "$nh" "$maxw" "$maxh" "$pmm" "$pclk" "$name" "$custom" "$no_edid" "$max_backing" "$f" "$tmp")
        plutil -lint "$tmp" >/dev/null
        mkdir -p "$(dirname "$f")"
        install -o root -g wheel -m 644 "$tmp" "$f"
        rm -f "$tmp"
        done_vps="${done_vps}${vp_key} "
        IFS='|' read -r ed_st ppmm_out sizes_out <<<"$res"
        echo "  ok    [#$idx / $kind / $drv] $name ($(printf '%04x:%04x' "$vid" "$pid"), ${nw}x${nh})"
        echo "        file: $f"
        echo "        HiDPI looks-like: $sizes_out (ppmm=$ppmm_out, EDID=$ed_st)"
        applied=$((applied + 1))
    done <<< "$lines"

    if [ "$applied" -eq 0 ]; then
        [ "$skipped" -gt 0 ] && exit 1
        echo "ERROR: no display matched target '$target'"
        exit 1
    fi

    if [ ! -f "$BK/ws-was-set" ]; then
        defaults read "$WS" DisplayResolutionEnabled >/dev/null 2>&1 && echo 1 > "$BK/ws-was-set" || echo 0 > "$BK/ws-was-set"
    fi
    defaults write "$WS" DisplayResolutionEnabled -bool YES
    echo "  ok    DisplayResolutionEnabled=YES"
    if has_intelxefb; then
        nvram intelxefb-hidpi=1
        echo "  ok    NVRAM intelxefb-hidpi=1 (IntelXeFB detected)"
    fi
    echo "== Restart macOS to apply; then choose your Retina scale in System Settings > Displays."
}

off() {
    local target="${1:-all}"
    [ "$(id -u)" = 0 ] || { echo "--off needs root: sudo bash $0 --off"; exit 1; }
    local lines; lines=$(enumerate_displays || true)
    local removed=0 matched=0 done_vps=" "
    while IFS=$'\t' read -r idx kind vid pid nw nh maxw maxh pmm scon ctatv pclk drv name; do
        [ -n "${vid:-}" ] || continue
        match_target "$target" "$idx" "$kind" || continue
        matched=$((matched + 1))
        local vp_key="${vid}:${pid}"
        [[ "$done_vps" == *" $vp_key "* ]] && continue
        done_vps="${done_vps}${vp_key} "
        local f; f=$(ovr_path "$vid" "$pid")
        if [ -f "$f" ] && is_our_override "$f"; then
            rm -f "$f"
            rmdir "$(dirname "$f")" 2>/dev/null || true
            echo "  ok    removed $f ($name)"
            removed=$((removed + 1))
        elif [ -f "$f" ]; then
            echo "  keep  $f (not written by this script)"
        fi
    done <<< "$lines"

    if [ "$target" != "all" ] && [ "$matched" -eq 0 ]; then
        echo "ERROR: no display matched target '$target'"
        exit 1
    fi

    if [ "$target" = "all" ] && [ -d "$OVR" ]; then
        local f
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            if is_our_override "$f"; then
                rm -f "$f"
                rmdir "$(dirname "$f")" 2>/dev/null || true
                echo "  ok    removed offline override $f"
                removed=$((removed + 1))
            fi
        done < <(find "$OVR" -maxdepth 2 -type f -name 'DisplayProductID-*' 2>/dev/null || true)

        if [ -f "$BK/ws-was-set" ]; then
            [ "$(cat "$BK/ws-was-set")" = 1 ] || { defaults delete "$WS" DisplayResolutionEnabled 2>/dev/null || true; echo "  ok    DisplayResolutionEnabled removed"; }
            rm -f "$BK/ws-was-set"
        fi
        if has_intelxefb; then
            nvram intelxefb-hidpi=0
            echo "  ok    NVRAM intelxefb-hidpi=0"
        fi
    fi
    echo "== Removed $removed override(s). Restart macOS to apply."
}

menu() {
    [ "$(id -u)" = 0 ] || { echo "Interactive menu needs root: sudo bash $0 --menu"; exit 1; }
    human
    echo ""
    echo "请选择操作 / Choose an action:"
    echo "  (1) 一键开启全部已连接屏幕的原生 Retina HiDPI（推荐 / 自动修复 HDMI-TV EDID）"
    echo "  (2) 开启指定的一个或多个屏幕（如输入 0 或 0,2；适用于台式机多屏 / 仅改部分屏幕）"
    echo "  (3) 一键开启全部屏幕 HiDPI，但保留原始 EDID（若外接显示器 HDMI 音频不可丢选此项）"
    echo "  (4) 自定义指定屏幕的 HiDPI 逻辑分辨率"
    echo "  (5) 仅关闭指定的一个或多个屏幕的 HiDPI Override（如输入 0 或 0,2）"
    echo "  (6) 关闭并清理全部 HiDPI Override（还原默认）"
    echo "  (0) 退出 / Exit"
    printf "\n输入编号 [0-6]: "
    local choice=""
    read -r choice || exit 0
    case "$choice" in
        1) on all "" 1 0 "" ;;
        2)
            printf "输入要开启的屏幕编号（单个如 0，多个用逗号或空格分隔如 0,2，或 all/internal/external）: "
            local tgt=""; read -r tgt || true
            [ -n "$tgt" ] || { echo "未输入屏幕编号，已取消"; exit 1; }
            printf "是否自动修复 HDMI-TV/YCbCr EDID？[Y/n]（需保留 HDMI 音频请选 n，默认 Y）: "
            local ans="" no_ed=0; read -r ans || true
            case "$ans" in n|N|no|NO) no_ed=1 ;; esac
            on "$tgt" "" 1 "$no_ed" ""
            ;;
        3) on all "" 1 1 "" ;;
        4)
            printf "选择目标屏幕 [all / 0 / 0,1 / internal / external] (默认 all): "
            local tgt=""; read -r tgt || true; [ -n "$tgt" ] || tgt="all"
            printf "输入逻辑分辨率列表，逗号分隔 (如 1920x1080,1706x960,1440x810,1152x648): "
            local cust=""; read -r cust || true
            [ -n "$cust" ] || { echo "未输入分辨率，已取消"; exit 1; }
            on "$tgt" "$cust" 1 0 ""
            ;;
        5)
            printf "输入要关闭 HiDPI 的屏幕编号（单个如 0，多个如 0,2）: "
            local tgt=""; read -r tgt || true
            [ -n "$tgt" ] || { echo "未输入屏幕编号，已取消"; exit 1; }
            off "$tgt"
            ;;
        6) off all ;;
        0) exit 0 ;;
        *) echo "无效选项: $choice"; exit 1 ;;
    esac
}

CMD=""
TARGET="all"
CUSTOM=""
FORCE=0
NO_EDID=0
MAX_BACKING=""

while [ $# -gt 0 ]; do
    case "$1" in
        --status|--on|--off|--menu|-i) CMD="$1"; shift ;;
        --head)       TARGET="${2:?--head requires an argument}"; shift 2 ;;
        --internal)   TARGET="internal"; shift ;;
        --external)   TARGET="external"; shift ;;
        --custom)     CUSTOM="${2:?--custom requires WxH,...}"; shift 2 ;;
        --max-backing) MAX_BACKING="${2:?--max-backing requires WxH}"; shift 2 ;;
        --force)      FORCE=1; shift ;;
        --no-edid-patch) NO_EDID=1; shift ;;
        -h|--help)    usage; exit 0 ;;
        *)            echo "Unknown option: $1"; usage; exit 2 ;;
    esac
done

case "$CMD" in
    "")         human ;;
    --status)   status ;;
    --on)       on "$TARGET" "$CUSTOM" "$FORCE" "$NO_EDID" "$MAX_BACKING" ;;
    --off)      off "$TARGET" ;;
    --menu|-i)  menu ;;
esac
