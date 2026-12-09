# Tools for release-prepare.sh: bzip2 compression, splitting, checksums.
# Kept apart from pi-gen's own Dockerfile so that file stays as upstream.
FROM debian:trixie-slim

RUN apt-get update \
	&& apt-get install -y --no-install-recommends coreutils pbzip2 \
	&& rm -rf /var/lib/apt/lists/*

WORKDIR /data
