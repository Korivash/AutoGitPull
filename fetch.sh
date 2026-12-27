#!/usr/bin/env bash
set -uo pipefail
version=2.1.0
unset CDPATH GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

usage() {
    cat <<'TEXT'
Keeps git folders up to date, and leaves your own changes alone.

  ./fetch.sh                      the folders in repos.txt
  ./fetch.sh ~/work/shop-bot      only this one
  ./fetch.sh '~/work/*'           every git folder in there (with the quotes)

  --dry-run         look, but change no file and no branch
  --every MINUTES   do it again until you stop it
  --log FILE        write down what was updated, left alone or failed
  --list FILE       use another list than repos.txt
  --timeout SECONDS give up on a server that does not answer (default 120)
  --                everything after this is a folder
TEXT
}
stop() { printf '%s\n' "$*" >&2; exit 2; }
number() { if ! [[ $2 =~ ^[0-9]{1,5}$ ]] || ((10#$2 < $3 || 10#$2 > $4)); then stop "$1 needs a number from $3 to $4."; fi; }

here=$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")
dry='' every=0 log='' list='' patience=120 paths=()
while (($#)); do
    case $1 in
        --dry-run) dry=1 ;;
        --every | --log | --list | --timeout)
            [[ -n ${2:-} ]] || stop "$1 needs a value."
            case $1 in
                --every) number "$1" "$2" 1 10080; every=$((10#$2)) ;;
                --timeout) number "$1" "$2" 1 3600; patience=$((10#$2)) ;;
                --log) log=$2 ;;
                --list) list=$2 ;;
            esac
            shift ;;
        --help | -h) usage; exit 0 ;;
        --version) echo "$version"; exit 0 ;;
        --) shift; paths+=("$@"); break ;;
        -*) stop "Unknown option $1. A folder that starts with a dash goes after --" ;;
        *) paths+=("$1") ;;
    esac
    shift
done

command -v git >/dev/null || stop 'git was not found. Install the package git and try again.'
have=$(git version | grep -oE '[0-9]+(\.[0-9]+)+' | head -n 1)
[[ $(printf '%s\n' 2.29 "$have" | sort -V | head -n 1) == 2.29 ]] || stop "git $have is too old, this needs 2.29 or newer."
if [[ -n $log ]]; then { : >>"$log"; } 2>/dev/null || stop "Cannot write to $log"; fi

tmp=$(mktemp -d) || exit 2
trap 'rm -rf -- "${tmp:?}"' EXIT
trap 'exit 130' INT TERM HUP

export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS='' GCM_INTERACTIVE=never
if [[ -z ${GIT_SSH_COMMAND:-} ]] && ! git config --get core.sshCommand >/dev/null; then
    export GIT_SSH_COMMAND='ssh -o BatchMode=yes'
fi

paint() { if [[ -t 1 && -z ${NO_COLOR:-} ]]; then printf '\e[%sm%s\e[0m' "$1" "$2"; else printf '%s' "$2"; fi; }
clean() { tr -s '\000-\037\177' ' ' <<<"$1" | LC_ALL=C sed -E "s#://[^/[:space:]'\"]+@#://***@#g; s/\xc2[\x80-\x9f]/ /g; s/ \$//"; }
some() { if (($1 == 1)); then echo "1 $2"; else echo "$1 $2s"; fi; }

raw_git() {
    local seconds=$1
    shift
    LC_ALL=C timeout -k 5 "$seconds" git -C "$folder" -c core.fsmonitor=false -c submodule.recurse=false "$@" </dev/null 2>"$tmp/error"
}
run_git() {
    out=$(raw_git "$@")
    code=$?
    error=$(<"$tmp/error")
}
ask_git() { run_git 600 "$@"; ((code == 0)) || { because; return 1; }; }
names() {
    mapfile -d '' -t found < <(raw_git 600 diff --no-renames --name-only -z "$@")
    wait $! || { code=$? out='' error=$(<"$tmp/error"); because; return 1; }
}

result() { state=$1 note=${2:-}; }
because() {
    local line
    case $error in
        *'dubious ownership'*) result failed 'this folder belongs to another user, git will not touch it. Run this as the user who cloned it'; return ;;
        *'terminal prompts disabled'* | *'could not read Username'* | *'could not read Password'* | *'Authentication failed'* | *'Permission denied (publickey'*)
            result failed 'git needs a login. Run "git fetch" in that folder once by hand'; return ;;
    esac
    if ((code == 124 || code == 137)); then result failed "no answer after $patience seconds"; return; fi
    line=$(grep -m 1 -E '^(fatal|error):' <<<"$error")
    [[ -n $line ]] || line="$error $out"
    [[ $line == *[![:space:]]* ]] || line="git stopped with code $code"
    result failed "$line"
}

online_commit() {
    local remote ref seen
    if [[ -z $dry ]]; then
        run_git "$patience" fetch --quiet --no-recurse-submodules
        ((code == 0)) || { because; return 1; }
        ask_git rev-parse --verify '@{upstream}^{commit}' || return 1
    else
        ask_git config --get "branch.$branch.remote" || return 1
        remote=$out
        ask_git config --get "branch.$branch.merge" || return 1
        ref=$out
        [[ $remote != -* && $ref != -* ]] || { result failed 'the name of its remote or branch starts with "-"'; return 1; }
        run_git "$patience" ls-remote --exit-code "$remote" "$ref"
        ((code != 2)) || { result failed 'its branch no longer exists online'; return 1; }
        ((code == 0)) || { because; return 1; }
        seen=${out%%[[:space:]]*}
        # Brings the new commits into git's storage without moving a branch or a remote branch.
        run_git "$patience" fetch --quiet --no-recurse-submodules --no-tags --no-write-fetch-head --refmap= "$remote" "$ref"
        ((code == 0)) || { because; return 1; }
        out=$seen
    fi
    online=$out
    [[ $online =~ ^[0-9a-f]{40,64}$ ]] || { result failed 'git gave an answer this script does not understand'; return 1; }
}

find_overlap() {
    local name
    local -A mine=() gone=()
    overlap=()
    names HEAD || return 1
    for name in "${found[@]}"; do mine["$name"]=1; done
    names --diff-filter=D HEAD "$online" || return 1
    for name in "${found[@]}"; do gone["$name"]=1; done
    # git may replace a file it ignores without a word, so files that are new online are looked up on disk.
    names --diff-filter=A HEAD "$online" || return 1
    for name in "${found[@]}"; do
        if [[ -z ${gone["$name"]:-} && (-e $folder/$name || -L $folder/$name) ]]; then mine["$name"]=1; fi
    done
    names HEAD "$online" || return 1
    for name in "${found[@]}"; do [[ -z ${mine["$name"]:-} ]] || overlap+=("$name"); done
}

update_folder() {
    local mark old ahead behind list_of
    lines=()
    [[ -d $folder ]] || { result failed 'this folder does not exist'; return; }
    [[ -e $folder/.git ]] || { result failed 'not a git folder, there is no .git in it'; return; }
    ask_git rev-parse --absolute-git-dir || return
    for mark in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG rebase-merge rebase-apply; do
        [[ ! -e $out/$mark ]] || { result 'left alone' 'somebody is in the middle of a merge, rebase or similar'; return; }
    done
    run_git 600 symbolic-ref --quiet --short HEAD
    ((code == 0)) || { result 'left alone' 'it is on a single commit, not on a branch'; return; }
    branch=$out
    run_git 600 rev-parse --verify --quiet '@{upstream}'
    ((code == 0)) || { result 'left alone' "branch $branch is not connected to a branch online"; return; }

    online_commit || return
    ask_git rev-parse --verify 'HEAD^{commit}' || return
    old=$out
    ask_git rev-list --left-right --count "$old...$online" || return
    read -r ahead behind <<<"$out"
    if ((behind == 0)); then
        result 'up to date'
        ((ahead == 0)) || note="$(some "$ahead" commit) here not pushed yet"
        return
    fi
    ((ahead == 0)) || { result 'left alone' "both sides have new commits ($ahead here, $behind online), merge it by hand"; return; }

    find_overlap || return
    if ((${#overlap[@]})); then
        printf -v list_of '%s, ' "${overlap[@]:0:3}"
        list_of=${list_of%, }
        ((${#overlap[@]} <= 3)) || list_of+=" and $((${#overlap[@]} - 3)) more"
        result 'left alone' "your own version of $list_of would be replaced"
        return
    fi

    ask_git log -5 '--format=%s (%an)' "$old..$online" || return
    mapfile -t lines <<<"$out"
    ((behind <= 5)) || lines+=("$((behind - 5)) more")
    if [[ -z $dry ]]; then
        run_git 600 merge --ff-only --no-autostash --no-overwrite-ignore --quiet "$online"
        ((code == 0)) || { because; state='left alone' lines=(); return; }
        result updated
    else
        result 'would update'
    fi
    note="$(some "$behind" 'new commit')  ${old:0:7} -> ${online:0:7}"
}

find_folders() {
    local wanted=("${paths[@]}") file=${list:-$here/repos.txt} item parent entry
    local -A known=()
    folders=()
    if ((${#wanted[@]} == 0)) && [[ -r $file ]]; then
        while IFS= read -r item || [[ -n $item ]]; do
            item=${item#$'\xef\xbb\xbf'}
            item=${item#"${item%%[![:space:]]*}"}
            item=${item%"${item##*[![:space:]]}"}
            if [[ $item == \"*\" ]]; then item=${item:1:-1}; fi
            [[ -z $item || $item == '#'* ]] || wanted+=("$item")
        done <"$file"
    fi
    for item in "${wanted[@]}"; do
        # shellcheck disable=SC2088
        [[ $item != '~/'* ]] || item=$HOME/${item:2}
        [[ $item == /* ]] || item=./$item
        if [[ $item == */\* && -d ${item%\*} ]]; then
            parent=$(cd -- "${item%\*}" && pwd)
            for entry in "${parent%/}"/*; do
                if [[ -d $entry && -e $entry/.git && -z ${known["$entry"]:-} ]]; then known["$entry"]=1; folders+=("$entry"); fi
            done
        else
            entry=$(cd -- "$item" 2>/dev/null && pwd) || entry=${item#./}
            if [[ -z ${known["$entry"]:-} ]]; then known["$entry"]=1; folders+=("$entry"); fi
        fi
    done
}

write_log() {
    [[ -n $log ]] || return 0
    if [[ -f $log ]] && (($(stat -c %s -- "$log") > 1048576)); then mv -f -- "$log" "$log.old"; fi
    printf '%(%Y-%m-%d %H:%M:%S)T  %-13s%s\n' -1 "$1" "$2" >>"$log"
}

round() {
    local folder state note line name branch online out error code width=0 trouble=0
    local lines=() found=() overlap=()
    local -A count=([updated]=0 ['would update']=0 ['up to date']=0 ['left alone']=0 [failed]=0)
    local -A color=([updated]=32 ['would update']=36 ['up to date']=37 ['left alone']=33 [failed]=31)
    for folder in "${folders[@]}"; do
        name=$(clean "${folder##*/}")
        ((${#name} <= width)) || width=${#name}
    done
    for folder in "${folders[@]}"; do
        update_folder
        count["$state"]=$((${count["$state"]} + 1))
        name=$(clean "${folder##*/}")
        note=$(clean "$note")
        printf -v line '  %-13s' "$state"
        paint "${color["$state"]}" "$line"
        printf -v line '%s%*s  %s' "$name" $((width - ${#name})) '' "$note"
        printf '%s\n' "${line%"${line##*[![:space:]]}"}"
        for line in "${lines[@]}"; do paint 90 "                 + $(clean "$line")"; echo; done
        [[ $state != 'left alone' && $state != failed ]] || trouble=1
        [[ $state == 'up to date' ]] || write_log "$state" "$(clean "$folder")  $note"
    done
    if [[ -n $dry ]]; then line="${count['would update']} would be updated"; else line="${count[updated]} updated"; fi
    printf '\n  %s, %s up to date, %s left alone, %s failed\n' "$line" "${count['up to date']}" "${count['left alone']}" "${count[failed]}"
    return "$trouble"
}

while :; do
    find_folders
    if ((${#folders[@]} == 0)); then
        stop $'No git folders to look after. Name one, or put them in repos.txt, one per line:\n  ./fetch.sh ~/work/shop-bot'
    fi
    printf '\nAutoGitPull %s  %(%H:%M)T  %s%s\n\n' "$version" -1 "$(some ${#folders[@]} folder)" "${dry:+, dry run: your files and branches stay as they are}"
    round
    final=$?
    ((every)) || exit "$final"
    sleep $((every * 60))
done
