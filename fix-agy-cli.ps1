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
$SettingsPath = Join-Path $env:APPDATA "Antigravity\User\settings.json"

function Test-IsAdmin {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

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

function Test-CurlOAuth {
    param([string]$ProxyUrl = $null)
    $curlCmd = Get-Command curl.exe -ErrorAction SilentlyContinue
    if (-not $curlCmd) {
        return $null
    }
    $tmpOut = Join-Path $env:TEMP ("agy_curl_" + [Guid]::NewGuid().ToString("N") + ".tmp")
    try {
        $args = @("-s", "-o", $tmpOut, "-w", "%{http_code}", "-X", "POST", "--max-time", "8")
        if ($ProxyUrl) {
            $args += @("-x", $ProxyUrl)
        } else {
            $args += @("--noproxy", "*")
        }
        $args += "https://oauth2.googleapis.com/token"
        $out = & curl.exe @args 2>$null
        return ($out -join "").Trim()
    } catch {
        return "-1"
    } finally {
        if (Test-Path $tmpOut) {
            Remove-Item -Path $tmpOut -Force -ErrorAction SilentlyContinue
        }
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

function Apply-NetworkMode {
    param([string]$Mode)
    switch ($Mode) {
        "http" {
            [Environment]::SetEnvironmentVariable("HTTP_PROXY", $HttpProxyUrl, "User")
            [Environment]::SetEnvironmentVariable("HTTPS_PROXY", $HttpProxyUrl, "User")
            [Environment]::SetEnvironmentVariable("NO_PROXY", "localhost,127.0.0.1", "User")
            [Environment]::SetEnvironmentVariable("ALL_PROXY", $null, "User")

            $env:HTTP_PROXY = $HttpProxyUrl
            $env:HTTPS_PROXY = $HttpProxyUrl
            $env:NO_PROXY = "localhost,127.0.0.1"
            $env:ALL_PROXY = $null

            $json = @"
{
  "http.proxy": "$HttpProxyUrl",
  "http.proxySupport": "on"
}
"@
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

            $json = @"
{
  "http.proxy": "$SocksIdeProxyUrl",
  "http.proxySupport": "on"
}
"@
        }
        default {
            [Environment]::SetEnvironmentVariable("HTTP_PROXY", $null, "User")
            [Environment]::SetEnvironmentVariable("HTTPS_PROXY", $null, "User")
            [Environment]::SetEnvironmentVariable("NO_PROXY", "localhost,127.0.0.1", "User")
            [Environment]::SetEnvironmentVariable("ALL_PROXY", $null, "User")

            $env:HTTP_PROXY = $null
            $env:HTTPS_PROXY = $null
            $env:NO_PROXY = "localhost,127.0.0.1"
            $env:ALL_PROXY = $null

            $json = "{}"
        }
    }

    Write-SettingsFile -Path $SettingsPath -JsonContent $json
    Broadcast-EnvironmentChange
}

function Find-AgyCli {
    $cmd = Get-Command agy, antigravity-cli -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd -and $cmd.Source) {
        return $cmd.Source
    }
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA "agy\bin\agy.exe"),
        (Join-Path $env:LOCALAPPDATA "Programs\Antigravity\bin\agy.exe"),
        (Join-Path $env:LOCALAPPDATA "Programs\antigravity-cli\agy.exe")
    )
    foreach ($path in $candidates) {
        if (Test-Path $path) {
            return $path
        }
    }
    return $null
}

function Test-AgyModels {
    param([string]$ExePath)
    $out = & $ExePath models 2>&1
    $code = $LASTEXITCODE
    $text = ($out | Out-String).Trim()
    return [PSCustomObject]@{
        Success = ($code -eq 0 -and -not [string]::IsNullOrWhiteSpace($text))
        Code    = $code
        Output  = $text
    }
}

function Invoke-AgyCliFix {
    $isAdmin = Test-IsAdmin

    Write-Host "=== 1. Поиск Antigravity CLI (agy) ===" -ForegroundColor Cyan
    $agyExe = Find-AgyCli
    if (-not $agyExe) {
        Write-Host "ОШИБКА: agy.exe (antigravity-cli) не найден." -ForegroundColor Red
        Write-Host "Ожидаемый путь: $(Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe')" -ForegroundColor Yellow
        Write-Host "Установите Antigravity CLI или добавьте agy.exe в PATH и запустите скрипт снова." -ForegroundColor Yellow
        return
    }
    Write-Host "Найден CLI: $agyExe" -ForegroundColor Green

    Write-Host "=== 2. Диагностика сети и очистка битых прокси ===" -ForegroundColor Cyan
    $envNames = @("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY")
    $hasMachineProxy = $false
    foreach ($scope in @("User", "Machine")) {
        foreach ($name in $envNames) {
            $val = [Environment]::GetEnvironmentVariable($name, $scope)
            if ($val) {
                Write-Host "Переменная [$scope] $name = $val" -ForegroundColor Yellow
                if ($scope -eq "Machine" -and $name -ne "NO_PROXY") {
                    $hasMachineProxy = $true
                }
            }
        }
    }

    if ($hasMachineProxy) {
        if ($isAdmin) {
            Write-Host "Очищаю системные [Machine] прокси-переменные..." -ForegroundColor Yellow
            foreach ($name in @("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY")) {
                [Environment]::SetEnvironmentVariable($name, $null, "Machine")
            }
        } else {
            Write-Host "ВНИМАНИЕ: заданы системные [Machine] прокси-переменные. Если вход не пройдёт, запустите PowerShell от имени администратора." -ForegroundColor Red
        }
    }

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

        if ($inetProps.AutoConfigURL) {
            $pacUrl = [string]$inetProps.AutoConfigURL
            Write-Host "Найден AutoConfigURL (PAC): $pacUrl" -ForegroundColor Yellow
            try {
                $pacResp = Invoke-WebRequest -Uri $pacUrl -UseBasicParsing -TimeoutSec 5
                Write-Host "PAC-скрипт отвечает (HTTP $($pacResp.StatusCode))." -ForegroundColor DarkGray
            } catch {
                Write-Host "AutoConfigURL ($pacUrl) не отвечает — удаляю битый PAC..." -ForegroundColor Yellow
                Remove-ItemProperty -Path $inetKey -Name AutoConfigURL -ErrorAction SilentlyContinue
            }
        }
    }

    $winHttpRaw = (& netsh winhttp show proxy 2>&1) -join "`n"
    if ($winHttpRaw -match "Direct access|Прямой доступ") {
        Write-Host "WinHTTP: прямой доступ (Direct access)."
    } else {
        Write-Host "ВНИМАНИЕ — прокси WinHTTP:" -ForegroundColor Yellow
        Write-Host $winHttpRaw -ForegroundColor Yellow
        if ($isAdmin) {
            Write-Host "Сбрасываю WinHTTP в direct..." -ForegroundColor Yellow
            netsh winhttp reset proxy | Out-Null
        }
    }

    $hostsFile = Join-Path $env:SystemRoot "System32\drivers\etc\hosts"
    if (Test-Path $hostsFile) {
        $hostHits = Get-Content -Path $hostsFile -ErrorAction SilentlyContinue | Where-Object {
            $_ -and ($_.Trim() -notmatch '^#') -and ($_ -match 'google|antigravity')
        }
        if ($hostHits) {
            Write-Host "ВНИМАНИЕ — найдены записи в hosts для google/antigravity:" -ForegroundColor Yellow
            $hostHits | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }
        } else {
            Write-Host "Файл hosts: записей для google/antigravity нет."
        }
    }

    $dnsRecords = Resolve-DnsName -Name "oauth2.googleapis.com" -ErrorAction SilentlyContinue | Where-Object { $_.Type -in @("A", "AAAA") }
    if ($dnsRecords) {
        foreach ($rec in $dnsRecords) {
            $ip = $rec.IPAddress
            $note = ""
            if ($ip -like "198.18.*") { $note = " [FakeIP!]" }
            elseif ($rec.Type -eq "AAAA") { $note = " [IPv6]" }
            Write-Host "DNS ($($rec.Type)) oauth2.googleapis.com -> $ip$note"
        }
    } else {
        Write-Host "DNS: не удалось разрешить oauth2.googleapis.com" -ForegroundColor Yellow
    }

    $httpAlive = Test-TcpPort -HostName $ProxyHost -Port $HttpProxyPort
    $socksAlive = Test-TcpPort -HostName $ProxyHost -Port $SocksProxyPort
    Write-Host ("HTTP  {0}:{1} -> {2}" -f $ProxyHost, $HttpProxyPort, $(if ($httpAlive) { "ОТКРЫТ" } else { "НЕ ДОСТУПЕН" }))
    Write-Host ("SOCKS {0}:{1} -> {2}" -f $ProxyHost, $SocksProxyPort, $(if ($socksAlive) { "ОТКРЫТ" } else { "НЕ ДОСТУПЕН" }))

    Write-Host "=== 3. Автоматический подбор режима до рабочего ответа agy ===" -ForegroundColor Cyan
    $candidates = @()
    if ($httpAlive) { $candidates += "http" }
    if ($socksAlive) { $candidates += "socks" }
    $candidates += "direct"

    $testedModes = @()
    foreach ($mode in $candidates) {
        $testedModes += $mode
        Write-Host "`n--- Пробую режим: $mode ---" -ForegroundColor Cyan
        Apply-NetworkMode -Mode $mode

        if ($mode -eq "http") {
            $oauthCode = Test-GoogleOAuth -ProxyUrl $HttpProxyUrl
            Write-Host "Проверка oauth2.googleapis.com через ${HttpProxyUrl}: HTTP $oauthCode (норма = 400)"
        } elseif ($mode -eq "socks") {
            $curlCode = Test-CurlOAuth -ProxyUrl $SocksAllProxyUrl
            if ($curlCode) {
                Write-Host "Проверка oauth2.googleapis.com через ${SocksAllProxyUrl} (curl): HTTP $curlCode (норма = 400)"
            }
        } else {
            $oauthCode = Test-GoogleOAuth -BypassProxy
            Write-Host "Проверка oauth2.googleapis.com напрямую / TUN: HTTP $oauthCode (норма = 400)"
        }

        Write-Host "Проверяю 'agy models'..."
        $res = Test-AgyModels -ExePath $agyExe
        if ($res.Success) {
            Write-Host "`nУСПЕХ! Antigravity CLI ответил (режим: $mode)." -ForegroundColor Green
            Write-Host $res.Output
            return
        }

        Write-Host "CLI ещё не авторизован или не получил список моделей (код $($res.Code))." -ForegroundColor Yellow
        if ($res.Output) {
            Write-Host $res.Output -ForegroundColor DarkGray
        }
        Write-Host "Запускаю интерактивный agy для входа в Google в режиме '$mode'..." -ForegroundColor Cyan
        Write-Host "-> Пройдите авторизацию в браузере, а затем выйдите из agy (Ctrl+D дважды или /exit), чтобы скрипт проверил результат." -ForegroundColor Yellow

        & $agyExe

        Write-Host "Повторно проверяю 'agy models' после входа..." -ForegroundColor Cyan
        $resAfter = Test-AgyModels -ExePath $agyExe
        if ($resAfter.Success) {
            Write-Host "`nГОТОВО! Вход выполнен, Antigravity CLI работает (режим: $mode)." -ForegroundColor Green
            Write-Host $resAfter.Output
            return
        }

        Write-Host "Режим '$mode' не сработал (код $($resAfter.Code)). Перехожу к следующему варианту..." -ForegroundColor Red
        if ($resAfter.Output) {
            Write-Host $resAfter.Output -ForegroundColor DarkGray
        }
    }

    Write-Host "`nНи один из режимов ($($testedModes -join ', ')) не дал рабочего ответа от agy models." -ForegroundColor Red
    Write-Host "Проверьте, что в Happ выбран рабочий сервер/локация (без 502 на oauth2.googleapis.com), и запустите скрипт ещё раз." -ForegroundColor Yellow
}

Invoke-AgyCliFix
