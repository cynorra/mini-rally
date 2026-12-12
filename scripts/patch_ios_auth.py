#!/usr/bin/env python3
"""Add the native sign-in bridge to the Godot-exported Xcode project.

Compiles ios/native/MiniRallyAuth.m into the app target and grants the
"Sign in with Apple" entitlement. Idempotent.
Usage: patch_ios_auth.py <export_dir> <ProjectName>
"""
import glob
import os
import plistlib
import shutil
import sys

export_dir, name = sys.argv[1], sys.argv[2]
pbx = os.path.join(export_dir, name + ".xcodeproj", "project.pbxproj")
source = os.path.join(os.path.dirname(__file__), "..", "ios", "native", "MiniRallyAuth.m")
os.makedirs(os.path.join(export_dir, name), exist_ok=True)
shutil.copy(source, os.path.join(export_dir, name, "MiniRallyAuth.m"))

s = open(pbx, encoding="utf-8").read()


def rep(old, new):
    global s
    if old not in s:
        sys.exit("ERROR: pattern not found in pbxproj: %r" % old)
    s = s.replace(old, new, 1)


REF, BF = "AA0000000000000000000001", "AA0000000000000000000002"
if REF not in s:
    rep("/* Begin PBXFileReference section */",
        "/* Begin PBXFileReference section */\n\t\t%s /* MiniRallyAuth.m */ = {isa = PBXFileReference; "
        "lastKnownFileType = sourcecode.c.objc; name = MiniRallyAuth.m; path = \"%s/MiniRallyAuth.m\"; "
        "sourceTree = SOURCE_ROOT; };" % (REF, name))
    # -fmodules links AuthenticationServices automatically.
    rep("/* Begin PBXBuildFile section */",
        "/* Begin PBXBuildFile section */\n\t\t%s /* MiniRallyAuth.m in Sources */ = {isa = PBXBuildFile; "
        "fileRef = %s /* MiniRallyAuth.m */; settings = {COMPILER_FLAGS = \"-fobjc-arc -fmodules\"; }; };" % (BF, REF))
    i = s.index("isa = PBXSourcesBuildPhase;")
    j = s.index("files = (", i) + len("files = (")
    s = s[:j] + "\n\t\t\t\t%s /* MiniRallyAuth.m in Sources */," % BF + s[j:]

found = glob.glob(os.path.join(export_dir, name, "*.entitlements"))
ent_path = found[0] if found else os.path.join(export_dir, name, name + ".entitlements")
entitlements = {}
if found:
    with open(ent_path, "rb") as f:
        entitlements = plistlib.load(f)
entitlements["com.apple.developer.applesignin"] = ["Default"]
with open(ent_path, "wb") as f:
    plistlib.dump(entitlements, f)

if "CODE_SIGN_ENTITLEMENTS" not in s:
    rel = os.path.relpath(ent_path, export_dir).replace(os.sep, "/")
    s = s.replace("buildSettings = {", "buildSettings = {\n\t\t\t\tCODE_SIGN_ENTITLEMENTS = \"%s\";" % rel)

open(pbx, "w", encoding="utf-8").write(s)
print("patched", pbx, "entitlements:", ent_path)
