#!/usr/bin/env bash
docker rm -f rsb-src rsb-dst >/dev/null 2>&1 || true
docker network rm rsync-bench-net >/dev/null 2>&1 || true
