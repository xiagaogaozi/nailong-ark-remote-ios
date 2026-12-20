# 方舟 Remote (iOS)

奶龙方舟（Nailong Ark）移动端远程控制 **iOS 版**，功能与通信协议完整对齐 Android 版 `v1.4.8`。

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
