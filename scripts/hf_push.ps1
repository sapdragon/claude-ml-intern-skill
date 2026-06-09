<#
.SYNOPSIS
  Push an ml-intern run to the HF Hub as a model repo (Windows / PowerShell port of hf_push.sh).
.DESCRIPTION
  Usage: hf_push.ps1 <run-dir> <slug>

  Requires HF_TOKEN in env or .env (sibling of this script's parent dir).
  Optional: HF_USER override (else huggingface_hub whoami).
  Optional: ML_TOKENIZER / ML_PROMPT env to override load_test.py defaults.
#>
param(
  [Parameter(Mandatory = $true)][string]$RunDir,
  [Parameter(Mandatory = $true)][string]$Slug
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path -PathType Container $RunDir)) {
  [Console]::Error.WriteLine("hf_push: run dir not found: $RunDir")
  exit 2
}

# Resolve a python launcher.
$py = $null
foreach ($cand in @("python", "python3", "py")) {
  if (Get-Command $cand -ErrorAction SilentlyContinue) { $py = $cand; break }
}
if (-not $py) {
  [Console]::Error.WriteLine("hf_push: no python interpreter found (tried python, python3, py)")
  exit 9
}

# Source skill .env if present.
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
    if ($val.Length -ge 2 -and (($val.StartsWith('"') -and $val.EndsWith('"')) -or ($val.StartsWith("'") -and $val.EndsWith("'")))) {
      $val = $val.Substring(1, $val.Length - 2)
    }
    Set-Item -Path "Env:$key" -Value $val
  }
}

# Resolve HF_TOKEN: env / .env, then cached cli token.
if (-not $env:HF_TOKEN) {
  $cached = Join-Path $HOME ".cache\huggingface\token"
  if (Test-Path $cached) { $env:HF_TOKEN = (Get-Content $cached -Raw).Trim() }
}
if (-not $env:HF_TOKEN) {
  [Console]::Error.WriteLine("hf_push: HF_TOKEN not set (env, $envFile, or huggingface-cli login). Aborting.")
  exit 3
}

# Resolve HF_USER.
if (-not $env:HF_USER) {
  $env:HF_TOKEN_FOR_PY = $env:HF_TOKEN
  $whoami = & $py -c "import os; from huggingface_hub import HfApi; print(HfApi(token=os.environ['HF_TOKEN_FOR_PY']).whoami()['name'])" 2>$null
  if ($LASTEXITCODE -eq 0 -and $whoami) { $env:HF_USER = $whoami.Trim() }
}
if (-not $env:HF_USER) {
  [Console]::Error.WriteLine("hf_push: could not resolve HF user. Set HF_USER or fix HF_TOKEN.")
  exit 4
}

$stamp = Get-Date -Format "yyyyMMdd-HHmm"
$baseRepo = "$($env:HF_USER)/ml-intern-$Slug-$stamp"

# Create temp staging dir.
$stage = Join-Path ([System.IO.Path]::GetTempPath()) ("ml-intern-" + [System.Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $stage | Out-Null

try {
  # --- Stage build (Python reads ML_* env vars; identical logic to hf_push.sh) ---
  $env:ML_RUN_DIR    = (Resolve-Path $RunDir).Path
  $env:ML_STAGE      = $stage
  $env:ML_SLUG       = $Slug
  $env:ML_HF_USER    = $env:HF_USER
  $env:ML_SCRIPT_DIR = $scriptDir
  if (-not $env:ML_TOKENIZER) { $env:ML_TOKENIZER = "gpt2" }
  if (-not $env:ML_PROMPT)    { $env:ML_PROMPT = "Once upon a time," }

  $stagePy = @'
import os, json, glob, dataclasses
from pathlib import Path

run = Path(os.environ["ML_RUN_DIR"])
stage = Path(os.environ["ML_STAGE"])
slug = os.environ["ML_SLUG"]
hf_user = os.environ["ML_HF_USER"]

import torch
try:
    from safetensors.torch import save_file
except Exception as e:
    print(f"hf_push: safetensors not installed: {e}", flush=True)
    raise SystemExit(5)

# pick ckpt: best per RESULTS.md > newest
ckpts = sorted(glob.glob(str(run / "ckpts" / "*.pt")))
if not ckpts:
    print("hf_push: no ckpts/*.pt found", flush=True); raise SystemExit(6)
best = None
results = run / "RESULTS.md"
if results.exists():
    for line in results.read_text().splitlines():
        if "ckpt_best_path" in line:
            cand = line.split("|")[-2].strip()
            if cand and (run / cand).exists():
                best = str(run / cand); break
if best is None:
    best = ckpts[-1]
print(f"hf_push: using ckpt {best}", flush=True)

state = torch.load(best, map_location="cpu", weights_only=False)
sd = state.get("model", state) if isinstance(state, dict) else state
sd = {k: v.contiguous() for k, v in sd.items() if hasattr(v, "shape")}
save_file(sd, str(stage / "model.safetensors"))
print(f"hf_push: wrote model.safetensors ({len(sd)} tensors)", flush=True)

model_py = run / "model.py"
model_class_name = None
if model_py.exists():
    (stage / "model.py").write_text(model_py.read_text())
    try:
        import importlib.util
        spec = importlib.util.spec_from_file_location("_mlintern_model", str(model_py))
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        cfg_cls = next((getattr(mod, n) for n in dir(mod) if n.endswith("Config") and dataclasses.is_dataclass(getattr(mod, n))), None)
        if cfg_cls is not None:
            d = dataclasses.asdict(cfg_cls())
            model_class_name = cfg_cls.__name__.replace("Config", "")
            d["_model_class"] = model_class_name
            (stage / "config.json").write_text(json.dumps(d, indent=2, default=str))
            print(f"hf_push: wrote config.json (class={model_class_name})", flush=True)
    except Exception as e:
        print(f"hf_push: could not synthesize config.json: {e}", flush=True)

# reproducibility bundle
for name in ["RESULTS.md", "VERIFY.md", "TASK.md", "PLAN.md", "RESEARCH.md",
             "DEBUG.md", "gen_samples.log", "train.log", "eval.log",
             "train.py", "train_v2.py", "train_full.py", "generate.py"]:
    src = run / name
    if src.exists():
        try:
            (stage / name).write_text(src.read_text(errors="replace"))
        except Exception:
            pass

for tk in ["tokenizer.json", "tokenizer_config.json", "special_tokens_map.json", "vocab.json", "merges.txt"]:
    src = run / tk
    if src.exists():
        try:
            (stage / tk).write_text(src.read_text(errors="replace"))
        except Exception:
            pass

# generate model card
metrics = results.read_text() if results.exists() else "(training still in progress — see train.log + eval.log)"
gen = ""
gs = run / "gen_samples.log"
if gs.exists():
    for line in gs.read_text().splitlines():
        if line.startswith("OUTPUT:"):
            gen = line[len("OUTPUT:"):].strip().strip("'\"")
            break

card_md = (
    "---\n"
    "library_name: transformers\n"
    "tags:\n"
    "- ml-intern\n"
    "- pretraining\n"
    "license: apache-2.0\n"
    "---\n\n"
    f"# ml-intern run: {slug}\n\n"
    "Trained autonomously by the [ml-intern Claude Code skill](https://github.com/AlexWortega/claude-ml-intern-skill).\n\n"
    "## Sample generation\n\n"
    f"> {gen[:500] if gen else '(no gen sample found)'}\n\n"
    "## Run metrics\n\n"
    f"{metrics}\n\n"
    "## Reproducibility\n\n"
    "The full source (model.py, training script, train.log, eval.log, VERIFY.md, RESEARCH.md, DEBUG.md, gen_samples.log) is bundled in this repo.\n"
)
(stage / "README.md").write_text(card_md)

# Templated load_test.py — substitute REPO, MODEL_CLASS, TOKENIZER, PROMPT
import os as _os
script_dir = Path(_os.environ.get("ML_SCRIPT_DIR", "."))
tpl_path = script_dir / "load_test.py.tpl"
if tpl_path.exists() and model_class_name:
    tok_guess = "gpt2"  # safe default; the skill should override via env when known
    prompt_guess = "Once upon a time,"
    body = tpl_path.read_text() \
        .replace("__REPO__", f"{hf_user}/__REPO_FULL__") \
        .replace("__MODEL_CLASS__", model_class_name) \
        .replace("__TOKENIZER__", _os.environ.get("ML_TOKENIZER", tok_guess)) \
        .replace("__PROMPT__", _os.environ.get("ML_PROMPT", prompt_guess))
    # __REPO_FULL__ stays as a placeholder; it's stamped to the real repo name
    # AFTER create_repo succeeds (which may pick a -2 / -3 suffix on collisions).
    (stage / "load_test.py").write_text(body)
    print("hf_push: staged load_test.py", flush=True)

print("hf_push: stage ready", flush=True)
'@

  $stagePy | & $py -
  if ($LASTEXITCODE -ne 0) {
    [Console]::Error.WriteLine("hf_push: staging failed")
    exit 7
  }

  # --- Create repo + (re-stamp load_test.py) + upload ---
  $env:ML_BASE = $baseRepo

  $uploadPy = @'
import os, sys
from pathlib import Path
from huggingface_hub import HfApi, create_repo, upload_folder

token = os.environ["HF_TOKEN"]
base  = os.environ["ML_BASE"]
stage = Path(os.environ["ML_STAGE"])
api   = HfApi(token=token)
repo_id = base
for suffix in ["", "-2", "-3", "-4", "-5"]:
    cand = base + suffix
    try:
        create_repo(cand, token=token, repo_type="model", private=False, exist_ok=False)
        repo_id = cand
        break
    except Exception as e:
        msg = str(e)
        if "already created this model repo" in msg or "You already created" in msg or "409" in msg:
            continue
        raise

# stamp the real repo id into load_test.py (placeholder __REPO_FULL__)
lt = stage / "load_test.py"
if lt.exists():
    lt.write_text(lt.read_text().replace("__REPO_FULL__", repo_id.split("/", 1)[-1]))

try:
    upload_folder(folder_path=str(stage), repo_id=repo_id, repo_type="model",
                  commit_message="ml-intern: initial upload", token=token)
except Exception as e:
    print(f"upload_folder failed, retrying with upload_large_folder: {e}", file=sys.stderr, flush=True)
    try:
        api.upload_large_folder(folder_path=str(stage), repo_id=repo_id, repo_type="model")
    except Exception as e2:
        print(f"upload_large_folder also failed: {e2}", file=sys.stderr, flush=True)
        raise
print(repo_id)
'@

  $out = $uploadPy | & $py -
  if ($LASTEXITCODE -ne 0 -or -not $out) {
    [Console]::Error.WriteLine("hf_push: upload failed")
    exit 8
  }

  $repoId = ($out | Select-Object -Last 1).Trim()
  $url = "https://huggingface.co/$repoId"
  Set-Content -Path (Join-Path $RunDir "PUBLISHED.md") -Value $url -NoNewline
  Write-Output $url
}
finally {
  if (Test-Path $stage) { Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue }
}
