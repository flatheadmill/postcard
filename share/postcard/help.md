# desc
Search, read, watch and send Slack messages.
# opt account -- < name >
Select the local account name.
# opt help
Display help for `postcard`.
# man
## DESCRIPTION
Postcard is machine-facing Slack tooling for programs and language models.
Login authorizes and saves a local Slack user grant. Search finds messages,
alias names exact account-local threads, and thread retrieves their messages.
Watch rings when a named reader has unread messages. Serve owns registered follows and sends their read instructions to Muster. Only thread advances a reader.
Post sends a Markdown card, optionally with files, to an exact thread,
conversation or user. Fetch retrieves a Slack-hosted original to a new local
path and returns a JSON receipt.
Retrievals return JSON pages; post returns the sent message's receipt using
your checked Slack identity.

Slack commands quietly renew due grants before taking their access snapshot.
Renewer performs one maintenance pass over saved accounts for a scheduler.
For a standing Muster window, register an existing reader with `follow`
under a shared `postcard serve` process. Use `follows` to check its state.
Run the named thread read in each notification to resume watching.

Foreground `watch` writes to stdout and stops on a failed renewal, unusable
access or a failed Slack request. See `postcard watch --help` for use with
`muster monitor`. Do not run both mechanisms for one reader.

Slack remains the human interface. Postcard preserves literal message data
and exposes pagination for the caller to continue explicitly.
## OPTIONS
> options
## COMMANDS
> commands
