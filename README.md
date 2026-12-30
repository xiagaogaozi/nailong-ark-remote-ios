# 方舟 Remote (iOS)

奶龙方舟（Nailong Ark）远程控制 **iOS 版 v2.4.8**（构建号 `20408`），支持 iOS 15 及以上版本。

## v2.4.8 更新

- 对齐官方 `v2.4.8`，内嵌移动前端保持不变。保留扫码和配对链接连接，iOS 版不包含 Android 的局域网自动发现功能。
- 在 iPhone 远程工作台中，聊天输入框聚焦时隐藏原生键盘附件栏，点击消息区空白处可收起键盘。
- iPhone 远程工作台仅将根视图的垂直负滚动偏移归零，移除与键盘动画冲突的聚焦和失焦定时回顶，缓解键盘弹出时页面下移、顶部露黑的问题。
- 保留原生防缩放与视口锁死机制，以及小说工坊原生选区菜单中的「修改」「删除」和系统拷贝等操作。

## Feather 软件源链接

在 Feather / AltStore / SideStore 中添加以下软件源 URL 即可直接安装与更新：

```text
https://raw.githubusercontent.com/xiagaogaozi/nailong-ark-remote-ios/main/feather-source.json
```

## 核心特性

- **100% 原生 Swift 零第三方依赖**：内置安全回环上下文（原生支持 `crypto.subtle`）并嵌入官方移动前端。
- **自签名 TLS 证书指纹固定（Certificate Pinning）**：完整支持局域网 / 私网自签名证书的 SHA-256 叶证书校验，同时兼容外网加密隧道标准 TLS 校验。
- **原生二维码扫描**：支持后置摄像头实时扫码、手电筒、双指捏合 / 快速变焦以及相册图片识别二维码。
- **完整工作台桥接**：完整支持 `ArkRemote` 与 `window.nailongMobileHost` 接口、深浅色状态栏切换、刘海屏/灵动岛安全区与键盘高度同步、主机密钥 Keychain 持久化以及后台本地通知提醒。
