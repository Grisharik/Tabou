# Tabou

[English](README.md) | [简体中文](README-ZH.md) | **Русский**

Tabou — приложение для Android, в котором можно общаться с ИИ. Скоро появятся и другие платформы. Его главные отличия: продуманный интерфейс и поддержка провайдеров со сквозным шифрованием (E2EE) и защищённой средой (TEE).

Телеметрии нет. Чаты и ключи API хранятся на устройстве в зашифрованной базе.

<p>
  <img src="docs/images/ru/pile.jpg" width="32%" alt="ИИ находит четыре фото Ниагарского водопада и присылает их стопкой">
  <img src="docs/images/ru/gallery.jpg" width="32%" alt="Та же стопка, открытая галереей">
  <img src="docs/images/ru/chat.png" width="32%" alt="Чат со сквозным шифрованием о договоре аренды">
</p>

[Скачать последний APK](https://github.com/Grisharik/tabou/releases/latest) (64-битный ARM). Интерфейс на английском, китайском и русском.

## Провайдеры

| Провайдер | Вход | Защита |
|---|---|---|
| OpenAI | Ключ API | HTTPS |
| Anthropic (Claude) | Ключ API | HTTPS |
| Grok | Подписка SuperGrok или X Premium | HTTPS |
| OpenRouter | Ключ API | HTTPS |
| Ollama, LM Studio | Не нужен | Работает на вашем компьютере |
| Venice | Ключ API | E2EE + TEE. Ответы зашифрованы, но их подлинность не подтверждается |
| NEAR AI Cloud | Ключ API | E2EE + TEE |
| Tinfoil | Ключ API | E2EE + TEE |
| Enclave42 | Ключ API | E2EE + TEE |
| Prem | Ключ API | E2EE + TEE. Ключ шифрования не подтверждён аттестацией |
| Любой сервер dstack | Ключ API | TEE |
| Любой API, совместимый с OpenAI или Claude | Ключ API, если нужен | HTTPS |

При обычном HTTPS провайдер может читать ваши сообщения. В режимах E2EE и TEE Tabou сначала проверяет аттестацию оборудования сервера и ничего не отправляет, если проверка не прошла.

## Инструменты для ИИ

Вместе с Tabou ставится изолированный контейнер с Ubuntu, который работает прямо на телефоне, без root. ИИ может выполнять команды, работать с файлами и присылать вам результат, но не достаёт до ваших чатов и ключей. Ещё он умеет открывать сайты и сам подключать себе MCP-серверы. Вы решаете, какие действия разрешены, какие требуют подтверждения, а какие запрещены.

## Сборка из исходников

Нужны Flutter 3.50.4, Android SDK с NDK 28.2.13676358 и `make`.

```sh
git clone https://github.com/Grisharik/tabou.git
cd tabou
flutter pub get
flutter build apk --release --target-platform android-arm64
```

Чтобы APK можно было установить, сначала добавьте свой ключ подписи: создайте `android/key.properties` с полями `storeFile`, `storePassword`, `keyAlias` и `keyPassword`. Без него APK получится неподписанным и без контейнера с Ubuntu.

## Лицензия

Tabou — свободная программа под лицензией [GNU General Public License v3.0](LICENSE).

В неё входят открытые программы, шрифт и фотографии других авторов, см. [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Tabou — независимый проект, он не связан с провайдерами, которых поддерживает.
