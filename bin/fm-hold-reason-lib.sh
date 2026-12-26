#!/usr/bin/env bash
# fm-hold-reason-lib.sh - the one reversible encoding of a captain-hold reason.
#
# tasks-axi stores a hold reason as one markdown line inside a parenthesised tag,
# so its own `hold` refuses parentheses and line breaks. A decision reason is
# ordinary prose, so bin/fm-captain-hold.sh encodes the reason where it writes
# it and every reader that shows it decodes it again, instead of banning the
# characters. Stored reasons use the reserved fm-hold-v1: prefix followed by
# base64-encoded reason bytes. Unmarked reasons are plain text. Readers decode only
# the hold-reason field, once, and keep line breaks in quoted output strings.
#
# Source this file; it defines functions only.

# fm_hold_reason_encode <reason>: print the storable form, no trailing newline.
fm_hold_reason_encode() {
  printf '%s' "$1" | python3 -I -c '
import base64, sys

sys.stdout.buffer.write(b"fm-hold-v1:" + base64.b64encode(sys.stdin.buffer.read()))
'
}

# fm_hold_reason_decode_stream [toon|markdown|json]: decode marked reason fields.
# Each form uses a runtime its own producer already requires: queue output
# (toon) uses the native queue's Python, the fleet snapshot (json) uses its jq,
# and hand-kept Markdown stays on Perl so a manual home needs no Python.
# All three keep the stored text of a payload that is not canonical base64 of
# valid UTF-8 without Unicode noncharacters. Historical literals that meet
# these conditions remain indistinguishable from encoded reasons.
fm_hold_reason_decode_stream() {
  case "${1:-toon}" in
    markdown) fm_hold_reason_decode_markdown ;;
    json) fm_hold_reason_decode_json ;;
    *) fm_hold_reason_decode_toon ;;
  esac
}

# Works on bytes, so anything outside a decoded reason passes through untouched.
fm_hold_reason_decode_markdown() {
  perl -MMIME::Base64=encode_base64,decode_base64 -e '
    use strict;
    use warnings;
    binmode STDIN;
    binmode STDOUT;
    my %short = ("\"" => "\\\"", "\\" => "\\\\", "\x08" => "\\b", "\t" => "\\t",
      "\n" => "\\n", "\f" => "\\f", "\r" => "\\r");
    sub decode_field {
      my ($value) = @_;
      my $payload = substr($value, length "fm-hold-v1:");
      my $bytes = decode_base64($payload);
      return $value unless encode_base64($bytes, "") eq $payload;
      my $copy = $bytes;
      return $value unless utf8::decode($copy)
        && $copy !~ /[^\x{0}-\x{d7ff}\x{e000}-\x{10ffff}]|\p{Noncharacter_Code_Point}/;
      $bytes =~ s/(["\\\x00-\x1f])/$short{$1} \/\/ sprintf("\\u%04x", ord $1)/ge;
      return "\"$bytes\"";
    }
    my $space = qr/
      \s | \xc2[\x85\xa0] | \xe1\x9a\x80 |
      \xe2\x80[\x80-\x8a\xa8\xa9\xaf] | \xe2\x81\x9f | \xe3\x80\x80
    /ax;
    while (my $line = <STDIN>) {
      $line =~ s{^([-*] .*\(hold:$space*)(fm-hold-v1:[A-Za-z0-9+/]*={0,2})(\).*)$}
        {$1 . decode_field($2) . $3}ae;
      print $line;
    }
  '
}

# jq replaces invalid UTF-8 while decoding, so re-encoding the result and
# comparing payloads rejects both invalid text and non-canonical base64.
# -e keeps empty input an error rather than an empty success.
fm_hold_reason_decode_json() {
  jq -ce '
    def decode_reason:
      if type == "string" and startswith("fm-hold-v1:") then
        . as $stored
        | .[("fm-hold-v1:" | length):] as $payload
        | (try ($payload | @base64d) catch null) as $decoded
        | if $decoded != null and ($decoded | @base64) == $payload
             and ($decoded | any(explode[]; (. >= 64976 and . <= 65007) or . % 65536 >= 65534) | not)
          then $decoded else $stored end
      else . end;
    .records |= map(if has("hold_reason") then .hold_reason |= decode_reason else . end)
  '
}

fm_hold_reason_decode_toon() {
  python3 -I -c '
import base64, json, re, signal, sys

signal.signal(signal.SIGPIPE, signal.SIG_DFL)
MARK = "fm-hold-v1:"
FIELD = re.compile(r"\"(?:[^\"\\]|\\.)*\"|[^,\n]+")
TABLE = re.compile(r"tasks\[[0-9]+\]\{([^}]*)\}:\n?")


def decode_field(raw):
    value = json.loads(raw) if raw.startswith("\"") else raw
    if not value.startswith(MARK):
        return raw
    payload = value[len(MARK):]
    try:
        data = base64.b64decode(payload, validate=True)
        if base64.b64encode(data).decode("ascii") != payload:
            return raw
        decoded = data.decode("utf-8")
    except ValueError:
        return raw
    if any(0xFDD0 <= point <= 0xFDEF or point % 0x10000 >= 0xFFFE for point in map(ord, decoded)):
        return raw
    return json.dumps(decoded, ensure_ascii=False)


# Undecodable input bytes round-trip unchanged through surrogateescape.
column, task = None, False
for raw_line in sys.stdin.buffer:
    line = raw_line.decode("utf-8", "surrogateescape")
    table = TABLE.fullmatch(line)
    if table:
        names = table.group(1).split(",")
        column = names.index("hold_reason") if "hold_reason" in names else None
        task = False
    elif column is not None and line.startswith("  "):
        fields = list(FIELD.finditer(line, 2))
        if column < len(fields):
            field = fields[column]
            line = line[:field.start()] + decode_field(field.group()) + line[field.end():]
    elif task and line.startswith("  hold_reason: "):
        body = line[len("  hold_reason: "):]
        end = "\n" if body.endswith("\n") else ""
        line = "  hold_reason: " + decode_field(body[:len(body) - len(end)]) + end
    elif not line.startswith("  "):
        column, task = None, line == "task:\n"
    sys.stdout.buffer.write(line.encode("utf-8", "surrogateescape"))
'
}
