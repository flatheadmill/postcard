# Local snapshots check both bindings before an observation can become a bell.
# account, o_reader and work belong to the caller. The grant stays in fields,
# never in a worker result, the inventory, command arguments or a control reply.
function postcard_follow_snapshot {
    typeset o_account=$account record=$reader_root/$account/readers/$o_reader.json
    integer postcard_account_allow_expired=1
    postcard_account_read && postcard_reader_read || return 1
    pin=$(jq -cn --arg client "$fields[1]" --arg team "$fields[2]" --arg user "$fields[3]" \
        --arg channel "$metadata[1]" --arg ts "$metadata[2]" \
        '{binding:{client_id:$client,team_id:$team,user_id:$user},channel:$channel,ts:$ts}') || return
}

function postcard_follow_observe {
    typeset -a fields metadata candidates sent_parents
    typeset -A seen
    typeset account=${key%/*} o_reader=${key#*/} account_grant pin
    typeset channel ts after cursor sent_dir='' directory=$share/commands/watch
    typeset probe_failure=retry probe_reason=invalid_page
    integer probe_delay=0 probe_deadline=$(( EPOCHSECONDS + 120 )) child count=100 found=0
    if ! postcard_follow_snapshot || [[ $pin != $pins[$key] ]]; then
        print -r -- 'stalled reader_or_binding_changed'
        return
    fi
    if (( pending[$key] )); then
        if [[ $metadata[4] == $pending[$key] ]]; then
            print -r -- "pending $metadata[4]"
        else
            print -r -- "released $metadata[4]"
        fi
        return
    fi
    if (( fields[5] && fields[5] <= EPOCHSECONDS )); then
        print -r -- 'retry grant_expired'
        return
    fi
    channel=$metadata[1] ts=$metadata[2] after=$metadata[3]
    if [[ -n $labels[$key] ]]; then
        typeset o_slug=$labels[$key]
        postcard_sent_directory || sent_dir=''
    fi
    if ! postcard_watch_probe; then
        print -r -- "$probe_failure $probe_reason $probe_delay"
    elif (( found )); then
        print -r -- "found $metadata[4]"
    else
        print -r -- "quiet $metadata[4]"
    fi
}

# Maintenance is coalesced per account and uses exactly the existing marked,
# locked operation. A pending reader still participates in this clock.
function postcard_follow_maintain {
    typeset account=$1 o_account=$1 account_grant renewal_health renewal_message
    typeset -a fields
    integer grant_usable next postcard_account_allow_expired=1
    typeset current
    if ! postcard_account_read; then
        print -r -- 'stalled invalid_account'
        return
    fi
    current=$(jq -cn --arg client "$fields[1]" --arg team "$fields[2]" --arg user "$fields[3]" \
        '{client_id:$client,team_id:$team,user_id:$user}') || return
    # Compare to every follow on this account. An old invalid follow cannot
    # authorize renewal for a different principal, or block a valid sibling.
    if ! print -rl -- "${(@v)defs}" | jq -se --arg account "$account" --argjson binding "$current" \
        'any(.[];.account==$account and .binding==$binding)' >/dev/null; then
        print -r -- 'stalled binding_changed'
        return
    fi
    if ! postcard_account "$fields[1]" "$fields[2]" "$fields[3]"; then
        print -r -- 'stalled invalid_account'
    elif [[ $renewal_health == login ]]; then
        print -r -- 'stalled login_required'
    elif [[ $renewal_health != ready ]] || (( ! grant_usable )); then
        integer delay=60
        [[ $renewal_health != busy ]] || delay=5
        (( fields[8] <= EPOCHSECONDS )) || delay=$(( fields[8] - EPOCHSECONDS ))
        print -r -- "retry credential_$renewal_health $delay"
    else
        next=$(( EPOCHSECONDS + 900 ))
        if (( fields[5] )); then
            if (( fields[5] > EPOCHSECONDS + 3600 )); then
                (( next <= fields[5] - 3599 )) || next=$(( fields[5] - 3599 ))
            else
                (( next <= fields[5] )) || next=$fields[5]
            fi
        fi
        print -r -- "ready $next"
    fi
}

function postcard_follow_mail {
    typeset account=${key%/*} reader=${key#*/} receipt
    # Muster may emit turn acceptance before its final inbox receipt. Its
    # warning about a failed nudge leaves that final receipt successful.
    # Suppress the sender inferred from a launching window. This service
    # delivers to the recipient and does not write a project window's outbox.
    if postcard_reader_bell "$account" "$reader" |
        "$mail_timeout" -k 2 30 "$muster_bin" messages send --slug "$targets[$key]" --from '' > "$work/mail" 2> "$work/mail-error"; then
        receipt=$(jq -scre 'last | select(.status=="ok") | .file |
            select(type=="string" and test("\\A[0-9A-Za-z._-]+\\z"))' "$work/mail") || receipt=''
        if [[ -n $receipt ]]; then
            print -r -- "published $receipt"
            return
        fi
    fi
    if [[ -f $work/mail-error ]] && command grep -Eq '^fatal: (no window exists for address:|retired address )' "$work/mail-error"; then
        print -r -- 'stalled mailbox_address'
    else
        print -r -- 'retry mailbox_unconfirmed 30'
    fi
}
