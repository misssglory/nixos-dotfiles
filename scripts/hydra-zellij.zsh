# Optional short aliases and completion for the hydra-zellij CLI.
alias hstart='hydra-zellij start'
alias hreset='hydra-zellij reset'
alias hstop='hydra-zellij stop'
alias hstatus='hydra-zellij status'

if (( $+functions[compdef] )); then
  _hydra_zellij() {
    local -a commands
    commands=(
      'start:Create tab or restart all panes'
      'reset:Create tab or restart all panes'
      'restart:Create tab or restart all panes'
      'stop:Stop all panes and close tab'
      'status:Show pane states'
      'focus:Focus the Hydra tab'
      'close:Alias for stop'
      'help:Show usage'
    )
    _describe 'hydra-zellij command' commands
  }
  compdef _hydra_zellij hydra-zellij
fi
