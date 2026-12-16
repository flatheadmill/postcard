function :help:stop {
    help=$(<${functions_source[:help:stop]:A:h}/help.md)
}

function :args:stop {
    eval "$(args -bx h,help -- "$@")"
}

function :execute:stop {
    (( $# == 0 )) || abend 'stop takes no positional arguments'
    postcard_follow_control stop
}
