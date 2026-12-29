# 方舟 Remote (iOS)

奶龙方舟（Nailong Ark）远程控制 **iOS 版 v2.4.4**（构建号 `20404`），支持 iOS 15 及以上版本。

## v2.4.4 更新

- 对齐官方 `v2.4.4` 主机选择页，保留扫码和配对链接连接。Android 的局域网自动发现不包含在 iOS 版中。
- 将移动端防缩放与视口锁死补丁迁入 iOS 原生壳，避免工作台因双指手势或输入聚焦而放大、偏移。
- 配合支持原生选区菜单的小说工坊，选中阅读正文时可直接点选「修改」「删除」，保留系统的拷贝等操作。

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
