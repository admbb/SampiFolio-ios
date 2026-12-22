# Read-only check for AGENTS.md thin-entry line budget and local Markdown links.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$agentsPath = Join-Path $root 'AGENTS.md'
$agentsLines = (Get-Content -LiteralPath $agentsPath).Count
if ($agentsLines -gt 30) {
    Write-Error "AGENTS.md exceeds 30-line thin-entry budget: $agentsLines lines"
    exit 1
}

$docs = @($agentsPath, (Join-Path $root 'README.md'))
foreach ($sub in @('agent', 'docs')) {
    $dir = Join-Path $root $sub
    if (Test-Path -LiteralPath $dir) {
        $docs += @(Get-ChildItem -LiteralPath $dir -Recurse -File -Filter '*.md' | ForEach-Object { $_.FullName })
    }
}

$failures = [System.Collections.Generic.List[string]]::new()
$links = 0
foreach ($doc in $docs) {
    $content = [System.IO.File]::ReadAllText($doc)
    foreach ($match in [regex]::Matches($content, '(?<!\!)\[[^\]]+\]\((?<target>[^)]+)\)')) {
        $target = $match.Groups['target'].Value.Trim()
        if ($target -match '^(https?://|mailto:|#)') { continue }
        $relative = ($target -split '#', 2)[0].Trim('<', '>')
        if ([string]::IsNullOrWhiteSpace($relative)) { continue }
        $links++
        $relative = [uri]::UnescapeDataString($relative)
        $resolved = Join-Path (Split-Path -Parent $doc) $relative
        if (-not (Test-Path -LiteralPath $resolved)) {
            $failures.Add("$doc -> $target")
        }
    }
}

if ($failures.Count -gt 0) {
    $failures | ForEach-Object { Write-Error "Missing link: $_" -ErrorAction Continue }
    exit 1
}

Write-Output "Agent navigation OK: AGENTS.md=$agentsLines lines, $($docs.Count) files, $links local links checked."
