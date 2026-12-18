#requires -Version 7.0
param(
    [uri] $BaseUrl = 'http://127.0.0.1:8090',
    [switch] $CheckImport
)

$ErrorActionPreference = 'Stop'
$baseAddress = $BaseUrl.AbsoluteUri.TrimEnd('/')
$composeFile = Join-Path $PSScriptRoot 'docker-compose.yaml'

function Wait-ForResult {
    param([string] $Description, [scriptblock] $Probe)

    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    do {
        try {
            $result = & $Probe
            if ($null -ne $result) {
                return $result
            }
        } catch {
            $lastError = $_.Exception.Message
        }
        Start-Sleep -Seconds 2
    } while ($timer.Elapsed.TotalSeconds -lt 60)
    throw "Timed out waiting for $Description. $lastError"
}

$null = Wait-ForResult 'personal health' {
    Invoke-WebRequest "$baseAddress/healthz" -TimeoutSec 5
}
Write-Host 'OK personal health'

$suffix = [guid]::NewGuid().ToString('N')
$account = @{
    email = "smoke-$suffix@example.test"
    password = "LocalSmoke-$suffix"
    username = "smoke-$suffix"
} | ConvertTo-Json -Compress
$tokens = Invoke-RestMethod "$baseAddress/v1/auth/register" -Method Post -ContentType 'application/json' -Body $account -TimeoutSec 10
if (-not $tokens.access_token) {
    throw 'Registration did not return an access token.'
}
$headers = @{ Authorization = "Bearer $($tokens.access_token)" }
$null = Invoke-WebRequest "$baseAddress/v1/profile" -Headers $headers -TimeoutSec 5
Write-Host 'OK personal registration and protected profile through Traefik'

$nearby = "$baseAddress/api/events/nearby?lat=55.75&lng=37.62&radius=1000"
$null = Wait-ForResult 'events HTTP API' {
    Invoke-WebRequest $nearby -Headers $headers -TimeoutSec 5
}
Write-Host 'OK authenticated events geo feed'

if ($CheckImport) {
    $topic = $env:ADVENTURE_EVENTS_TOPIC
    if (-not $topic) {
        $topic = 'events.raw'
    }
    $now = [DateTimeOffset]::UtcNow
    $eventTitle = "Adventure import smoke $suffix"
    $event = @{
        external_source = 'local-smoke'
        external_source_id = $suffix
        title = $eventTitle
        starts_at = $now.AddMinutes(10).ToString('o')
        ends_at = $now.AddHours(1).ToString('o')
        join_policy = 'open'
        location = @{
            name = 'Smoke Venue'
            address = 'Smoke Address'
            latitude = 55.75
            longitude = 37.62
        }
        tags = @('smoke')
    } | ConvertTo-Json -Compress -Depth 4
    $event | docker compose -f $composeFile exec -T redpanda rpk topic produce --allow-auto-topic-creation $topic
    if ($LASTEXITCODE -ne 0) {
        throw 'Redpanda rejected the test fixture.'
    }
    $match = Wait-ForResult 'imported meeting in geo feed' {
        (Invoke-RestMethod $nearby -Headers $headers -TimeoutSec 5) |
            Where-Object { $_.title -eq $eventTitle } |
            Select-Object -First 1
    }
    Write-Host 'OK Redpanda to events to geo feed'

    $joinUrl = "$baseAddress/api/events/$($match.id)/join"
    $null = Invoke-WebRequest $joinUrl -Method Post -Headers $headers -TimeoutSec 5
    $chatUrl = "$baseAddress/api/v1/chats/$($match.id)/messages"
    $null = Wait-ForResult 'chat history' {
        Invoke-WebRequest $chatUrl -Headers $headers -TimeoutSec 5
    }
    Write-Host 'OK event join and chat history through Traefik'
}
