<#
.SYNOPSIS
  Convenience HF Hub search (Windows / PowerShell port of hf_search.sh)
.DESCRIPTION
  Usage: hf_search.ps1 datasets|models <query> [limit]
  Prints top hits as JSON (id, downloads, likes).
#>
param(
  [string]$Kind = "datasets",
  [Parameter(Mandatory = $true)][string]$Query,
  [int]$Limit = 5
)

$ErrorActionPreference = "Stop"

if ($Kind -ne "datasets" -and $Kind -ne "models") {
  [Console]::Error.WriteLine("first arg must be 'datasets' or 'models'")
  exit 2
}

$encoded = [System.Uri]::EscapeDataString($Query)
$url = "https://huggingface.co/api/$Kind`?search=$encoded&limit=$Limit"

try {
  $resp = Invoke-RestMethod -Uri $url -TimeoutSec 15
} catch {
  [Console]::Error.WriteLine("hf_search.ps1: request failed: $($_.Exception.Message)")
  exit 1
}

$resp | ForEach-Object {
  [pscustomobject]@{ id = $_.id; downloads = $_.downloads; likes = $_.likes }
} | ConvertTo-Json -Depth 3
