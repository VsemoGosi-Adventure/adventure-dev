#requires -Version 7.0
param(
    [uri] $BaseUrl = 'http://127.0.0.1:8090',
    [switch] $CheckImport,
    [switch] $CheckNotifications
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

function New-SmokeAccount {
    $accountId = [guid]::NewGuid().ToString('N')
    $account = @{
        email = "smoke-$accountId@example.test"
        password = "LocalSmoke-$accountId"
        username = "smoke-$accountId"
    } | ConvertTo-Json -Compress
    $tokens = Invoke-RestMethod "$baseAddress/v1/auth/register" -Method Post -ContentType 'application/json' -Body $account -TimeoutSec 10
    if (-not $tokens.access_token) {
        throw 'Registration did not return an access token.'
    }
    return @{ Authorization = "Bearer $($tokens.access_token)" }
}

$suffix = [guid]::NewGuid().ToString('N')
$headers = New-SmokeAccount
$profile = Invoke-RestMethod "$baseAddress/v1/profile" -Headers $headers -TimeoutSec 5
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

if ($CheckNotifications) {
    $inboxUrl = "$baseAddress/api/v1/notifications"
    $null = Wait-ForResult 'notifications HTTP API' {
        Invoke-WebRequest $inboxUrl -Headers $headers -TimeoutSec 5
    }
    $recipientId = ([guid] $profile.userId).ToString()
    $otherHeaders = New-SmokeAccount
    $otherHeaders['X-User-ID'] = $recipientId
    $unauthorized = Invoke-WebRequest $inboxUrl -Headers @{ 'X-User-ID' = $recipientId } -SkipHttpErrorCheck -TimeoutSec 5
    if ($unauthorized.StatusCode -ne 401) {
        throw 'Traefik accepted a user ID without a Bearer token.'
    }

    $topic = $env:ADVENTURE_NOTIFICATIONS_TOPIC
    if (-not $topic) {
        $topic = 'notifications.requested.v1'
    }
    $title = "Adventure notification smoke $suffix"
    $command = @{
        schema_version = 1
        request_id = [guid]::NewGuid().ToString()
        recipient_user_id = $recipientId
        source = 'events'
        type = 'nearby_event'
        occurred_at = [DateTimeOffset]::UtcNow.ToString('o')
        title = $title
        body = 'Integration smoke message'
        payload = @{ event_id = [guid]::NewGuid().ToString() }
    } | ConvertTo-Json -Depth 3 -Compress

    $socketUri = [UriBuilder]::new("$inboxUrl/ws")
    $socketUri.Scheme = if ($BaseUrl.Scheme -eq 'https') { 'wss' } else { 'ws' }
    $socket = [System.Net.WebSockets.ClientWebSocket]::new()
    $deadline = [System.Threading.CancellationTokenSource]::new([timespan]::FromSeconds(60))
    try {
        $socket.Options.SetRequestHeader('Authorization', $headers.Authorization)
        $null = $socket.ConnectAsync($socketUri.Uri, $deadline.Token).GetAwaiter().GetResult()
        $keyedCommand = "$recipientId $command"
        @($keyedCommand, $keyedCommand) | docker compose -f $composeFile exec -T redpanda rpk topic produce --allow-auto-topic-creation -f '%k %v\n' $topic
        if ($LASTEXITCODE -ne 0) {
            throw 'Redpanda rejected the notification fixture.'
        }
        $bytes = [byte[]]::new(8192)
        $buffer = [System.ArraySegment[byte]]::new($bytes)
        $message = [System.IO.MemoryStream]::new()
        try {
            do {
                $frame = $socket.ReceiveAsync($buffer, $deadline.Token).GetAwaiter().GetResult()
                if ($frame.MessageType -ne [System.Net.WebSockets.WebSocketMessageType]::Text) {
                    throw 'Expected a WebSocket notification text frame.'
                }
                $message.Write($bytes, 0, $frame.Count)
            } until ($frame.EndOfMessage)
            $live = [System.Text.Encoding]::UTF8.GetString($message.ToArray()) | ConvertFrom-Json
        } finally {
            $message.Dispose()
        }
    } finally {
        $socket.Dispose()
        $deadline.Dispose()
    }
    if ($live.type -ne 'notification.created' -or $live.notification.title -ne $title) {
        throw 'The event received via WebSocket did not match the Kafka command.'
    }

    $inbox = Invoke-RestMethod $inboxUrl -Headers $headers -TimeoutSec 5
    $unread = Invoke-RestMethod "$inboxUrl/unread-count" -Headers $headers -TimeoutSec 5
    if (@($inbox.items).Count -ne 1 -or $inbox.items[0].id -ne $live.notification.id -or $unread.unread_count -ne 1) {
        throw 'Recipient inbox differs from the WebSocket notification or has duplicate entries.'
    }
    $readUrl = "$inboxUrl/$($live.notification.id)/read"
    $otherInbox = Invoke-RestMethod $inboxUrl -Headers $otherHeaders -TimeoutSec 5
    $crossUser = Invoke-WebRequest $readUrl -Method Patch -Headers $otherHeaders -SkipHttpErrorCheck -TimeoutSec 5
    if (@($otherInbox.items).Count -ne 0 -or $crossUser.StatusCode -ne 404) {
        throw 'Notification ownership check failed.'
    }
    $first = Invoke-RestMethod $readUrl -Method Patch -Headers $headers -TimeoutSec 5
    $second = Invoke-RestMethod $readUrl -Method Patch -Headers $headers -TimeoutSec 5
    $unread = Invoke-RestMethod "$inboxUrl/unread-count" -Headers $headers -TimeoutSec 5
    if (!$first.is_read -or !$first.read_at -or $first.read_at -ne $second.read_at -or $unread.unread_count -ne 0) {
        throw 'Notification read state is incorrect or not idempotent.'
    }
    Write-Host 'OK Kafka to notification inbox and WebSocket through Traefik, user isolation and read state'
}
