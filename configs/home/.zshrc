# ==============================================================================
# Native zsh setup without Oh My Zsh.
#
# Backups:
#   ~/.zshrc.backup
#   ~/.zshrc.backup.<YYYYMMDD-HHMMSS>
#   ~/.oh-my-zsh.backup
# ==============================================================================

# ------------------------------------------------------------------------------
# 1. Shell Environment
# ------------------------------------------------------------------------------

# Terminal
export TERM="xterm-256color"

# Keep PATH tidy and deduplicated.
typeset -U path PATH

# Core autoloads
autoload -Uz add-zsh-hook colors compinit
colors
setopt prompt_subst

# Allow comments in interactive shells.
setopt interactivecomments

# ------------------------------------------------------------------------------
# 2. Completion System
# ------------------------------------------------------------------------------

# User-installed command completions.
if [[ -d "$HOME/.local/share/zsh/site-functions" ]]; then
  fpath=("$HOME/.local/share/zsh/site-functions" $fpath)
fi

# z plugin fpath
if [[ -d "$HOME/.zsh/plugins/z" ]]; then
  fpath=("$HOME/.zsh/plugins/z" $fpath)
fi

# Initialize completion.
compinit -d "$HOME/.zcompdump"

# Try case-insensitive prefix matching first, then substring matching.
# Examples: `cd down<Tab>` -> Downloads; `cd 421<Tab>` -> MATH421.
zstyle ':completion:*' matcher-list \
  'm:{a-zA-Z}={A-Za-z}' \
  'm:{a-zA-Z}={A-Za-z} l:|=* r:|=*'
# Discover newly installed commands without restarting the current shell.
zstyle ':completion:*' rehash true
zmodload zsh/complist
zstyle ':completion:*' menu select
zstyle ':completion:*' list-colors "${(s.:.)LS_COLORS}"
setopt auto_menu
setopt complete_in_word

# ------------------------------------------------------------------------------
# 3. History
# ------------------------------------------------------------------------------

HISTFILE="$HOME/.zsh_history"
HISTSIZE=100000
SAVEHIST=100000

# Keep a large shared history without polluting it with low-value duplicates.
setopt APPEND_HISTORY
setopt EXTENDED_HISTORY
setopt HIST_EXPIRE_DUPS_FIRST
setopt HIST_IGNORE_ALL_DUPS
setopt HIST_IGNORE_DUPS
setopt HIST_IGNORE_SPACE
setopt HIST_REDUCE_BLANKS
setopt HIST_SAVE_NO_DUPS
setopt SHARE_HISTORY

# SHARE_HISTORY already appends/imports incrementally across sessions, so keep the
# history-write behavior unambiguous by disabling overlapping modes.
unsetopt INC_APPEND_HISTORY
unsetopt INC_APPEND_HISTORY_TIME

# Keep standard Ctrl-R search and make Up/Down search by the current prefix.
if autoload -Uz up-line-or-beginning-search down-line-or-beginning-search \
  && autoload +X up-line-or-beginning-search down-line-or-beginning-search 2>/dev/null; then
  zle -N up-line-or-beginning-search
  zle -N down-line-or-beginning-search
  history_search_up_widget=up-line-or-beginning-search
  history_search_down_widget=down-line-or-beginning-search
else
  history_search_up_widget=history-beginning-search-backward
  history_search_down_widget=history-beginning-search-forward
fi

bindkey '^R' history-incremental-search-backward
bindkey '^[[A' "$history_search_up_widget"
bindkey '^[[B' "$history_search_down_widget"
bindkey '^[OA' "$history_search_up_widget"
bindkey '^[OB' "$history_search_down_widget"
[[ -n "${terminfo[kcuu1]-}" ]] && bindkey "${terminfo[kcuu1]}" "$history_search_up_widget"
[[ -n "${terminfo[kcud1]-}" ]] && bindkey "${terminfo[kcud1]}" "$history_search_down_widget"
unset history_search_up_widget history_search_down_widget

# ------------------------------------------------------------------------------
# 4. Plugins
# ------------------------------------------------------------------------------

ZSH_PLUGIN_HOME="${ZSH_PLUGIN_HOME:-$HOME/.oh-my-zsh/custom/plugins}"
ZSH_ARCH_PLUGIN_HOME="/usr/share/zsh/plugins"
ZSH_LEGACY_PLUGIN_HOME="$HOME/.zsh/plugins"
# Homebrew keeps each plugin in its own share/<name> directory.
ZSH_BREW_PLUGIN_HOME="${HOMEBREW_PREFIX:-/opt/homebrew}/share"

# git
if [[ -r "$ZSH_LEGACY_PLUGIN_HOME/git/git.plugin.zsh" ]]; then
  source "$ZSH_LEGACY_PLUGIN_HOME/git/git.plugin.zsh"
fi

# sudo
if [[ -r "$ZSH_LEGACY_PLUGIN_HOME/sudo/sudo.plugin.zsh" ]]; then
  source "$ZSH_LEGACY_PLUGIN_HOME/sudo/sudo.plugin.zsh"
fi

# z (directory jumper)
if [[ -r "$ZSH_LEGACY_PLUGIN_HOME/z/z.plugin.zsh" ]]; then
  source "$ZSH_LEGACY_PLUGIN_HOME/z/z.plugin.zsh"
fi

# autosuggestions
if [[ -r "$ZSH_PLUGIN_HOME/zsh-autosuggestions/zsh-autosuggestions.zsh" ]]; then
  source "$ZSH_PLUGIN_HOME/zsh-autosuggestions/zsh-autosuggestions.zsh"
  bindkey '^\' autosuggest-accept
elif [[ -r "$ZSH_ARCH_PLUGIN_HOME/zsh-autosuggestions/zsh-autosuggestions.zsh" ]]; then
  source "$ZSH_ARCH_PLUGIN_HOME/zsh-autosuggestions/zsh-autosuggestions.zsh"
  bindkey '^\' autosuggest-accept
elif [[ -r "$ZSH_BREW_PLUGIN_HOME/zsh-autosuggestions/zsh-autosuggestions.zsh" ]]; then
  source "$ZSH_BREW_PLUGIN_HOME/zsh-autosuggestions/zsh-autosuggestions.zsh"
  bindkey '^\' autosuggest-accept
fi

# syntax highlighting (load last)
if [[ -r "$ZSH_PLUGIN_HOME/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh" ]]; then
  source "$ZSH_PLUGIN_HOME/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh"
elif [[ -r "$ZSH_ARCH_PLUGIN_HOME/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh" ]]; then
  source "$ZSH_ARCH_PLUGIN_HOME/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh"
elif [[ -r "$ZSH_BREW_PLUGIN_HOME/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh" ]]; then
  source "$ZSH_BREW_PLUGIN_HOME/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh"
fi

unset ZSH_PLUGIN_HOME ZSH_ARCH_PLUGIN_HOME ZSH_LEGACY_PLUGIN_HOME ZSH_BREW_PLUGIN_HOME

# ------------------------------------------------------------------------------
# 5. PATH
# ------------------------------------------------------------------------------

if [[ "$OSTYPE" == linux* ]]; then
  # Remove stray node_modules home entries.
  path=(${path:#/usr/lib/node_modules/bin/home/*})

  # Prepend core user directories.
  path=(
    /usr/lib/node_modules/bin
    "$HOME/.npm-global/bin"
    "$HOME/.local/bin"
    $path
  )
  export PATH

  # Prepend ~/bin for user scripts.
  path=("$HOME/bin" $path)
  export PATH

  # Prepend npm global (re-prioritize).
  export PATH="$HOME/.npm-global/bin:$PATH"

  # Prepend ~/.local/bin (cursor / general user tools).
  export PATH="$HOME/.local/bin:$PATH"

  # bun
  export BUN_INSTALL="$HOME/.bun"
  export PATH="$BUN_INSTALL/bin:$PATH"
else
  # ~/.zprofile already put Homebrew on PATH.
  path=("$HOME/.local/bin" "$HOME/bin" $path)
  export PATH
fi

# ------------------------------------------------------------------------------
# 6. Aliases
# ------------------------------------------------------------------------------

# General
alias cfast='nvim ~/.config/fastfetch/'
alias ckitty='nvim ~/.config/kitty'
alias cl='clear'
alias l="ls -a"
alias ll='lsd -l'
alias lla='lsd -la'
alias ls='lsd'
alias n='nvim'
alias y='yazi'
alias zshrc='nvim ~/.zshrc'

if [[ "$OSTYPE" == linux* ]]; then
  alias down='sudo pacman -S'
  alias open="xdg-open"
  # Full system update (repo + AUR) under ONE snapper pre/post pair.
  # snap-pac's per-transaction snapshots are skipped via SNAP_PAC_SKIP,
  # which sudo is told to pass through to pacman's hooks.
  unalias upd 2>/dev/null
  upd() {
    local pre rc
    pre=$(snapper -c root create -t pre -p -c number -d "upd: paru -Syu $*") || return
    SNAP_PAC_SKIP=y paru -Syu --sudoflags=--preserve-env=SNAP_PAC_SKIP "$@"
    rc=$?
    snapper -c root create -t post --pre-number "$pre" -c number -d "upd: paru -Syu $*"
    return $rc
  }
else
  # macOS has its own `open`.
  alias down='brew install'
  alias upd='brew update && brew upgrade'
fi

### Coding Agent (account switchers set up on the Linux machine)
if [[ "$OSTYPE" == linux* ]]; then
  alias codex-launch="codex-switch launch"
  alias clauth-start="clauth start"
fi

# Directory navigation
alias cd..='cd ..'

# Git
alias gita='git add .'
alias gitc='git commit -m '
alias gitp='git push'

# Keep a few core git shortcuts available even without Oh My Zsh plugin loading.
alias gl='git pull'
alias gp='git push'
alias gst='git status'

if [[ "$OSTYPE" == linux* ]]; then
  # Conda environments
  alias condaa='conda activate'
  alias condac='conda create -n'
  alias condad='conda deactivate'
  alias 2048llm="conda activate 2048llm"

  alias codex-pro='env -u CODEX_HOME codex --profile deepseek-pro'
  alias codex-flash='env -u CODEX_HOME codex --profile deepseek-flash'
fi

# Python venv
alias uva='source .venv/bin/activate'

# Fastfetch random
if [[ -x "$HOME/bin/fastfetch-random" ]]; then
  alias fastfetch="$HOME/bin/fastfetch-random"
fi

# ------------------------------------------------------------------------------
# 7. Conda (Lazy Loading)
# ------------------------------------------------------------------------------

if [[ "$OSTYPE" == linux* ]]; then
__load_conda() {
  unset -f conda __load_conda

  local conda_root="$HOME/miniconda3"
  local conda_setup

  if [[ -x "$conda_root/bin/conda" ]]; then
    conda_setup="$("$conda_root/bin/conda" shell.zsh hook 2>/dev/null)"
    if [[ $? -eq 0 && -n "$conda_setup" ]]; then
      eval "$conda_setup"
    elif [[ -r "$conda_root/etc/profile.d/conda.sh" ]]; then
      source "$conda_root/etc/profile.d/conda.sh"
    else
      path=("$conda_root/bin" $path)
      export PATH
    fi
  fi
}

conda() {
  __load_conda
  conda "$@"
}
fi

# ------------------------------------------------------------------------------
# 8. Prompt (Agnoster-like, without Oh My Zsh)
# ------------------------------------------------------------------------------

AGNOSTER_SEGMENT_SEPARATOR=''
AGNOSTER_BRANCH_ICON=''
AGNOSTER_DETACHED_ICON='➦'
AGNOSTER_TAG_ICON='◈'

agnoster_prompt_segment() {
  local bg="$1"
  local fg="$2"
  local text="$3"

  if [[ -n "$AGNOSTER_CURRENT_BG" && "$AGNOSTER_CURRENT_BG" != "$bg" ]]; then
    print -n " %{%K{$bg}%F{$AGNOSTER_CURRENT_BG}%}${AGNOSTER_SEGMENT_SEPARATOR}%{%F{$fg}%} "
  else
    print -n "%{%K{$bg}%F{$fg}%} "
  fi

  AGNOSTER_CURRENT_BG="$bg"
  print -n -- "$text"
}

agnoster_prompt_end() {
  if [[ -n "$AGNOSTER_CURRENT_BG" ]]; then
    print -n " %{%k%F{$AGNOSTER_CURRENT_BG}%}${AGNOSTER_SEGMENT_SEPARATOR}%{%f%}"
  fi
}

agnoster_prompt_context() {
  if [[ $EUID -eq 0 || -n "$SSH_CONNECTION" || "$USER" != "${DEFAULT_USER:-$LOGNAME}" ]]; then
    agnoster_prompt_segment black white "$(print -P '%n@%m')"
  fi
}

agnoster_prompt_env() {
  local env_name=""

  if [[ -n "$CONDA_DEFAULT_ENV" ]]; then
    env_name="$CONDA_DEFAULT_ENV"
  elif [[ -n "$VIRTUAL_ENV" ]]; then
    env_name="${VIRTUAL_ENV:t}"
  fi

  if [[ -n "$env_name" ]]; then
    agnoster_prompt_segment blue black "$env_name"
  fi
}

agnoster_git_segment() {
  command -v git >/dev/null || return
  command git rev-parse --is-inside-work-tree >/dev/null 2>&1 || return

  local ref repo_path git_bg git_fg dirty_state git_marks mode branch_icon
  local ahead behind counts
  local -a count_parts

  repo_path="$(command git rev-parse --git-dir 2>/dev/null)"
  ref="$(command git symbolic-ref --quiet --short HEAD 2>/dev/null)" || \
    ref="${AGNOSTER_TAG_ICON} $(command git describe --exact-match --tags HEAD 2>/dev/null)" || \
    ref="${AGNOSTER_DETACHED_ICON} $(command git rev-parse --short HEAD 2>/dev/null)"

  dirty_state="$(command git status --porcelain --ignore-submodules=dirty 2>/dev/null)"
  if [[ -n "$dirty_state" ]]; then
    git_bg="yellow"
    git_fg="black"
  else
    git_bg="green"
    git_fg="black"
  fi

  branch_icon="$AGNOSTER_BRANCH_ICON"
  counts="$(command git rev-list --left-right --count @{upstream}...HEAD 2>/dev/null)"
  if [[ -n "$counts" ]]; then
    count_parts=(${(z)counts})
    behind="${count_parts[1]:-0}"
    ahead="${count_parts[2]:-0}"
    if (( ahead > 0 && behind > 0 )); then
      branch_icon='⇅'
    elif (( ahead > 0 )); then
      branch_icon='↱'
    elif (( behind > 0 )); then
      branch_icon='↰'
    fi
  fi

  git_marks=""
  if [[ -n "$dirty_state" ]]; then
    if print -r -- "$dirty_state" | command grep -q '^[AMDRCU]'; then
      git_marks+='✚'
    fi
    if print -r -- "$dirty_state" | command grep -q '^.[MTD]'; then
      git_marks+='±'
    fi
    if print -r -- "$dirty_state" | command grep -q '??'; then
      git_marks+='?'
    fi
  fi

  mode=""
  if [[ -e "${repo_path}/BISECT_LOG" ]]; then
    mode=' <B>'
  elif [[ -e "${repo_path}/MERGE_HEAD" ]]; then
    mode=' >M<'
  elif [[ -e "${repo_path}/rebase" || -e "${repo_path}/rebase-apply" || -e "${repo_path}/rebase-merge" || -e "${repo_path}/../.dotest" ]]; then
    mode=' >R>'
  fi

  agnoster_prompt_segment "$git_bg" "$git_fg" "${branch_icon} ${ref}${git_marks:+ ${git_marks}}${mode}"
}

agnoster_status_segment() {
  local last_status="$1"
  local status_text=""

  if (( last_status != 0 )); then
    status_text+="✘ ${last_status}"
  fi

  if (( EUID == 0 )); then
    [[ -n "$status_text" ]] && status_text+=" "
    status_text+="⚡"
  fi

  if (( ${#jobstates} > 0 )); then
    [[ -n "$status_text" ]] && status_text+=" "
    status_text+="⚙"
  fi

  if [[ -n "$status_text" ]]; then
    agnoster_prompt_segment black white "$status_text"
  fi
}

agnoster_build_prompt() {
  local last_status="$?"
  AGNOSTER_CURRENT_BG=""

  agnoster_status_segment "$last_status"
  agnoster_prompt_context
  agnoster_prompt_env
  agnoster_prompt_segment blue black "$(print -P '%~')"
  agnoster_git_segment
  agnoster_prompt_end

  print
  if (( last_status == 0 )); then
    print -n '%{%F{green}%}❯%{%f%} '
  else
    print -n '%{%F{red}%}❯%{%f%} '
  fi
}

PROMPT='$(agnoster_build_prompt)'

# ------------------------------------------------------------------------------
# 9. Startup
# ------------------------------------------------------------------------------

# Run random fastfetch once for each new interactive zsh.
run_random_fastfetch() {
  emulate -L zsh
  setopt null_glob

  command -v fastfetch >/dev/null || return 0

  local logo_dir="${XDG_CONFIG_HOME:-$HOME/.config}/fastfetch/logo"
  local -a logos
  logos=("$logo_dir"/braille-logo_*.txt(N-.))

  if (( ${#logos} > 0 )); then
    local logo="${logos[$(( RANDOM % ${#logos} + 1 ))]}"
    command fastfetch --logo-type file --logo "$logo" || true
  else
    command fastfetch --logo none || true
  fi
}

if [[ -o interactive && -z "${__RUN_RANDOM_FASTFETCH_DONE-}" ]]; then
  typeset -g __RUN_RANDOM_FASTFETCH_DONE=1
  run_random_fastfetch
fi

# (disabled) Fastfetch resize hook.
# source $HOME/Downloads/project/fastfetch/scripts/fastfetch-resize.zsh

# ------------------------------------------------------------------------------
# 10. Proxy (Clash)
# ------------------------------------------------------------------------------

#export http_proxy="http://127.0.0.1:7890"
#export https_proxy="http://127.0.0.1:7890"
#export all_proxy="socks5://127.0.0.1:7891"
#
#export HTTP_PROXY="$http_proxy"
#export HTTPS_PROXY="$https_proxy"
#export ALL_PROXY="$all_proxy"
#
# ------------------------------------------------------------------------------
# 11. Tools & CLI Integrations
# ------------------------------------------------------------------------------

if [[ "$OSTYPE" == linux* ]]; then
# --- jj (Jujutsu) ---
autoload -U compinit
compinit
if command -v jj >/dev/null 2>&1; then
  source <(COMPLETE=zsh jj)
fi

# --- codex ---
codex1() {
    CODEX_HOME="$HOME/.codex-plus1" \
        CODEX_SQLITE_HOME="$HOME/.codex" \
        command codex "$@"
}

codex2() {
    CODEX_HOME="$HOME/.codex-plus2" \
        CODEX_SQLITE_HOME="$HOME/.codex" \
        command codex "$@"
}
# --- cursor / deepseek ---
# API keys and provider auth belong in ~/.zshrc.local (never commit secrets).

# --- bun ---
[ -s "$HOME/.bun/_bun" ] && source "$HOME/.bun/_bun"

# --- grok ---

# kimi-code
export PATH="$HOME/.kimi-code/bin:$PATH"
else
# --- zoxide: `z` here; Linux uses the z plugin above ---
if command -v zoxide >/dev/null 2>&1; then
  eval "$(zoxide init zsh)"
fi
fi

# ------------------------------------------------------------------------------
# 12. Local Overrides
# ------------------------------------------------------------------------------

# Machine-local/private overrides. Keep this last so install.sh can manage
# ~/.zshrc while preserving local values in ~/.zshrc.local.
if [[ -r "$HOME/.zshrc.local" ]]; then
  source "$HOME/.zshrc.local"
fi

if [[ "$OSTYPE" == linux* ]]; then
# >>> grok installer >>>
export PATH="$HOME/.grok/bin:$PATH"
fpath=(~/.grok/completions/zsh $fpath)
autoload -Uz compinit && compinit -C
# <<< grok installer <<<


# Added by Antigravity CLI installer
export PATH="$HOME/.local/bin:$PATH"

# clauth completions, when clauth is installed
[[ -r "$HOME/.clauth/completions/clauth.zsh" ]] && source "$HOME/.clauth/completions/clauth.zsh"
fi
