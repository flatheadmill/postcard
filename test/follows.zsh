#!/bin/zsh -f
setopt pipefail no_bgnice
umask 077
typeset root=${ZSH_ARGZERO:A:h:h} fixture=$(mktemp -d /tmp/postcard-follow.XXXXXX)
typeset cli=$root/bin/postcard owner=0 address=workshop
typeset fixture_home=$fixture/home state=$fixture/state config=$fixture/config
typeset readers=$state/postcard/accounts/widgets/readers mail=$state/muster/messages/$address
typeset -a isolated=( env HOME=$fixture_home XDG_CONFIG_HOME=$config XDG_STATE_HOME=$state
    MUSTER_STATE_HOME=$state/muster MUSTER_MESSAGES_SSH= MUSTER_SLUG= FOLLOW_TEST=$fixture
    PATH=$fixture/bin:$PATH )
function cleanup {
    unsetopt err_exit
    if [[ -e $fixture/CA.block ]]; then rm -f -- "$fixture/CA.block"; fi
    if (( owner )); then kill -TERM $owner 2>/dev/null || :; wait $owner 2>/dev/null || :; fi
    if [[ -n ${POSTCARD_RETURN_DRIVER:-} ]]; then "$isolated[@]" "$POSTCARD_RETURN_DRIVER" cleanup "$address" || :; fi
    if (( $1 )); then
        print -u2 -- "Follow fixture failed: $(cat $fixture/err 2>/dev/null)"
    fi
    rm -rf -- "$fixture"
}
trap 'cleanup 1; exit 1' INT TERM HUP
function pc { "$isolated[@]" "$cli" "$@"; }
function ms { "$isolated[@]" muster "$@"; }
function eventually {
    integer attempt
    for attempt in {1..160}; do "$@" && return 0; sleep 0.05; done
    print -u2 -- "timed out: $*"
    pc follows >&2 || :
    return 1
}
function has_files {
    typeset -a inbox=( $mail/.inbox/*(N.) )
    (( $#inbox == $1 ))
}
function state_is {
    pc follows | jq -e --arg reader "$1" --arg state "$2" \
        'any(.follows[];.reader==$reader and .state==$state)' >/dev/null
}
function running { pc status >/dev/null 2>&1; }
function start {
    "$isolated[@]" "$cli" serve > $fixture/out 2>> $fixture/err &
    owner=$!
    eventually running
}
function stop {
    pc stop | jq -e '.owner=="stopped"' >/dev/null
    wait $owner
    owner=0
}
function exercise {
    setopt localoptions err_return
    mkdir -p "$fixture/bin" "$fixture_home/pane/$address" "$readers" "$config/postcard/accounts/widgets"
    ln -s "$root/test/follow-curl.zsh" "$fixture/bin/curl"
    if [[ -n ${POSTCARD_RETURN_DRIVER:-} ]]; then
        isolated+=( MUSTER_TEST_NODE=$(node -p process.execPath) )
        "$isolated[@]" "$POSTCARD_RETURN_DRIVER" setup "$address"
        ln -s "$state/muster/fixture-cli/bin/muster" "$fixture/bin/muster"
        if [[ ${POSTCARD_RETURN_MODE:-rejected} == accepted ]]; then
            "$isolated[@]" "$POSTCARD_RETURN_DRIVER" attach "$address" >/dev/null
        fi
    else
        ln -s "${MUSTER_TEST_CLI:-$commands[muster]}" "$fixture/bin/muster"
    fi
    # Gate the reply after Muster has put the file in the inbox. This catches
    # a stop that throws away a send still awaiting its publication receipt.
    mkdir "$fixture/mail-tool"
    mv "$fixture/bin/muster" "$fixture/mail-tool/muster"
    cat > "$fixture/bin/muster" <<'WRAPPER'
#!/bin/zsh -f
if [[ $1 == messages && $2 == send && -f $FOLLOW_TEST/hold-mail ]]; then
    "$FOLLOW_TEST/mail-tool/muster" "$@" || exit
    : > "$FOLLOW_TEST/mail-published"
    while [[ -f $FOLLOW_TEST/hold-mail ]]; do sleep 0.05; done
else
    exec "$FOLLOW_TEST/mail-tool/muster" "$@"
fi
WRAPPER
    chmod +x "$fixture/bin/muster"
    typeset credentials=$config/postcard/accounts/widgets/credentials.json
    jq -n --argjson expires "$(( $(date +%s) + 300 ))" \
        '{client_id:"123.1",team_id:"T1",user_id:"U1",scope:"channels:history",
          access_token:"fixture-old",refresh_token:"fixture-refresh",expires_at:$expires}' > "$credentials"
    typeset reader channel
    for reader in a b; do
        channel=C${(U)reader}
        jq -n --arg channel "$channel" '{version:1,binding:{client_id:"123.1",team_id:"T1",user_id:"U1"},
            channel:$channel,ts:"1.0",through:"1.0",generation:1}' > "$readers/$reader.json"
        : > "$fixture/$channel.data"
    done
    : > "$fixture/CA.block"
    # A receipt for this window suppresses a bell without advancing B.
    typeset receipts=$state/postcard/sent/team-T1/CB
    mkdir -p "$receipts"
    print -r -- '{"version":1,"binding":{"client_id":"123.1","team_id":"T1","user_id":"U1"},"channel":"CB","thread_ts":"1.0","ts":"2.0","slug":"workshop"}' > "$receipts/2.0.json"
    print -r -- '{"ts":"2.0","user":"U1"}' > "$fixture/CB.data"
    start
    if pc serve >/dev/null 2>&1; then print -u2 'duplicate owner started'; return 1; fi
    for reader in a b; do
        pc --account widgets follow --to "$address" --slug "$address" --reader "$reader" --interval 1 >/dev/null
    done
    eventually test -e "$fixture/blocked"
    pc status | jq -e '.registered==2' >/dev/null
    pc --account widgets follow --to "$address" --slug "$address" --reader b --interval 1 >/dev/null
    eventually state_is b watching
    has_files 0
    : > "$fixture/CB.throttle"
    print -r -- '{"ts":"3.0","user":"U2"}' >> "$fixture/CB.data"
    eventually state_is b retry
    : > "$fixture/CB.tls"
    rm "$fixture/CB.throttle"
    function transient_tls {
        pc follows | jq -e 'any(.follows[];.reader=="b" and .state=="retry" and .reason=="transport")' >/dev/null
    }
    eventually transient_tls
    rm "$fixture/CB.tls"
    eventually state_is b pending
    has_files 1
    print -r -- '{"ts":"3.0","user":"U2"}' > "$fixture/CA.data"
    rm "$fixture/CA.block"
    eventually state_is a pending
    has_files 2
    [[ $(wc -l < "$fixture/refreshes") -eq 1 ]]
    jq -es 'all(.[];.generation==1 and .through=="1.0")' "$readers/"*.json >/dev/null
    if [[ -n ${POSTCARD_RETURN_DRIVER:-} ]]; then
        if [[ ${POSTCARD_RETURN_MODE:-rejected} == accepted ]]; then
            [[ $(rg -c '^accepted ' "$state/muster/turns") == 2 ]]
            "$isolated[@]" "$POSTCARD_RETURN_DRIVER" down "$address"
        else
            [[ ! -e $state/muster/codex/app-server.pid ]]
            [[ $(rg -c '^rejected$' "$state/muster/turns") == 2 ]]
        fi
        [[ ! -e $mail/.read ]]
        typeset -a queue=( $state/muster/codex/nudges/{processing,requests}/*.json(N.) )
        (( $#queue == 0 ))
    fi
    typeset calls=$(wc -l < "$fixture/CB.calls")
    if [[ ${POSTCARD_TEST_RESTART:-orderly} == crash ]]; then
        kill -KILL "$owner"
        wait "$owner" 2>/dev/null || :
        owner=0
    else
        stop
    fi
    pc follows | jq -e '.owner=="unreachable" and all(.follows[];.pending.generation==1 and (has("state")|not))' > /dev/null
    start
    eventually state_is b pending
    has_files 2
    [[ $(wc -l < "$fixture/CB.calls") -eq $calls ]]
    # Optional integration driver opens the returning fixture TUI and supplies its
    # actual mailbox read. Standalone runs exercise the same real mailbox directly.
    if [[ -n ${POSTCARD_RETURN_DRIVER:-} ]]; then
        "$isolated[@]" "$POSTCARD_RETURN_DRIVER" attach "$address" > "$fixture/batch"
    else
        ms messages read --slug "$address" > "$fixture/batch"
    fi
    ms messages peek --slug "$address" && return 1
    [[ $(wc -l < "$mail/.read") -eq 1 ]]
    for reader in a b; do
        rg -Fq "postcard --account widgets thread --reader $reader" "$fixture/batch"
        pc --account widgets thread --reader "$reader" | jq -e '.generation==1 and (.messages|length)>0' >/dev/null
    done
    jq -es 'all(.[];.generation==2)' "$readers/"*.json >/dev/null
    : > "$fixture/hold-mail"
    print -r -- '{"ts":"4.0","user":"U2"}' >> "$fixture/CA.data"
    eventually test -e "$fixture/mail-published"
    kill -TERM "$owner"
    rm "$fixture/hold-mail"
    wait "$owner"
    owner=0
    has_files 3
    pc follows | jq -e 'any(.follows[];.reader=="a" and .pending.generation==2)' >/dev/null
    start
    pc --account widgets unfollow --reader b >/dev/null
    stop
    start
    pc follows | jq -e '[.follows[].reader]==["a"]' >/dev/null
    [[ -f $readers/b.json && -f $receipts/2.0.json ]]
    # Read with no new messages: an empty publication also releases an older
    # receipt. On return the owner must remove it from the durable inventory.
    : > "$fixture/CA.data"
    pc --account widgets thread --reader a | jq -e '.messages==[]' >/dev/null
    function released {
        pc follows | jq -e 'any(.follows[];.reader=="a" and .pending==null and .state=="watching")' >/dev/null
    }
    eventually released

    # Deletion during a live observation cannot authorize a later publication.
    rm -f "$fixture/blocked"
    : > "$fixture/CA.block"
    eventually test -e "$fixture/blocked"
    pc --account widgets unfollow --reader a >/dev/null
    print -r -- '{"ts":"5.0","user":"U2"}' > "$fixture/CA.data"
    rm "$fixture/CA.block"
    stop
    has_files 3
    start
    pc follows | jq -e '.follows==[]' >/dev/null
    pc --account widgets follow --reader a --to "$address" --interval 1 >/dev/null
    stop
    # Simulate a replacement saved account with a due rotating grant. The
    # registration belongs to the old principal and must never redeem this one.
    jq '.user_id="UOTHER"|.expires_at=1' "$credentials" > "$fixture/replaced"
    mv "$fixture/replaced" "$credentials"
    start
    eventually state_is a stalled
    pc follows | jq -e '.follows[0].reason=="binding_changed"' >/dev/null
    [[ $(wc -l < "$fixture/refreshes") -eq 1 ]]
    stop
    print -r -- 'follows: two readers, independent probes, renewal, throttle, durable mail, restart, read and unfollow passed'

}
exercise
integer result=$?
cleanup $result
exit $result
