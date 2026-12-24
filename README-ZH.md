# Tabou

[English](README.md) | **简体中文** | [Русский](README-RU.md)

Tabou 是一款 Android 上的 AI 聊天应用，后续将支持更多平台。它有两大特点：精心打磨的界面，以及对端到端加密（E2EE）和可信执行环境（TEE）服务商的支持。

没有任何遥测。聊天记录和 API 密钥都保存在设备上的加密数据库中。

<p>
  <img src="docs/images/zh/pile.jpg" width="32%" alt="AI 找到四张尼亚加拉瀑布的照片，并以一叠图片的形式发送">
  <img src="docs/images/zh/gallery.jpg" width="32%" alt="同一叠图片以图库形式打开">
  <img src="docs/images/zh/chat.png" width="32%" alt="一段关于租房合同的端到端加密聊天">
</p>

[下载最新 APK](https://github.com/Grisharik/tabou/releases/latest)（64 位 ARM）。界面支持英文、中文和俄文。

## 服务商

| 服务商 | 登录方式 | 保护方式 |
|---|---|---|
| OpenAI | API 密钥 | HTTPS |
| Anthropic (Claude) | API 密钥 | HTTPS |
| Grok | SuperGrok 或 X Premium 订阅 | HTTPS |
| OpenRouter | API 密钥 | HTTPS |
| Ollama、LM Studio | 无需登录 | 在你自己的电脑上运行 |
| Venice | API 密钥 | E2EE + TEE。回复已加密，但无法验证其真实性 |
| NEAR AI Cloud | API 密钥 | E2EE + TEE |
| Tinfoil | API 密钥 | E2EE + TEE |
| Enclave42 | API 密钥 | E2EE + TEE |
| Prem | API 密钥 | E2EE + TEE。加密密钥未经远程证明 |
| 任意 dstack 服务器 | API 密钥 | TEE |
| 任意兼容 OpenAI 或 Claude 的 API | API 密钥（如需要） | HTTPS |

仅使用 HTTPS 时，服务商可以读取你的消息。在 E2EE 和 TEE 模式下，Tabou 会先验证服务器的硬件证明，验证失败则不会发送任何内容。

## AI 工具

Tabou 自带一个隔离的 Ubuntu 容器，直接在手机上运行，无需 root。AI 可以执行命令、处理文件并把结果发给你，但无法接触你的聊天记录和密钥。它还能浏览网页，并自行配置 MCP 服务器。哪些操作直接允许、哪些需要你确认、哪些禁止，都由你决定。

## 从源码构建

需要 Flutter 3.50.4、带有 NDK 28.2.13676358 的 Android SDK，以及 `make`。

```sh
git clone https://github.com/Grisharik/tabou.git
cd tabou
flutter pub get
flutter build apk --release --target-platform android-arm64
```

要得到可以安装的 APK，请先添加自己的签名密钥：创建 `android/key.properties`，填写 `storeFile`、`storePassword`、`keyAlias` 和 `keyPassword`。否则生成的 APK 没有签名，也不包含 Ubuntu 容器。

## 许可证

Tabou 是自由软件，采用 [GNU General Public License v3.0](LICENSE) 许可证。

其中包含他人创作的开源软件、字体和照片，详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。Tabou 是独立项目，与所支持的服务商没有关联。
