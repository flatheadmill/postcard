#!/bin/zsh -f
# Only the destination under the disposable test home is ever consulted.
setopt err_exit
typeset header=$(cat)
case $argv[-1] in
    (https://slack.com/api/oauth.v2.access)
        print -r -- refresh >> $FOLLOW_TEST/refreshes
        while (( $# )); do
            case $1 in
                (--output) typeset output=$2 ;;
                (--dump-header) typeset headers=$2 ;;
            esac
            shift
        done
        print -r -- 'HTTP/1.1 200 OK' > "$headers"
        print -r -- '{"ok":true,"token_type":"user","access_token":"fixture-new","refresh_token":"fixture-next","expires_in":43200,"scope":"channels:history"}' > "$output"
        print -rn -- 200 ;;
    (https://slack.com/api/conversations.replies)
        typeset channel='' after='' headers=''
        while (( $# )); do
            case $1 in
                (channel=*) channel=${1#channel=} ;;
                (oldest=*) after=${1#oldest=} ;;
                (--dump-header) headers=$2 ;;
            esac
            shift
        done
        print -r -- "$after" >> "$FOLLOW_TEST/$channel.calls"
        if [[ -e $FOLLOW_TEST/$channel.block ]]; then
            : > "$FOLLOW_TEST/blocked"
            while [[ -e $FOLLOW_TEST/$channel.block ]]; do sleep 0.05; done
        fi
        if [[ -e $FOLLOW_TEST/$channel.tls ]]; then exit 35; fi
        if [[ -e $FOLLOW_TEST/$channel.throttle ]]; then
            printf 'HTTP/1.1 429 Too Many Requests\r\nRetry-After: 2\r\n' > "$headers"
            exit 22
        fi
        jq -cs --arg after "$after" \
            '{ok:true,messages:map(select((.ts|tonumber)>($after|tonumber)))}' "$FOLLOW_TEST/$channel.data" ;;
    (*) print -u2 -- 'unexpected fixture request'; exit 98 ;;
esac
