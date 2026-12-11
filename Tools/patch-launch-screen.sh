#!/usr/bin/env bash
# Replace Spotify's hardcoded dark LaunchScreen.storyboardc with a dynamic
# systemBackgroundColor variant (white in Light Mode, black in Dark Mode) while
# preserving Spotify's original centered "Default" logo asset, and switch
# UIStatusBarStyle to UIStatusBarStyleDefault so the launch status bar matches
# the OS appearance from frame 0.
#
# Usage:
#   patch-launch-screen.sh <Spotify.app>  # patch app bundle in place
#   patch-launch-screen.sh <path.ipa>     # patch IPA in place

set -euo pipefail

PB=/usr/libexec/PlistBuddy
CLEANUP_DIRS=()

cleanup() {
    local d
    if [ "${#CLEANUP_DIRS[@]}" -gt 0 ]; then
        for d in "${CLEANUP_DIRS[@]}"; do
            if [ -n "$d" ] && [ -e "$d" ]; then
                rm -rf "$d"
            fi
        done
    fi
}
trap cleanup EXIT

compile_launch_storyboard() {
    local out_dir="$1"
    local work_dir="$2"
    local sb_path="$work_dir/LaunchScreen.storyboard"

    cat > "$sb_path" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<document type="com.apple.InterfaceBuilder3.CocoaTouch.Storyboard.XIB" version="3.0" toolsVersion="21507" targetRuntime="iOS.CocoaTouch" propertyAccessControl="none" useAutolayout="YES" launchScreen="YES" useTraitCollections="YES" useSafeAreas="YES" colorMatched="YES" initialViewController="01J-lp-oVM">
    <device id="retina6_12" orientation="portrait" appearance="light"/>
    <dependencies>
        <deployment identifier="iOS"/>
        <plugIn identifier="com.apple.InterfaceBuilder.IBCocoaTouchPlugin" version="21505"/>
        <capability name="Safe area layout guides" minToolsVersion="9.0"/>
        <capability name="System colors in document resources" minToolsVersion="11.0"/>
        <capability name="documents saved in the Xcode 8 format" minToolsVersion="8.0"/>
    </dependencies>
    <scenes>
        <scene sceneID="EHf-IW-A2E">
            <objects>
                <viewController id="01J-lp-oVM" sceneMemberID="viewController">
                    <view key="view" contentMode="scaleToFill" id="MkI-aN-x20">
                        <rect key="frame" x="0.0" y="0.0" width="393" height="852"/>
                        <autoresizingMask key="autoresizingMask" widthSizable="YES" heightSizable="YES"/>
                        <subviews>
                            <imageView opaque="NO" userInteractionEnabled="NO" contentMode="center" horizontalHuggingPriority="251" verticalHuggingPriority="251" image="Default" translatesAutoresizingMaskIntoConstraints="NO" id="Spt-Lg-Img">
                                <rect key="frame" x="36.666666666666657" y="196" width="320" height="460"/>
                                <color key="backgroundColor" white="0.0" alpha="0.0" colorSpace="custom" customColorSpace="genericGamma22GrayColorSpace"/>
                                <constraints>
                                    <constraint firstAttribute="width" constant="320" id="W-320"/>
                                    <constraint firstAttribute="height" constant="460" id="H-460"/>
                                </constraints>
                            </imageView>
                        </subviews>
                        <viewLayoutGuide key="safeArea" id="6Tk-OE-BBY"/>
                        <color key="backgroundColor" systemColor="systemBackgroundColor"/>
                        <constraints>
                            <constraint firstItem="Spt-Lg-Img" firstAttribute="centerX" secondItem="MkI-aN-x20" secondAttribute="centerX" id="CX-Ctr"/>
                            <constraint firstItem="Spt-Lg-Img" firstAttribute="centerY" secondItem="MkI-aN-x20" secondAttribute="centerY" id="CY-Ctr"/>
                        </constraints>
                    </view>
                </viewController>
                <placeholder placeholderIdentifier="IBFirstResponder" id="iYj-Kq-Ea1" userLabel="First Responder" sceneMemberID="firstResponder"/>
            </objects>
            <point key="canvasLocation" x="53" y="375"/>
        </scene>
    </scenes>
    <resources>
        <image name="Default" width="136" height="136"/>
        <systemColor name="systemBackgroundColor">
            <color white="1" alpha="1" colorSpace="custom" customColorSpace="genericGamma22GrayColorSpace"/>
        </systemColor>
    </resources>
</document>
XML

    rm -rf "$out_dir"
    xcrun ibtool --errors --warnings --notices \
        --module Spotify \
        --auto-activate-custom-fonts \
        --target-device iphone \
        --target-device ipad \
        --minimum-deployment-target 15.0 \
        --output-format human-readable-text \
        --compile "$out_dir" "$sb_path"

    [ -f "$out_dir/Info.plist" ] || { echo "[patch-launch-screen] missing compiled Info.plist" >&2; return 1; }
    [ -f "$out_dir/01J-lp-oVM-view-MkI-aN-x20.nib" ] || { echo "[patch-launch-screen] missing compiled view nib" >&2; return 1; }
    [ -f "$out_dir/UIViewController-01J-lp-oVM.nib" ] || { echo "[patch-launch-screen] missing compiled controller nib" >&2; return 1; }
}

patch_app() {
    local app="$1"
    local plist="$app/Info.plist"
    [ -f "$plist" ] || { echo "[patch-launch-screen] no Info.plist in $app" >&2; return 1; }

    local work_dir
    work_dir="$(mktemp -d -t patch-launch-screen.XXXXXX)"
    CLEANUP_DIRS+=("$work_dir")

    local sb_name
    sb_name="$("$PB" -c "Print :UILaunchStoryboardName" "$plist" 2>/dev/null || echo "LaunchScreen")"
    sb_name="${sb_name%.storyboard}"
    sb_name="${sb_name%.storyboardc}"
    local target_sbc="$app/${sb_name}.storyboardc"

    local compiled="$work_dir/${sb_name}.storyboardc"
    compile_launch_storyboard "$compiled" "$work_dir"

    rm -rf "$target_sbc"
    cp -R "$compiled" "$target_sbc"

    if "$PB" -c "Print :UIStatusBarStyle" "$plist" >/dev/null 2>&1; then
        "$PB" -c "Set :UIStatusBarStyle UIStatusBarStyleDefault" "$plist"
    else
        "$PB" -c "Add :UIStatusBarStyle string UIStatusBarStyleDefault" "$plist"
    fi

    # Remove forced dark UIUserInterfaceStyle if a future Spotify build introduces it
    if "$PB" -c "Print :UIUserInterfaceStyle" "$plist" >/dev/null 2>&1; then
        "$PB" -c "Delete :UIUserInterfaceStyle" "$plist"
    fi

    plutil -lint "$plist" >/dev/null
    echo "[patch-launch-screen] patched $(basename "$app") (${sb_name}.storyboardc + UIStatusBarStyleDefault)"
}

patch_ipa() {
    local ipa abs tmp app
    ipa="$1"
    abs="$(cd "$(dirname "$ipa")" && pwd)/$(basename "$ipa")"
    tmp="$(mktemp -d -t patch-launch-screen-ipa.XXXXXX)"
    CLEANUP_DIRS+=("$tmp")

    ( cd "$tmp" && unzip -q "$abs" )
    app="$(find "$tmp/Payload" -maxdepth 2 -name '*.app' -type d | head -1)"
    [ -n "$app" ] || { echo "[patch-launch-screen] no .app in $ipa" >&2; return 1; }

    patch_app "$app"

    rm -f "$abs"
    ( cd "$tmp" && zip -qry "$abs" Payload )
}

target="${1:-}"
if [ -z "$target" ]; then
    echo "Usage: $0 <Spotify.app|path.ipa>" >&2
    exit 1
fi

if [ -d "$target" ]; then
    patch_app "$target"
elif [ -f "$target" ] && [[ "$target" == *.ipa || "$target" == *.zip ]]; then
    patch_ipa "$target"
else
    echo "[patch-launch-screen] bad target: $target" >&2
    exit 1
fi
