function :help:follows {
    help=$(<${functions_source[:help:follows]:A:h}/help.md)
}

function :args:follows {
    eval "$(args -bx h,help -- "$@")"
}

function :execute:follows {
    (( $# == 0 )) || abend 'follows takes no positional arguments'
    postcard_follow_control follows
}
