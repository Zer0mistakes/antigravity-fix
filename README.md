# Antigravity Clean Reinstall & Proxy Fix (Windows)

Скрипт для чистой переустановки официального Google Antigravity и автоматической настройки сети/прокси (`127.0.0.1:10809` HTTP / `127.0.0.1:10808` SOCKS5 / прямой доступ / TUN), чтобы убрать ошибку `Post "https://oauth2.googleapis.com/token": Bad Gateway` при входе в аккаунт.

## Быстрый запуск (PowerShell)

```powershell
irm https://raw.githubusercontent.com/Zer0mistakes/antigravity-fix/main/fix-antigravity.ps1 | iex
```

## Что делает скрипт

1. Останавливает процессы `Antigravity` и `language_server`.
2. Проверяет локальные порты `127.0.0.1:10809` (HTTP) и `127.0.0.1:10808` (SOCKS5).
3. Проверяет системный прокси Windows в реестре и отключает его, если он указывает на неработающий порт.
4. Проверяет реальный доступ к `https://oauth2.googleapis.com/token` (ожидаемый код `400`).
5. Выбирает рабочий сетевой режим (`http://127.0.0.1:10809`, прямой/TUN без прокси или `socks5://127.0.0.1:10808`).
6. Полностью удаляет старую установку и кэш Antigravity (`%LOCALAPPDATA%\Programs\Antigravity`, `%APPDATA%\Antigravity`, `%LOCALAPPDATA%\Antigravity`, `%USERPROFILE%\.gemini\antigravity`).
7. Записывает `%APPDATA%\Antigravity\User\settings.json`, обновляет пользовательские переменные среды и рассылает `WM_SETTINGCHANGE`.
8. Устанавливает официальный `Google.Antigravity` через `winget` (с запасным открытием `https://antigravity.google/download`), повторно применяет `settings.json` и запускает Antigravity.
