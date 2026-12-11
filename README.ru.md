# TrustTunnel NAVQS

[English](README.md) · Русский

TrustTunnel NAVQS — неофициальный форк [TrustTunnel Flutter Client](https://github.com/TrustTunnel/TrustTunnelFlutterClient) для Android. Он подключается к собственным серверам TrustTunnel.

**[Скачать APK v0.0.0-navqs.31 для Android](https://github.com/cyberspinex/TrustTunnelFlutterClient/releases/tag/v0.0.0-navqs.31)**

## Чем NAVQS отличается от оригинала

1. **Ночная тема.** Можно выбрать светлую или тёмную тему либо следовать системной настройке Android.
2. **App VPN — маршрутизация по приложениям.** Через VPN идут только выбранные приложения либо выбранные приложения обходят VPN. Правила App VPN сохраняются локально.
3. **Плитка быстрых настроек.** Подключиться к серверу TrustTunnel по умолчанию и отключиться можно из панели быстрых настроек Android, даже когда приложение закрыто.

## Скачивание и установка

Скачай файл `.apk` из раздела **Assets** на странице выпуска. Первый публичный предварительный выпуск предназначен для Android-устройств с процессором ARM64 (`arm64-v8a`). Другие версии будут доступны в [списке выпусков](https://github.com/cyberspinex/TrustTunnelFlutterClient/releases).

Чтобы пользоваться плиткой, сначала настрой сервер по умолчанию в NAVQS и выдай разрешение Android на VPN, когда система его запросит. Затем открой редактирование панели быстрых настроек и добавь плитку TrustTunnel NAVQS.

## Сборка Android-адаптера

В рабочей копии форка выполни `make init`. Для доступа к GitHub Packages укажи имя пользователя в `GITHUB_ACTOR` и токен с правом `read:packages` в `GPR_KEY`. Затем выполни `make prepare-android-app-vpn` из корня проекта.

Команда собирает адаптер из коммита, указанного в `android/app-vpn-sdk.rev`, и включает ARM64-движок версии `1.3.0-rc.3`. При сборке APK Gradle берёт AAR из `android/.navqs-sdk`.

## Документация оригинального проекта

Инструкции по сборке и настройке VPN приведены в [английском README](README.md#upstream-documentation).
