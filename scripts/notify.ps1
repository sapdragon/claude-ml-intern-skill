<#
.SYNOPSIS
  ml-intern skill notifier — Telegram + Slack (Windows / PowerShell port of notify.sh)
.DESCRIPTION
  Usage: notify.ps1 <event> "<message>"
  Graceful no-op if tokens unset. Always exits 0 so the skill never crashes on a missing webhook.
#>
param(
  [string]$Event = "event",
  [string]$Message = ""
)

$ErrorActionPreference = "Continue"

# Source .env from skill folder if present (next to this script's parent).
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$envFile = Join-Path (Split-Path -Parent $scriptDir) ".env"
if (Test-Path $envFile) {
  foreach ($line in Get-Content $envFile) {
    $t = $line.Trim()
    if ($t -eq "" -or $t.StartsWith("#")) { continue }
    $idx = $t.IndexOf("=")
    if ($idx -lt 1) { continue }
    $key = $t.Substring(0, $idx).Trim()
    $val = $t.Substring($idx + 1).Trim()
    # strip optional surrounding quotes
    if ($val.Length -ge 2 -and (($val.StartsWith('"') -and $val.EndsWith('"')) -or ($val.StartsWith("'") -and $val.EndsWith("'")))) {
      $val = $val.Substring(1, $val.Length - 2)
    }
    Set-Item -Path "Env:$key" -Value $val
  }
}

$hostShort = $env:COMPUTERNAME
if (-not $hostShort) { $hostShort = "unknown" }
$text = "[ml-intern@$hostShort] ${Event}: ${Message}"

# --- Telegram ---
if ($env:TG_BOT_TOKEN -and $env:TG_CHAT_ID) {
  try {
    $null = Invoke-RestMethod -Method Post -TimeoutSec 10 `
      -Uri "https://api.telegram.org/bot$($env:TG_BOT_TOKEN)/sendMessage" `
      -Body @{ chat_id = $env:TG_CHAT_ID; text = $text }
  } catch {
    [Console]::Error.WriteLine("notify.ps1: telegram send failed")
  }
} else {
  [Console]::Error.WriteLine("notify.ps1: TG_BOT_TOKEN/TG_CHAT_ID unset — skipping telegram")
}

# --- Slack ---
if ($env:SLACK_BOT_TOKEN -and $env:SLACK_CHANNEL_ID) {
  $payload = @{ channel = $env:SLACK_CHANNEL_ID; text = $text } | ConvertTo-Json -Compress
  try {
    $null = Invoke-RestMethod -Method Post -TimeoutSec 10 `
      -Uri "https://slack.com/api/chat.postMessage" `
      -Headers @{ Authorization = "Bearer $($env:SLACK_BOT_TOKEN)" } `
      -ContentType "application/json; charset=utf-8" `
      -Body $payload
  } catch {
    [Console]::Error.WriteLine("notify.ps1: slack send failed")
  }
} elseif ($env:SLACK_WEBHOOK_URL) {
  $payload = @{ text = $text } | ConvertTo-Json -Compress
  try {
    $null = Invoke-RestMethod -Method Post -TimeoutSec 10 `
      -Uri $env:SLACK_WEBHOOK_URL `
      -ContentType "application/json" `
      -Body $payload
  } catch {
    [Console]::Error.WriteLine("notify.ps1: slack webhook send failed")
  }
} else {
  [Console]::Error.WriteLine("notify.ps1: SLACK_BOT_TOKEN/SLACK_CHANNEL_ID and SLACK_WEBHOOK_URL unset — skipping slack")
}

exit 0
