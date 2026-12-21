# Source this file explicitly in interactive zsh to send structured hints.
[[ -o interactive ]] || return 0
autoload -Uz add-zsh-hook
typeset -g _maccyzig_family=other

function maccyzig_classify_command() {
  case "${1%% *}" in
    git|gh|jj) _maccyzig_family=vcs ;;
    make|cmake|ninja|zig|cargo|go|npm|pnpm|bun) _maccyzig_family=build ;;
    pytest|jest|vitest) _maccyzig_family=test ;;
    psql|mysql|sqlite3|redis-cli) _maccyzig_family=database ;;
    ssh|mosh) _maccyzig_family=remote ;;
    *) _maccyzig_family=other ;;
  esac
}

function maccyzig_prompt_context() {
  local result=$?
  local bin="${MACCYZIG_BIN:-/Applications/MaccyZig.app/Contents/MacOS/maccy-zig}"
  [[ -x "$bin" ]] || return 0
  (
    local root branch
    root="$(command git rev-parse --show-toplevel 2>/dev/null)"
    if [[ -n "$root" ]]; then branch="$(command git symbolic-ref -q --short HEAD 2>/dev/null)"; fi
    MZ_EXIT_STATUS="$result" MZ_PROJECT="${root:t}" MZ_BRANCH="$branch" MZ_COMMAND_KIND="$_maccyzig_family" \
      "$bin" context shell
  ) </dev/null >/dev/null 2>&1 &!
  return 0
}
add-zsh-hook preexec maccyzig_classify_command
add-zsh-hook precmd maccyzig_prompt_context
