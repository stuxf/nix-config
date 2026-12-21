#!/usr/bin/env nix-shell
#!nix-shell -i bash -p bash curl jq
# shellcheck shell=bash

set -euo pipefail

manifestFile="$(dirname "${BASH_SOURCE[0]}")/manifest.json"
baseUrl=https://downloads.claude.ai/claude-code-releases

version="${1:-$(curl -sSfL "$baseUrl/latest")}"
curl -sSfL "$baseUrl/$version/manifest.zst.json" | jq -S . >"$manifestFile"
echo "claude-code $(jq -r .version "$manifestFile")"
