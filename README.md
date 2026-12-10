# Antigravity Clean Reinstall & Proxy Fix (Windows)

Скрипт для диагностики сети, чистой переустановки официального Google Antigravity и автоматической настройки прокси (`127.0.0.1:10809` HTTP / `127.0.0.1:10808` SOCKS5 / прямой доступ / TUN), чтобы устранить ошибку `Post "https://oauth2.googleapis.com/token": Bad Gateway` и `Sign-in failed while exchanging authorization code`.

**`winget` не требуется** — скрипт сам скачивает официальный установщик Windows напрямую с серверов Google.

## Быстрый запуск (PowerShell)

```powershell
irm https://raw.githubusercontent.com/Zer0mistakes/antigravity-fix/main/fix-antigravity.ps1 | iex
```

*(Если в диагностике обнаружатся системные переменные `[Machine]` или прокси `WinHTTP`, запустите PowerShell от имени администратора и выполните ту же команду.)*

## Что делает скрипт

1. Останавливает все процессы `Antigravity` и `language_server`.
2. Проводит полную сетевую диагностику:
   - проверяет локальные порты `127.0.0.1:10809` (HTTP) и `127.0.0.1:10808` (SOCKS5);
   - проверяет переменные окружения `User` и `Machine` (`HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, `NO_PROXY`);
   - проверяет системный прокси Windows (`ProxyEnable`, `ProxyServer`) и `AutoConfigURL` (PAC) — отключает мёртвые настройки;
   - проверяет `WinHTTP` (`netsh winhttp show proxy`), файл `hosts` (записи для `google`/`antigravity`) и DNS-разрешение `oauth2.googleapis.com` (включая `FakeIP` `198.18.*` и `IPv6`).
3. Тестирует реальный доступ к `https://oauth2.googleapis.com/token` (норма = `400`) через `Invoke-WebRequest` и `curl.exe` (`127.0.0.1:10809` и напрямую/TUN).
4. Выбирает рабочий сетевой режим (`http://127.0.0.1:10809`, прямой/TUN со сбросом лишних прокси или `socks5://127.0.0.1:10808`).
5. Полностью удаляет старую установку и кэш Antigravity (`%LOCALAPPDATA%\Programs\Antigravity`, `%APPDATA%\Antigravity`, `%LOCALAPPDATA%\Antigravity`, `%USERPROFILE%\.gemini\antigravity`).
6. Записывает `%APPDATA%\Antigravity\User\settings.json`, обновляет переменные среды и рассылает `WM_SETTINGCHANGE`.
7. Напрямую скачивает официальный установщик `Antigravity-x64.exe` / `Antigravity-arm64.exe` с `storage.googleapis.com` (версию берёт из `microsoft/winget-pkgs`, с запасной ссылкой на `2.39.0` и резервом через `winget`), устанавливает в тихом режиме (`/S`), повторно применяет `settings.json` и запускает Antigravity.
