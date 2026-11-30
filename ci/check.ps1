# CI checks for AI Quota Tray - Windows PowerShell 5.1 + .NET Framework 4.
# Called by .github/workflows/ci.yml on a windows-latest runner.
# Keep this file ASCII-only: Windows PowerShell 5.1 reads a UTF-8 file without a
# BOM with the system code page, so non-ASCII text there can break parsing.
#
# Steps:
#   1. Parse every .ps1 with the PowerShell 5.1 parser.
#   2. PSScriptAnalyzer - only Error-severity findings fail the build.
#   3. Build AIQuotaTray.exe and hiddenrun.exe with csc, the same way install.ps1 does.
#   4. Smoke test hiddenrun.exe (arguments, stdout and exit code passed through).
#   5. Package AIQuotaTray.zip for the artifact upload.

$ErrorActionPreference = 'Stop'

function Fail([string]$message) {
    Write-Host "::error::$message"
    exit 1
}

$root = $env:GITHUB_WORKSPACE
if (-not $root) { $root = (Get-Location).Path }
Set-Location -LiteralPath $root

Write-Host '== environment =='
$PSVersionTable | Out-String | Write-Host
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc)) { Fail "csc.exe not found: $csc" }
"csc: $csc" | Write-Host

Write-Host '== 1. PowerShell syntax check (PowerShell 5.1 parser) =='
$files = @(Get-ChildItem -Path $root -Filter *.ps1 -Recurse -File | Sort-Object FullName)
if ($files.Count -eq 0) { Fail 'No .ps1 files found.' }
$parseFailed = 0
foreach ($f in $files) {
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
    if ($errors -and $errors.Count -gt 0) {
        $parseFailed++
        Write-Host "::error file=$($f.Name)::$($errors.Count) parse error(s)"
        foreach ($e in $errors) {
            Write-Host ("  {0}:{1}  {2}" -f $e.Extent.StartLineNumber, $e.Extent.StartColumnNumber, $e.Message)
        }
    } else {
        Write-Host ("OK    {0}  ({1} tokens)" -f $f.Name, $tokens.Count)
    }
}
if ($parseFailed -gt 0) { Fail "PowerShell syntax check failed in $parseFailed file(s)." }

Write-Host '== 2. PSScriptAnalyzer (errors only) =='
if (-not (Get-Module -ListAvailable -Name PSScriptAnalyzer)) {
    Install-Module PSScriptAnalyzer -Scope CurrentUser -Force -AllowClobber
}
Import-Module PSScriptAnalyzer
"PSScriptAnalyzer " + (Get-Module PSScriptAnalyzer).Version | Write-Host

$analyzerErrors = @(Invoke-ScriptAnalyzer -Path $root -Recurse -Severity Error)
$analyzerAll = @(Invoke-ScriptAnalyzer -Path $root -Recurse)
if ($analyzerErrors.Count -gt 0) {
    $analyzerErrors | Format-Table RuleName, ScriptName, Line, Message -AutoSize -Wrap | Out-String -Width 200 | Write-Host
    Fail "PSScriptAnalyzer found $($analyzerErrors.Count) error(s)."
}
"PSScriptAnalyzer: 0 errors, $($analyzerAll.Count) warning/information finding(s) (build continues)" | Write-Host

Write-Host '== 3. Build AIQuotaTray.exe and hiddenrun.exe (csc, .NET Framework 4) =='
$gac = Join-Path $env:WINDIR 'Microsoft.NET\assembly\GAC_MSIL\System.Management.Automation'
$sma = Get-ChildItem -Path $gac -Recurse -Filter System.Management.Automation.dll | Select-Object -First 1
if (-not $sma) { Fail "System.Management.Automation.dll not found under $gac" }
"reference: $($sma.FullName)" | Write-Host

$trayArgs = @('/nologo', '/target:winexe', '/out:AIQuotaTray.exe', "/reference:$($sma.FullName)")
if (Test-Path -LiteralPath 'ai_quota.ico') { $trayArgs += '/win32icon:ai_quota.ico' }
$trayArgs += 'AIQuotaTray.cs'
& $csc @trayArgs
if ($LASTEXITCODE -ne 0) { Fail "AIQuotaTray.cs build failed (csc exit $LASTEXITCODE)" }

& $csc /nologo /target:winexe /out:hiddenrun.exe hiddenrun.cs
if ($LASTEXITCODE -ne 0) { Fail "hiddenrun.cs build failed (csc exit $LASTEXITCODE)" }

foreach ($exe in @('AIQuotaTray.exe', 'hiddenrun.exe')) {
    if (-not (Test-Path -LiteralPath $exe)) { Fail "$exe was not produced." }
    Get-Item -LiteralPath $exe | Select-Object Name, Length | Format-Table -AutoSize | Out-String | Write-Host
}

Write-Host '== 4. Smoke test hiddenrun.exe =='
# The app starts hiddenrun.exe through System.Diagnostics.Process with redirected
# stdout/stderr and reads ExitCode. PowerShell itself does not wait for a
# GUI-subsystem exe (hiddenrun.exe is built as /target:winexe), so calling it with
# '&' leaves $LASTEXITCODE unchanged and captures no output. Use the same way the
# app does.
$smokePsi = New-Object System.Diagnostics.ProcessStartInfo
$smokePsi.FileName = (Join-Path $root 'hiddenrun.exe')
$smokePsi.Arguments = 'cmd /c "echo hidden-run-ok& exit 7"'
$smokePsi.WorkingDirectory = $env:TEMP
$smokePsi.UseShellExecute = $false
$smokePsi.CreateNoWindow = $true
$smokePsi.RedirectStandardOutput = $true
$smokePsi.RedirectStandardError = $true
$smokeProc = [System.Diagnostics.Process]::Start($smokePsi)
$smokeErrTask = $smokeProc.StandardError.ReadToEndAsync()
$smokeOut = $smokeProc.StandardOutput.ReadToEnd()
if (-not $smokeProc.WaitForExit(30000)) { $smokeProc.Kill(); Fail 'hiddenrun.exe did not finish within 30 seconds.' }
$smokeCode = $smokeProc.ExitCode
$smokeErr = $smokeErrTask.Result
"stdout: $smokeOut" | Write-Host
if ($smokeErr) { "stderr: $smokeErr" | Write-Host }
"exit code: $smokeCode" | Write-Host
if ($smokeCode -ne 7) { Fail "hiddenrun.exe did not pass the exit code through (expected 7, got $smokeCode)" }
if ("$smokeOut" -notmatch 'hidden-run-ok') { Fail 'hiddenrun.exe did not pass stdout through.' }

Write-Host '== 5. Package AIQuotaTray.zip =='
$items = @(
    'AIQuotaTray.exe', 'hiddenrun.exe',
    'AIQuotaTray.ps1', 'AIQuotaTray.cs', 'codex_usage.ps1', 'hiddenrun.cs',
    'install.cmd', 'install.ps1', 'start.cmd',
    'ai_quota.ico', 'make_icon.ps1',
    'README.md', 'README.en.md', 'LICENSE', 'docs'
) | Where-Object { Test-Path -LiteralPath $_ }
Compress-Archive -Path $items -DestinationPath AIQuotaTray.zip -Force
Get-Item AIQuotaTray.zip | Select-Object Name, Length | Format-Table -AutoSize | Out-String | Write-Host

Write-Host 'All checks passed.'
exit 0
