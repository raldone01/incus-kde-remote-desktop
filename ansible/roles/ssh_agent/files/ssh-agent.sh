#!/bin/sh
# Respect an existing agent, including SSH agent forwarding.
if [ -z "${SSH_AUTH_SOCK:-}" ]; then
  _incus_agent_socket="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/ssh-agent.socket"
  if [ -S "$_incus_agent_socket" ]; then
    export SSH_AUTH_SOCK="$_incus_agent_socket"
  fi
  unset _incus_agent_socket
fi
