#!/usr/bin/env bash
# modules/45-git.sh — Stage 3: dedicated Git module.
#
# Owns:
#   - git + git-lfs + gh CLI + delta (delta where the distro packages it)
#   - per-user global git config (admin, and a minimal one for deploy)
#   - safe.directory wildcard for deploy, so it can read admin's /srv/repos
#
# Splits from 50-dev so the dev module is purely about language runtimes.
set -Eeuo pipefail

mod_45_git_description()
{
  echo "Git, Git LFS, GitHub CLI, delta, safe.directory"
}
mod_45_git_stage()
{
  echo "3"
}
mod_45_git_dependencies()
{
  echo "30-security"
}
mod_45_git_config_keys()
{
  echo "ADMIN_USER DEPLOY_USER GIT_DEFAULT_BRANCH GIT_USER_NAME GIT_USER_EMAIL ENABLE_GITHUB_CLI"
}

mod_45_git_check()
{
  command -v git >/dev/null || return 1
  command -v git-lfs >/dev/null || return 1
  if bootstrap_config_bool ENABLE_GITHUB_CLI; then
    command -v gh >/dev/null || return 1
  fi
  user_run "$ADMIN_USER" git config --global --get init.defaultBranch >/dev/null
}

# _apply_git_config USER KEY VALUE [KEY VALUE...]
_apply_git_config()
{
  local user="$1" home
  shift
  bootstrap_action_confirm "configure Git for $user" 1
  ((BOOTSTRAP_ACTION_SKIPPED)) && return 0
  if ((BOOTSTRAP_DRY_RUN)); then
    log_info "would configure Git for $user"
    return 0
  fi
  home="$(user_home "$user")"
  fs_track_content "$home/.gitconfig"
  while (($#)); do
    user_run "$user" git config --global "$1" "$2"
    shift 2
  done
  user_run "$user" git lfs install --skip-repo >/dev/null
}

# _trust_only_own_repos USER — removes the safe.directory wildcard that versions
# before 0.3 set. Git runs commands that a repository configures. With the
# wildcard, whoever makes a repository that admin looks at gets admin's sudo.
_trust_only_own_repos()
{
  local user="$1"
  user_run "$user" git config --global --get-all safe.directory 2>/dev/null | grep -xF '*' >/dev/null || return 0
  log_info "Git: $user no longer trusts repositories of other users"
  bootstrap_action_confirm "stop trusting other users' repositories as $user" 1
  ((BOOTSTRAP_ACTION_SKIPPED || BOOTSTRAP_DRY_RUN)) && return 0
  fs_track_content "$(user_home "$user")/.gitconfig"
  user_run "$user" git config --global --unset-all safe.directory '^\*$'
}

mod_45_git_install()
{
  ensure_packages git git-lfs ca-certificates
  ensure_packages_available git-delta
  if bootstrap_config_bool ENABLE_GITHUB_CLI; then
    ensure_package gh
  fi

  local -a shared=(
    init.defaultBranch "$GIT_DEFAULT_BRANCH"
    pull.rebase true
  )
  local -a admin=(
    core.autocrlf input
    rerere.enabled true
    push.autoSetupRemote true
    push.default simple
    branch.autoSetupMerge always
    branch.sort -committerdate
    diff.algorithm histogram
    help.autocorrect 10
  )
  if [[ -n "$GIT_USER_NAME" ]]; then
    admin+=(user.name "$GIT_USER_NAME")
  fi
  if [[ -n "$GIT_USER_EMAIL" ]]; then
    admin+=(user.email "$GIT_USER_EMAIL")
  fi
  if command -v delta >/dev/null; then
    admin+=(
      core.pager delta
      interactive.diffFilter 'delta --color-only'
      delta.navigate true
      delta.line-numbers true
    )
  fi

  _apply_git_config "$ADMIN_USER" "${shared[@]}" "${admin[@]}"
  _trust_only_own_repos "$ADMIN_USER"
  # deploy gets no identity: CI sets it per job.
  _apply_git_config "$DEPLOY_USER" "${shared[@]}" safe.directory '*'
}

mod_45_git_validate()
{
  mod_45_git_check || {
    log_error "git, git-lfs, gh, or the Git config of $ADMIN_USER is missing"
    return 1
  }
}

mod_45_git_rollback()
{
  # The previous ~/.gitconfig files are in the rollback registry.
  :
}
