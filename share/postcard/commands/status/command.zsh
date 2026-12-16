function :help:status {
    help=$(<${functions_source[:help:status]:A:h}/help.md)
}

function :args:status {
    eval "$(args -bx h,help -- "$@")"
}

function :execute:status {
    (( $# == 0 )) || abend 'status takes no positional arguments'
    postcard_follow_control status
}
