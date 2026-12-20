# Optional Zsh shortcuts and completion for hydra-zellij.
alias hstart='hydra-zellij start'
alias hreset='hydra-zellij reset'
alias hstop='hydra-zellij stop'
alias hstatus='hydra-zellij status'

if (( $+functions[compdef] )); then
  _hydra_zellij() {
    local -a commands
    commands=(
      'start:Create tab or restart existing panes'
      'reset:Same as start'
      'restart:Same as start'
      'stop:Stop all processes and close tab'
      'close:Same as stop'
      'status:Show actual pane names and states'
      'focus:Focus Hydra tab'
      'help:Show help'
    )
    if (( CURRENT == 2 )); then
      _describe 'hydra-zellij command' commands
    else
      _arguments '*:option:(--runv --no-runv --shells)'
    fi
  }
  compdef _hydra_zellij hydra-zellij
fi
