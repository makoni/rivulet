#!/bin/bash
# Run from the repository root before building or uploading release assets.
set -euo pipefail
version=$(sed -n 's/.*public static let version = "\([^"]*\)".*/\1/p' Sources/RivuletCore/RivuletCore.swift)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-dev)?$ ]] || { echo 'Invalid source version' >&2; exit 1; }
if [[ $GITHUB_EVENT_NAME == push && ( $GITHUB_REF_NAME != "v$version" || $version == *-dev ) ]]; then
    echo "Expected a release tag matching the stable source version ($version)" >&2
    exit 1
fi
printf '%s\n' "$version"
