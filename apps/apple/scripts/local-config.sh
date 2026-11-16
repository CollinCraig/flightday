# Source after changing to the project root. Do not enable shell tracing with credentials.
_fd_config_exports="$(python3 scripts/local_config.py --shell)" || return $?
eval "$_fd_config_exports"
unset _fd_config_exports
