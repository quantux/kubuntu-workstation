#!/bin/bash
set -uo pipefail

# Verifica se o sudo está instalado
if ! command -v sudo >/dev/null 2>&1; then
    echo "❌ O sudo não está instalado. Este script precisa do sudo."
    exit 1
fi

# Verifica se o script está sendo executado via sudo
if [ -z "${SUDO_USER:-}" ]; then
    echo "❌ Execute este script usando sudo: sudo $0"
    exit 1
fi

# Global
USER_NAME="$SUDO_USER"
USER_UID=$(id -u "$USER_NAME")
USER_HOME=$(getent passwd "$USER_NAME" | cut -d: -f6)
SCRIPT_DIR=$(dirname "$(readlink -f "$0")")
# Aceita a cópia instalada em ~/.custom/kubuntu-workstation; senão usa a do repositório.
EXCLUDE_FILE="$USER_HOME/.custom/kubuntu-workstation/ignore-files"
[ -f "$EXCLUDE_FILE" ] || EXCLUDE_FILE="$SCRIPT_DIR/ignore-files"
RESTIC_REPO="${RESTIC_REPO:-/media/restic/restic_notebook_repo}"

# Testa se o repositório existe
if [ ! -d "$RESTIC_REPO" ]; then
  echo "O caminho $RESTIC_REPO não existe."
  exit 1
fi

# Testa se o restic está instalado
if command -v restic >/dev/null 2>&1; then
    echo "✅ Restic está instalado."
    restic version
else
    echo "❌ Restic não está instalado."
    exit 1
fi

# Se a senha já estiver no ambiente, valida que o caminho é um repositório
# restic de verdade antes de começar. Sem senha, o próprio restic backup valida.
if [ -n "${RESTIC_PASSWORD:-}${RESTIC_PASSWORD_FILE:-}${RESTIC_PASSWORD_COMMAND:-}" ]; then
    if ! restic -r "$RESTIC_REPO" cat config >/dev/null 2>&1; then
        echo "❌ $RESTIC_REPO não é um repositório restic válido (ou a senha está incorreta)."
        exit 1
    fi
fi

user_do() {
    sudo -u "$USER_NAME" bash -l -c "$1"
}

# Pergunta se deve rodar o `homelab backup` (appdata Docker do Pi) antes do
# backup do sistema. O tar.gz resultante fica em ~/.custom/homelab/backups e,
# como está na home, entra no restic junto com o restante do sistema.
run_homelab_backup() {
    local bin="$USER_HOME/.local/bin/homelab"
    if [ ! -x "$bin" ]; then
        bin=$(sudo -u "$USER_NAME" bash -l -c 'command -v homelab' 2>/dev/null || true)
    fi
    if [ -z "$bin" ] || [ ! -x "$bin" ]; then
        echo "⚠️  CLI homelab não encontrado (esperado em $USER_HOME/.local/bin/homelab)." >&2
        echo "    Seguindo com o backup do sistema sem o homelab backup." >&2
        return 0
    fi
    echo "Rodando homelab backup (appdata Docker do Pi) como $USER_NAME..."
    echo "   (pode levar ~30 min; o backup do sistema só começa depois)"
    if sudo -u "$USER_NAME" env HOME="$USER_HOME" USER="$USER_NAME" \
        LOGNAME="$USER_NAME" PATH="$USER_HOME/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
        "$bin" backup; then
        echo "✅ homelab backup concluído."
    else
        echo "⚠️  homelab backup falhou; seguindo com o backup do sistema." >&2
    fi
}

HOMELAB_ANSWER="${KUBUNTU_HOMELAB_BACKUP:-}"
if [ -z "$HOMELAB_ANSWER" ]; then
    if [ -t 0 ]; then
        read -r -p "Rodar também o homelab backup (appdata do Pi) antes do backup do sistema? (s/N): " ans || ans="n"
        HOMELAB_ANSWER="$ans"
    else
        HOMELAB_ANSWER="n"
        echo "ℹ️  Sem terminal interativo; homelab backup não será executado (use KUBUNTU_HOMELAB_BACKUP=s para rodar)."
    fi
fi
case "${HOMELAB_ANSWER,,}" in
    s|sim|y|yes|1|true) run_homelab_backup ;;
esac

# Registra o wallpaper em uso (Plasma) para reaplicá-lo na restauração (etapa 26).
# A configuração do Plasma em si já vai no backup; aqui guardamos apenas a
# escolha num arquivo simples. Lê a chave "Image" do grupo
# [Wallpaper][<plugin>][General] do containment do desktop via PlasmaScript.
echo "Registrando wallpaper em uso..."
WALLPAPER_STATE="$USER_HOME/.config/kubuntu-workstation/wallpaper"
user_do "mkdir -p '$USER_HOME/.config/kubuntu-workstation'"
WALLPAPER_JS='var c=desktops()[0]; c.currentConfigGroup=["Wallpaper",c.wallpaperPlugin,"General"]; print(c.readConfig("Image"));'
sudo -u "$USER_NAME" env \
    XDG_RUNTIME_DIR="/run/user/${USER_UID}" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${USER_UID}/bus" \
    qdbus6 org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "$WALLPAPER_JS" \
    > "$WALLPAPER_STATE" 2>/dev/null \
    || echo "⚠️  Não foi possível registrar o wallpaper (continuando)."

# --- Fidelidade da sessão Plasma ---
# O backup roda dentro da sessão ativa. Decisões do Plasma/KWin ainda em
# memória podem não ter sido gravadas em disco. Avisamos e sincronizamos os
# buffers antes de ler os arquivos. Feito ANTES de derrubar os containers,
# para que um cancelamento não os deixe parados.
if pgrep -x plasmashell >/dev/null 2>&1; then
    echo "⚠️  Sessão Plasma ativa detectada."
    echo "   Para um backup fiel, feche os aplicativos abertos e, de preferência,"
    echo "   faça logout antes de rodar o backup (as configs são gravadas ao sair)."
    if [ -t 0 ]; then
        read -r -p "Continuar com o backup mesmo assim? (y/N): " ans || ans="n"
        case "$ans" in
            [Yy]*) ;;
            *) echo "Backup cancelado."; exit 1 ;;
        esac
    fi
fi
sync

# Para os containers Docker usando docker compose
echo "Parando containers com docker compose..."
docker compose -f "$USER_HOME/.custom/docker-apps/docker-compose.yml" down

# Descobre e desliga VMs libvirt para o backup ficar consistente
RUNNING_VMS=()
if command -v virsh >/dev/null 2>&1; then
    mapfile -t RUNNING_VMS < <(virsh -c qemu:///system list --name 2>/dev/null | tr -d '\r' | sed '/^$/d')
fi
if [ "${#RUNNING_VMS[@]}" -gt 0 ]; then
    echo "Desligando VMs libvirt: ${RUNNING_VMS[*]}"
    for vm in "${RUNNING_VMS[@]}"; do
        virsh -c qemu:///system shutdown "$vm" >/dev/null 2>&1 || true
    done
    for i in $(seq 1 60); do
        running="$(virsh -c qemu:///system list --name 2>/dev/null | tr -d '\r' || true)"
        remaining=0
        for vm in "${RUNNING_VMS[@]}"; do
            if printf '%s\n' "$running" | grep -Fxq "$vm"; then
                remaining=1
            fi
        done
        [ "$remaining" -eq 0 ] && break
        sleep 2
    done
    if [ "$remaining" -ne 0 ]; then
        echo "⚠️  Timeout esperando as VMs desligarem; o backup pode ficar inconsistente." >&2
    fi
fi

# Caminhos de sistema que fazem parte da configuração "fora da home"
# (defaults globais do KDE, login/sessão do SDDM, teclado, /etc/environment,
# machine-id e estado do Tailscale).
#
# /etc/machine-id: preserva o UUID da máquina. O ID do RustDesk é ligado a ele;
# restaurar o mesmo valor na mesma máquina evita um UUID_MISMATCH/reassign.
# /var/lib/tailscale: chave/estado do nó Tailscale; preserva o IP 100.x e o
# nome do nó (ex.: quantux-1) após a formatação.
SYSTEM_PATHS=(
    /etc/xdg
    /etc/sddm.conf
    /etc/sddm.conf.d
    /etc/default/keyboard
    /etc/environment
    /etc/machine-id
    /var/lib/tailscale
    /etc/libvirt
    /var/lib/libvirt
    /etc/vm-gpu-profile
    /usr/local/sbin/vm-gpu-profile.sh
    /etc/systemd/system/vm-gpu-profile.service
    /etc/sunshine-dnat.nft
    /usr/local/sbin/sunshine-dnat.sh
    /etc/systemd/system/sunshine-dnat.service
)
BACKUP_PATHS=("$USER_HOME")
for p in "${SYSTEM_PATHS[@]}"; do
    [ -e "$p" ] && BACKUP_PATHS+=("$p")
done

# --- Exclusões automáticas dos .gitignore dos projetos em ~/workspace ---
# Arquivos ignorados pelo git nos repositórios dentro de ~/workspace não vão
# para o backup. Fora de ~/workspace nada é afetado: repositórios em outras
# pastas continuam sendo copiados por inteiro, mesmo que tenham .gitignore.
WORKSPACE_DIR="$USER_HOME/workspace"
GIT_EXCLUDES=()

# Escapa metacaracteres de glob do restic (filepath.Match), já que cada
# caminho é passado como padrão exato em --exclude.
restic_escape_pattern() {
    local p="$1"
    if [[ "$p" == *[\\\*\?\[\]\$]* ]]; then
        p=$(printf '%s' "$p" | sed -e 's/\\/\\\\/g' -e 's/\*/\\*/g' \
            -e 's/?/\\?/g' -e 's/\[/\\[/g' -e 's/\]/\\]/g' -e 's/\$/\\$/g')
    fi
    printf '%s' "$p"
}

collect_gitignore_excludes() {
    local tmp_git root rel path

    [ -d "$WORKSPACE_DIR" ] || return 0
    if ! command -v git >/dev/null 2>&1; then
        echo "⚠️  git não encontrado; .gitignore de $WORKSPACE_DIR não será aplicado."
        return 0
    fi

    # Work-tree sintético com índice vazio: assim somente os .gitignore
    # existentes dentro do projeto valem. Sem isso, um .gitignore de um
    # repositório pai (ex.: a própria home) vazaria regras para cá.
    tmp_git=$(mktemp -d) || return 0
    if ! git init -q --bare "$tmp_git" >/dev/null 2>&1; then
        rm -rf "$tmp_git"
        echo "⚠️  Não foi possível preparar as exclusões do git (continuando)."
        return 0
    fi

    # Um projeto por vez: filhos diretos de ~/workspace e raízes de repositórios
    # aninhados (o git não desce em repositório embutido, então cada raiz
    # precisa ser varrida separadamente).
    while IFS= read -r root; do
        [ -d "$root" ] || continue
        while IFS= read -r -d '' rel; do
            path="$root/${rel%/}"
            GIT_EXCLUDES+=("--exclude=$(restic_escape_pattern "$path")")
        done < <(
            cd "$root" &&
            git --git-dir="$tmp_git" --work-tree="$root" \
                ls-files --others --ignored --exclude-standard --directory -z 2>/dev/null
        )
    done < <(
        {
            find "$WORKSPACE_DIR" -mindepth 1 -maxdepth 1 -type d -print
            find "$WORKSPACE_DIR" -name .git -prune -printf '%h\n'
        } 2>/dev/null | sort -u
    )

    rm -rf "$tmp_git"
}

collect_gitignore_excludes
if [ "${#GIT_EXCLUDES[@]}" -gt 0 ]; then
    echo "Excluindo ${#GIT_EXCLUDES[@]} caminho(s) ignorado(s) pelo git em $WORKSPACE_DIR."
fi

# Voláteis do libvirt: nunca entram no backup (runtime/sockets/locks).
LIBVIRT_EXCLUDES=(
    --exclude=/var/lib/libvirt/qemu/domain-*
    --exclude=/var/lib/libvirt/qemu/ram
    --exclude=/var/lib/libvirt/qemu/save
    --exclude=/var/lib/libvirt/qemu/dump
    --exclude=/var/lib/libvirt/qemu/checkpoint
    --exclude=/var/lib/libvirt/dnsmasq/*.status
    --exclude=/var/lib/libvirt/dnsmasq/*.leases
)

# Executa o backup com restic
echo "Iniciando backup com Restic no repositório: $RESTIC_REPO"
restic -r "$RESTIC_REPO" backup "${BACKUP_PATHS[@]}" --exclude-file="$EXCLUDE_FILE" \
    "${LIBVIRT_EXCLUDES[@]}" "${GIT_EXCLUDES[@]}" -vv --tag mths --tag kubuntu

# Depois do backup, sobe os containers novamente
echo "Subindo containers com docker compose..."
docker compose -f "$USER_HOME/.custom/docker-apps/docker-compose.yml" up -d stirling-pdf ollama

# E religa as VMs que estavam rodando
if [ "${#RUNNING_VMS[@]}" -gt 0 ]; then
    echo "Religando VMs libvirt: ${RUNNING_VMS[*]}"
    for vm in "${RUNNING_VMS[@]}"; do
        virsh -c qemu:///system start "$vm" >/dev/null 2>&1 || \
            echo "⚠️  Não foi possível religar a VM $vm." >&2
    done
fi

echo "Backup concluído com sucesso!"
