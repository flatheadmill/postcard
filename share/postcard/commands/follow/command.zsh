function :help:follow {
    help=$(<${functions_source[:help:follow]:A:h}/help.md)
}

function :args:follow {
    typeset o_interval=15
    eval "$(args -r ,reader -r ,to -s ,slug -d ,interval -bx h,help -- "$@")"
}

function :execute:follow {
    (( $# == 0 )) || abend 'follow takes no positional arguments'
    postcard_follow_control follow
}
