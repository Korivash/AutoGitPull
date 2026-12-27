Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
$tool = Join-Path (Split-Path $PSScriptRoot) 'fetch.ps1'
$shell = (Get-Process -Id $PID).Path
$box = Join-Path ([System.IO.Path]::GetTempPath()) ('agp-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory $box | Out-Null
$env:GIT_CONFIG_NOSYSTEM = '1'
$env:GIT_CONFIG_GLOBAL = Join-Path $box 'gitconfig'
[System.IO.File]::WriteAllText($env:GIT_CONFIG_GLOBAL, "[user]`n name = Test`n email = test@example.com`n[init]`n defaultBranch = main`n[core]`n autocrlf = false`n[advice]`n detachedHead = false`n")
$script:bad = 0

function Git-In([string]$Where) {
    $before = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $out = & git -C $Where @args 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE; $ErrorActionPreference = $before
    if ($code -ne 0) { throw "git $args : $out" }
    $out
}
function Put([string]$Folder, [string]$Name, [string]$Text) { [System.IO.File]::WriteAllText((Join-Path $Folder $Name), $Text) }
function Look([string]$Folder, [string]$Name) { [System.IO.File]::ReadAllText((Join-Path $Folder $Name)) }
function Check([string]$What, [bool]$Good) {
    if ($Good) { Write-Host "  ok    $What" } else { Write-Host "  FAIL  $What" -ForegroundColor Red; Write-Host $script:text; $script:bad++ }
}
function Run {
    $before = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $script:text = (& $shell -NoProfile -ExecutionPolicy Bypass -File $tool @args 2>&1 | ForEach-Object { "$_" }) -join "`n"
    $script:code = $LASTEXITCODE; $ErrorActionPreference = $before
}
function New-Pair([string]$Name) {
    $online = Join-Path $box "online-$([guid]::NewGuid().ToString('N').Substring(0, 6)).git"
    $friend = Join-Path $box "friend-$([guid]::NewGuid().ToString('N').Substring(0, 6))"
    $mine = Join-Path $box $Name
    Git-In $box init -q --bare $online | Out-Null
    Git-In $box clone -q $online $friend | Out-Null
    Put $friend 'server.cfg' "one`n"; Put $friend 'readme.txt' "hello`n"; Put $friend '.gitignore' "secret.json`n"
    Git-In $friend add -A | Out-Null; Git-In $friend commit -q -m 'First' | Out-Null; Git-In $friend push -q origin main | Out-Null
    Git-In $box clone -q $online $mine | Out-Null
    [pscustomobject]@{ Mine = $mine; Friend = $friend; Online = $online }
}
function Push-File($Pair, [string]$Name, [string]$Text, [string]$Message = 'Change') {
    Put $Pair.Friend $Name $Text
    Git-In $Pair.Friend add -f -- $Name | Out-Null
    Git-In $Pair.Friend commit -q -m $Message | Out-Null
    Git-In $Pair.Friend push -q origin main | Out-Null
}
function Head($Pair) { Git-In $Pair.Mine rev-parse HEAD }

try {
    $p = New-Pair 'plain'
    Run $p.Mine
    Check 'nothing new is up to date' ($code -eq 0 -and $text -match 'up to date\s+plain')
    Push-File $p 'server.cfg' "two`n" 'Open the second door'
    Run $p.Mine
    Check 'new commits arrive' ($code -eq 0 -and $text -match 'updated\s+plain\s+1 new commit' -and (Look $p.Mine 'server.cfg') -eq "two`n")
    Check 'the commit subject is shown' ($text -match '\+ Open the second door \(Test\)')

    $p = New-Pair 'dirty'
    Put $p.Mine 'readme.txt' "my note`n"
    Push-File $p 'server.cfg' "two`n"
    Run $p.Mine
    Check 'changes in another file survive the update' ($code -eq 0 -and (Look $p.Mine 'readme.txt') -eq "my note`n" -and (Look $p.Mine 'server.cfg') -eq "two`n")
    Check 'and are still uncommitted' ((Git-In $p.Mine status --porcelain) -match 'readme.txt')

    $p = New-Pair 'overlap'
    Git-In $p.Mine config merge.autoStash true | Out-Null
    Put $p.Mine 'server.cfg' "mine`n"
    Push-File $p 'server.cfg' "two`n"
    $was = Head $p; Run $p.Mine
    Check 'a file changed on both sides is left alone' ($code -eq 1 -and $text -match 'left alone\s+overlap.*server\.cfg' -and (Look $p.Mine 'server.cfg') -eq "mine`n" -and (Head $p) -eq $was)
    Check 'nothing was stashed' (-not (Git-In $p.Mine stash list))

    $p = New-Pair 'ignored'
    Put $p.Mine 'secret.json' 'my token'
    Push-File $p 'secret.json' 'theirs'
    Run $p.Mine
    Check 'an ignored file is not replaced' ($code -eq 1 -and $text -match 'secret\.json' -and (Look $p.Mine 'secret.json') -eq 'my token')

    $p = New-Pair 'untracked'
    Put $p.Mine 'new.txt' 'mine'
    Push-File $p 'new.txt' 'theirs'
    Run $p.Mine -DryRun
    Check 'the dry run sees the same problem' ($code -eq 1 -and $text -match 'left alone\s+untracked.*new\.txt')
    Run $p.Mine
    Check 'an untracked file is not replaced' ($code -eq 1 -and (Look $p.Mine 'new.txt') -eq 'mine')

    $p = New-Pair 'both'
    Put $p.Mine 'readme.txt' "mine`n"; Git-In $p.Mine commit -q -am 'Mine' | Out-Null
    $was = Head $p
    Run $p.Mine
    Check 'unpushed commits are mentioned' ($code -eq 0 -and $text -match '1 commit here not pushed yet')
    Push-File $p 'server.cfg' "two`n"
    Run $p.Mine
    Check 'no merge commit is made' ($code -eq 1 -and $text -match '1 here, 1 online' -and (Head $p) -eq $was)

    $p = New-Pair 'look only'
    $was = Head $p
    Push-File $p 'server.cfg' "two`n" 'Look first'
    Run $p.Mine -DryRun
    Check 'a dry run shows what would come' ($code -eq 0 -and $text -match 'would update\s+look only\s+1 new commit' -and $text -match 'Look first')
    Check 'a dry run moves nothing' ((Head $p) -eq $was -and (Git-In $p.Mine rev-parse origin/main) -eq $was -and (Look $p.Mine 'server.cfg') -eq "one`n" -and -not (Test-Path (Join-Path $p.Mine '.git\FETCH_HEAD')))

    $p = New-Pair 'busy'
    Put $p.Mine '.git\MERGE_HEAD' (Head $p)
    Run $p.Mine
    Check 'a merge in progress is left alone' ($code -eq 1 -and $text -match 'left alone\s+busy')

    $p = New-Pair 'detached'
    Git-In $p.Mine checkout -q --detach | Out-Null
    Run $p.Mine
    Check 'a folder without a branch is left alone' ($code -eq 1 -and $text -match 'not on a branch')

    $p = New-Pair 'lonely'
    Git-In $p.Mine checkout -q -b idea | Out-Null
    Run $p.Mine
    Check 'a branch that is only here is left alone' ($code -eq 1 -and $text -match 'idea is not connected')

    $odd = Join-Path $box 'odd'; New-Item -ItemType Directory $odd | Out-Null
    foreach ($name in 'a & echo hacked', '$(echo hacked)', '[cars] 100%', ('m' + [char]0xF6 + 'bel')) {
        $p = New-Pair (Join-Path 'odd' $name)
        Push-File $p 'server.cfg' "two`n"
    }
    New-Item -ItemType Directory (Join-Path $odd 'no repo') | Out-Null
    $list = Join-Path $box 'list.txt'
    [System.IO.File]::WriteAllText($list, "# my folders`r`n`r`n`"$odd\*`"`r`n")
    $log = Join-Path $box 'pull.log'
    Run -List $list -Log $log
    Check 'a star finds every git folder, whatever its name' ($code -eq 0 -and $text -match '4 updated, 0 up to date, 0 left alone, 0 failed' -and $text -notmatch '(?m)^hacked')
    Check 'the log has one line for each' (@([System.IO.File]::ReadAllLines($log)).Count -eq 4)
    Run -List $list -Log $log
    Check 'quiet rounds are not logged' ($code -eq 0 -and @([System.IO.File]::ReadAllLines($log)).Count -eq 4)

    $p = New-Pair 'token'
    Git-In $p.Mine remote set-url origin 'https://someone:hunter2@127.0.0.1:9/x.git' | Out-Null
    Run $p.Mine -Log $log
    Check 'a failed connection is reported' ($code -eq 1 -and $text -match 'failed\s+token')
    Check 'a token in the address is never printed or logged' (($text + [System.IO.File]::ReadAllText($log)) -notmatch 'hunter2')

    $p = New-Pair 'silent'
    Git-In $p.Mine config remote.origin.uploadpack 'sleep 40;' | Out-Null
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    Run $p.Mine -TimeoutSeconds 2
    Check 'a server that never answers is given up' ($code -eq 1 -and $text -match 'no answer after 2 seconds' -and $clock.Elapsed.TotalSeconds -lt 25)

    Run (Join-Path $box 'nowhere') $odd
    Check 'wrong folders are named, not guessed' ($code -eq 1 -and $text -match 'does not exist' -and $text -match 'no \.git in it' -and $text -match '2 failed')
    Run -List (Join-Path $box 'missing.txt')
    Check 'no folders at all gives code 2' ($code -eq 2)

    $p = New-Pair 'bat'
    Push-File $p 'server.cfg' "two`n"
    $script:text = (& (Join-Path (Split-Path $PSScriptRoot) 'start.bat') $p.Mine | ForEach-Object { "$_" }) -join "`n"
    Check 'start.bat passes the folder on' ($LASTEXITCODE -eq 0 -and $text -match 'updated\s+bat')
}
finally {
    Set-Location ([System.IO.Path]::GetTempPath())
    Remove-Item -LiteralPath $box -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host ''
if ($bad -gt 0) { Write-Host "$bad failed" -ForegroundColor Red; exit 1 }
Write-Host 'All good.'
