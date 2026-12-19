#Requires -Version 5.1
param(
    [Parameter(Mandatory)]
    [ValidateSet('up', 'iphone', 'timepad', 'push', 'logs', 'down')]
    [string] $Action
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$frontend = Join-Path $repo 'sources/frontend'
$logs = Join-Path $repo '.live'
$processFile = Join-Path $logs 'processes.txt'
$phoneProcessFile = Join-Path $logs 'iphone-processes.txt'
$compose = @('compose', '--project-directory', $repo, '-p', 'adventure-real')
$env:ADVENTURE_HTTP_PORT = '8490'
$env:ADVENTURE_DASHBOARD_PORT = '8491'
$env:ADVENTURE_KAFKA_PORT = '19493'
$env:ADVENTURE_IMAGE_PREFIX = 'adventure-real-'
$previewPort = '8492'
$metroPort = '8493'
$modelPort = '8494'

function Invoke-LiveCommand($Executable) {
    & $Executable @args
    if ($LASTEXITCODE -ne 0) { throw "$Executable exited with code $LASTEXITCODE." }
}

function Start-LiveProcess($Name, $Executable, $Arguments, $Directory, $StateFile = $processFile) {
    $process = Start-Process -FilePath $Executable -ArgumentList $Arguments -WorkingDirectory $Directory `
        -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $logs "$Name.log") `
        -RedirectStandardError (Join-Path $logs "$Name.err.log")
    "$($process.Id) $($process.StartTime.ToUniversalTime().Ticks)" | Add-Content -LiteralPath $StateFile
    $process
}

function Stop-LiveProcesses($StateFile = $processFile) {
    if (-not (Test-Path -LiteralPath $StateFile)) { return }
    foreach ($record in Get-Content -LiteralPath $StateFile) {
        $processId, $started = $record -split ' ', 2
        $process = Get-Process -Id $processId -ErrorAction SilentlyContinue
        if ($process -and $process.StartTime.ToUniversalTime().Ticks -eq $started) {
            if ($PSVersionTable.PSVersion.Major -ge 7) {
                $process.Kill($true)
            } else {
                Invoke-LiveCommand taskkill.exe /PID $processId /T /F | Out-Null
            }
            if (-not $process.WaitForExit(5000)) { throw "Process $processId did not stop." }
        }
    }
    Remove-Item -LiteralPath $StateFile
}

function Wait-LiveEndpoints($Processes, $Urls) {
    $deadline = [DateTime]::UtcNow.AddSeconds(60)
    foreach ($url in $Urls) {
        do {
            if ($Processes.Where({ $_.HasExited }).Count) { throw "A local process stopped. See the logs in $logs" }
            try {
                Invoke-WebRequest $url -UseBasicParsing -TimeoutSec 3 | Out-Null
                break
            } catch {
                if ([DateTime]::UtcNow -ge $deadline) { throw "$url did not start. See the logs in $logs" }
                Start-Sleep -Seconds 1
            }
        } while ($true)
    }
}

function Get-PhoneAddress {
    $interfaces = [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()
    foreach ($adapter in $interfaces) {
        if ($adapter.OperationalStatus -ne 'Up') { continue }
        $network = $adapter.GetIPProperties()
        $gateway = $network.GatewayAddresses | Where-Object {
            $_.Address.AddressFamily -eq 'InterNetwork' -and -not $_.Address.Equals([Net.IPAddress]::Any)
        }
        foreach ($unicast in $network.UnicastAddresses) {
            $address = $unicast.Address
            if ($address.AddressFamily -ne 'InterNetwork' -or [Net.IPAddress]::IsLoopback($address)) { continue }
            if ($env:ADVENTURE_PHONE_HOST) {
                if ($address.ToString() -eq $env:ADVENTURE_PHONE_HOST) { return $address.ToString() }
            } elseif ($gateway) {
                return $address.ToString()
            }
        }
    }
    throw 'Set ADVENTURE_PHONE_HOST to the IPv4 address of the PC on the same network as the iPhone.'
}

function Invoke-LiveAction {
    switch ($Action) {
        'up' {
            $model = if ($env:ADVENTURE_QWEN_MODEL) {
                $env:ADVENTURE_QWEN_MODEL
            } else {
                Join-Path (Split-Path -Parent $repo) '.local-models/qwen2.5-0.5b-instruct-q4_k_m.gguf'
            }
            $model = (Resolve-Path -LiteralPath $model).Path
            $llama = Get-Command llama-server -CommandType Application | Select-Object -First 1 -ExpandProperty Source
            $npm = Get-Command npm.cmd -CommandType Application | Select-Object -First 1 -ExpandProperty Source
            $node = Get-Command node -CommandType Application | Select-Object -First 1 -ExpandProperty Source

            Stop-LiveProcesses
            Invoke-LiveCommand python (Join-Path $PSScriptRoot 'fetch-sources.py')
            Invoke-LiveCommand docker @compose up -d --build --wait
            $topics = (Invoke-LiveCommand docker @compose exec -T redpanda rpk topic list) -join "`n"
            foreach ($topic in 'events.raw', 'notifications.requested.v1') {
                if ($topics -notmatch ('(?m)^\s*' + [regex]::Escape($topic) + '\s')) {
                    Invoke-LiveCommand docker @compose exec -T redpanda rpk topic create $topic
                }
            }

            Push-Location $frontend
            try { Invoke-LiveCommand $npm ci } finally { Pop-Location }

            $env:EXPO_PUBLIC_API_URL = '/'
            $env:BROWSER = 'none'
            $env:ADVENTURE_PREVIEW_HOST = '127.0.0.1'
            $env:ADVENTURE_PREVIEW_PORT = $previewPort
            $env:ADVENTURE_METRO_PORT = $metroPort
            $processes = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()
            try {
                $modelArgs = @('-m', ('"' + $model + '"'), '--host', '127.0.0.1', '--port', $modelPort,
                    '--alias', 'qwen2.5-0.5b-instruct', '--reasoning', 'off', '-ngl', '0', '-c', '1024', '-np', '1', '-t', '2')
                $processes.Add((Start-LiveProcess qwen $llama $modelArgs $repo))
                $metroArgs = @('node_modules/expo/bin/cli', 'start', '--web', '--localhost', '--port', $metroPort)
                $processes.Add((Start-LiveProcess metro $node $metroArgs $frontend))
                $processes.Add((Start-LiveProcess preview $node @('scripts/live-preview.js') $frontend))
                Wait-LiveEndpoints $processes.ToArray() @("http://127.0.0.1:$modelPort/health", "http://127.0.0.1:$previewPort/")
                Write-Host "Web: http://localhost:$previewPort | API: http://127.0.0.1:$env:ADVENTURE_HTTP_PORT"
                Write-Host 'Sign in and set your interests and location before starting Timepad.'
                Write-Host "Logs: $logs"
            } catch {
                Stop-LiveProcesses
                throw
            } finally {
                foreach ($process in $processes) {
                    $process.Dispose()
                }
            }
        }
        'iphone' {
            Invoke-WebRequest "http://127.0.0.1:$env:ADVENTURE_HTTP_PORT/healthz" -UseBasicParsing -TimeoutSec 5 | Out-Null
            $address = Get-PhoneAddress
            $baseUrl = "http://${address}:8495"
            $node = Get-Command node -CommandType Application | Select-Object -First 1 -ExpandProperty Source
            $expoCli = 'node_modules/expo/bin/cli'
            $phoneFrontend = if ($env:ADVENTURE_PHONE_FRONTEND) { (Resolve-Path -LiteralPath $env:ADVENTURE_PHONE_FRONTEND).Path } else { $frontend }
            if (-not (Test-Path -LiteralPath (Join-Path $phoneFrontend $expoCli))) { throw 'Install the frontend dependencies before starting Expo Go.' }

            Stop-LiveProcesses $phoneProcessFile
            $env:EXPO_PUBLIC_API_URL = $baseUrl
            $env:EXPO_PACKAGER_PROXY_URL = $baseUrl
            $env:ADVENTURE_PREVIEW_HOST = $address
            $env:ADVENTURE_PREVIEW_PORT = '8495'
            $env:ADVENTURE_METRO_PORT = '8496'
            $processes = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()
            try {
                $metroArgs = @($expoCli, 'start', '--go', '--localhost', '--port', $env:ADVENTURE_METRO_PORT, '--max-workers', '1')
                $processes.Add((Start-LiveProcess iphone-metro $node $metroArgs $phoneFrontend $phoneProcessFile))
                $processes.Add((Start-LiveProcess iphone-preview $node @('scripts/live-preview.js') $phoneFrontend $phoneProcessFile))
                Wait-LiveEndpoints $processes.ToArray() @("$baseUrl/status")
                Write-Host "iPhone: $baseUrl/_expo/loading?platform=ios"
            } catch {
                Stop-LiveProcesses $phoneProcessFile
                throw
            } finally {
                foreach ($process in $processes) { $process.Dispose() }
            }
        }
        'timepad' {
            Invoke-RestMethod "http://127.0.0.1:$modelPort/health" -UseBasicParsing -TimeoutSec 5 | Out-Null
            if ([string]::IsNullOrWhiteSpace($env:TIMEPAD_TOKEN)) {
                $crawlerEnv = Join-Path (Split-Path -Parent $repo) 'crawler/internal/config/.env'
                if (Test-Path -LiteralPath $crawlerEnv -PathType Leaf) {
                    foreach ($line in Get-Content -LiteralPath $crawlerEnv -Encoding UTF8) {
                        if ($line -match '^\s*(?:export\s+)?TIMEPAD_TOKEN\s*=\s*(?:"(?<token>[^"]*)"|''(?<token>[^'']*)''|(?<token>[^#\s]*))\s*(?:#.*)?$') {
                            $env:TIMEPAD_TOKEN = $Matches.token
                        }
                    }
                }
            }
            if ([string]::IsNullOrWhiteSpace($env:TIMEPAD_TOKEN)) {
                $secureToken = Read-Host 'Timepad token' -AsSecureString
                $env:TIMEPAD_TOKEN = [Net.NetworkCredential]::new('', $secureToken).Password
            }
            if ([string]::IsNullOrWhiteSpace($env:TIMEPAD_TOKEN)) { throw 'A Timepad token is required.' }
            $env:TIMEPAD_URL = 'https://api.timepad.ru/v1/events.json'
            $env:CATEGORY_MODEL_URL = "http://host.docker.internal:$modelPort/v1/chat/completions"
            Invoke-LiveCommand docker @compose up -d --no-deps events-category-worker
            Invoke-LiveCommand docker @compose up -d --build --no-deps --force-recreate crawler
            Invoke-LiveCommand docker @compose logs --tail 30 crawler events-category-worker
        }
        'push' {
            $env:NOTIFY_PUSH_MODE = 'expo'
            Invoke-LiveCommand docker @compose up -d --no-deps notifications
        }
        'logs' { Invoke-LiveCommand docker @compose --profile crawler --profile classification logs -f --tail 40 }
        'down' {
            Stop-LiveProcesses $phoneProcessFile
            Stop-LiveProcesses
            Invoke-LiveCommand docker @compose --profile crawler --profile classification down
        }
    }
}

if ($Action -in 'up', 'iphone', 'down') {
    New-Item -ItemType Directory -Force $logs | Out-Null
    $lock = [IO.File]::Open((Join-Path $logs 'run.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    try { Invoke-LiveAction } finally { $lock.Dispose() }
} else {
    Invoke-LiveAction
}
