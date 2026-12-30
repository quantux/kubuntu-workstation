#!/usr/bin/env bash
# Wrapper de operação do kubuntu-workstation (equivalente ao run.sh do genesis).
#
# Uso:
#   ./run.sh                         # restauração completa (site.yml)
#   ./run.sh site                    # idem
#   ./run.sh backup                  # backup restic (backup.yml)
#   ./run.sh check                   # site.yml --check
#   ./run.sh check-backup            # backup.yml --check
#   ./run.sh tags docker,rustdesk    # site.yml --tags ...
#   ./run.sh list-tags               # lista as tags
#   ./run.sh list-tasks              # lista as tarefas
#   ./run.sh --tags docker           # flags extras vão para o site.yml
#   ./run.sh site --tags docker
#
# Variáveis de ambiente:
#   KUBUNTU_RESTORE=s|n   responde ao prompt do restore (evita a pergunta)
#   KUBUNTU_HOMELAB_BACKUP=s|n  responde ao prompt do homelab backup (backup.yml)
#   KUBUNTU_TAGS=...      atalho para --tags
#   KUBUNTU_FORCE=1       força downloads/reinstalações (-e kubuntu_force=true)
#   KUBUNTU_LOG_DIR=...   diretório de logs (padrão /var/log/kubuntu-workstation)
#   RESTIC_PASSWORD_FILE / RESTIC_PASSWORD_COMMAND / RESTIC_PASSWORD
#                         senha do restic sem prompt (repassada ao playbook)
#
# O playbook usa become/sudo, então o wrapper se reexecuta como root e mantém o
# ambiente. SUDO_USER é preservado de propósito: é por ele que o playbook
# descobre o usuário humano (kubuntu_user/kubuntu_home).
set -euo pipefail

SELF="$(readlink -f "$0")"
ROOT="$(cd "$(dirname "$SELF")" && pwd)"

if [ "${EUID}" -ne 0 ]; then
  if command -v sudo >/dev/null 2>&1; then
    exec sudo -E bash "$SELF" "$@"
  fi
  if command -v su >/dev/null 2>&1 && [ -t 0 ]; then
    echo "[run] sudo ausente; pedindo senha de root via su" >&2
    exec su -c "$(printf '%q ' bash "$SELF" "$@")" root
  fi
  echo "[run] rode como root:" >&2
  echo "  su -" >&2
  echo "  cd $(pwd) && ./run.sh" >&2
  exit 1
fi

# Tudo roda como root; fixa HOME para não criar arquivos root:root na home do
# usuário (o playbook escreve lá explicitamente com o dono correto).
export HOME=/root USER=root LOGNAME=root
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PYTHONDONTWRITEBYTECODE=1
export DEBIAN_FRONTEND=noninteractive

LOGDIR="${KUBUNTU_LOG_DIR:-/var/log/kubuntu-workstation}"
mkdir -p "$LOGDIR"
TS="$(date +%Y%m%d-%H%M%S)"
BOOTLOG="$LOGDIR/run-$TS.log"
export ANSIBLE_LOG_PATH="$LOGDIR/ansible-$TS.log"

# Troca de VT / logout no meio da execução não deve matar o wrapper.
trap '' HUP
exec > >(tee -a "$BOOTLOG") 2>&1

echo "[run] início $(date '+%Y-%m-%d %H:%M:%S %z')"
VIRT="$(systemd-detect-virt 2>/dev/null || true)"
echo "[run] host: $(hostname) | kernel: $(uname -r) | virt: ${VIRT:-none}"
echo "[run] projeto: $ROOT"
echo "[run] log do wrapper: $BOOTLOG"
echo "[run] log do ansible: $ANSIBLE_LOG_PATH"
trap 'rc=$?; echo "[run] fim $(date "+%Y-%m-%d %H:%M:%S %z") — código de saída: $rc"; echo "[run] logs em $LOGDIR"; exit $rc' EXIT

cd "$ROOT"

if [ ! -f ansible.cfg ] || [ ! -f site.yml ]; then
  echo "[run] não encontrei ansible.cfg/site.yml em $ROOT" >&2
  exit 1
fi

# Instala o Ansible se o host novo ainda não tiver (Kubuntu/Ubuntu).
if ! command -v ansible-playbook >/dev/null 2>&1; then
  echo "[run] ansible-playbook ausente; instalando via apt..."
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  if ! apt-get install -y --no-install-recommends ansible-core; then
    echo "[run] ansible-core indisponível; tentando o pacote ansible..."
    apt-get install -y --no-install-recommends ansible
  fi
fi

if ! command -v ansible-playbook >/dev/null 2>&1; then
  echo "[run] não foi possível instalar o ansible-playbook." >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# Subcomandos
# ---------------------------------------------------------------------------
CMD="${1:-site}"
if [ $# -gt 0 ]; then
  shift
fi

PLAYBOOK="site.yml"
EXTRA=()

case "$CMD" in
  site)
    PLAYBOOK="site.yml"
    ;;
  backup)
    PLAYBOOK="backup.yml"
    ;;
  check)
    PLAYBOOK="site.yml"
    EXTRA=(--check)
    ;;
  check-backup)
    PLAYBOOK="backup.yml"
    EXTRA=(--check)
    ;;
  tags)
    if [ $# -lt 1 ]; then
      echo "[run] uso: $0 tags tag1,tag2" >&2
      exit 2
    fi
    PLAYBOOK="site.yml"
    EXTRA=(--tags "$1")
    shift
    ;;
  list-tags)
    PLAYBOOK="site.yml"
    EXTRA=(--list-tags)
    ;;
  list-tasks)
    PLAYBOOK="site.yml"
    EXTRA=(--list-tasks)
    ;;
  -*)
    # Flags soltas (ex.: ./run.sh --tags docker) vão para o site.yml.
    PLAYBOOK="site.yml"
    set -- "$CMD" "$@"
    ;;
  *)
    echo "[run] comando desconhecido: $CMD" >&2
    echo "[run] use: site | backup | check | check-backup | tags <t> | list-tags | list-tasks" >&2
    exit 2
    ;;
esac

# ---------------------------------------------------------------------------
# Variáveis de conveniência -> -e
# ---------------------------------------------------------------------------
ENV_ARGS=()

if [ -n "${KUBUNTU_TAGS:-}" ]; then
  ENV_ARGS+=(--tags "$KUBUNTU_TAGS")
fi

if [ -n "${KUBUNTU_FORCE:-}" ]; then
  ENV_ARGS+=(-e "kubuntu_force=true")
fi

if [ -n "${KUBUNTU_HOMELAB_BACKUP:-}" ]; then
  ENV_ARGS+=(-e "kubuntu_homelab_backup=${KUBUNTU_HOMELAB_BACKUP}")
fi

# Senha vinda do ambiente/arquivo: define a variável vazia para o vars_prompt
# não perguntar; o role common/restic_env usa RESTIC_PASSWORD_FILE/COMMAND.
if [ -n "${RESTIC_PASSWORD_FILE:-}" ] || \
   [ -n "${RESTIC_PASSWORD_COMMAND:-}" ] || \
   [ -n "${RESTIC_PASSWORD:-}" ]; then
  ENV_ARGS+=(-e "kubuntu_restic_password=")
fi

# Execuções parciais/check/list não devem parar no prompt do restore nem no da
# senha do restic (o restore não vai rodar). O check-backup é exceção: o
# backup.yml valida a senha mesmo em --check.
case "$CMD" in
  check|tags|list-tags|list-tasks)
    if [ -z "${KUBUNTU_RESTORE:-}" ]; then
      ENV_ARGS+=(-e "kubuntu_restore_prompt=n" -e "kubuntu_restic_password=")
    fi
    ;;
esac

if [ -n "${KUBUNTU_RESTORE:-}" ] && [ "$PLAYBOOK" = "site.yml" ]; then
  ENV_ARGS+=(-e "kubuntu_restore_prompt=${KUBUNTU_RESTORE}")
fi

echo "[run] playbook: $PLAYBOOK ${EXTRA[*]:-} ${ENV_ARGS[*]:-} $*"
ansible-playbook -i inventory/local.yml "$PLAYBOOK" "${EXTRA[@]}" "${ENV_ARGS[@]}" "$@"
