#!/usr/bin/env python3
import argparse
import datetime
import json
import os


def main():
    parser = argparse.ArgumentParser(description="Update Feather / AltStore source JSON")
    parser.add_argument("--output", required=True)
    parser.add_argument("--repo", required=True, help="owner/repo")
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--ipa-name", required=True)
    parser.add_argument("--ipa-size", required=True, type=int)
    parser.add_argument("--notes", default="奶龙方舟 iOS 远程控制端，对齐 Android 版核心协议与功能。")
    args = parser.parse_args()

    now_iso = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    owner = args.repo.split("/")[0]
    icon_url = f"https://raw.githubusercontent.com/{args.repo}/main/assets/icon.png"
    download_url = f"https://github.com/{args.repo}/releases/download/{args.tag}/{args.ipa_name}"

    existing_versions = []
    if os.path.exists(args.output):
        try:
            with open(args.output, "r", encoding="utf-8") as f:
                old = json.load(f)
                old_apps = old.get("apps", [])
                if old_apps and isinstance(old_apps[0].get("versions"), list):
                    existing_versions = [
                        v for v in old_apps[0]["versions"]
                        if v.get("version") != args.version
                    ]
        except Exception:
            existing_versions = []

    new_version_entry = {
        "version": args.version,
        "buildVersion": str(args.build),
        "date": now_iso,
        "localizedDescription": args.notes,
        "downloadURL": download_url,
        "size": args.ipa_size,
        "minOSVersion": "15.0"
    }

    all_versions = [new_version_entry] + existing_versions[:19]

    source = {
        "name": "奶龙方舟 iOS 软件源",
        "identifier": "com.nailong.ark.remote.source",
        "subtitle": "奶龙方舟远程控制 iOS 客户端",
        "description": "方舟 Remote iOS 版 Feather / AltStore / SideStore 软件源，支持扫码配对、自签名证书指纹固定、局域网直连与外网加密隧道。",
        "iconURL": icon_url,
        "website": f"https://github.com/{args.repo}",
        "tintColor": "#5B8CFF",
        "featuredApps": [
            "com.nailong.ark.remote"
        ],
        "apps": [
            {
                "name": "方舟 Remote",
                "bundleIdentifier": "com.nailong.ark.remote",
                "developerName": owner,
                "subtitle": "扫码直连你的电脑完整 AI 工作台",
                "localizedDescription": (
                    "奶龙方舟移动端远程控制 iOS 客户端（对齐 Android v1.4.8）。\n\n"
                    "主要特性：\n"
                    "• 原生相机与相册二维码扫描配对\n"
                    "• 支持局域网/私网自签名 TLS 证书 SHA-256 指纹固定\n"
                    "• 支持外网加密隧道与多台电脑主机安全存储管理\n"
                    "• 完整同步电脑端移动 AI 工作台、深浅色状态栏、键盘安全区适配与后台本地通知提醒"
                ),
                "iconURL": icon_url,
                "tintColor": "#5B8CFF",
                "category": "utilities",
                "version": args.version,
                "versionDate": now_iso,
                "versionDescription": args.notes,
                "downloadURL": download_url,
                "size": args.ipa_size,
                "versions": all_versions,
                "appPermissions": {
                    "entitlements": [],
                    "privacy": {
                        "NSCameraUsageDescription": "用于扫描电脑端奶龙方舟的配对二维码",
                        "NSPhotoLibraryUsageDescription": "用于从相册选择配对二维码或发送图片给电脑端工作台",
                        "NSLocalNetworkUsageDescription": "用于连接同一局域网内的电脑端奶龙方舟工作台"
                    }
                }
            }
        ],
        "news": []
    }

    with open(args.output, "w", encoding="utf-8", newline="\n") as f:
        json.dump(source, f, ensure_ascii=False, indent=2)
        f.write("\n")

    print(f"Updated {args.output}: version={args.version}, size={args.ipa_size}, url={download_url}")


if __name__ == "__main__":
    main()
