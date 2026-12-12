#!/usr/bin/env python3
"""Link the AdMob SPM deps into the Godot-exported Xcode project (Godot 4.6).

The Poing AdMob export plugin generates <export>/admob_spm/Package.swift, but tries to patch
project.pbxproj before Godot has written it, so the patch is silently skipped on 4.6.
This applies the same edits (mirrors addons/admob/internal/services/pbxproj_service.gd)
after the export. Idempotent. Usage: patch_ios_admob_spm.py <export_dir> <ProjectName>
"""
import os
import sys

export_dir, name = sys.argv[1], sys.argv[2]
pbx = os.path.join(export_dir, name + ".xcodeproj", "project.pbxproj")
if not os.path.isdir(os.path.join(export_dir, "admob_spm")):
    sys.exit("ERROR: %s/admob_spm missing (AdMob export plugin did not run)" % export_dir)
s = open(pbx, encoding="utf-8").read()
if "AD0000000000000000000001" in s:
    print("already patched")
    sys.exit(0)

REF, DEP, BF = "AD0000000000000000000001", "AD0000000000000000000002", "AD0000000000000000000003"
REFC = REF + ' /* XCLocalSwiftPackageReference "admob_spm" */'


def rep(old, new):
    global s
    if old not in s:
        sys.exit("ERROR: pattern not found in pbxproj: %r" % old)
    s = s.replace(old, new, 1)


rep("/* End PBXGroup section */",
    "/* End PBXGroup section */\n\n/* Begin XCLocalSwiftPackageReference section */\n"
    "\t\t%s = {\n\t\t\tisa = XCLocalSwiftPackageReference;\n\t\t\trelativePath = \"admob_spm\";\n\t\t};\n"
    "/* End XCLocalSwiftPackageReference section */\n\n"
    "/* Begin XCSwiftPackageProductDependency section */\n"
    "\t\t%s /* PoingGodotAdMobDeps */ = {\n\t\t\tisa = XCSwiftPackageProductDependency;\n"
    "\t\t\tpackage = %s;\n\t\t\tproductName = \"PoingGodotAdMobDeps\";\n\t\t};\n"
    "/* End XCSwiftPackageProductDependency section */" % (REFC, DEP, REFC))
rep("/* Begin PBXBuildFile section */",
    "/* Begin PBXBuildFile section */\n\t\t%s /* PoingGodotAdMobDeps in Frameworks */ = {isa = PBXBuildFile; "
    "productRef = %s /* PoingGodotAdMobDeps */; };" % (BF, DEP))
rep("productRefGroup =", "packageReferences = (\n\t\t\t\t%s,\n\t\t\t);\n\t\t\tproductRefGroup =" % REFC)
rep("buildRules = (", "packageProductDependencies = (\n\t\t\t\t%s /* PoingGodotAdMobDeps */,\n\t\t\t);\n\t\t\tbuildRules = (" % DEP)
i = s.index("isa = PBXFrameworksBuildPhase;")
j = s.index("files = (", i) + len("files = (")
s = s[:j] + "\n\t\t\t\t%s /* PoingGodotAdMobDeps in Frameworks */," % BF + s[j:]
open(pbx, "w", encoding="utf-8").write(s)
print("patched", pbx)
