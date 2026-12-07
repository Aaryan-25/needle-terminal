#!/bin/sh
# {{name}}: a Needle extension written as a shell script.
# It talks to Needle with lines of words separated by TABs (Ctrl+E → BRIDGE has the full list).
# What it prints goes to Needle; what Needle says arrives on its input. Its errors (>&2) go to the JOURNAL.
# Save this file and it restarts by itself.

# tell Needle what it offers
printf 'command\t{{name}}:hello\tSays hello from a shell script\n'
printf 'key\tctrl+alt+j\t{{name}}:hello\n'
printf 'on\tdoc.save\n'                  # send me "event doc.save …" after every save

# then listen, one line at a time
while IFS= read -r line; do
  kind="$(printf '%s' "$line" | cut -f1)"
  case "$kind" in
    hello) echo "{{name}} started" >&2 ;;
    run)   printf 'say\tHello from {{name}}, a shell script!\n' ;;
    event) printf 'log\tsaved: %s\n' "$(printf '%s' "$line" | cut -f3)" ;;
    reply) ;;                             # answers to "call" lines
    bye)   exit 0 ;;
  esac
done
