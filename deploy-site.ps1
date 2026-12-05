# Build site/ at a commit and upload it to the Cloudflare Pages project fcpm-new (fcpublicmedia.org).
# Windows PowerShell 5.1 or PowerShell 7; deploy-site is the same for Linux, macOS and Git Bash.
#
#   powershell -ExecutionPolicy Bypass -File .\deploy-site.ps1            build HEAD, check it, upload it as production
#   powershell -ExecutionPolicy Bypass -File .\deploy-site.ps1 -Build     build and check only; keep the copy and say where
#   powershell -ExecutionPolicy Bypass -File .\deploy-site.ps1 -Rev <commit>
#
# Needs Git, Ruby with jekyll, Python 3 (or $env:PYTHON), Node 22+, and $env:CLOUDFLARE_API_TOKEN for the upload.

param(
  [switch]$Build,
  [string]$Rev = $(if ($env:FCPM_DEPLOY_REV) { $env:FCPM_DEPLOY_REV } else { 'HEAD' })
)
$ErrorActionPreference = 'Stop'

function Step {
  param([string]$Exe, [string[]]$Arguments)
  & $Exe @Arguments | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "$Exe $($Arguments -join ' ') exited $LASTEXITCODE" }
}

function Find-Python {
  if ($env:PYTHON) { return @($env:PYTHON) }
  if (Get-Command py -ErrorAction SilentlyContinue) { return @('py', '-3') }
  $uv = Get-Command uv -ErrorAction SilentlyContinue
  if ($uv) { return @($uv.Source, 'run', '--no-project', '--python', '3.12', 'python') }
  $winget = Join-Path "$env:LOCALAPPDATA" 'Microsoft\WinGet\Links\uv.exe'
  if (Test-Path $winget) { return @($winget, 'run', '--no-project', '--python', '3.12', 'python') }
  return @('python')
}

function Py {
  param([string[]]$Arguments)
  $python = @(Find-Python)
  $rest = @()
  if ($python.Count -gt 1) { $rest = @($python[1..($python.Count - 1)]) }
  & $python[0] @($rest + $Arguments) | Out-Host
  return $LASTEXITCODE
}

function Deploy {
  param([string]$Copy)
  Push-Location (Join-Path $Copy 'site')
  try {
    $short = (& git rev-parse --short HEAD).Trim()
    Set-Content -Path '_revision.yml' -Value "revision: $short" -Encoding Ascii
    $env:JEKYLL_ENV = 'production'
    Step 'ruby' @('-S', 'jekyll', 'build', '--quiet', '--config', '_config.yml,_revision.yml')
    foreach ($check in 'bin/test_nothing_internal_is_published.py', 'bin/test_site_runs_no_code.py') {
      if ((Py @($check)) -ne 0) { throw "$check failed" }
    }
    if ((Py @('bin/tanks_live.py', '_site')) -ne 0) {
      if (-not $Build) {
        Write-Host 'deploy-site: not uploading. Deploy the site-worker first, then run this again.'
        return 1
      }
      Write-Host 'deploy-site: a deploy would stop here (above).'
    }
  } finally {
    Remove-Item Env:JEKYLL_ENV -ErrorAction SilentlyContinue
    Pop-Location
  }
  if ($Build) {
    Write-Host "built: $(Join-Path $Copy 'site\_site') (remove with: git worktree remove --force $Copy)"
    return 0
  }

  if (-not $env:CLOUDFLARE_API_TOKEN) { throw 'set CLOUDFLARE_API_TOKEN to a token that can edit Cloudflare Pages' }
  Push-Location $Copy
  try {
    $said = (& git log -1 --format=%s) -replace '["&|<>^%!]', ''
    $hash = (& git rev-parse HEAD).Trim()
    Step 'npx' @('--yes', 'wrangler@4', 'pages', 'deploy', 'site/_site',
      '--project-name', 'fcpm-new', '--branch', 'main',
      '--commit-hash', $hash, '--commit-message', $said, '--commit-dirty=false')
  } finally {
    Pop-Location
  }
  return 0
}

$root = $PSScriptRoot
$copy = Join-Path ([IO.Path]::GetTempPath()) ("site-deploy-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
Step 'git' @('-C', $root, 'worktree', 'add', '--quiet', '--detach', $copy, $Rev)
$code = 1
try {
  $code = Deploy $copy
} finally {
  if (-not $Build) { & git -C $root worktree remove --force $copy }
}
exit $code
