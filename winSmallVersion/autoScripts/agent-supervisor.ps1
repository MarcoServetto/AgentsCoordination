$ErrorActionPreference = 'Stop'
$scheduleFile = Join-Path $PSScriptRoot 'scheduledTasks.txt'
$cleanup = Join-Path $PSScriptRoot 'cleanup-watchdog.ps1'
$sessDir = Join-Path $env:USERPROFILE '.claude\sessions'
$timersDir = 'C:\data\timers'
New-Item -ItemType Directory -Force -Path $timersDir | Out-Null

function send($agentName, $msg) {
  $live = Get-ChildItem -LiteralPath $sessDir -Filter '*.json' | ForEach-Object {
    $info = Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json
    if (-not $info.messagingSocketPath) { return }
    if (-not $info.procStart) { return }
    $proc = Get-Process -Id $info.pid -ErrorAction SilentlyContinue
    if (-not $proc) { return }
    if ($proc.StartTime.ToFileTimeUtc() -ne [int64]$info.procStart) { return }
    $info
  }
  $match = @($live | Where-Object { $_.name -eq $agentName })
  if ($match.Count -ne 1) { throw "expected exactly one live session named '$agentName', found $($match.Count)" }
  $target = $match[0]
  $keyFile = Get-ChildItem -LiteralPath $sessDir -Filter "$($target.pid).*.key" | Select-Object -First 1
  $token = (Get-Content -LiteralPath $keyFile.FullName -Raw | ConvertFrom-Json).peerToken
  $auth = @{ type = 'auth'; token = $token } | ConvertTo-Json -Compress
  $user = @{ type = 'user'; message = @{ role = 'user'; content = $msg } } | ConvertTo-Json -Compress
  $pipe = New-Object System.IO.Pipes.NamedPipeClientStream '.', ($target.messagingSocketPath -replace '^\\\\\.\\pipe\\', ''), ([System.IO.Pipes.PipeDirection]::InOut)
  try {
    $pipe.Connect(5000)
    $writer = New-Object System.IO.StreamWriter $pipe
    $writer.NewLine = "`n"
    $writer.WriteLine($auth)
    $writer.WriteLine($user)
    $writer.Flush()
  } finally {
    $pipe.Dispose()
  }
}

function clearSession($agentName) {
  Get-ChildItem -LiteralPath $sessDir -Filter '*.json' -ErrorAction SilentlyContinue | ForEach-Object {
    $info = Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json
    if ($info.name -ne $agentName) { return }
    Remove-Item -LiteralPath $_.FullName -Force
    Get-ChildItem -LiteralPath $sessDir -Filter "$($info.pid).*.key" | Remove-Item -Force
  }
}

function start_agent($agentName, $workDir) {
  Remove-Item -LiteralPath (Join-Path $workDir '.claude\scheduled_tasks.lock') -Force -ErrorAction SilentlyContinue
  clearSession $agentName
  Start-Process -FilePath 'claude' -ArgumentList "--remote-control $agentName -n $agentName --continue" -WorkingDirectory $workDir -WindowStyle Hidden
}

function check_action($last, $now) {
  if (-not (Test-Path -LiteralPath $scheduleFile)) {
    send 'winSmallCoordinator' 'scheduler_failed'
    return $false
  }
  foreach ($line in Get-Content -LiteralPath $scheduleFile) {
    if (-not $line.Trim()) { continue }
    $parts = $line -split ',' | ForEach-Object { $_.Trim() }
    $time = [datetime]::ParseExact($parts[0], 'HH:mm', $null)
    $scheduled = $now.Date.AddHours($time.Hour).AddMinutes($time.Minute)
    if ($scheduled -gt $last -and $scheduled -le $now) { send $parts[1] $parts[2] }
  }
  return $true
}

function check_timers() {
  foreach ($timer in Get-ChildItem -LiteralPath $timersDir -File) {
    $agentName, $id, $start, $deadline, $label = $timer.Name -split '_', 5
    $proc = Get-Process -Id $id -ErrorAction SilentlyContinue
    if (-not ($proc -and $proc.StartTime.ToFileTimeUtc() -eq [int64]$start)) {
      send $agentName "timer ${label}: the job ended"
      Remove-Item -LiteralPath $timer.FullName
      continue
    }
    if ((Get-Date) -lt [datetime]::ParseExact($deadline, 'yyyyMMddHHmm', $null)) { continue }
    taskkill /T /F /PID $id | Out-Null
    send $agentName "timer ${label}: the deadline is reached, the job and the processes it started are killed"
    Remove-Item -LiteralPath $timer.FullName
  }
}

Register-ObjectEvent -InputObject ([Microsoft.Win32.SystemEvents]) -EventName SessionEnding -Action {
  'winSmall1', 'winSmall2', 'winSmall3', 'winSmallCoordinator' | ForEach-Object { clearSession $_ }
} | Out-Null

while ($true) {
  try {
    (New-Object Net.Sockets.TcpClient('api.anthropic.com', 443)).Dispose()
    break
  } catch {
    Start-Sleep -Seconds 5
  }
}

start_agent 'winSmall1' 'C:\data\fearlessBranch1'
start_agent 'winSmall2' 'C:\data\fearlessBranch2'
start_agent 'winSmall3' 'C:\data\fearlessBranch3'
start_agent 'winSmallCoordinator' 'C:\data\winSmallCoordinator'

Start-Sleep -Seconds 60

$last = Get-Date
$lastCleanup = $last
try {
  while ($true) {
    $now = Get-Date
    if (-not (check_action $last $now)) { break }
    $last = $now
    check_timers
    if (($now - $lastCleanup).TotalHours -ge 1) {
      $lastCleanup = $now
      & $cleanup
    }
    Start-Sleep -Seconds 60
  }
} catch { #any crash anywhere makes it all stop
  send 'winSmallCoordinator' 'scheduler_failed'
}
