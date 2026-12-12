#!/usr/bin/env bash
# Backticks in single quotes below are Markdown, not command substitutions.
# shellcheck disable=SC2016
set -Eeuo pipefail

usage() {
    cat <<'EOF'
Usage: propose-refresh.sh COMMAND [OPTIONS]

Put the refreshed inputs that scripts/refresh-vendor.sh left in the working
tree on a branch of their own and open a pull request for them, instead of
committing them to main. Used by the vendor refresh workflow.

Commands:
  changed
      Succeed when the working tree holds refreshed inputs that differ from
      HEAD, fail (status 1) when it does not.
  status --branch NAME
      Print "same" when the remote branch already holds exactly the tree the
      working tree would give, "different" when it holds something else, and
      "absent" when there is no such branch.
  push --branch NAME --title TEXT --message TEXT
       (--body-file FILE | --kernel-result RESULT [--run-url URL])
      Commit the refreshed inputs to NAME, push it and open or update its
      pull request. The last line printed is "current" when nothing changed,
      "unchanged" when the branch already holds this refresh, "manual" when
      the branch has commits from a maintainer (it is left alone), otherwise
      "pushed". Without --body-file the description is written here: what
      changed, which packages a merge rebuilds, and what the run checked.
      RESULT is the kernel step's outcome: pass, unchanged, fail or infra.
  close --branch NAME --comment TEXT
      Close the open pull request of NAME and delete the branch, unless the
      branch has commits from a maintainer.

Options:
  --base NAME     Branch the pull request targets (default: main)
  --remote NAME   Git remote (default: origin)

push and close call gh, which reads its token from GH_TOKEN.
EOF
}

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$repo_root"

# Everything refresh-vendor.sh writes.
refresh_paths=(
    vendor
    config/dragon-q8b.env
    config/armbian-sc8280xp-edge-patches.list
    config/armbian-sc8280xp-edge-patches.sha256
    packaging/inputs.lock
    packaging/qnn
)
bot_name='github-actions[bot]'
bot_email='41898282+github-actions[bot]@users.noreply.github.com'

fail() { printf 'propose-refresh: %s\n' "$*" >&2; exit 1; }

command=${1:-}
[[ $# -gt 0 ]] && shift
branch=
base=main
remote=origin
title=
message=
body_file=
comment=
kernel_result=
run_url=
while [[ $# -gt 0 ]]; do
    case "$1" in
        --branch) branch=${2:?missing branch}; shift 2 ;;
        --base) base=${2:?missing base}; shift 2 ;;
        --remote) remote=${2:?missing remote}; shift 2 ;;
        --title) title=${2:?missing title}; shift 2 ;;
        --message) message=${2:?missing message}; shift 2 ;;
        --body-file) body_file=${2:?missing body file}; shift 2 ;;
        --comment) comment=${2:?missing comment}; shift 2 ;;
        --kernel-result) kernel_result=${2:?missing kernel result}; shift 2 ;;
        --run-url) run_url=${2:?missing run URL}; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; fail "unknown argument: $1" ;;
    esac
done

# The tree a commit of the refreshed inputs on top of HEAD would have. Uses
# an index of its own, so the real index and the working tree stay as they
# are.
candidate_tree() {
    local index tree
    index=$(mktemp)
    GIT_INDEX_FILE=$index git read-tree HEAD
    GIT_INDEX_FILE=$index git add -A -- "${refresh_paths[@]}"
    tree=$(GIT_INDEX_FILE=$index git write-tree)
    rm -f "$index"
    printf '%s\n' "$tree"
}

changed_files() {
    git status --porcelain=v1 --untracked-files=all -- "${refresh_paths[@]}" | cut -c4-
}

# Fetch the remote branch. Returns 1 when it does not exist.
fetch_branch() {
    git ls-remote --exit-code --heads "$remote" "refs/heads/$branch" >/dev/null 2>&1 || return 1
    git fetch --quiet "$remote" "+refs/heads/$branch:refs/remotes/$remote/$branch"
}

# The address of the first commit on the remote branch that is not the
# workflow's own. Such a branch is never replaced or deleted.
maintainer_commit() {
    git log --format='%ae' "$remote/$base..$remote/$branch" | grep -Fxv "$bot_email" | head -n 1 || true
}

open_pull_request() {
    gh pr list --head "$branch" --base "$base" --state open --json number --jq '.[0].number // empty'
}

# Describe the refresh committed at HEAD for its pull request.
describe_refresh() {
    local kernel_line packages pins count
    case "$kernel_result" in
        pass) kernel_line='New kernel inputs: `scripts/verify-kernel-build.sh --compile` passed (patch queue, Fedora `%prep` and config, Q8B DTB, overlays, compile).' ;;
        unchanged) kernel_line='Kernel inputs are unchanged.' ;;
        fail) kernel_line='New kernel inputs failed `scripts/verify-kernel-build.sh` and are **not** part of this pull request. They are on `bot/kernel-refresh` with a pull request of their own.' ;;
        infra) kernel_line='Fedora'"'"'s kernel sources could not be downloaded, so the kernel inputs were left as they are. The next run tries again.' ;;
    esac
    packages=$(bash scripts/detect-affected-packages.sh --base HEAD~1 --head HEAD)
    pins=$(git diff --no-color -U0 HEAD~1 HEAD -- config/dragon-q8b.env | grep -E '^[+-][A-Z0-9_]+=' || true)
    count=$(git diff --name-only HEAD~1 HEAD | wc -l | tr -d ' ')
    echo 'The nightly refresh found newer upstream inputs. Nothing is committed to `main` or'
    echo 'published until this pull request is merged.'
    echo
    echo '**Merging publishes to COPR.** The push to `main` rebuilds the packages below, runs'
    echo 'the QEMU test and submits them to COPR. Machines that install from that COPR'
    echo 'automatically will pick them up. Nothing here has run on a board.'
    echo
    echo "Packages a merge rebuilds: ${packages:-none}"
    echo
    echo 'Checked in the refresh run:'
    echo
    echo '- `scripts/ci-checks.sh` passed on this tree (ShellCheck, vendored-input checks, a'
    echo '  source and binary build of every support package).'
    echo "- $kernel_line"
    echo
    if [[ -n "$pins" ]]; then
        echo 'Changed pins (`config/dragon-q8b.env`):'
        echo
        echo '```diff'
        printf '%s\n' "$pins"
        echo '```'
        echo
    fi
    echo "$count files changed; the diff has the details."
    echo
    echo 'GitHub does not start the pull-request checks for a pull request that a workflow'
    echo 'opened. Close and reopen it to run them. Later nightly runs replace this branch'
    echo 'while it holds only their own commits.'
    if [[ -n "$run_url" ]]; then
        echo
        echo "Workflow run: $run_url"
    fi
}

case "$command" in
    changed)
        [[ -n "$(changed_files)" ]]
        ;;
    status)
        [[ -n "$branch" ]] || fail "status needs --branch"
        if ! fetch_branch; then
            echo absent
        elif [[ "$(candidate_tree)" == "$(git rev-parse "$remote/$branch^{tree}")" ]]; then
            echo same
        else
            echo different
        fi
        ;;
    push)
        [[ -n "$branch" && -n "$title" && -n "$message" ]] ||
            fail "push needs --branch, --title and --message"
        if [[ -n "$body_file" ]]; then
            [[ -r "$body_file" ]] || fail "cannot read $body_file"
        else
            case "$kernel_result" in
                pass|unchanged|fail|infra) ;;
                *) fail "push needs --body-file, or --kernel-result pass|unchanged|fail|infra" ;;
            esac
        fi
        if [[ -z "$(changed_files)" ]]; then
            echo current
            exit 0
        fi
        git switch --quiet -C "$branch"
        git add -A -- "${refresh_paths[@]}"
        git -c "user.name=$bot_name" -c "user.email=$bot_email" commit --quiet -m "$message"
        if fetch_branch; then
            if [[ -n "$(maintainer_commit)" ]]; then
                echo "::warning title=Refresh branch left alone::$branch has commits from a maintainer, so the nightly refresh was not pushed over them. Merge or delete the branch to resume."
                echo manual
                exit 0
            fi
            if [[ "$(git rev-parse 'HEAD^{tree}')" == "$(git rev-parse "$remote/$branch^{tree}")" ]]; then
                echo unchanged
                exit 0
            fi
        fi
        if [[ -z "$body_file" ]]; then
            body_file=$(mktemp)
            describe_refresh > "$body_file"
        fi
        git push --quiet --force "$remote" "HEAD:refs/heads/$branch"
        pr=$(open_pull_request)
        if [[ -n "$pr" ]]; then
            gh pr edit "$pr" --title "$title" --body-file "$body_file" >/dev/null
        else
            gh pr create --base "$base" --head "$branch" --title "$title" --body-file "$body_file" >/dev/null ||
                echo "::warning::Could not open a pull request (allow GitHub Actions to create pull requests in the repository settings). The refresh is on branch $branch."
        fi
        echo pushed
        ;;
    close)
        [[ -n "$branch" && -n "$comment" ]] || fail "close needs --branch and --comment"
        if fetch_branch && [[ -n "$(maintainer_commit)" ]]; then
            exit 0
        fi
        while IFS= read -r pr; do
            [[ -n "$pr" ]] || continue
            gh pr close "$pr" --delete-branch --comment "$comment"
        done < <(gh pr list --head "$branch" --base "$base" --state open --json number --jq '.[].number')
        ;;
    -h|--help|help) usage ;;
    *) usage >&2; exit 2 ;;
esac
