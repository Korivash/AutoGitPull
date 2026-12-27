<#
.SYNOPSIS
Keeps git folders on this PC up to date, and leaves your own changes alone.

.DESCRIPTION
Fetches each folder and moves it forward if that is possible without a merge.
Anything else is reported and left as it is.

.EXAMPLE
.\fetch.ps1 C:\work\shop-bot

.EXAMPLE
.\fetch.ps1 C:\work\* -DryRun

.EXAMPLE
.\fetch.ps1 -Every 10
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)]
    [string[]]$Path,
    [string]$List,
    [switch]$DryRun,
    [ValidateRange(0, 10080)]
    [int]$Every = 0,
    [string]$Log,
    [ValidateRange(1, 3600)]
    [int]$TimeoutSeconds = 120
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
$version = '2.0.0'
$utf8 = New-Object System.Text.UTF8Encoding $false

function Find-Git {
    $found = Get-Command git -CommandType Application -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -like '*.exe' } | Select-Object -First 1
    if ($found) { return $found.Path }
    $desktop = Join-Path $env:LOCALAPPDATA 'GitHubDesktop\app-*\resources\app\git\cmd\git.exe'
    $bundled = Get-ChildItem $desktop -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($bundled) { return $bundled.FullName }
    return $null
}

function Protect-Text([string]$Text) {
    $Text = $Text -replace '(?<=://)[^/\s''"]+@', '***@'
    $Text -replace '[\x00-\x1f\x7f-\x9f]+', ' '
}

function ConvertTo-Argument([string]$Value) {
    if ($Value -notmatch '[\s"]' -and $Value -ne '') { return $Value }
    $Value = $Value -replace '(\\*)"', '$1$1\"'
    $Value = $Value -replace '(\\+)$', '$1$1'
    '"' + $Value + '"'
}

function Invoke-Git([string]$Folder, [string[]]$Arguments, [int]$Timeout = 600) {
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName = $script:git
    $start.WorkingDirectory = $Folder
    $all = @('-c', 'core.fsmonitor=false', '-c', 'submodule.recurse=false') + $Arguments
    $start.Arguments = ($all | ForEach-Object { ConvertTo-Argument $_ }) -join ' '
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = $script:utf8
    $start.StandardErrorEncoding = $script:utf8
    foreach ($name in 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE') { $start.EnvironmentVariables.Remove($name) }
    # Nobody is there to answer a login window in a scheduled task.
    $start.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'
    $start.EnvironmentVariables['GCM_INTERACTIVE'] = 'never'
    $start.EnvironmentVariables['LC_ALL'] = 'C'

    $process = [System.Diagnostics.Process]::Start($start)
    $process.StandardInput.Close()
    $out = $process.StandardOutput.ReadToEndAsync()
    $err = $process.StandardError.ReadToEndAsync()
    $done = $process.WaitForExit($Timeout * 1000)
    if (-not $done) {
        & "$env:SystemRoot\System32\taskkill.exe" /PID $process.Id /T /F 2>&1 | Out-Null
        $process.WaitForExit(5000) | Out-Null
    }
    $read = [System.Threading.Tasks.Task]::WaitAll(@($out, $err), 5000)
    [pscustomobject]@{
        Code     = $(if ($done) { $process.ExitCode } else { -1 })
        TimedOut = -not $done
        Out      = $(if ($read) { $out.Result } else { '' })
        Error    = $(if ($read) { $err.Result } else { '' })
    }
}

function Read-Git([string]$Folder, [string[]]$Arguments) {
    $answer = Invoke-Git $Folder $Arguments
    if ($answer.Code -ne 0) { throw (Get-Reason $answer) }
    $answer.Out.Trim()
}

function Get-Reason($Answer) {
    if ($Answer.TimedOut) { return "no answer after $TimeoutSeconds seconds" }
    if ($Answer.Error -match 'dubious ownership') {
        return 'this folder belongs to another Windows user, git will not touch it. Run this as the user who cloned it'
    }
    if ($Answer.Error -match 'terminal prompts disabled|could not read Username|Cannot prompt|Authentication failed') {
        return 'git needs a login. Run "git fetch" in that folder once by hand'
    }
    $line = $Answer.Error -split '\r?\n' | Where-Object { $_ -match '^(fatal|error):' } | Select-Object -First 1
    if (-not $line) { $line = ($Answer.Error + ' ' + $Answer.Out).Trim() }
    if (-not $line) { $line = "git stopped with code $($Answer.Code)" }
    (Protect-Text $line).Trim()
}

function Get-Names([string]$Folder, [string[]]$Arguments) {
    $answer = Invoke-Git $Folder $Arguments
    if ($answer.Code -ne 0) { throw (Get-Reason $answer) }
    @($answer.Out -split "`0" | Where-Object { $_ })
}

function Format-Count([int]$Number, [string]$Word) {
    if ($Number -eq 1) { "1 $Word" } else { "$Number ${Word}s" }
}

function Format-Names([string[]]$Names) {
    $text = (@($Names | Select-Object -First 3) -join ', ')
    if ($Names.Count -gt 3) { $text += " and $($Names.Count - 3) more" }
    $text
}

function New-Result([string]$State, [string]$Note = '', [string[]]$Lines = @()) {
    [pscustomobject]@{ State = $State; Note = $Note; Lines = $Lines }
}

function Get-OnlineCommit([string]$Folder, [string]$Branch) {
    if (-not $DryRun) {
        $fetch = Invoke-Git $Folder @('fetch', '--quiet', '--no-recurse-submodules') $TimeoutSeconds
        if ($fetch.Code -ne 0) { throw (Get-Reason $fetch) }
        return Read-Git $Folder @('rev-parse', '--verify', '@{upstream}^{commit}')
    }
    $remote = Read-Git $Folder @('config', '--get', "branch.$Branch.remote")
    $ref = Read-Git $Folder @('config', '--get', "branch.$Branch.merge")
    if ($remote.StartsWith('-') -or $ref.StartsWith('-')) { throw 'the name of its remote or branch starts with "-"' }
    $look = Invoke-Git $Folder @('ls-remote', '--exit-code', $remote, $ref) $TimeoutSeconds
    if ($look.Code -eq 2) { throw "its branch no longer exists online" }
    if ($look.Code -ne 0) { throw (Get-Reason $look) }
    # Brings the new commits into git's storage without moving a branch or a remote branch.
    $fetch = Invoke-Git $Folder @('fetch', '--quiet', '--no-recurse-submodules', '--no-tags', '--no-write-fetch-head', '--refmap=', $remote, $ref) $TimeoutSeconds
    if ($fetch.Code -ne 0) { throw (Get-Reason $fetch) }
    ($look.Out -split '\s')[0]
}

function Get-Overlap([string]$Folder, [string]$Commit) {
    $incoming = Get-Names $Folder @('diff', '--no-renames', '--name-only', '-z', 'HEAD', $Commit)
    $touched = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in (Get-Names $Folder @('diff', '--no-renames', '--name-only', '-z', 'HEAD'))) { $touched.Add($name) | Out-Null }
    $gone = @(Get-Names $Folder @('diff', '--no-renames', '--name-only', '-z', '--diff-filter=D', 'HEAD', $Commit))
    # git may replace a file it ignores without a word, so files that are new online are looked up on disk.
    foreach ($name in (Get-Names $Folder @('diff', '--no-renames', '--name-only', '-z', '--diff-filter=A', 'HEAD', $Commit))) {
        if ($gone -notcontains $name -and (Test-Path -LiteralPath (Join-Path $Folder $name))) { $touched.Add($name) | Out-Null }
    }
    @($incoming | Where-Object { $touched.Contains($_) })
}

function Update-Folder([string]$Folder) {
    if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { return New-Result 'failed' 'this folder does not exist' }
    if (-not (Test-Path -LiteralPath (Join-Path $Folder '.git'))) { return New-Result 'failed' 'not a git folder, there is no .git in it' }
    try {
        $gitDir = Read-Git $Folder @('rev-parse', '--absolute-git-dir')
        foreach ($mark in 'MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD', 'BISECT_LOG', 'rebase-merge', 'rebase-apply') {
            if (Test-Path -LiteralPath (Join-Path $gitDir $mark)) {
                return New-Result 'left alone' 'somebody is in the middle of a merge, rebase or similar'
            }
        }
        $head = Invoke-Git $Folder @('symbolic-ref', '--quiet', '--short', 'HEAD')
        if ($head.Code -ne 0) { return New-Result 'left alone' 'it is on a single commit, not on a branch' }
        $branch = $head.Out.Trim()
        if ((Invoke-Git $Folder @('rev-parse', '--verify', '--quiet', '@{upstream}')).Code -ne 0) {
            return New-Result 'left alone' "branch $branch is not connected to a branch online"
        }

        $online = Get-OnlineCommit $Folder $branch
        if ($online -notmatch '^[0-9a-f]{40,64}$') { throw 'git gave an answer this script does not understand' }
        $old = Read-Git $Folder @('rev-parse', '--verify', 'HEAD^{commit}')
        $ahead, $behind = (Read-Git $Folder @('rev-list', '--left-right', '--count', "$old...$online")) -split '\s+'

        if ([int]$behind -eq 0) {
            $note = if ([int]$ahead -gt 0) { "$(Format-Count $ahead 'commit') here not pushed yet" } else { '' }
            return New-Result 'up to date' $note
        }
        if ([int]$ahead -gt 0) {
            return New-Result 'left alone' "both sides have new commits ($ahead here, $behind online), merge it by hand"
        }

        $overlap = @(Get-Overlap $Folder $online)
        if ($overlap.Count -gt 0) {
            return New-Result 'left alone' "your own version of $(Format-Names $overlap) would be replaced"
        }

        $subjects = @((Read-Git $Folder @('log', '-5', '--format=%s (%an)', "$old..$online")) -split '\r?\n' | ForEach-Object { '+ ' + (Protect-Text $_) })
        if ([int]$behind -gt 5) { $subjects += "+ $([int]$behind - 5) more" }
        $note = "$(Format-Count $behind 'new commit')  $($old.Substring(0, 7)) -> $($online.Substring(0, 7))"
        if ($DryRun) { return New-Result 'would update' $note $subjects }

        $merge = Invoke-Git $Folder @('merge', '--ff-only', '--no-autostash', '--no-overwrite-ignore', '--quiet', $online)
        if ($merge.Code -ne 0) { return New-Result 'left alone' (Get-Reason $merge) }
        New-Result 'updated' $note $subjects
    }
    catch { New-Result 'failed' (Protect-Text $_.Exception.Message) }
}

function Get-Folders {
    $wanted = @($Path | Where-Object { $_ })
    if ($wanted.Count -eq 0) {
        $file = if ($List) { $List } else { Join-Path $PSScriptRoot 'repos.txt' }
        if (-not (Test-Path -LiteralPath $file)) { return @() }
        $wanted = @(Get-Content -LiteralPath $file -Encoding UTF8 | ForEach-Object { $_.Trim().Trim('"') } | Where-Object { $_ -and -not $_.StartsWith('#') })
    }
    foreach ($item in $wanted) {
        if ($item -match '^(.+)[\\/]\*$') {
            $parent = $Matches[1]
            if (-not (Test-Path -LiteralPath $parent)) { $item; continue }
            Get-ChildItem -LiteralPath $parent -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '.git') } | ForEach-Object { $_.FullName }
        }
        elseif (Test-Path -LiteralPath $item -PathType Container) { (Get-Item -LiteralPath $item -Force).FullName.TrimEnd('\') }
        else { $item }
    }
}

function Write-LogLine([string]$Text) {
    if (-not $Log) { return }
    $file = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Log)
    if ((Test-Path -LiteralPath $file) -and (Get-Item -LiteralPath $file).Length -gt 1MB) {
        Move-Item -LiteralPath $file -Destination "$file.old" -Force
    }
    [System.IO.File]::AppendAllText($file, "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $Text`r`n", $utf8)
}

function Invoke-Round([string[]]$Folders) {
    $colors = @{ 'updated' = 'Green'; 'would update' = 'Cyan'; 'up to date' = 'Gray'; 'left alone' = 'Yellow'; 'failed' = 'Red' }
    $count = @{ 'updated' = 0; 'would update' = 0; 'up to date' = 0; 'left alone' = 0; 'failed' = 0 }
    $width = ($Folders | ForEach-Object { (Split-Path $_ -Leaf).Length } | Measure-Object -Maximum).Maximum
    foreach ($folder in $Folders) {
        $result = Update-Folder $folder
        $count[$result.State]++
        $name = (Split-Path $folder -Leaf).PadRight($width)
        Write-Host ('  ' + $result.State.PadRight(13)) -ForegroundColor $colors[$result.State] -NoNewline
        Write-Host ("$name  $($result.Note)").TrimEnd()
        foreach ($line in $result.Lines) { Write-Host "                 $line" -ForegroundColor DarkGray }
        if ($result.State -ne 'up to date') { Write-LogLine "$($result.State.PadRight(13))$folder  $($result.Note)" }
    }
    $moved = if ($DryRun) { "$($count['would update']) would be updated" } else { "$($count['updated']) updated" }
    Write-Host ''
    Write-Host "  $moved, $($count['up to date']) up to date, $($count['left alone']) left alone, $($count['failed']) failed"
    if ($count['left alone'] + $count['failed'] -gt 0) { 1 } else { 0 }
}

$git = Find-Git
if (-not $git) {
    Write-Host 'git was not found. Install it from https://git-scm.com/download/win and try again.' -ForegroundColor Red
    exit 2
}
if (-not $env:GIT_SSH_COMMAND -and (Invoke-Git $PSScriptRoot @('config', '--get', 'core.sshCommand')).Code -ne 0) {
    $env:GIT_SSH_COMMAND = 'ssh -o BatchMode=yes'
}

do {
    $folders = @(Get-Folders | Select-Object -Unique)
    if ($folders.Count -eq 0) {
        Write-Host 'No git folders to look after. Name one, or put them in repos.txt, one per line:' -ForegroundColor Yellow
        Write-Host '  .\fetch.ps1 C:\work\shop-bot'
        exit 2
    }
    $mode = if ($DryRun) { ', dry run: your files and branches stay as they are' } else { '' }
    Write-Host ''
    Write-Host "AutoGitPull $version  $(Get-Date -Format 'HH:mm')  $(Format-Count $folders.Count 'folder')$mode"
    Write-Host ''
    $code = Invoke-Round $folders
    if ($Every -gt 0) { Start-Sleep -Seconds ($Every * 60) }
} while ($Every -gt 0)
exit $code
