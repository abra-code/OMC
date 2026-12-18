# shift_ids.awk - adds "offset" to the number of every "id": <number> in ActionUI JSON text.
# Run as: awk -v offset=<integer> -f shift_ids.awk
# Only the "id" key is changed (not "valueId" or other keys that end in id). Spaces and tabs around
# the colon are kept as they are. Character classes are left out on purpose: mawk, the awk of
# Debian and Ubuntu, may not have them.
{
    rest = $0
    out = ""
    while (match(rest, /"id"[ \t]*:[ \t]*[0-9]+/)) {
        start = RSTART
        len = RLENGTH
        token = substr(rest, start, len)
        digits = token
        sub(/^"id"[ \t]*:[ \t]*/, "", digits)
        prefix = substr(token, 1, len - length(digits))
        out = out substr(rest, 1, start - 1) prefix (digits + offset)
        rest = substr(rest, start + len)
    }
    print out rest
}
