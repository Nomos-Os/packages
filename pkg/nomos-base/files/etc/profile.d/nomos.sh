# NomOS: mise command wrappers first (e.g. claude via mullvad-exclude), then mise shims and ~/.local/bin
_um_wrappers="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}/command-wrappers/bin"
case ":$PATH:" in *":$_um_wrappers:"*) ;; *) PATH="$_um_wrappers${PATH:+:$PATH}" ;; esac
case ":$PATH:" in *":$HOME/.local/share/mise/shims:"*) ;; *) PATH="${PATH:+$PATH:}$HOME/.local/share/mise/shims" ;; esac
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) PATH="${PATH:+$PATH:}$HOME/.local/bin" ;; esac
export PATH
unset _um_wrappers
