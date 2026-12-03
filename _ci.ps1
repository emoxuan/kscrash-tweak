$ErrorActionPreference = "SilentlyContinue"
$in = "protocol=https`nhost=github.com`n`n"
$out = $in | git credential fill 2>$null
$tok = ($out -split "`n" | Where-Object { $_ -match "^password=" }) -replace "^password=", ""
$h = @{ Authorization = "token $tok"; "User-Agent" = "dsh"; "Accept" = "application/vnd.github+json" }
$repo = "emoxuan/kscrash-tweak"
$sha = "656aa4e"
$deadline = (Get-Date).AddHours(1)
$tries = 0
while ((Get-Date) -lt $deadline -and $tries -lt 12) {
    $r = Invoke-RestMethod "https://api.github.com/repos/$repo/actions/runs?per_page=6" -Headers $h -TimeoutSec 30
    $run = $r.workflow_runs | Where-Object { $_.head_sha -like "$sha*" } | Select-Object -First 1
    if (-not $run) { "等 run…"; Start-Sleep -Seconds 30; $tries++; continue }
    "run $($run.id) $($run.status)"
    $waited = 0
    while ($run.status -ne "completed" -and $waited -lt 1800) {
        Start-Sleep -Seconds 30
        $waited += 30
        $run = Invoke-RestMethod "https://api.github.com/repos/$repo/actions/runs/$($run.id)" -Headers $h -TimeoutSec 25
    }
    "-> $($run.conclusion) (attempt $($run.run_attempt))"
    if ($run.conclusion -eq "success") { "BUILD OK"; break }
    $jobs = Invoke-RestMethod $run.jobs_url -Headers $h -TimeoutSec 25
    $qt = $false
    foreach ($j in $jobs.jobs) {
        if ($j.conclusion -eq "cancelled" -and -not $j.runner_name -and $j.steps.Count -eq 0) { $qt = $true }
    }
    if ($qt) {
        $tries++
        "排队超时，重跑 $tries"
        Invoke-WebRequest "https://api.github.com/repos/$repo/actions/runs/$($run.id)/rerun" -Method POST -Headers $h -Body '{"enable_debug_logging":false}' -ContentType "application/json" -TimeoutSec 30 -UseBasicParsing | Out-Null
        Start-Sleep -Seconds 90
        continue
    }
    "失败："
    foreach ($j in $jobs.jobs) {
        "  job $($j.name): $($j.conclusion)"
        foreach ($s in $j.steps) { if ($s.conclusion -eq "failure") { "    X $($s.name)" } }
    }
    break
}
