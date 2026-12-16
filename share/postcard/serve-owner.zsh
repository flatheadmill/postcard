# Only the owner mutates the registry or decides to send a bell.
function postcard_follow_load {
    typeset row=$1 key values
    typeset -a f
    values=$(print -r -- "$row" | jq -r '.account+"/"+.reader,.to,(.interval|tostring),
        (.slug//""),({binding,channel,ts}|tojson),(.pending.generation//0|tostring)') || return
    f=( "${(@f)values}" )
    key=$f[1]
    defs[$key]=$row targets[$key]=$f[2] intervals[$key]=$f[3] labels[$key]=$f[4]
    pins[$key]=$f[5] pending[$key]=$f[6] due[$key]=0 phase[$key]=starting
}

function postcard_follow_save {
    if [[ -L $registry || ( -e $registry && ( ! -f $registry || ! -O $registry ) ) ]]; then
        fatal=1
        return 1
    fi
    print -rl -- "${(@v)defs}" | jq -cs -L $share/jq 'include "follow"; [.] | inventory' \
        > "$work/inventory" && command mv -f "$work/inventory" "$registry" || {
        fatal=1
        return 1
    }
}

function postcard_follow_list {
    typeset key account=$1
    {
        for key in ${(ok)defs}; do
            [[ -z $account || $account == ${key%/*} ]] || continue
            print -r -- "$defs[$key]" | jq -c --arg phase "$phase[$key]" --arg reason "$reason[$key]" \
                --argjson last "${last_probe[$key]:-null}" --argjson next "${due[$key]:-0}" \
                --argjson since "${since[$key]:-null}" \
                '. + {state:$phase,reason:(if $reason=="" then null else $reason end),
                      last_probe:$last,next_check:$next,started:$since} | if .state=="stalled" then .next_check=null else . end' || return
        done
    } | jq -sc '{owner:"running",follows:.}'
}

function postcard_follow_register {
    typeset fd=$1 row=$2 account o_reader key pin definition stored account_grant
    typeset -a fields metadata
    definition=$(print -r -- "$row" | jq -ce -L $share/jq \
        'include "follow"; .follow | {account,reader,to,interval,slug} | select(definition)') ||
        { print -u $fd -- '{"error":"invalid follow"}'; return; }
    account=$(jq -r .account <<< "$definition") o_reader=$(jq -r .reader <<< "$definition")
    key=$account/$o_reader
    if ! postcard_follow_snapshot; then
        print -u $fd -- '{"error":"existing reader and matching account required"}'
        return
    fi
    stored=$(jq -cn --argjson def "$definition" --argjson pin "$pin" '$def+$pin+{pending:null}') || return 1
    if [[ -n $defs[$key] ]]; then
        if ! jq -en --argjson old "$defs[$key]" --argjson new "$stored" '($old|.pending=null)==$new' >/dev/null; then
            print -u $fd -- '{"error":"conflicting follow; unfollow before replacing it"}'
            return
        fi
        if [[ $maintenance_state[$account] == stalled ]]; then maintenance_due[$account]=0; fi
        if [[ -n $blocked[$key] ]]; then
            unset "blocked[$key]"
            due[$key]=0 phase[$key]=starting reason[$key]=''
        fi
    elif [[ -n $pids[$key] ]]; then
        print -u $fd -- '{"error":"previous follow is stopping"}'
        return
    else
        postcard_follow_load "$stored" && postcard_follow_save ||
            { print -u $fd -- '{"error":"cannot save follow"}'; return; }
    fi
    print -r -u $fd -- "$defs[$key]"
}

function postcard_follow_request {
    typeset fd=$1 request op account reader key
    IFS= read -r -t 1 -u $fd request || return
    op=$(jq -ers 'select(length==1)|.[0].op|strings' <<< "$request") || {
        print -u $fd -- '{"error":"invalid request"}'; return
    }
    case $op in
        (status) print -r -u $fd -- '{"owner":"running","registered":'"${#defs}"'}' ;;
        (stop) stopfd=$fd stopping=1 ;;
        (follows)
            account=$(jq -er '.account|strings' <<< "$request") || return
            postcard_follow_list "$account" >&$fd ;;
        (follow) postcard_follow_register $fd "$request" ;;
        (unfollow)
            key=$(jq -er -L $share/jq 'include "follow"; select((.account|account_name) and
                (.reader|reader_name)) | .account+"/"+.reader' <<< "$request") ||
                { print -u $fd -- '{"error":"invalid reader selection"}'; return; }
            if [[ -n $defs[$key] ]]; then
                unset "defs[$key]"
                postcard_follow_save || { print -u $fd -- '{"error":"cannot remove follow"}'; return; }
                if [[ $kinds[$key] == probe ]]; then
                    kill -TERM "$pids[$key]" 2>/dev/null
                    kill -CONT "$pids[$key]" 2>/dev/null
                fi
                unset "last_probe[$key]" "since[$key]" "reason[$key]" "blocked[$key]"
            fi
            print -u $fd -- '{"registered":false}' ;;
        (*) print -u $fd -- '{"error":"unknown control operation"}' ;;
    esac
}

function postcard_follow_start {
    typeset key=$1 kind=$2 work=$run/job-$(( ++sequence ))
    mkdir "$work" || return
    (
        exec {listener}>&- {lockfd}>&-
        # Observe and maintenance functions wait on their own child jobs so
        # cancellation can reap a curl or jq even during a long observation.
        function postcard_worker_cancel {
            typeset job
            for job in ${(k)jobstates}; do kill -TERM %$job 2>/dev/null; done
            wait 2>/dev/null
            exit 143
        }
        trap postcard_worker_cancel INT TERM HUP
        case $kind in
            (probe) postcard_follow_observe ;;
            (maintenance) postcard_follow_maintain "${key#/}" ;;
            (mail) postcard_follow_mail ;;
        esac
    ) </dev/null > "$work/result" 2>/dev/null &
    pids[$key]="$!" kinds[$key]=$kind scratch[$key]=$work since[$key]=$EPOCHSECONDS
}

function postcard_follow_complete {
    typeset key=$1 kind=$kinds[$1] account=${1#/} result pin account_grant o_reader
    typeset -a f fields metadata
    result=$(<"$scratch[$key]/result")
    f=( ${=result} )
    if [[ -n $overdue[$key] ]]; then
        f=( retry probe_timeout 5 )
        unset "overdue[$key]"
    fi
    command rm -rf -- "$scratch[$key]"
    unset "pids[$key]" "kinds[$key]" "scratch[$key]" "since[$key]"
    if [[ $kind == maintenance ]]; then
        case $f[1] in
            (ready) maintenance_state[$account]=ready maintenance_due[$account]=$f[2] ;;
            (retry) maintenance_state[$account]=retry maintenance_due[$account]=$(( EPOCHSECONDS + ${f[3]:-5} )) ;;
            (stalled) maintenance_state[$account]=stalled maintenance_due[$account]=$(( EPOCHSECONDS + 60 )) ;;
            (*) maintenance_state[$account]=retry maintenance_due[$account]=$(( EPOCHSECONDS + 60 )) ;;
        esac
        maintenance_reason[$account]=${f[2]:-worker_failed}
        return 0
    fi
    [[ -n $defs[$key] ]] || return 0
    account=${key%/*} o_reader=${key#*/}
    due[$key]=$(( EPOCHSECONDS + intervals[$key] ))
    reason[$key]=''
    case $f[1] in
        (pending) phase[$key]=pending ;;
        (released)
            # The reader alone publishes a generation. Keep the durable mail
            # receipt until we have seen that publication, including after boot.
            defs[$key]=$(jq -ce '.pending=null' <<< "$defs[$key]") || return 1
            postcard_follow_save || return
            pending[$key]=0 phase[$key]=watching due[$key]=0 ;;
        (found|quiet)
            last_probe[$key]=$EPOCHSECONDS
            if [[ $f[1] == found ]] && (( !stopping )); then
                if ! postcard_follow_snapshot || [[ $pin != $pins[$key] ]]; then
                    phase[$key]=stalled reason[$key]=reader_or_binding_changed
                elif [[ $metadata[4] == $f[2] ]]; then
                    phase[$key]=publishing generation[$key]=$f[2]
                    postcard_follow_start "$key" mail || return
                else
                    phase[$key]=watching
                fi
            else
                phase[$key]=watching
            fi ;;
        (published)
            pending[$key]=$generation[$key]
            defs[$key]=$(jq -ce --argjson g "$pending[$key]" --arg file "$f[2]" \
                '.pending={generation:$g,file:$file}' <<< "$defs[$key]") || return 1
            postcard_follow_save || return
            phase[$key]=pending ;;
        (retry)
            phase[$key]=retry reason[$key]=$f[2]
            (( due[$key] >= EPOCHSECONDS + ${f[3]:-1} )) || due[$key]=$(( EPOCHSECONDS + f[3] ))
            [[ $f[2] != grant_expired ]] || maintenance_due[$account]=0 ;;
        (stalled) phase[$key]=stalled reason[$key]=$f[2] ;;
        (*) phase[$key]=retry reason[$key]=worker_failed ;;
    esac
    if [[ $phase[$key] == stalled ]]; then
        blocked[$key]=1
    fi
    return 0
}

function postcard_follow_tick {
    typeset key account id
    for id in ${(k)pids}; do
        if kill -0 "$pids[$id]" 2>/dev/null; then
            if [[ $kinds[$id] == probe && -z $overdue[$id] ]] && (( EPOCHSECONDS - since[$id] >= 120 )); then
                overdue[$id]=1
                kill -TERM "$pids[$id]" 2>/dev/null
                kill -CONT "$pids[$id]" 2>/dev/null
            fi
            continue
        fi
        wait $pids[$id] 2>/dev/null
        postcard_follow_complete "$id" || return 1
    done
    typeset -a keys=( ${(ok)defs} )
    integer i n=$#keys
    # Rotate admission among due follows. Slow pages cannot occupy every
    # iteration ahead of a later reader.
    for (( i=0; i<n && ${#pids}<capacity; i++ )); do
        key=$keys[$(( 1 + (round_robin+i)%n ))]
        account=${key%/*}
        [[ -z $pids[$key] && -z $blocked[$key] ]] || continue
        if (( EPOCHSECONDS >= maintenance_due[$account] )); then
            [[ -n $pids[/$account] ]] || postcard_follow_start "/$account" maintenance || return
            continue
        fi
        if [[ $maintenance_state[$account] != ready ]]; then
            phase[$key]=$maintenance_state[$account] reason[$key]=$maintenance_reason[$account]
            due[$key]=$maintenance_due[$account]
            continue
        fi
        (( EPOCHSECONDS >= due[$key] )) || continue
        if (( pending[$key] )); then phase[$key]=checking_reader
        else phase[$key]=probing
        fi
        reason[$key]=''
        postcard_follow_start "$key" probe || return
    done
    (( n == 0 )) || round_robin=$(( (round_robin+1)%n ))
    return 0
}
