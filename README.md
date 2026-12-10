# Antigravity Clean Reinstall & Proxy Fix (Windows)

Скрипты для диагностики сети, чистой переустановки официального Google Antigravity и автоматической настройки прокси (`127.0.0.1:10809` HTTP / `127.0.0.1:10808` SOCKS5 / прямой доступ / TUN), чтобы устранить ошибку `Post "https://oauth2.googleapis.com/token": Bad Gateway` и `Sign-in failed while exchanging authorization code`.

**`winget` не требуется** — основной скрипт сам скачивает официальный установщик Windows напрямую с серверов Google.

## Вариант 1: Автоподбор для Antigravity CLI (`agy`)

Скрипт `fix-agy-cli.ps1` очищает битые прокси/PAC/WinHTTP и по очереди автоматически пробует режимы (`127.0.0.1:10809` HTTP → `127.0.0.1:10808` SOCKS5 → прямой/TUN), запуская вход в `agy` до тех пор, пока `agy models` не вернёт успешный ответ:

```powershell
irm https://raw.githubusercontent.com/Zer0mistakes/antigravity-fix/main/fix-agy-cli.ps1 | iex
```

## Вариант 2: Полная переустановка и настройка Antigravity Desktop

```powershell
irm https://raw.githubusercontent.com/Zer0mistakes/antigravity-fix/main/fix-antigravity.ps1 | iex
```

*(Если в диагностике обнаружатся системные переменные `[Machine]` или прокси `WinHTTP`, запустите PowerShell от имени администратора и выполните команду снова.)*

## Что делают скрипты

1. Останавливают процессы `Antigravity` / `language_server` (в desktop-скрипте).
2. Проводят полную сетевую диагностику:
   - проверяют локальные порты `127.0.0.1:10809` (HTTP) и `127.0.0.1:10808` (SOCKS5);
   - проверяют переменные окружения `User` и `Machine` (`HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, `NO_PROXY`);
   - проверяют системный прокси Windows (`ProxyEnable`, `ProxyServer`) и `AutoConfigURL` (PAC) — отключают мёртвые настройки;
   - проверяют `WinHTTP` (`netsh winhttp show proxy`), файл `hosts` (записи для `google`/`antigravity`) и DNS-разрешение `oauth2.googleapis.com` (включая `FakeIP` `198.18.*` и `IPv6`).
3. Тестируют реальный доступ к `https://oauth2.googleapis.com/token` (норма = `400`).
4. Настраивают `%APPDATA%\Antigravity\User\settings.json`, переменные среды и рассылают `WM_SETTINGCHANGE`.
5. `fix-agy-cli.ps1` перебирает режимы до рабочего ответа `agy models`; `fix-antigravity.ps1` переустанавливает официальный `Google.Antigravity` напрямую с `storage.googleapis.com`.
