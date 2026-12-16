function :help:watch {
    help=$(<${functions_source[:help:watch]:A:h}/help.md)
}

function :args:watch {
    typeset o_interval=15
    eval "$(args ,slug -r ,reader -d ,interval -bx h,help -- "$@")"
}

function :execute:watch {
    setopt localoptions localtraps pipefail no_bgnice extendedglob
    (( $# == 0 )) || abend 'watch takes no positional arguments'
    [[ ! -v o_slug ]] || postcard_label_check slug "$o_slug" || return
    [[ $o_reader =~ '^[a-z0-9][a-z0-9._-]{0,63}$' ]] || abend 'invalid reader name'
    [[ $o_interval == <-> ]] || abend 'interval must be a positive whole number of seconds'
    typeset interval=${o_interval##0#}
    [[ -n $interval ]] || abend 'interval must be a positive whole number of seconds'
    # zselect parses centiseconds into a signed native long. Check before
    # appending the two zeroes so a large argument cannot wrap into a busy loop.
    (( $#interval < 17 )) || {
        [[ $#interval == 17 && ! $interval > 92233720368547758 ]] || abend 'interval exceeds the native timer range'
    }

    typeset account channel ts after cursor record work='' sent_dir='' saved_umask=$(umask)
    typeset notice failure='' probe_failure probe_reason probe_delay
    typeset directory=${functions_source[:execute:watch]:A:h}
    typeset -a fields=() metadata=() principal=() sent_parents=() candidates=()
    typeset -A seen=()
    integer count=100 child generation pending=0 found postcard_account_allow_expired=1 watch_stopping=0
    float next_probe=0 next_maintenance=0 now deadline
    zmodload zsh/parameter zsh/zselect zsh/stat || return

    function postcard_watch_cleanup {
        watch_stopping=1
        typeset job
        for job in ${(k)jobstates}; do
            kill -TERM %$job 2>/dev/null
        done
        wait 2>/dev/null
        [[ -z $work ]] || rm -rf -- "$work"
        work=''
        umask $saved_umask
    }
    function postcard_watch_read {
        postcard_reader_read || return
        [[ $metadata[1] == $channel && $metadata[2] == $ts ]] || {
            warn 'reader %s changed its thread address' "$o_reader"; return 1
        }
    }
    function postcard_watch_notice {
        # Like the bell, the final notice must be interruptible on a full pipe.
        print -r -- "$notice" &
        child=$!
        wait $child || { warn 'watch notification output failed'; return 1; }
    }
    # Signal paths clean up explicitly; cleanup is safe if always also unwinds.
    # Reap jobs before removing scratch, even just before a PID was recorded.
    trap 'postcard_watch_cleanup; exit 130' INT
    trap 'postcard_watch_cleanup; exit 143' TERM HUP
    trap 'warn "watch notification output failed"; postcard_watch_cleanup; exit 141' PIPE
    typeset postcard_account_cleanup=postcard_watch_cleanup
    {
        umask 077
        work=$(mktemp -d "${TMPDIR:-/tmp}/postcard.watch.XXXXXX") || return
        postcard_account_read || return
        # Pin the selection even while access is expired. Another saved account
        # cannot redirect this watch, and login may change tokens, not identity.
        typeset o_account=$account
        principal=( "$fields[1]" "$fields[2]" "$fields[3]" )
        record=${XDG_STATE_HOME:-$HOME/.local/state}/postcard/accounts/$account/readers/$o_reader.json
        postcard_reader_read || return
        channel=$metadata[1] ts=$metadata[2]
        if [[ -v o_slug ]]; then
            postcard_sent_directory || { sent_dir=''; warn 'local receipts unavailable; own-post notifications may occur'; }
        fi
        while true; do
            postcard_watch_read || return
            now=$EPOCHREALTIME
            # Maintenance has its own deadline. Neither an unread bell nor a
            # long message interval can postpone credential health indefinitely.
            if (( now >= next_maintenance || (now >= next_probe && metadata[4] != pending) )); then
                postcard_account || return
                [[ $fields[1] == $principal[1] && $fields[2] == $principal[2] && $fields[3] == $principal[3] ]] || {
                    warn 'account %s changed its client, workspace or user binding' "$account"; return 1
                }
                # A watcher owns observation, not recovery. Leave failed
                # maintenance to the human instead of keeping a retry loop alive.
                if [[ $renewal_health != ready ]] || (( ! grant_usable )); then
                    warn 'account %s: %s' "$account" "${renewal_message:-access is unusable}"
                    if [[ $renewal_health == login ]]; then
                        failure=" Reauthentication is required. Ask the human to coordinate one login: postcard --account ${(q)account} login --client-id ${(q)fields[1]}."
                    fi
                    return 1
                fi
                next_maintenance=$(( EPOCHREALTIME + 900 ))
                # Renew promptly when a short-lived grant expires.
                (( fields[5] <= EPOCHSECONDS || fields[5] >= next_maintenance )) || next_maintenance=$fields[5]
            fi
            if (( metadata[4] != pending && grant_usable && EPOCHREALTIME >= next_probe )); then
                after=$metadata[3] generation=$metadata[4]
                postcard_watch_probe || return
                if (( found )); then
                    # A publication during the probe discards its observation.
                    # A publication racing stdout may still yield a stale hint;
                    # pending always names the generation actually probed.
                    postcard_watch_read || return
                    if (( metadata[4] == generation )); then
                        # A builtin can defer traps while stdout is blocked.
                        # Own it as a job so the parent can stop and reap it.
                        # Account and reader grammars make these bare command
                        # arguments safe to reproduce in the instruction.
                        postcard_reader_bell "$account" "$o_reader" &
                        child=$!
                        wait $child || {
                            warn 'watch notification output failed'; return 1
                        }
                        pending=$generation
                    fi
                fi
                next_probe=$(( EPOCHREALTIME + interval ))
            fi
            # Local inspection retains the requested interval. Health wakes may
            # occur earlier, but they never move the next Slack probe forward.
            now=$EPOCHREALTIME
            deadline=$(( now + interval ))
            (( next_probe <= now || next_probe >= deadline )) || deadline=$next_probe
            (( next_maintenance >= deadline )) || deadline=$next_maintenance
            # Waiting on a job keeps cancellation out of zselect's EINTR loop.
            integer delay=$(( (deadline - now) * 100 ))
            (( delay > 0 )) || delay=1
            zselect -t $delay &
            child=$!
            wait $child
        done
    } always {
        integer watch_result=$?
        if (( watch_result != 0 && ! watch_stopping )); then
            notice="Postcard watch stopped for account ${account:-${o_account:-unknown}}. Inform the human user. Do not troubleshoot, repair credentials, restart the watcher, or start competing login attempts.${failure}"
            postcard_watch_notice
        fi
        postcard_watch_cleanup
    }
}
