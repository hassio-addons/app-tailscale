#!/usr/bin/env bash
# shellcheck shell=bash

set -e

declare is_supported=0

iptables -t mangle -N probe_owner 2>/dev/null || true
iptables -t mangle -A probe_owner -m owner --gid-owner 0 -j RETURN 2>/dev/null || is_supported=$?
iptables -t mangle -F probe_owner 2>/dev/null || true
iptables -t mangle -X probe_owner 2>/dev/null || true
exit $is_supported
