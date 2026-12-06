#!/bin/bash
exec 3<>/dev/tcp/127.0.0.1/__PORT__ || { echo "gh: the sandbox's gh shim cannot be reached" >&2; exit 127; }
printf '%s\0' "$PWD" "$#" "$@" >&3
IFS=' ' read -r status out err <&3
[[ $status =~ ^[0-9]+$ && $out =~ ^[0-9]+$ && $err =~ ^[0-9]+$ ]] || { echo "gh: the sandbox's gh shim sent no answer" >&2; exit 127; }
head -c "$out" <&3
head -c "$err" <&3 >&2
exit "$status"
