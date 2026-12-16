function :help:unfollow {
    help=$(<${functions_source[:help:unfollow]:A:h}/help.md)
}

function :args:unfollow {
    eval "$(args -r ,reader -bx h,help -- "$@")"
}

function :execute:unfollow {
    (( $# == 0 )) || abend 'unfollow takes no positional arguments'
    postcard_follow_control unfollow
}
