#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${CONFIG_FILE:-$SCRIPT_DIR/config.env}"

join_by() {
  local delimiter="$1"
  shift
  local first="${1-}"
  shift || true
  printf "%s" "$first"
  for item in "$@"; do
    printf "%s%s" "$delimiter" "$item"
  done
}

quote_words() {
  local pieces=()
  local item
  for item in "$@"; do
    pieces+=("$(printf "%q" "$item")")
  done
  join_by " " "${pieces[@]}"
}

log() {
  printf "[%s] %s\n" "$1" "$2"
}

trim() {
  local value="$1"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf "%s" "$value"
}

abs_path() {
  local path="$1"

  if [[ "$path" == /* ]]; then
    printf "%s" "$path"
  else
    printf "%s/%s" "$PWD" "$path"
  fi
}

prompt_with_default() {
  local prompt="$1"
  local default_value="$2"
  local reply

  read -r -p "$prompt [$default_value]: " reply
  reply="$(trim "$reply")"
  if [[ -z "$reply" ]]; then
    printf "%s" "$default_value"
  else
    printf "%s" "$reply"
  fi
}

prompt_choice() {
  local prompt="$1"
  local default_value="$2"
  shift 2
  local choices=("$@")
  local reply
  local choice

  while true; do
    read -r -p "$prompt [$default_value]: " reply
    reply="$(trim "${reply:-$default_value}")"
    for choice in "${choices[@]}"; do
      if [[ "$reply" == "$choice" ]]; then
        printf "%s" "$reply"
        return
      fi
    done
    echo "Allowed values: $(join_by ", " "${choices[@]}")" >&2
  done
}

split_csv_into_array() {
  local input="$1"
  local -n out_ref=$2
  local piece

  out_ref=()
  IFS=',' read -r -a out_ref <<<"$input"
  for piece in "${!out_ref[@]}"; do
    out_ref[$piece]="$(trim "${out_ref[$piece]}")"
  done
}

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "Required command not found: $1" >&2
    exit 1
  fi
}

has_slurm() {
  command -v scontrol >/dev/null 2>&1
}

set_defaults() {
  KERNEL_HOST_SOURCE=manual
  SLURM_NODELIST_EXPR=
  KERNEL_HOSTS=(gpu-828 gpu-973)

  JUPYTER_USER=ubuntu
  JUPYTER_GROUP=ubuntu
  JUPYTER_HOME_DIR=/home/ubuntu
  JUPYTER_NOTEBOOK_DIR=/home/ubuntu/notebook
  JUPYTER_PORT=8888
  JUPYTER_BIND_IP=0.0.0.0
  JUPYTER_PASSWORD_HASH=
  CONTROLLER_SSH_OPTIONS=(-o BatchMode=yes)

  JUPYTER_PYTHON_PACKAGES=(jupyterlab jupyter_server ipykernel jupyter_client)
}

find_config_venvs() {
  local candidate
  local matches=()

  if [[ -x /config/venv/bin/python ]]; then
    matches+=("/config/venv")
  fi

  for candidate in /config/venv/*; do
    if [[ -x "$candidate/bin/python" ]]; then
      matches+=("$candidate")
    fi
  done

  printf "%s\n" "${matches[@]}"
}

fallback_venv_path() {
  printf "%s/.venv" "$JUPYTER_NOTEBOOK_DIR"
}

default_runtime_dir() {
  printf "%s/.jupyter-runtime" "$JUPYTER_NOTEBOOK_DIR"
}

prompt_select_path() {
  local prompt="$1"
  shift
  local options=("$@")
  local index=1
  local reply

  echo "$prompt" >&2
  for reply in "${options[@]}"; do
    printf "  %d) %s\n" "$index" "$reply" >&2
    index=$((index + 1))
  done

  while true; do
    read -r -p "Select a number [1]: " reply
    reply="$(trim "${reply:-1}")"
    if [[ "$reply" =~ ^[0-9]+$ ]] && (( reply >= 1 && reply <= ${#options[@]} )); then
      printf "%s" "${options[$((reply - 1))]}"
      return
    fi
    echo "Please enter a number between 1 and ${#options[@]}." >&2
  done
}

choose_default_venv_path() {
  local candidates=()

  mapfile -t candidates < <(find_config_venvs)
  if [[ ${#candidates[@]} -eq 1 ]]; then
    printf "%s" "${candidates[0]}"
    return
  fi

  if [[ ${#candidates[@]} -gt 1 ]]; then
    if [[ -t 0 ]]; then
      prompt_select_path "Multiple cluster venvs found under /config/venv:" "${candidates[@]}"
      return
    fi

    echo "Multiple venvs found under /config/venv. Set JUPYTER_VENV_PATH explicitly in $CONFIG_FILE." >&2
    printf "Candidates: %s\n" "$(join_by ", " "${candidates[@]}")" >&2
    exit 1
  fi

  printf "%s" "$(fallback_venv_path)"
}

describe_default_venv_path() {
  printf "/config/venv or choose from /config/venv/<name>; fallback: %s" "$(fallback_venv_path)"
}

apply_derived_settings() {
  : "${JUPYTER_HOME_DIR:=/home/$JUPYTER_USER}"
  : "${JUPYTER_APP_DIR:=$JUPYTER_NOTEBOOK_DIR}"
  : "${JUPYTER_VENV_PATH:=$(choose_default_venv_path)}"
  : "${JUPYTER_RUNTIME_DIR:=$(default_runtime_dir)}"

  if ! declare -p CONTROLLER_SSH_OPTIONS >/dev/null 2>&1; then
    CONTROLLER_SSH_OPTIONS=(-o BatchMode=yes)
  fi
}

migrate_legacy_defaults() {
  local legacy_notebook_dir="$JUPYTER_HOME_DIR"
  local preferred_notebook_dir="$JUPYTER_HOME_DIR/notebook"
  local legacy_venv_path="$JUPYTER_HOME_DIR/.venv"
  local legacy_runtime_dir="$JUPYTER_HOME_DIR/.jupyter-runtime"

  if [[ "$JUPYTER_NOTEBOOK_DIR" == "$legacy_notebook_dir" ]]; then
    JUPYTER_NOTEBOOK_DIR="$preferred_notebook_dir"
  fi

  if [[ "${JUPYTER_APP_DIR:-}" == "$legacy_notebook_dir" ]]; then
    JUPYTER_APP_DIR="$JUPYTER_NOTEBOOK_DIR"
  fi

  if [[ "$JUPYTER_VENV_PATH" == "$legacy_venv_path" ]]; then
    JUPYTER_VENV_PATH="$(fallback_venv_path)"
  fi

  if [[ "$JUPYTER_RUNTIME_DIR" == "$legacy_runtime_dir" ]]; then
    JUPYTER_RUNTIME_DIR="$(default_runtime_dir)"
  fi
}

load_config() {
  set_defaults

  if [[ -f "$CONFIG_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$CONFIG_FILE"
  fi

  apply_derived_settings
  migrate_legacy_defaults
}

resolve_hosts_from_slurm() {
  local expr="$1"

  if [[ -z "$expr" ]]; then
    echo "SLURM_NODELIST_EXPR is empty." >&2
    exit 1
  fi

  if ! has_slurm; then
    echo "Slurm requested, but scontrol is not available." >&2
    exit 1
  fi

  mapfile -t KERNEL_HOSTS < <(scontrol show hostnames "$expr")
  if [[ ${#KERNEL_HOSTS[@]} -eq 0 ]]; then
    echo "Slurm expression resolved to no hosts: $expr" >&2
    exit 1
  fi
}

resolve_kernel_hosts() {
  if [[ "$KERNEL_HOST_SOURCE" == "slurm" ]]; then
    resolve_hosts_from_slurm "$SLURM_NODELIST_EXPR"
  fi
}

validate_config() {
  if [[ ${#KERNEL_HOSTS[@]} -eq 0 ]]; then
    echo "KERNEL_HOSTS must contain at least one host." >&2
    exit 1
  fi
}

normalize_paths() {
  if [[ "$JUPYTER_VENV_PATH" == "$JUPYTER_NOTEBOOK_DIR" ]]; then
    JUPYTER_VENV_PATH="$(fallback_venv_path)"
  fi

  if [[ -z "${JUPYTER_RUNTIME_DIR:-}" ]]; then
    JUPYTER_RUNTIME_DIR="$(default_runtime_dir)"
  fi
}

slugify() {
  local input="$1"
  local output

  output="$(printf "%s" "$input" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
  if [[ -z "$output" ]]; then
    output="project"
  fi
  printf "%s" "$output"
}

save_config() {
  install -d "$(dirname "$CONFIG_FILE")"
  cat >"$CONFIG_FILE" <<EOF
KERNEL_HOST_SOURCE=$(printf "%q" "$KERNEL_HOST_SOURCE")
SLURM_NODELIST_EXPR=$(printf "%q" "$SLURM_NODELIST_EXPR")
KERNEL_HOSTS=($(quote_words "${KERNEL_HOSTS[@]}"))

JUPYTER_USER=$(printf "%q" "$JUPYTER_USER")
JUPYTER_GROUP=$(printf "%q" "$JUPYTER_GROUP")
JUPYTER_HOME_DIR=$(printf "%q" "$JUPYTER_HOME_DIR")
JUPYTER_APP_DIR=$(printf "%q" "$JUPYTER_APP_DIR")
JUPYTER_VENV_PATH=$(printf "%q" "$JUPYTER_VENV_PATH")
JUPYTER_NOTEBOOK_DIR=$(printf "%q" "$JUPYTER_NOTEBOOK_DIR")
JUPYTER_RUNTIME_DIR=$(printf "%q" "$JUPYTER_RUNTIME_DIR")
JUPYTER_PORT=$(printf "%q" "$JUPYTER_PORT")
JUPYTER_BIND_IP=$(printf "%q" "$JUPYTER_BIND_IP")
JUPYTER_PASSWORD_HASH=$(printf "%q" "$JUPYTER_PASSWORD_HASH")
CONTROLLER_SSH_OPTIONS=($(quote_words "${CONTROLLER_SSH_OPTIONS[@]}"))

JUPYTER_PYTHON_PACKAGES=($(quote_words "${JUPYTER_PYTHON_PACKAGES[@]}"))
EOF
}

detect_python_and_pip() {
  if command -v python3 >/dev/null 2>&1; then
    PYTHON_BIN="$(command -v python3)"
  elif command -v python >/dev/null 2>&1; then
    PYTHON_BIN="$(command -v python)"
  else
    echo "python3/python is required and was not found." >&2
    exit 1
  fi

  if ! "$PYTHON_BIN" -m pip --version >/dev/null 2>&1; then
    echo "pip is required and was not found for $PYTHON_BIN." >&2
    exit 1
  fi

  PYTHON_VERSION="$("$PYTHON_BIN" -V 2>&1)"
  PIP_VERSION="$("$PYTHON_BIN" -m pip --version 2>&1)"
  log "python" "$PYTHON_VERSION"
  log "pip" "$PIP_VERSION"
}

prompt_for_password() {
  local password
  local confirm

  while true; do
    read -r -s -p "Jupyter password (leave blank to generate one): " password
    echo

    if [[ -z "$password" ]]; then
      printf "%s" "$password"
      return
    fi

    read -r -s -p "Confirm Jupyter password: " confirm
    echo

    if [[ "$password" == "$confirm" ]]; then
      printf "%s" "$password"
      return
    fi

    echo "Passwords did not match." >&2
  done
}

generate_password() {
  "$PYTHON_BIN" - <<'PY'
import secrets
import string

alphabet = string.ascii_letters + string.digits
print("".join(secrets.choice(alphabet) for _ in range(24)))
PY
}

hash_password() {
  local plaintext="$1"

  JUPYTER_PASSWORD_PLAINTEXT="$plaintext" "$JUPYTER_VENV_PATH/bin/python" - <<'PY'
from jupyter_server.auth.security import passwd
import os

print(passwd(os.environ["JUPYTER_PASSWORD_PLAINTEXT"]))
PY
}

ensure_password_hash() {
  local plaintext=

  if [[ -n "$JUPYTER_PASSWORD_HASH" ]]; then
    return
  fi

  if [[ -t 0 ]]; then
    plaintext="$(prompt_for_password)"
  fi

  if [[ -z "$plaintext" ]]; then
    plaintext="$(generate_password)"
    log "auth" "Generated Jupyter password: $plaintext"
  fi

  JUPYTER_PASSWORD_HASH="$(hash_password "$plaintext")"
  save_config
}

ensure_uv() {
  if command -v uv >/dev/null 2>&1; then
    UV_BIN="$(command -v uv)"
    log "uv" "Using $UV_BIN"
    return
  fi

  log "uv" "Installing uv with pip --user for $JUPYTER_USER"
  sudo -u "$JUPYTER_USER" -H "$PYTHON_BIN" -m pip install --user uv

  if [[ -x "$JUPYTER_HOME_DIR/.local/bin/uv" ]]; then
    UV_BIN="$JUPYTER_HOME_DIR/.local/bin/uv"
    log "uv" "Installed $UV_BIN"
    return
  fi

  if command -v uv >/dev/null 2>&1; then
    UV_BIN="$(command -v uv)"
    log "uv" "Installed $UV_BIN"
    return
  fi

  echo "uv installation completed, but the uv binary could not be located." >&2
  exit 1
}

ensure_layout() {
  local jupyter_data_dir="$JUPYTER_HOME_DIR/.local/share/jupyter"

  sudo install -d -o "$JUPYTER_USER" -g "$JUPYTER_GROUP" -m 0755 "$JUPYTER_HOME_DIR/.jupyter"
  sudo install -d -o "$JUPYTER_USER" -g "$JUPYTER_GROUP" -m 0755 "$JUPYTER_HOME_DIR/.local/bin"
  sudo install -d -o "$JUPYTER_USER" -g "$JUPYTER_GROUP" -m 0755 "$jupyter_data_dir"
  sudo install -d -o "$JUPYTER_USER" -g "$JUPYTER_GROUP" -m 0755 "$jupyter_data_dir/kernels"
  sudo install -d -o "$JUPYTER_USER" -g "$JUPYTER_GROUP" -m 0755 "$JUPYTER_APP_DIR"
  sudo install -d -o "$JUPYTER_USER" -g "$JUPYTER_GROUP" -m 0755 "$JUPYTER_RUNTIME_DIR"
  sudo install -d -o "$JUPYTER_USER" -g "$JUPYTER_GROUP" -m 0755 "$JUPYTER_NOTEBOOK_DIR"

  if sudo test -e "$jupyter_data_dir/notebook_secret"; then
    sudo chown "$JUPYTER_USER:$JUPYTER_GROUP" "$jupyter_data_dir/notebook_secret"
    sudo chmod 0600 "$jupyter_data_dir/notebook_secret"
  fi

  if sudo test -e "$JUPYTER_RUNTIME_DIR/jupyter_cookie_secret"; then
    sudo chown "$JUPYTER_USER:$JUPYTER_GROUP" "$JUPYTER_RUNTIME_DIR/jupyter_cookie_secret"
    sudo chmod 0600 "$JUPYTER_RUNTIME_DIR/jupyter_cookie_secret"
  fi
}

repair_notebook_permissions() {
  log "permissions" "Repairing ownership under $JUPYTER_NOTEBOOK_DIR"
  sudo chown -R "$JUPYTER_USER:$JUPYTER_GROUP" "$JUPYTER_NOTEBOOK_DIR"
}

ensure_venv() {
  if [[ -x "$JUPYTER_VENV_PATH/bin/python" ]]; then
    log "venv" "Using existing $JUPYTER_VENV_PATH"
    return
  fi

  log "venv" "Creating $JUPYTER_VENV_PATH"
  sudo install -d -o "$JUPYTER_USER" -g "$JUPYTER_GROUP" -m 0755 "$(dirname "$JUPYTER_VENV_PATH")"
  sudo -u "$JUPYTER_USER" -H "$UV_BIN" venv "$JUPYTER_VENV_PATH" --python "$PYTHON_BIN"
}

install_python_packages() {
  log "packages" "Installing Jupyter packages with uv"
  sudo -u "$JUPYTER_USER" -H "$UV_BIN" pip install \
    --python "$JUPYTER_VENV_PATH/bin/python" \
    "${JUPYTER_PYTHON_PACKAGES[@]}"
}

write_jupyter_config() {
  local config_dir="$JUPYTER_HOME_DIR/.jupyter"

  sudo tee "$config_dir/jupyter_server_config.py" >/dev/null <<EOF
c.ServerApp.ip = "$JUPYTER_BIND_IP"
c.ServerApp.port = $JUPYTER_PORT
c.ServerApp.open_browser = False
c.ServerApp.root_dir = "$JUPYTER_NOTEBOOK_DIR"
c.ServerApp.allow_remote_access = True
c.PasswordIdentityProvider.hashed_password = "$JUPYTER_PASSWORD_HASH"
c.PasswordIdentityProvider.password_required = True
EOF
  sudo chown "$JUPYTER_USER:$JUPYTER_GROUP" "$config_dir/jupyter_server_config.py"
  sudo chmod 0600 "$config_dir/jupyter_server_config.py"
}

write_remote_kernel_launcher() {
  local host="$1"
  local launcher_name="remote-kernel-$host"
  local launcher_path="$JUPYTER_HOME_DIR/.local/bin/$launcher_name"
  local python_path="$JUPYTER_VENV_PATH/bin/python"
  local python_path_q
  local ssh_args=()
  local option

  python_path_q="$(printf "%q" "$python_path")"

  for option in "${CONTROLLER_SSH_OPTIONS[@]}"; do
    ssh_args+=("$(printf '  %q\n' "$option")")
  done

  sudo tee "$launcher_path" >/dev/null <<EOF
#!/usr/bin/env bash
set -euo pipefail

CONNECTION_FILE="\$1"

# Parse connection file to get ports and notebook directory
parse_connection() {
  python3 -c "
import json, sys, os
with open(sys.argv[1]) as f:
    c = json.load(f)
for p in ['shell_port', 'iopub_port', 'stdin_port', 'control_port', 'hb_port']:
    print(c[p])
# Print notebook directory (or fallback to $JUPYTER_NOTEBOOK_DIR)
session = c.get('jupyter_session', '')
if session:
    print(os.path.dirname(session))
else:
    print('$JUPYTER_NOTEBOOK_DIR')
" "\$1"
}

mapfile -t PARSED < <(parse_connection "\$CONNECTION_FILE")
PORTS=("\${PARSED[@]:0:5}")
NOTEBOOK_DIR="\${PARSED[5]}"

# Build SSH port forwarding arguments
PORT_FORWARDS=()
for port in "\${PORTS[@]}"; do
  PORT_FORWARDS+=(-L "127.0.0.1:\$port:127.0.0.1:\$port")
done

SSH_ARGS=(
$(printf '%s\n' "${ssh_args[@]}")
)

exec /usr/bin/ssh \\
  "\${SSH_ARGS[@]}" \\
  "\${PORT_FORWARDS[@]}" \\
  $JUPYTER_USER@$host \\
  "cd \\"\$NOTEBOOK_DIR\\" && $python_path_q -m ipykernel_launcher -f \\"\$CONNECTION_FILE\\""
EOF
  sudo chown "$JUPYTER_USER:$JUPYTER_GROUP" "$launcher_path"
  sudo chmod 0755 "$launcher_path"
}

write_kernel_spec() {
  local host="$1"
  local kernel_name="${2:-$host}"
  local display_name="${3:-$host}"
  local launcher_name="${4:-remote-kernel-$host}"
  local kernel_dir="$JUPYTER_HOME_DIR/.local/share/jupyter/kernels/$kernel_name"

  sudo install -d -o "$JUPYTER_USER" -g "$JUPYTER_GROUP" -m 0755 "$kernel_dir"
  sudo tee "$kernel_dir/kernel.json" >/dev/null <<EOF
{
  "argv": [
    "$JUPYTER_HOME_DIR/.local/bin/$launcher_name",
    "{connection_file}"
  ],
  "display_name": "$display_name",
  "language": "python",
  "metadata": {
    "debugger": true
  }
}
EOF
  sudo chown "$JUPYTER_USER:$JUPYTER_GROUP" "$kernel_dir/kernel.json"
  sudo chmod 0644 "$kernel_dir/kernel.json"
}

write_all_kernel_specs() {
  local host
  for host in "${KERNEL_HOSTS[@]}"; do
    write_remote_kernel_launcher "$host"
    write_kernel_spec "$host"
  done
}

write_named_remote_kernel_launcher() {
  local launcher_name="$1"
  local host="$2"
  local python_path="$3"
  local launcher_path="$JUPYTER_HOME_DIR/.local/bin/$launcher_name"
  local python_path_q
  local ssh_args=()
  local option

  python_path_q="$(printf "%q" "$python_path")"

  for option in "${CONTROLLER_SSH_OPTIONS[@]}"; do
    ssh_args+=("$(printf '  %q\n' "$option")")
  done

  sudo tee "$launcher_path" >/dev/null <<EOF
#!/usr/bin/env bash
set -euo pipefail

CONNECTION_FILE="\$1"

# Parse connection file to get ports and notebook directory
parse_connection() {
  python3 -c "
import json, sys, os
with open(sys.argv[1]) as f:
    c = json.load(f)
for p in ['shell_port', 'iopub_port', 'stdin_port', 'control_port', 'hb_port']:
    print(c[p])
# Print notebook directory (or fallback to $JUPYTER_NOTEBOOK_DIR)
session = c.get('jupyter_session', '')
if session:
    print(os.path.dirname(session))
else:
    print('$JUPYTER_NOTEBOOK_DIR')
" "\$1"
}

mapfile -t PARSED < <(parse_connection "\$CONNECTION_FILE")
PORTS=("\${PARSED[@]:0:5}")
NOTEBOOK_DIR="\${PARSED[5]}"

# Build SSH port forwarding arguments
PORT_FORWARDS=()
for port in "\${PORTS[@]}"; do
  PORT_FORWARDS+=(-L "127.0.0.1:\$port:127.0.0.1:\$port")
done

SSH_ARGS=(
$(printf '%s\n' "${ssh_args[@]}")
)

exec /usr/bin/ssh \\
  "\${SSH_ARGS[@]}" \\
  "\${PORT_FORWARDS[@]}" \\
  $JUPYTER_USER@$host \\
  "cd \\"\$NOTEBOOK_DIR\\" && $python_path_q -m ipykernel_launcher -f \\"\$CONNECTION_FILE\\""
EOF
  sudo chown "$JUPYTER_USER:$JUPYTER_GROUP" "$launcher_path"
  sudo chmod 0755 "$launcher_path"
}

add_project_kernels() {
  local project_dir="$1"
  local project_name_override="${2:-}"
  local project_dir_abs project_name project_slug project_venv host kernel_name launcher_name

  project_dir_abs="$(abs_path "$project_dir")"
  project_name="${project_name_override:-$(basename "$project_dir_abs")}"
  project_slug="$(slugify "$project_name")"
  project_venv="$project_dir_abs/.venv/bin/python"

  if [[ ! -x "$project_venv" ]]; then
    echo "Project venv not found: $project_venv" >&2
    exit 1
  fi

  ensure_layout

  for host in "${KERNEL_HOSTS[@]}"; do
    kernel_name="${project_slug}-$(slugify "$host")"
    launcher_name="remote-kernel-$kernel_name"
    write_named_remote_kernel_launcher "$launcher_name" "$host" "$project_venv"
    write_kernel_spec "$host" "$kernel_name" "$project_name ($host)" "$launcher_name"
  done

  log "done" "Project kernels installed for $project_name on: $(join_by ", " "${KERNEL_HOSTS[@]}")"
}

write_systemd_unit() {
  sudo tee /etc/systemd/system/jupyterlab.service >/dev/null <<EOF
[Unit]
Description=JupyterLab
After=network.target

[Service]
Type=simple
User=$JUPYTER_USER
Group=$JUPYTER_GROUP
WorkingDirectory=$JUPYTER_NOTEBOOK_DIR
Environment="PATH=$JUPYTER_VENV_PATH/bin:/usr/bin:/bin"
Environment="JUPYTER_RUNTIME_DIR=$JUPYTER_RUNTIME_DIR"
ExecStart=$JUPYTER_VENV_PATH/bin/jupyter lab --config=$JUPYTER_HOME_DIR/.jupyter/jupyter_server_config.py
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  sudo systemctl daemon-reload
  sudo systemctl enable --now jupyterlab.service
}

setup_controller() {
  detect_python_and_pip
  ensure_uv
  ensure_layout
  repair_notebook_permissions
  ensure_venv
  install_python_packages
  ensure_password_hash
  write_jupyter_config
  write_all_kernel_specs
  write_systemd_unit
}

print_summary() {
  log "done" "JupyterLab configured on $(hostname -f 2>/dev/null || hostname)"
  log "done" "Kernelspecs installed for: $(join_by ", " "${KERNEL_HOSTS[@]}")"
  if [[ "$KERNEL_HOST_SOURCE" == "slurm" ]]; then
    log "slurm" "Resolved from: $SLURM_NODELIST_EXPR"
  fi
}

interactive_setup() {
  local host_source hosts_csv action

  if [[ ! -t 0 ]]; then
    echo "Interactive mode requires a TTY." >&2
    exit 1
  fi

  load_config
  detect_python_and_pip

  echo "Interactive JupyterLab setup"
  echo

  if has_slurm; then
    host_source="$(prompt_choice "How should I get the GPU host list? (manual, slurm)" "$KERNEL_HOST_SOURCE" manual slurm)"
  else
    host_source=manual
  fi
  KERNEL_HOST_SOURCE="$host_source"

  if [[ "$KERNEL_HOST_SOURCE" == "slurm" ]]; then
    SLURM_NODELIST_EXPR="$(prompt_with_default "Slurm host expression" "${SLURM_NODELIST_EXPR:-gpu-[828,973]}")"
    resolve_hosts_from_slurm "$SLURM_NODELIST_EXPR"
    echo "Resolved hosts: $(join_by ", " "${KERNEL_HOSTS[@]}")"
  else
    hosts_csv="$(prompt_with_default "Kernel hosts (comma-separated)" "$(join_by ", " "${KERNEL_HOSTS[@]}")")"
    split_csv_into_array "$hosts_csv" KERNEL_HOSTS
    SLURM_NODELIST_EXPR=
  fi

  JUPYTER_NOTEBOOK_DIR="$(prompt_with_default "Notebook directory" "$JUPYTER_NOTEBOOK_DIR")"
  JUPYTER_PORT="$(prompt_with_default "Jupyter port" "$JUPYTER_PORT")"
  JUPYTER_BIND_IP="$(prompt_with_default "Jupyter bind IP" "$JUPYTER_BIND_IP")"

  apply_derived_settings
  JUPYTER_VENV_PATH="$(prompt_with_default "Python venv path" "$(fallback_venv_path)")"
  JUPYTER_APP_DIR="${JUPYTER_APP_DIR:-$JUPYTER_NOTEBOOK_DIR}"
  JUPYTER_RUNTIME_DIR="$(prompt_with_default "Jupyter runtime directory" "$(default_runtime_dir)")"
  normalize_paths
  if [[ -z "$JUPYTER_PASSWORD_HASH" ]]; then
    ensure_layout
    ensure_venv
    ensure_password_hash
  fi
  validate_config
  save_config

  echo
  echo "Saved config to $CONFIG_FILE"

  action="$(prompt_choice "Run which step now? (save-only, controller, all)" "all" save-only controller all)"
  case "$action" in
    save-only)
      ;;
    controller|all)
      setup_controller
      print_summary
      ;;
  esac
}

usage() {
  cat <<EOF
Usage: $(basename "$0") [--config PATH] <command> [command options]

Commands:
  setup                Prompt for controller and GPU host settings, then save $CONFIG_FILE
  controller           Install uv, create/use the controller venv, write config, base GPU kernels, and systemd
  kernelspecs          Refresh the base GPU kernelspecs from the saved config
  add-project-kernels  Create one remote GPU kernelspec per host for a project venv
  help                 Show this help

Quick start:
  1. $(basename "$0") setup
  2. $(basename "$0") controller
  3. $(basename "$0") add-project-kernels /home/ubuntu/notebook/project-5

add-project-kernels:
  Usage: $(basename "$0") [--config PATH] add-project-kernels <project-dir> [--name DISPLAY_NAME]
  Default venv path: <project-dir>/.venv/bin/python

Examples:
  $(basename "$0") setup
  $(basename "$0") controller
  $(basename "$0") add-project-kernels /home/ubuntu/notebook/project-5
  $(basename "$0") add-project-kernels /home/ubuntu/notebook/customer-a --name "customer-a"
EOF
}

main() {
  require_cmd bash
  require_cmd sudo
  require_cmd ssh

  local action project_dir project_name

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --config)
        if [[ $# -lt 2 ]]; then
          echo "--config requires a path." >&2
          exit 1
        fi
        CONFIG_FILE="$2"
        shift 2
        ;;
      -h|--help|help)
        usage
        return
        ;;
      *)
        action="$1"
        shift
        break
        ;;
    esac
  done

  action="${action:-setup}"

  case "$action" in
    setup|interactive)
      interactive_setup
      ;;
    controller|all)
      load_config
      resolve_kernel_hosts
      normalize_paths
      validate_config
      setup_controller
      print_summary
      ;;
    kernelspecs)
      load_config
      resolve_kernel_hosts
      normalize_paths
      validate_config
      ensure_layout
      write_all_kernel_specs
      print_summary
      ;;
    add-project-kernels)
      if [[ $# -eq 0 ]]; then
        echo "add-project-kernels requires a project directory." >&2
        usage
        exit 1
      fi

      project_dir="$1"
      shift
      project_name=

      while [[ $# -gt 0 ]]; do
        case "$1" in
          --name)
            if [[ $# -lt 2 ]]; then
              echo "--name requires a value." >&2
              exit 1
            fi
            project_name="$2"
            shift 2
            ;;
          -h|--help)
            usage
            return
            ;;
          *)
            echo "Unknown option for add-project-kernels: $1" >&2
            exit 1
            ;;
        esac
      done

      load_config
      resolve_kernel_hosts
      normalize_paths
      validate_config
      add_project_kernels "$project_dir" "$project_name"
      ;;
    *)
      echo "Unknown command: $action" >&2
      usage
      exit 1
      ;;
  esac
}

main "$@"
