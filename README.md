<p align="center"><img src="docs/header.svg" width="100%" alt="Three folders on a shelf. Letters fly into the first two. A cat sleeps on the third, so its letter waits."></p>

# AutoGitPull

Your friends push. Your server still runs the version from Tuesday.

AutoGitPull keeps the git folders on a Windows PC or server up to date by itself. It only moves a folder forward when nothing of yours gets in the way. If somebody is working in there, it says so and leaves the folder alone.

```text
> .\fetch.ps1 C:\work\*

AutoGitPull 2.0.0  01:27  4 folders

  left alone   garage    your own version of secret.json would be replaced
  left alone   map-pack  your own version of server.cfg would be replaced
  updated      shop-bot  2 new commits  19cd6f1 -> d1a86a4
                 + Fix the price of apples (Ben)
                 + Open the shop on Sundays (Ana)
  up to date   website

  1 updated, 1 up to date, 2 left alone, 0 failed
```

## Set it up

You need Windows and [git](https://git-scm.com/download/win).

1. [Download the ZIP](https://github.com/Korivash/AutoGitPull/archive/refs/heads/main.zip) and unpack it somewhere permanent, for example `C:\Tools\AutoGitPull`.
2. Copy `repos.example.txt` to `repos.txt` and write your folders into it, one per line. A star means every git folder in there:

   ```text
   C:\work\shop-bot
   C:\FXServer\resources\*
   ```

3. Double-click `start.bat`.

Want to look first? This shows what would happen and leaves your files and branches as they are:

```bat
start.bat -DryRun
```

## Let it run by itself

**In a window that stays open**, every 10 minutes:

```bat
start.bat -Every 10
```

**With the Windows Task Scheduler**, every 10 minutes. Change the path to yours:

```bat
schtasks /create /tn "AutoGitPull" /tr "\"C:\Tools\AutoGitPull\start.bat\" -Log C:\Tools\AutoGitPull\pull.log" /sc minute /mo 10
```

A small window shows up for a moment each time. To get rid of it, open the task and choose **Run whether user is logged on or not**. Let the task run as the Windows user who cloned the folders; git refuses folders that belong to somebody else.

## What it will not do

- **Replace your changes.** If a file was changed on both sides, the whole folder stays as it is.
- **Replace files that git ignores.** Plain `git pull` does that without a word: if your `secret.json` is in `.gitignore` and somebody pushes a file with that name, yours is gone. Here it stays.
- **Merge, rebase, stash, reset or push.** If both sides have new commits, you get a message and decide yourself.
- **Wait for a password.** If git needs a login, you read that in the result.
- **Print a login.** If the address of a repo has a token in it, it shows up as `***`.

## Options

| Option | What it does |
|---|---|
| one or more folders | Only these, instead of the ones in `repos.txt` |
| `-DryRun` | Look, but change no file and no branch. New commits are already downloaded into git's storage |
| `-Every 10` | Do it again every 10 minutes until you close the window |
| `-Log pull.log` | Write down what was updated, left alone or failed. Folders with no news are not logged |
| `-List other.txt` | Use another list than `repos.txt` |
| `-TimeoutSeconds 60` | Give up on a server that does not answer. Default: 120 |

`fetch.ps1` takes the same options if you use PowerShell. The exit code is `0` if all is well, `1` if a folder was left alone or failed, and `2` if there was nothing to do.

## What the answers mean

| It says | What to do |
|---|---|
| `your own version of ... would be replaced` | Commit, move or delete that file, then run it again |
| `both sides have new commits` | Merge or rebase by hand, once |
| `branch ... is not connected to a branch online` | `git push -u origin <branch>`, if you want it online |
| `it is on a single commit, not on a branch` | `git switch main`, or leave it if that is on purpose |
| `git needs a login` | Run `git fetch` in that folder once and log in |
| `this folder belongs to another Windows user` | Change the user of the task, see above |

## Coming from the first version?

You wrote your path into `fetch.ps1` or `start.bat`. Your old copy keeps working. For the new one, put the path into `repos.txt` instead, and point your scheduled task at the new `start.bat`.

One thing is different: the old script merged when both sides had new commits. This one leaves the folder alone and tells you.

## Changing the code

It is one file, `fetch.ps1`. The tests build small repos in a temporary folder and never touch yours:

```bat
powershell -ExecutionPolicy Bypass -File tests\test.ps1
```
