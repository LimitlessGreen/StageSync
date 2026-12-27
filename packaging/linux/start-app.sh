#!/bin/sh
# Bedienplatz in der eingestellten Version
exec "$(dirname "$0")/stagectl" app "$@"
