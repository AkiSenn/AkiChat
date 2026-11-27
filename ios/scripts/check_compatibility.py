"""Fast regression checks, complementary to the compiler's deployment-target checks."""
from pathlib import Path
import plistlib
import re
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
FORBIDDEN = [r"\bNavigationStack\b", r"\bNavigationSplitView\b", r"\bPhotosPicker\b", r"\bSwiftData\b", r"\.bytes\(for:", r"AttributedString\(markdown:", r"\.safeAreaInset\(", r"\.task\s*\{", r"\.searchable\(", r"\.textSelection\(", r"\.presentationDetents\("]

def main():
    project = (ROOT / "AkiChat.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
    targets = re.findall(r'IPHONEOS_DEPLOYMENT_TARGET = "([^"]+)"', project)
    assert len(targets) == 8 and set(targets) == {"14.0"}, targets
    assert 'PRODUCT_BUNDLE_IDENTIFIER = "com.akisenn.akichat"' in project
    scheme = ET.parse(ROOT / "AkiChat.xcodeproj/xcshareddata/xcschemes/AkiChat.xcscheme")
    assert scheme.find(".//TestableReference/BuildableReference") is not None
    with (ROOT / "AkiChat/Info.plist").open("rb") as f:
        info = plistlib.load(f)
    assert info["LSRequiresIPhoneOS"] and info["CFBundleExecutable"] == "$(EXECUTABLE_NAME)"
    assert info.get("NSAppTransportSecurity") == {"NSAllowsLocalNetworking": True}
    assert info.get("NSLocalNetworkUsageDescription")
    for path in (ROOT / "AkiChat").rglob("*.swift"):
        text = path.read_text(encoding="utf-8")
        for pattern in FORBIDDEN:
            assert not re.search(pattern, text), f"Newer API needs manual review: {path}: {pattern}"
        assert not re.search(r"UserDefaults.*(?:key|Key)", text), path
        assert not re.search(r"(?:print|NSLog|debugPrint)\s*\(", text), f"Unexpected runtime logging: {path}"
        assert "serverTrust" not in text, f"TLS override: {path}"
        for match in re.finditer(r"\bPicker\s*\(", text):
            window = text[max(0, match.start() - 120):min(len(text), match.end() + 900)]
            assert ("pickerStyle(" in window or "LabeledMenuRow(" in window), f"Unstyled Picker defaults to wheel on iOS 14: {path}"
    composer = (ROOT / "AkiChat/UI/ChatComposer.swift").read_text(encoding="utf-8")
    for callback in ["action: onThinking", "action: onSearch"]:
        assert callback in composer, callback
    for old in ["store.setThinking(", "store.updateConversationOption(", "guard store.settings.options.externalConsent", "onAdvanced() }\n                        else"]:
        assert old not in composer, f"Old composer behavior returned: {old}"
    for filename in ["AdvancedConversationView.swift", "SettingsView.swift"]:
        text = (ROOT / "AkiChat/UI" / filename).read_text(encoding="utf-8")
        assert "ReasoningControls()" not in text, filename
    console = (ROOT / "AkiChat/UI/AdvancedConversationView.swift").read_text(encoding="utf-8")
    for duplicate in ["searchMode", "searchProviderID", "searchConsent", "模型思考设置", "ReasoningControls"]:
        assert duplicate not in console, duplicate
    assert not list(ROOT.rglob("Package.resolved")), "Review deployment targets and licenses before adding packages"
    print("iOS 14 source/project checks passed (compiler availability checking still required)")

if __name__ == "__main__":
    main()
