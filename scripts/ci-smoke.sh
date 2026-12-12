#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
    cat <<'EOF'
Usage: ci-smoke.sh [--engine podman|docker] [--image IMAGE] [--skip-lfs]

Run scripts/ci-checks.sh, the checks GitHub Actions runs on every pull
request and push, in a Fedora container. Use it on a host that is not Fedora
(or to check against a clean Fedora install). It does not prepare or build
the kernel.

  --skip-lfs   Do not run "git lfs pull" in the container. The Radxa archives
               must then already be materialised in the working tree.
EOF
}

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck disable=SC1091
source "$repo_root/config/dragon-q8b.env"
engine=
image="fedora:${FEDORA_RELEASE:?}"
skip_lfs=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --engine) engine=${2:?missing container engine}; shift 2 ;;
        --image) image=${2:?missing container image}; shift 2 ;;
        --skip-lfs) skip_lfs=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

if [[ -z "$engine" ]]; then
    if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
        engine=docker
    elif command -v podman >/dev/null 2>&1 && podman info >/dev/null 2>&1; then
        engine=podman
    else
        echo "no usable Docker or Podman engine found" >&2
        echo "start Docker Desktop or run 'podman machine start'" >&2
        exit 1
    fi
fi

case "$engine" in
    podman|docker) command -v "$engine" >/dev/null || {
        echo "container engine not found: $engine" >&2
        exit 1
    } ;;
    *) echo "unsupported container engine: $engine" >&2; exit 2 ;;
esac

echo "Running CI checks with $engine and $image"

"$engine" run --rm --interactive \
    --env GITHUB_WORKSPACE=/tmp/dragon-q8b-workspace \
    --volume "$repo_root:/src:ro" \
    "$image" bash -s -- "$skip_lfs" <<'EOF'
set -Eeuo pipefail

skip_lfs=${1:?missing LFS mode}
# The tools scripts/ci-checks.sh needs; build-publish.yml installs them in its
# "Install Fedora build tools and Git LFS" step.
dnf -y --disablerepo='*openh264*' install \
    bash coreutils git git-lfs findutils grep sed awk diffutils \
    rpm-build rpmdevtools kernel-rpm-macros systemd-rpm-macros python3-devel \
    make gcc dtc binutils tar gzip xz ShellCheck patch kernel-devel dotnet-sdk-10.0 util-linux

mkdir -p "$GITHUB_WORKSPACE"
cp -a /src/. "$GITHUB_WORKSPACE/"
repo_root="${GITHUB_WORKSPACE:?GITHUB_WORKSPACE is unset}"
git config --global --add safe.directory "$repo_root"
git -C "$repo_root" rev-parse --show-toplevel
if [[ "$skip_lfs" -eq 0 ]]; then
    git -C "$repo_root" lfs install --local
    git -C "$repo_root" lfs pull
fi

bash "$repo_root/scripts/ci-checks.sh"
EOF
