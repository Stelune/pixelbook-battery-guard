#!/bin/bash

if [ "${1:-}" = "post" ]; then
    /usr/local/bin/battery-guard.sh --force >/dev/null 2>&1
fi
