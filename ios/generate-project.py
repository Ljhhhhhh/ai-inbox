#!/usr/bin/env python3
"""Regenerate the Xcode 16+ project using only the Python standard library."""
from hashlib import sha256
from pathlib import Path
from xml.etree import ElementTree as ET
import json
import plistlib

ROOT = Path(__file__).resolve().parent
PROJECT = ROOT / "Fubiao.xcodeproj"
OBJECTS = {}
CONFIGS = {
    "Debug": ("app.fubiao.ios.dev", "development"),
    "Acceptance": ("app.fubiao.ios.acceptance", "acceptance"),
    "Release": ("app.fubiao.ios", "personal"),
}
APP, SHARE, WIDGET, UNIT, UI = "Fubiao", "FubiaoShare", "FubiaoWidget", "FubiaoTests", "FubiaoUITests"
TARGETS = {
    APP: ("application", "wrapper.application", ".app", ["App", "Core", "Storage", "Services", "Design", "Features", "Resources"]),
    SHARE: ("app-extension", "wrapper.app-extension", ".appex", ["ShareExtension"]),
    WIDGET: ("app-extension", "wrapper.app-extension", ".appex", ["Widget"]),
    UNIT: ("bundle.unit-test", "wrapper.cfbundle", ".xctest", ["Tests/Store", "Tests/Home", "Tests/App"]),
    UI: ("bundle.ui-testing", "wrapper.cfbundle", ".xctest", ["UITests"]),
}


# 扩展按文件复用主应用的代码，不复制一份。主应用另收分享读取逻辑，供单测使用。
DESIGN = ["Design/" + name + ".swift" for name in ("Theme", "SVGPath", "SeaPaths", "SeaGeometry", "SeaScene")]
SHARED_SOURCES = {
    APP: ["ShareExtension/ShareIntake.swift", "ShareExtension/ShareSession.swift", "Widget/WidgetFace.swift"],
    WIDGET: ["App/WidgetRequest.swift", "App/RecordFromWidgetIntent.swift"] + DESIGN + ["Design/BuoyPhysics.swift", "Design/BuoyLayer.swift"],
    SHARE: ["Services/ShareHandoff.swift", "Core/InboxStore.swift", "Core/CaptureMedia.swift", "Core/VoiceTodo.swift", "Storage/CaptureKind.swift"]
           + DESIGN + ["Design/" + name + ".swift" for name in
                       ("Typography", "Glyphs", "Components", "BuoyPhysics", "BuoyLayer")],
}


def uid(key):
    return sha256(key.encode()).hexdigest()[:24].upper()


def obj(key, isa, **fields):
    ref = uid(key)
    assert ref not in OBJECTS, key
    OBJECTS[ref] = dict(isa=isa, **fields)
    return ref


def config_list(target=None):
    refs = []
    for name, (bundle, profile) in CONFIGS.items():
        debug = name != "Release"
        if target is None:
            settings = dict(
                SDKROOT="iphoneos", SUPPORTED_PLATFORMS="iphoneos iphonesimulator", IPHONEOS_DEPLOYMENT_TARGET="17.0",
                TARGETED_DEVICE_FAMILY="1", SUPPORTS_MACCATALYST="NO", SWIFT_VERSION="5.0", CLANG_ENABLE_MODULES="YES",
                CODE_SIGN_STYLE="Automatic", CURRENT_PROJECT_VERSION="1", MARKETING_VERSION="0.1",
                ENABLE_TESTABILITY="YES" if debug else "NO", SWIFT_OPTIMIZATION_LEVEL="-Onone" if debug else "-O",
                SWIFT_ACTIVE_COMPILATION_CONDITIONS={"Debug": "DEBUG", "Acceptance": "DEBUG ACCEPTANCE", "Release": ""}[name],
                DEBUG_INFORMATION_FORMAT="dwarf" if debug else "dwarf-with-dsym",
                FUBIAO_APP_ID=bundle, FUBIAO_PROFILE=profile, FUBIAO_GROUP="group." + bundle + ".share",
            )
        else:
            suffix = {APP: "", SHARE: ".share", WIDGET: ".widget", UNIT: ".tests", UI: ".uitests"}[target]
            settings = dict(PRODUCT_NAME=target, PRODUCT_BUNDLE_IDENTIFIER="$(FUBIAO_APP_ID)" + suffix,
                            LD_RUNPATH_SEARCH_PATHS=["$(inherited)", "@executable_path/Frameworks"])
            if target in (APP, SHARE, WIDGET):
                settings["INFOPLIST_FILE"] = "Configuration/" + target + ".plist"
            else:
                settings["GENERATE_INFOPLIST_FILE"] = "YES"
            if target in (APP, SHARE):
                settings["CODE_SIGN_ENTITLEMENTS"] = "Configuration/ShareGroup.entitlements"
            if target in (SHARE, WIDGET):
                settings.update(APPLICATION_EXTENSION_API_ONLY="YES", SKIP_INSTALL="YES")
                settings["LD_RUNPATH_SEARCH_PATHS"].append("@executable_path/../../Frameworks")
            if target == APP:
                settings.update(ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon", OTHER_LDFLAGS=["$(inherited)", "-lsqlite3"])
            if target == UNIT:
                settings.update(TEST_HOST="$(BUILT_PRODUCTS_DIR)/Fubiao.app/Fubiao", BUNDLE_LOADER="$(TEST_HOST)")
            if target == UI:
                settings["TEST_TARGET_NAME"] = APP
        refs.append(obj(f"config/{target}/{name}", "XCBuildConfiguration", buildSettings=settings, name=name))
    return obj(f"configs/{target}", "XCConfigurationList", buildConfigurations=refs, defaultConfigurationIsVisible=0,
               defaultConfigurationName="Release")


def phase(target, kind, files=(), **options):
    return obj(f"phase/{target}/{kind}", "PBX" + kind + "BuildPhase", buildActionMask=2147483647,
               files=list(files), runOnlyForDeploymentPostprocessing=0, **options)


def dependency(owner, target):
    proxy = obj(f"proxy/{owner}/{target}", "PBXContainerItemProxy", containerPortal=uid("project"),
                proxyType=1, remoteGlobalIDString=uid(target), remoteInfo=target)
    return obj(f"dependency/{owner}/{target}", "PBXTargetDependency", target=uid(target), targetProxy=proxy)


def plist(name, payload):
    (ROOT / "Configuration" / name).write_bytes(plistlib.dumps(payload, sort_keys=False))


def info_plists():
    base = dict(CFBundleDevelopmentRegion="zh-Hans", CFBundleExecutable="$(EXECUTABLE_NAME)",
                CFBundleIdentifier="$(PRODUCT_BUNDLE_IDENTIFIER)", CFBundleInfoDictionaryVersion="6.0",
                CFBundleName="$(PRODUCT_NAME)", CFBundleVersion="$(CURRENT_PROJECT_VERSION)",
                CFBundleShortVersionString="$(MARKETING_VERSION)")
    shared = dict(FubiaoLibrary="$(FUBIAO_PROFILE)", FubiaoAppGroup="$(FUBIAO_GROUP)")
    plist("Fubiao.plist", dict(base, **shared, CFBundleDisplayName="浮标", CFBundlePackageType="APPL",
                              NSCameraUsageDescription="拍照收进浮标，或扫描配对二维码连接你的资料库。",
                              NSMicrophoneUsageDescription="按住或点一下声波键时录音，录音先存在这台手机上。",
                              NSPhotoLibraryAddUsageDescription="只在你点「存图」时，把分享海报写进相册；不读取你的照片。",
                              NSLocalNetworkUsageDescription="连接你在局域网内指定的浮标服务器，配对并同步记录。",
                              CFBundleURLTypes=[{"CFBundleURLName": "$(FUBIAO_APP_ID)", "CFBundleURLSchemes": ["$(FUBIAO_APP_ID)"]}],
                              # 只用系统自带的 HTTPS、钥匙串、数据保护和 CryptoKit 摘要，见 docs/ios-privacy.md。
                              ITSAppUsesNonExemptEncryption=False,
                              LSRequiresIPhoneOS=True, UILaunchScreen={}, UISupportedInterfaceOrientations=["UIInterfaceOrientationPortrait"],
                              UIApplicationSceneManifest={"UIApplicationSupportsMultipleScenes": False}))
    # 用谓词而不是按类型计数的字典：超过 20 件时仍把全部附件交给面板，由它说清哪些没收，系统不会悄悄丢掉。
    rule = ('SUBQUERY(extensionItems, $item, SUBQUERY($item.attachments, $file, '
            'ANY $file.registeredTypeIdentifiers UTI-CONFORMS-TO "public.data" OR '
            'ANY $file.registeredTypeIdentifiers UTI-CONFORMS-TO "public.url"'
            ').@count >= 1 AND $item.attachments.@count <= 100).@count >= 1')
    plist("FubiaoShare.plist", dict(base, **shared, CFBundleDisplayName="收进浮标", CFBundlePackageType="XPC!",
        NSExtension={"NSExtensionPointIdentifier": "com.apple.share-services",
                     "NSExtensionPrincipalClass": "$(PRODUCT_MODULE_NAME).ShareViewController",
                     "NSExtensionAttributes": {"NSExtensionActivationRule": rule}}))
    plist("FubiaoWidget.plist", dict(base, CFBundleDisplayName="浮标", CFBundlePackageType="XPC!", FubiaoAppID="$(FUBIAO_APP_ID)",
        NSExtension={"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"}))
    plist("ShareGroup.entitlements", {"com.apple.security.application-groups": ["$(FUBIAO_GROUP)"]})


def project():
    products, folders, targets = [], [], []
    shared = {path: obj("shared/" + path, "PBXFileReference", lastKnownFileType="sourcecode.swift",
                        path=path, sourceTree="<group>")
              for path in dict.fromkeys(path for paths in SHARED_SOURCES.values() for path in paths)}
    policy = obj("docs/privacy-policy", "PBXFileReference", lastKnownFileType="net.daringfireball.markdown",
                 name="privacy-policy.md", path="../docs/privacy-policy.md", sourceTree="<group>")
    for target, (product_type, file_type, ext, paths) in TARGETS.items():
        product = obj(target + "/product", "PBXFileReference", explicitFileType=file_type,
                      includeInIndex=0, path=target + ext, sourceTree="BUILT_PRODUCTS_DIR")
        products.append(product)
        groups = [obj("folder/" + path, "PBXFileSystemSynchronizedRootGroup", path=path,
                      sourceTree="<group>", explicitFileTypes={}, explicitFolders=[]) for path in paths]
        folders.extend(groups)
        sources = [obj(f"shared/{target}/{path}", "PBXBuildFile", fileRef=shared[path])
                   for path in SHARED_SOURCES.get(target, [])]
        resources = []
        if target == APP:
            # 应用内离线可读的隐私政策就是仓库里这一份，不另抄。
            resources.append(obj("resource/privacy", "PBXBuildFile", fileRef=policy))
        phases = [phase(target, "Sources", sources), phase(target, "Frameworks"), phase(target, "Resources", resources)]
        dependencies = []
        if target == APP:
            embeds = [obj("embed/" + child, "PBXBuildFile", fileRef=uid(child + "/product"),
                          settings={"ATTRIBUTES": ["RemoveHeadersOnCopy"]}) for child in (SHARE, WIDGET)]
            phases.append(phase(target, "CopyFiles", embeds, dstPath="", dstSubfolderSpec=13, name="Embed App Extensions"))
            dependencies.extend(dependency(target, child) for child in (SHARE, WIDGET))
        if target in (UNIT, UI):
            dependencies.append(dependency(target, APP))
        targets.append(obj(target, "PBXNativeTarget", buildConfigurationList=config_list(target), buildPhases=phases,
                           buildRules=[], dependencies=dependencies, fileSystemSynchronizedGroups=groups, name=target,
                           productName=target, productReference=product, productType="com.apple.product-type." + product_type))
    product_group = obj("products", "PBXGroup", children=products, name="Products", sourceTree="<group>")
    group = obj("main-group", "PBXGroup", children=folders + list(shared.values()) + [policy, product_group], sourceTree="<group>")
    obj("project", "PBXProject", attributes={"BuildIndependentTargetsInParallel": "YES",
        "LastUpgradeCheck": "1600", "TargetAttributes": {uid(t): {"TestTargetID": uid(APP)} for t in (UNIT, UI)}},
        buildConfigurationList=config_list(), compatibilityVersion="Xcode 16.0", developmentRegion="zh-Hans",
        hasScannedForEncodings=0, knownRegions=["zh-Hans", "en", "Base"], mainGroup=group, preferredProjectObjectVersion=77,
        productRefGroup=product_group, projectDirPath="", projectRoot="", targets=targets)
    # OpenStep format, quoted strings preserve paths and build setting substitutions exactly.
    def encode(value, depth=0):
        indent = "\t" * depth
        if isinstance(value, dict):
            lines = [f"{indent}\t{json.dumps(k)} = {encode(v, depth + 1)};" for k, v in value.items()]
            return "{\n" + "\n".join(lines) + "\n" + indent + "}"
        if isinstance(value, list):
            return "(" + ", ".join(encode(v, depth + 1) for v in value) + ")"
        return json.dumps(value, ensure_ascii=False)
    contents = dict(archiveVersion=1, classes={}, objectVersion=77, objects=OBJECTS, rootObject=uid("project"))
    (PROJECT / "project.pbxproj").write_text("// !$*UTF8*$!\n" + encode(contents) + "\n")


def scheme(name, run_config):
    def reference(node, target):
        ET.SubElement(node, "BuildableReference", BuildableIdentifier="primary", BlueprintIdentifier=uid(target),
                      BuildableName=target + TARGETS[target][2], BlueprintName=target,
                      ReferencedContainer="container:Fubiao.xcodeproj")
    root = ET.Element("Scheme", LastUpgradeVersion="1600", version="1.7")
    build = ET.SubElement(root, "BuildAction", parallelizeBuildables="YES", buildImplicitDependencies="YES")
    entries = ET.SubElement(build, "BuildActionEntries")
    reference(ET.SubElement(entries, "BuildActionEntry", buildForTesting="YES", buildForRunning="YES",
                            buildForProfiling="YES", buildForArchiving="YES", buildForAnalyzing="YES"), APP)
    debugger = {"selectedDebuggerIdentifier": "Xcode.DebuggerFoundation.Debugger.LLDB",
                "selectedLauncherIdentifier": "Xcode.DebuggerFoundation.Launcher.LLDB"}
    test = ET.SubElement(root, "TestAction", buildConfiguration="Acceptance", **debugger,
                         shouldUseLaunchSchemeArgsEnv="YES")
    testables = ET.SubElement(test, "Testables")
    for target in (UNIT, UI):
        reference(ET.SubElement(testables, "TestableReference", skipped="NO"), target)
    launch = ET.SubElement(root, "LaunchAction", buildConfiguration=run_config, **debugger, launchStyle="0",
                           useCustomWorkingDirectory="NO", ignoresPersistentStateOnLaunch="NO",
                           debugDocumentVersioning="YES", allowLocationSimulation="NO")
    reference(ET.SubElement(launch, "BuildableProductRunnable", runnableDebuggingMode="0"), APP)
    profile = ET.SubElement(root, "ProfileAction", buildConfiguration=run_config, shouldUseLaunchSchemeArgsEnv="YES")
    reference(ET.SubElement(profile, "BuildableProductRunnable", runnableDebuggingMode="0"), APP)
    ET.SubElement(root, "AnalyzeAction", buildConfiguration=run_config)
    ET.SubElement(root, "ArchiveAction", buildConfiguration="Release", revealArchiveInOrganizer="YES")
    ET.indent(root, space="  ")
    path = PROJECT / "xcshareddata" / "xcschemes" / (name + ".xcscheme")
    path.write_bytes(ET.tostring(root, encoding="utf-8", xml_declaration=True) + b"\n")


if __name__ == "__main__":
    (PROJECT / "xcshareddata" / "xcschemes").mkdir(parents=True, exist_ok=True)
    (ROOT / "Configuration").mkdir(exist_ok=True)
    info_plists()
    project()
    scheme("Fubiao", "Debug")
    scheme("Fubiao-Acceptance", "Acceptance")
