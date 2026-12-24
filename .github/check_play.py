"""Checks an APK against the Google Play requirements that are easy to break by accident."""
import glob
import os
import re
import struct
import subprocess
import sys
import zipfile

apk = sys.argv[1]
tools = sorted(glob.glob(os.environ["ANDROID_HOME"] + "/build-tools/*"), key=lambda p: [int(n) for n in re.findall(r"\d+", p)])[-1]
info = subprocess.run([f"{tools}/aapt2", "dump", "badging", apk], capture_output=True, text=True, check=True).stdout
problems = []
target = int(re.search(r"targetSdkVersion:'(\d+)'", info)[1])
if target < 36:
    problems.append(f"targetSdk is {target}, Google Play needs 36 or higher")
permissions = sorted(re.findall(r"uses-permission: name='([^']+)'", info))
for p in permissions:
    if p.endswith(("USE_EXACT_ALARM", "QUERY_ALL_PACKAGES", "AD_ID", "MANAGE_EXTERNAL_STORAGE")):
        problems.append(f"restricted permission {p}")
if "application-debuggable" in info:
    problems.append("the build is debuggable")
with zipfile.ZipFile(apk) as z:
    libs = [n for n in z.namelist() if re.match(r"lib/(arm64-v8a|x86_64)/.*[.]so$", n)]
    for name in libs:
        elf = z.read(name)
        offset, size, count = struct.unpack_from("<Q", elf, 32)[0], *struct.unpack_from("<HH", elf, 54)
        for i in range(count):
            kind, align = struct.unpack_from("<I", elf, offset + i * size)[0], struct.unpack_from("<Q", elf, offset + i * size + 48)[0]
            if kind == 1 and align < 16384:
                problems.append(f"{name} is not built for 16 KB memory pages")
                break
print(f"::notice title=play::targetSdk {target}; {len(libs)} 64-bit libraries; {', '.join(p.split('.')[-1] for p in permissions)}")
for p in problems:
    print(f"::error::{p}")
sys.exit(bool(problems))
