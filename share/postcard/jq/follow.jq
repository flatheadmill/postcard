def account_name: type == "string" and test("\\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\\z");
def reader_name: type == "string" and test("\\A[a-z0-9][a-z0-9._-]{0,63}\\z");
def plain: type == "string" and length > 0 and (test("[[:cntrl:]\u2028\u2029]")|not);
def definition:
    type == "object" and (.account|account_name) and (.reader|reader_name)
    and (.to|type == "string" and test("\\A[a-z0-9]+(_[a-z0-9]+)*(-[a-z0-9]+(_[a-z0-9]+)*)*\\z"))
    and (.slug == null or (.slug|plain and length <= 64))
    and (.interval|type == "number" and floor == . and . >= 1 and . <= 9007199254740991);
def saved_follow:
    definition and keys==["account","binding","channel","interval","pending","reader","slug","to","ts"]
    and (.binding|type == "object" and keys==["client_id","team_id","user_id"] and all(.client_id,.user_id,.team_id; plain))
    and (.channel|type == "string" and test("\\A[CDG][A-Z0-9]+\\z"))
    and (.ts|type == "string" and test("\\A[0-9]+\\.[0-9]+\\z"))
    and (.pending == null or (.pending|type == "object" and keys==["file","generation"] and
         (.generation|type == "number" and . >= 1 and . <= 9007199254740991 and floor == .)
         and (.file|plain)));
def inventory:
    if length == 1 and (.[0]|type == "array" and all(.[];saved_follow) and
       length == (unique_by([.account,.reader])|length))
    then .[0] else error("invalid follow inventory") end;
