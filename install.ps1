<#
.SYNOPSIS
  One-command installer for the ml-intern Claude Code skill (Windows / PowerShell port of install.sh).
.DESCRIPTION
  Usage:
    irm https://raw.githubusercontent.com/AlexWortega/claude-ml-intern-skill/main/install.ps1 | iex
    $env:TARGET="codex"; irm https://raw.githubusercontent.com/AlexWortega/claude-ml-intern-skill/main/install.ps1 | iex

  TARGET selects the install destination: claude | codex | <custom-path>
#>
$ErrorActionPreference = "Stop"

$Repo = "https://github.com/AlexWortega/claude-ml-intern-skill"
$Target = if ($env:TARGET) { $env:TARGET } else { "claude" }

switch -Regex ($Target) {
  '^claude$' { $Dest = Join-Path $HOME ".claude\skills\ml-intern" }
  '^codex$'  { $Dest = Join-Path $HOME ".codex\prompts\ml-intern" }
  '^([A-Za-z]:[\\/]|[\\/]|\.\.?[\\/])' { $Dest = $Target }   # absolute or relative path
  default    { $Dest = Join-Path $HOME ".claude\skills\$Target" }
}

$parent = Split-Path -Parent $Dest
if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }

if (Test-Path (Join-Path $Dest ".git")) {
  Write-Host "[ml-intern] already installed at $Dest — pulling latest"
  git -C $Dest pull --ff-only
} else {
  Write-Host "[ml-intern] cloning into $Dest"
  git clone --depth 1 $Repo $Dest
}

$envFile = Join-Path $Dest ".env"
if (-not (Test-Path $envFile)) {
  Copy-Item (Join-Path $Dest ".env.example") $envFile
  Write-Host "[ml-intern] wrote starter $envFile — fill in HF_TOKEN, TG_BOT_TOKEN, SLACK_* as needed"
}

Write-Host @"

[ml-intern] installed at: $Dest

Next:
  1. Fill secrets in $envFile (HF_TOKEN minimum; TG/Slack optional)
  2. Open any ``claude`` session (Claude Code) and just describe an ML task,
     or invoke explicitly with /ml-intern <task>.

Examples:
  /ml-intern implement DeepSeek-V3 at ~100M params, train 100 steps on TinyStories
  /ml-intern fine-tune Qwen2.5-0.5B-Instruct on samsum, report ROUGE
  /ml-intern reproduce the LayerNorm paper at GPT-2 scale

Source: $Repo
"@
