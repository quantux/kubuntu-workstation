#!/usr/bin/env bash
# Rotina de pós-formatação: garante o repositório, instala o Ansible (via run.sh)
# e executa a restauração completa (site.yml).
#
# Uso típico após formatar o Kubuntu:
#   sudo apt-get update && sudo apt-get install -y git openssh-client
#   # (clone ou copie este repositório, ou rode este script de dentro dele)
#   RESTIC_PASSWORD_FILE=/caminho/da/senha KUBUNTU_RESTORE=s ./post-format.sh
#
# Sem variáveis, o ./run.sh pergunta se deve restaurar do restic.
set -euo pipefail

REPO_URL="${KUBUNTU_REPO_URL:-git@github.com:quantux/kubuntu-workstation.git}"
REPO_DIR="${KUBUNTU_REPO_DIR:-$HOME/workspace/kubuntu-workstation}"
SELF_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"

if [ -f "$SELF_DIR/site.yml" ] && [ -f "$SELF_DIR/run.sh" ]; then
  REPO_DIR="$SELF_DIR"
else
  if ! command -v git >/dev/null 2>&1; then
    echo "[post-format] git ausente; instalando via apt..."
    sudo apt-get update
    sudo apt-get install -y git
  fi
  mkdir -p "$(dirname "$REPO_DIR")"
  if [ ! -d "$REPO_DIR/.git" ]; then
    echo "[post-format] clonando $REPO_URL em $REPO_DIR..."
    git clone "$REPO_URL" "$REPO_DIR"
  fi
fi

cd "$REPO_DIR"
echo "[post-format] executando ./run.sh $* (log em /var/log/kubuntu-workstation/)"
exec ./run.sh "$@"
