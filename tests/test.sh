#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2088,SC2034
set -uo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
box=$(mktemp -d) || exit 1
server=''
trap 'cd /; [[ -z $server ]] || kill "$server"; rm -rf -- "${box:?}"' EXIT
export HOME=$box GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=$box/gitconfig
printf '[user]\n name = Test\n email = test@example.com\n[init]\n defaultBranch = main\n[core]\n autocrlf = false\n[advice]\n detachedHead = false\n' >"$GIT_CONFIG_GLOBAL"
cd "$box" || exit 1
good=0 bad=0 n=0 text='' code=0

run() { text=$("$root/fetch.sh" "$@" 2>&1 </dev/null); code=$?; }
check() {
    local what=$1
    shift
    if "$@"; then echo "  ok    $what"; good=$((good + 1)); else printf '  FAIL  %s (code %s)\n%s\n' "$what" "$code" "$text"; bad=$((bad + 1)); fi
}
says() { [[ $code == "$1" ]] && grep -qE -- "$2" <<<"$text"; }
never() { ! grep -qE -- "$1" <<<"$text"; }
holds() { [[ $(cat -- "$mine/$1") == "$2" ]]; }
head_is() { [[ $(git -C "$mine" rev-parse HEAD) == "$1" ]]; }
nothing_ran() { [[ -z $(find "$box" -name hacked) ]]; }
all() { local step; for step; do eval "$step" || return 1; done; }

pair() {
    n=$((n + 1))
    online=$box/online-$n.git friend=$box/friend-$n mine=$box/$1
    git init -q --bare "$online" && git clone -q "$online" "$friend" 2>/dev/null
    echo one >"$friend/server.cfg"; echo hello >"$friend/readme.txt"; printf 'secret.json\nprivate\n' >"$friend/.gitignore"
    git -C "$friend" add -A; git -C "$friend" commit -qm First; git -C "$friend" push -q origin main
    git clone -q -- "$online" "$mine"
}
push() {
    mkdir -p "$(dirname "$friend/$1")"
    echo "$2" >"$friend/$1"
    git -C "$friend" add -f -- "$1"; git -C "$friend" commit -qm "${3:-Change}"; git -C "$friend" push -q origin main
}

pair plain
run "$mine"
check 'nothing new is up to date' says 0 'up to date +plain'
push server.cfg two 'Open the second door'
run "$mine"
check 'new commits arrive' all "says 0 'updated +plain +1 new commit'" 'holds server.cfg two'
check 'the commit subject is shown' says 0 '\+ Open the second door \(Test\)'

pair dirty
echo 'my note' >"$mine/readme.txt"
push server.cfg two
run "$mine"
check 'changes in another file survive the update' all 'says 0 updated' "holds readme.txt 'my note'" 'holds server.cfg two'
check 'and are still uncommitted' grep -q readme.txt <(git -C "$mine" status --porcelain)

pair overlap
git -C "$mine" config merge.autoStash true
echo mine >"$mine/server.cfg"
push server.cfg two
was=$(git -C "$mine" rev-parse HEAD)
run "$mine"
check 'a file changed on both sides is left alone' all "says 1 'left alone +overlap.*server\.cfg'" 'holds server.cfg mine' 'head_is "$was"'
check 'nothing was stashed' test -z "$(git -C "$mine" stash list)"

pair ignored
echo 'my token' >"$mine/secret.json"
push secret.json theirs
run "$mine"
check 'an ignored file is not replaced' all "says 1 'left alone.*secret\.json'" "holds secret.json 'my token'"

pair hidden
echo 'my notes' >"$mine/private"
push private/plan.txt theirs
was=$(git -C "$mine" rev-parse HEAD)
run "$mine"
check 'an ignored file is not replaced by a folder of that name' all 'says 1 "left alone"' "holds private 'my notes'" 'head_is "$was"'

pair untracked
echo mine >"$mine/new.txt"
push new.txt theirs
run "$mine" --dry-run
check 'the dry run sees the same problem' says 1 'left alone +untracked.*new\.txt'
run "$mine"
check 'an untracked file is not replaced' all 'says 1 new' 'holds new.txt mine'

pair both
echo mine >"$mine/readme.txt"
git -C "$mine" commit -qam Mine
was=$(git -C "$mine" rev-parse HEAD)
run "$mine"
check 'unpushed commits are mentioned' says 0 '1 commit here not pushed yet'
push server.cfg two
run "$mine"
check 'no merge commit is made' all "says 1 '1 here, 1 online'" 'head_is "$was"'

pair 'look only'
was=$(git -C "$mine" rev-parse HEAD)
push server.cfg two 'Look first'
run --dry-run "$mine"
check 'a dry run shows what would come' all "says 0 'would update +look only +1 new commit'" "says 0 'Look first'"
check 'a dry run moves nothing' all 'head_is "$was"' 'holds server.cfg one' '[[ $(git -C "$mine" rev-parse origin/main) == "$was" ]]' '[[ ! -e $mine/.git/FETCH_HEAD ]]'

pair busy
git -C "$mine" rev-parse HEAD >"$mine/.git/MERGE_HEAD"
run "$mine"
check 'a merge in progress is left alone' says 1 'left alone +busy'

pair detached
git -C "$mine" checkout -q --detach
run "$mine"
check 'a folder without a branch is left alone' says 1 'not on a branch'

pair lonely
git -C "$mine" checkout -qb idea
run "$mine"
check 'a branch that is only here is left alone' says 1 'idea is not connected'

mkdir odd
for name in 'a & touch hacked' '$(touch hacked)' '`touch hacked`' '[cars] 100%' möbel "it's \"quoted\"" '-rf' '--log' 'star *' $'two\nlines'; do
    pair "odd/$name"
    push server.cfg two
done
mkdir 'odd/no repo'
printf '# my folders\r\n\r\n"%s/odd/*"\r\n' "$box" >list.txt
run --list list.txt --log pull.log
check 'a star finds every git folder, whatever its name' says 0 '10 updated, 0 up to date, 0 left alone, 0 failed'
check 'no name was run as a command' nothing_ran
check 'the log has one line for each' test "$(wc -l <pull.log)" = 10
run --list list.txt --log pull.log
check 'quiet rounds are not logged' all 'says 0 "10 up to date"' '[[ $(wc -l <pull.log) == 10 ]]'
run '~/odd/*'
check 'a quoted star and ~ work on the command line' says 0 '10 folders'
cd odd || exit 1
run -- -rf --log
check 'folders that start with a dash go after --' says 0 '2 up to date, 0 left alone, 0 failed'
cd ..

pair branches
odd_branch='x;touch${IFS}hacked;$(touch${IFS}hacked)&"its"'
git -C "$friend" checkout -qb "$odd_branch"
git -C "$friend" push -q origin "$odd_branch"
git -C "$mine" fetch -q
git -C "$mine" checkout -q "$odd_branch"
echo two >"$friend/server.cfg"
git -C "$friend" commit -qam 'Odd $(touch hacked)'
git -C "$friend" push -q origin "$odd_branch"
run --dry-run "$mine"
check 'an odd branch name works in a dry run' says 0 'would update +branches'
run "$mine"
check 'and for real, and is not run' all 'says 0 "updated +branches"' 'holds server.cfg two' nothing_ran

pair token
git -C "$mine" remote set-url origin 'https://someone:hunter2@127.0.0.1:9/x.git'
run "$mine" --log pull.log
check 'a failed connection is reported' says 1 'failed +token'
check 'a token in the address is never printed or logged' all 'never hunter2' '! grep -q hunter2 pull.log'

pair locked
python3 -c '
import http.server
class No(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(401); self.send_header("WWW-Authenticate", "Basic realm=x"); self.send_header("Content-Length", "0"); self.end_headers()
    def log_message(self, *a): pass
s = http.server.HTTPServer(("127.0.0.1", 0), No); print(s.server_port, flush=True); s.serve_forever()' >port.txt &
server=$!
for _ in $(seq 50); do [[ ! -s port.txt ]] || break; sleep 0.1; done
git -C "$mine" remote set-url origin "http://127.0.0.1:$(cat port.txt)/x.git"
SECONDS=0
run "$mine"
check 'a login is reported, not waited for' all "says 1 'git needs a login'" '((SECONDS < 10))'

pair silent
git -C "$mine" config remote.origin.uploadpack 'sleep 40;'
SECONDS=0
run "$mine" --timeout 2
check 'a server that never answers is given up' all "says 1 'no answer after 2 seconds'" '((SECONDS < 15))'

run "$box/nowhere" "$box/odd"
check 'wrong folders are named, not guessed' all "says 1 'does not exist'" "says 1 'no \.git in it'" "says 1 '2 failed'"
run --list missing.txt
check 'no folders at all gives code 2' says 2 'No git folders'
run --dryrun
check 'an unknown option gives code 2 and does nothing' says 2 'Unknown option --dryrun'

pair again
timeout 5 "$root/fetch.sh" "$mine" --every 1 >every.txt 2>&1
check 'with --every it stays and waits' all '[[ $? == 0 && $(grep -c "up to date  *again" every.txt) == 1 ]]' '! pgrep -f "$root/fetch.sh" >/dev/null'

printf '\n%s passed, %s failed\n' "$good" "$bad"
((bad == 0))
