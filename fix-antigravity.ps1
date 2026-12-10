#Requires -Version 5.1
$ErrorActionPreference = "Continue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

try {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 -bor [System.Net.SecurityProtocolType]::Tls13
} catch {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
}

$ProxyHost = "127.0.0.1"
$HttpProxyPort = 10809
$SocksProxyPort = 10808
$HttpProxyUrl = "http://${ProxyHost}:${HttpProxyPort}"
$SocksAllProxyUrl = "socks5h://${ProxyHost}:${SocksProxyPort}"
$SocksIdeProxyUrl = "socks5://${ProxyHost}:${SocksProxyPort}"

$InstallDir = Join-Path $env:LOCALAPPDATA "Programs\Antigravity"
$AntigravityExe = Join-Path $InstallDir "Antigravity.exe"
$SettingsDir = Join-Path $env:APPDATA "Antigravity\User"
$SettingsPath = Join-Path $SettingsDir "settings.json"

function Test-TcpPort {
    param(
        [string]$HostName,
        [int]$Port,
        [int]$TimeoutMs = 1000
    )
    $client = $null
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $iar = $client.BeginConnect($HostName, $Port, $null, $null)
        $ok = $iar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)
        if ($ok -and $client.Connected) {
            $client.EndConnect($iar)
            return $true
        }
        return $false
    } catch {
        return $false
    } finally {
        if ($client) {
            $client.Close()
        }
    }
}

function Test-GoogleOAuth {
    param(
        [string]$ProxyUrl = $null,
        [switch]$BypassProxy
    )
    $origDefaultProxy = [System.Net.WebRequest]::DefaultWebProxy
    $origHttp = $env:HTTP_PROXY
    $origHttps = $env:HTTPS_PROXY
    $origAll = $env:ALL_PROXY

    try {
        if ($BypassProxy) {
            $env:HTTP_PROXY = $null
            $env:HTTPS_PROXY = $null
            $env:ALL_PROXY = $null
            [System.Net.WebRequest]::DefaultWebProxy = [System.Net.GlobalProxySelection]::GetEmptyWebProxy()
        }

        $params = @{
            Uri             = "https://oauth2.googleapis.com/token"
            Method          = "Post"
            UseBasicParsing = $true
            TimeoutSec      = 10
        }
        if ($ProxyUrl) {
            $params["Proxy"] = $ProxyUrl
        }

        $resp = Invoke-WebRequest @params
        return [int]$resp.StatusCode
    } catch {
        if ($_.Exception.Response) {
            return [int]$_.Exception.Response.StatusCode
        }
        return -1
    } finally {
        [System.Net.WebRequest]::DefaultWebProxy = $origDefaultProxy
        $env:HTTP_PROXY = $origHttp
        $env:HTTPS_PROXY = $origHttps
        $env:ALL_PROXY = $origAll
    }
}

function Broadcast-EnvironmentChange {
    try {
        if (-not ("Win32.NativeMethods" -as [type])) {
            Add-Type -Namespace "Win32" -Name "NativeMethods" -MemberDefinition @"
[System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true, CharSet = System.Runtime.InteropServices.CharSet.Auto)]
public static extern System.IntPtr SendMessageTimeout(
    System.IntPtr hWnd,
    uint Msg,
    System.UIntPtr wParam,
    string lParam,
    uint fuFlags,
    uint uTimeout,
    out System.UIntPtr lpdwResult
);
"@
        }
        $HWND_BROADCAST = [IntPtr]0xffff
        $WM_SETTINGCHANGE = 0x001A
        $SMTO_ABORTIFHUNG = 0x0002
        $result = [UIntPtr]::Zero
        [Win32.NativeMethods]::SendMessageTimeout(
            $HWND_BROADCAST,
            $WM_SETTINGCHANGE,
            [UIntPtr]::Zero,
            "Environment",
            $SMTO_ABORTIFHUNG,
            5000,
            [ref]$result
        ) | Out-Null
    } catch {
        Write-Host "Не удалось отправить WM_SETTINGCHANGE (не критично): $($_.Exception.Message)" -ForegroundColor DarkGray
    }
}

function Write-SettingsFile {
    param(
        [string]$Path,
        [string]$JsonContent
    )
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $JsonContent, $utf8NoBom)
}

Write-Host "=== 1. Остановка процессов Antigravity ===" -ForegroundColor Cyan
Get-Process | Where-Object {
    $_.ProcessName -match "Antigravity|language_server" -or
    ($_.Path -and $_.Path.StartsWith($InstallDir, [System.StringComparison]::OrdinalIgnoreCase))
} | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2

Write-Host "=== 2. Проверка локальных портов прокси ===" -ForegroundColor Cyan
$httpAlive = Test-TcpPort -HostName $ProxyHost -Port $HttpProxyPort
$socksAlive = Test-TcpPort -HostName $ProxyHost -Port $SocksProxyPort

Write-Host ("HTTP  {0}:{1} -> {2}" -f $ProxyHost, $HttpProxyPort, $(if ($httpAlive) { "ОТКРЫТ" } else { "НЕ ДОСТУПЕН" }))
Write-Host ("SOCKS {0}:{1} -> {2}" -f $ProxyHost, $SocksProxyPort, $(if ($socksAlive) { "ОТКРЫТ" } else { "НЕ ДОСТУПЕН" }))

Write-Host "=== 3. Проверка системного прокси Windows ===" -ForegroundColor Cyan
$inetKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings"
if (Test-Path $inetKey) {
    $inetProps = Get-ItemProperty -Path $inetKey -ErrorAction SilentlyContinue
    if ($inetProps.ProxyEnable -eq 1 -and $inetProps.ProxyServer) {
        $rawServer = [string]$inetProps.ProxyServer
        $candidate = $rawServer
        if ($rawServer -match "https=([^;]+)") {
            $candidate = $Matches[1]
        } elseif ($rawServer -match "http=([^;]+)") {
            $candidate = $Matches[1]
        } elseif ($rawServer -match ";") {
            $candidate = ($rawServer -split ";")[0]
        }
        $candidate = $candidate -replace "^https?://", "" -replace "/.*$", ""
        $parts = $candidate -split ":"
        $winHost = $parts[0]
        $winPort = 0
        if ($parts.Count -ge 2) {
            [int]::TryParse($parts[1], [ref]$winPort) | Out-Null
        }

        $winProxyAlive = $false
        if ($winHost -and $winPort -gt 0) {
            $winProxyAlive = Test-TcpPort -HostName $winHost -Port $winPort
        }

        if (-not $winProxyAlive) {
            Write-Host "Найден мёртвый системный прокси ($rawServer) — отключаю ProxyEnable=0..." -ForegroundColor Yellow
            Set-ItemProperty -Path $inetKey -Name ProxyEnable -Value 0 -ErrorAction SilentlyContinue
        } else {
            Write-Host "Системный прокси Windows активен и отвечает ($rawServer)." -ForegroundColor Green
        }
    } else {
        Write-Host "Системный прокси Windows выключен."
    }
}

Write-Host "=== 4. Тест доступа к Google OAuth (норма = 400) ===" -ForegroundColor Cyan
$codeViaHttp = -1
if ($httpAlive) {
    $codeViaHttp = Test-GoogleOAuth -ProxyUrl $HttpProxyUrl
    Write-Host "Через HTTP-прокси ${HttpProxyUrl}: код $codeViaHttp"
}

$codeDirect = Test-GoogleOAuth -BypassProxy
Write-Host "Напрямую / через TUN: код $codeDirect"

Write-Host "=== 5. Выбор рабочего сетевого режима ===" -ForegroundColor Cyan
$mode = "broken"
$settingsJson = "{}"

if ($codeViaHttp -eq 400) {
    $mode = "http"
    Write-Host "Выбран режим: локальный HTTP-прокси $HttpProxyUrl" -ForegroundColor Green
    $settingsJson = @"
{
  "http.proxy": "$HttpProxyUrl",
  "http.proxySupport": "on"
}
"@
} elseif ($codeDirect -eq 400) {
    $mode = "direct"
    Write-Host "Выбран режим: прямое подключение / TUN (прокси-переменные будут очищены)" -ForegroundColor Green
    $settingsJson = "{}"
} elseif ($socksAlive) {
    $mode = "socks"
    Write-Host "HTTP 10809 и прямой доступ не ответили 400, но открыт SOCKS5 $SocksIdeProxyUrl — включаю его." -ForegroundColor Yellow
    $settingsJson = @"
{
  "http.proxy": "$SocksIdeProxyUrl",
  "http.proxySupport": "on"
}
"@
} else {
    $mode = "broken"
    Write-Host "ВНИМАНИЕ: ни 127.0.0.1:10809, ни прямое подключение/TUN не достучались до Google OAuth (ожидался код 400)." -ForegroundColor Red
    Write-Host "Битые прокси-переменные будут очищены. Переключите сервер/локацию в Happ и повторите вход." -ForegroundColor Yellow
    $settingsJson = "{}"
}

Write-Host "=== 6. Чистое удаление Antigravity и кэша ===" -ForegroundColor Cyan
$uninstaller = Join-Path $InstallDir "unins000.exe"
if (Test-Path $uninstaller) {
    Write-Host "Запуск штатного деинсталлятора..."
    Start-Process -FilePath $uninstaller -ArgumentList "/VERYSILENT /NORESTART" -Wait
}

$pathsToClean = @(
    $InstallDir,
    (Join-Path $env:APPDATA "Antigravity"),
    (Join-Path $env:LOCALAPPDATA "Antigravity"),
    (Join-Path $env:USERPROFILE ".gemini\antigravity")
)

foreach ($path in $pathsToClean) {
    if (Test-Path $path) {
        Write-Host "Удаление: $path"
        Remove-Item -Path $path -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "=== 7. Применение настроек и переменных окружения ===" -ForegroundColor Cyan
Write-SettingsFile -Path $SettingsPath -JsonContent $settingsJson

switch ($mode) {
    "http" {
        [Environment]::SetEnvironmentVariable("HTTP_PROXY", $HttpProxyUrl, "User")
        [Environment]::SetEnvironmentVariable("HTTPS_PROXY", $HttpProxyUrl, "User")
        [Environment]::SetEnvironmentVariable("NO_PROXY", "localhost,127.0.0.1", "User")
        [Environment]::SetEnvironmentVariable("ALL_PROXY", $null, "User")

        $env:HTTP_PROXY = $HttpProxyUrl
        $env:HTTPS_PROXY = $HttpProxyUrl
        $env:NO_PROXY = "localhost,127.0.0.1"
        $env:ALL_PROXY = $null
    }
    "socks" {
        [Environment]::SetEnvironmentVariable("HTTP_PROXY", $null, "User")
        [Environment]::SetEnvironmentVariable("HTTPS_PROXY", $null, "User")
        [Environment]::SetEnvironmentVariable("NO_PROXY", "localhost,127.0.0.1", "User")
        [Environment]::SetEnvironmentVariable("ALL_PROXY", $SocksAllProxyUrl, "User")

        $env:HTTP_PROXY = $null
        $env:HTTPS_PROXY = $null
        $env:NO_PROXY = "localhost,127.0.0.1"
        $env:ALL_PROXY = $SocksAllProxyUrl
    }
    default {
        [Environment]::SetEnvironmentVariable("HTTP_PROXY", $null, "User")
        [Environment]::SetEnvironmentVariable("HTTPS_PROXY", $null, "User")
        [Environment]::SetEnvironmentVariable("NO_PROXY", $null, "User")
        [Environment]::SetEnvironmentVariable("ALL_PROXY", $null, "User")

        $env:HTTP_PROXY = $null
        $env:HTTPS_PROXY = $null
        $env:NO_PROXY = $null
        $env:ALL_PROXY = $null
    }
}

Broadcast-EnvironmentChange

Write-Host "=== 8. Установка официального Antigravity ===" -ForegroundColor Cyan
if (Get-Command winget -ErrorAction SilentlyContinue) {
    Write-Host "Установка Google.Antigravity через winget..."
    winget install --id Google.Antigravity -e --force --disable-interactivity --accept-package-agreements --accept-source-agreements
} else {
    Write-Host "winget не найден, перехожу к ручной загрузке..." -ForegroundColor Yellow
}

if (-not (Test-Path $AntigravityExe)) {
    Write-Host "Открываю официальную страницу загрузки: https://antigravity.google/download" -ForegroundColor Yellow
    Start-Process "https://antigravity.google/download"
    Read-Host "Скачайте и установите Antigravity, затем нажмите Enter для продолжения"
}

Write-Host "=== 9. Финализация и запуск Antigravity ===" -ForegroundColor Cyan
Write-SettingsFile -Path $SettingsPath -JsonContent $settingsJson

if (Test-Path $AntigravityExe) {
    Write-Host "Запускаю Antigravity с проверенными сетевыми настройками..." -ForegroundColor Green
    Start-Process -FilePath $AntigravityExe
} else {
    Write-Host "Antigravity.exe не найден по пути $AntigravityExe. Запустите Antigravity вручную после установки." -ForegroundColor Yellow
}
