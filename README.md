# kubuntu-workstation

Restauração pós-instalação do **Kubuntu (KDE Plasma)** em **Ansible**.

> Originalmente scripts Bash (`recover.sh` + `steps/`) para Linux Mint, depois
> adaptados ao Kubuntu. A restauração foi convertida para playbooks/roles
> Ansible, preservando o comportamento de cada etapa. O backup continua
> disponível nos scripts (`backup.sh`) e também em `backup.yml`.

## Requisitos

- Kubuntu com `sudo` e Python 3.
- Ansible (`ansible-core`), versão 2.16 ou superior:
  ```bash
  sudo apt-get install -y ansible git
  ```
- Repositório restic montado/disponível **somente** se for restaurar o backup.

## Estrutura

```text
run.sh                   wrapper de operação (sudo, logs, subcomandos)
ansible.cfg              configuração (inventário local, become)
inventory/local.yml      alvo localhost
group_vars/all.yml       variáveis (restic, compose, RustDesk, LAN)
site.yml                 restauração pós-instalação (equivale ao recover.sh)
backup.yml               backup restic em Ansible (equivale ao backup.sh)
roles/                   uma role por área/etapa
pacotes_apt.txt          lista de pacotes apt
pacotes_flatpak.txt      lista de apps Flatpak
ignore-files             exclusões do restic
backup.sh                backup restic em Bash (mantido)
```

## Rotina completa após formatar (do zero)

Depois de instalar o Kubuntu, o fluxo completo é:

```bash
# 1) preparar git/SSH (a chave github precisa estar disponível para clonar o repo privado)
sudo apt-get update && sudo apt-get install -y git openssh-client

# 2) obter este repositório (ou rodar o post-format.sh de onde ele estiver)
mkdir -p ~/workspace
git clone git@github.com:quantux/kubuntu-workstation.git ~/workspace/kubuntu-workstation
cd ~/workspace/kubuntu-workstation

# 3) rodar tudo (restore restic + pacotes + configurações + seccam_vision etc.)
./post-format.sh
# ou, sem interação, com a senha do restic em arquivo:
RESTIC_PASSWORD_FILE=/caminho/da/senha KUBUNTU_RESTORE=s ./post-format.sh
```

O `post-format.sh` só clona o repositório (se chamado fora dele) e chama o
`./run.sh`; as roles do `site.yml` são idempotentes. O restore restic devolve
a home (inclusive `~/.config/seccam_vision/env`, `~/.config/systemd/user/` e
`~/workspace/seccam_vision` sem `data/`/modelos ignorados), e a role
`seccam_vision` recria o que faltar (venv, `models/yolo11n.pt`, modelo
`qwen2.5vl:3b` no Ollama, unit systemd e serviço ativo).

## Uso

O `run.sh` é o jeito recomendado: ele se reexecuta com sudo, preserva o
ambiente, instala o Ansible se faltar e grava logs em
`/var/log/kubuntu-workstation/`.

```bash
cd ~/workspace/kubuntu-workstation

# Restauração completa (pergunta sobre o restore restic)
./run.sh

# Rodar apenas um grupo de tarefas
./run.sh tags docker
./run.sh tags docker,rustdesk

# Backup restic
./run.sh backup

# Simular sem alterar o sistema
./run.sh check
./run.sh check-backup

# Ver as tags e tarefas disponíveis
./run.sh list-tags
./run.sh list-tasks

# Repassar flags extras ao playbook
./run.sh --tags docker
./run.sh site --tags docker -vvv
```

Os comandos `ansible-playbook` continuam disponíveis, mas exigem `-K` (ou
execução como root):

```bash
ansible-playbook site.yml -K
ansible-playbook backup.yml -K
ansible-playbook site.yml -K --tags docker
```

> **Por que sudo?** O playbook usa `become: true` para administrar o sistema.
> O `run.sh` cuida disso automaticamente; ao chamar `ansible-playbook` direto,
> use `-K` ou rode como root.

Para pular as perguntas em automação, já que `vars_prompt` não aceita resposta
por pipe:

```bash
KUBUNTU_RESTORE=n ./run.sh
# equivale a:
ansible-playbook site.yml \
  -e kubuntu_restore_prompt=n -e kubuntu_restic_password=
```

Variáveis aceitas pelo `run.sh`: `KUBUNTU_RESTORE=s|n`, `KUBUNTU_TAGS`,
`KUBUNTU_FORCE=1`, `KUBUNTU_LOG_DIR` e as variáveis de senha do restic
(`RESTIC_PASSWORD`, `RESTIC_PASSWORD_FILE`, `RESTIC_PASSWORD_COMMAND`).

## Restore restic

O `site.yml` pergunta, no início:

1. **Restaurar os dados do restic?** (`s/N`, padrão não);
2. **Senha do repositório restic** (vazio = usar `RESTIC_PASSWORD_FILE` ou
   `RESTIC_PASSWORD_COMMAND`).

Respondendo `s`, o playbook instala apenas o `restic` (apt update + pacote),
mostra os snapshots da tag `mths` e restaura o mais recente **antes** de
instalar qualquer outro pacote. Sem repositório ou sem senha, ele aborta com
instruções. O caminho só precisa existir e ser um **repositório restic válido**
(validado pelo próprio `restic snapshots`); pode ser uma pasta copiada, não
precisa ser mountpoint.

O restore **preserva o checkout atual do repositório** por padrão: a role
`restore` exclui `playbook_dir` e `playbook_dir/*` do restic, então o
`kubuntu-workstation` (inclusive `.git` e arquivos não commitados) não é
sobrescrito pelo snapshot. Isso é controlado por
`kubuntu_restore_keep_repo: true` em `group_vars/all.yml`; defina `false` se
quiser restaurar também a cópia do repositório que estiver no snapshot.

A senha também pode vir do ambiente, sem prompt:

```bash
RESTIC_PASSWORD_FILE=~/.restic-pass ./run.sh
# equivale a:
RESTIC_PASSWORD_FILE=~/.restic-pass ansible-playbook site.yml \
  -e kubuntu_restore_prompt=s
```

O caminho do repositório e a tag ficam em `group_vars/all.yml`
(`kubuntu_restic_repo`, `kubuntu_restic_tag`) e podem ser sobrescritos com
`-e`, por exemplo:

```bash
./run.sh -e kubuntu_restic_repo=/outro/repo
```

O caminho só precisa existir e ser um repositório restic válido; não exige
mountpoint. Uma pasta copiada para `/media/restic/restic_notebook_repo`
funciona normalmente.

## Diferenças em relação ao `recover.sh`

| Antes (`recover.sh`) | Agora (`site.yml`) |
|---|---|
| Marcadores em `~/.postinstall/steps` | Idempotência dos módulos Ansible |
| Continuava após uma etapa falhar | **Interrompe no primeiro erro**; retome com `--tags`/`--start-at-task` |
| Logs em `~/.postinstall/logs/<run>/` | Saída do Ansible; use `ANSIBLE_LOG_PATH=/caminho/ansible.log` para gravar |
| Pergunta “recomeçar do zero?” | Reexecutar é seguro; use `--tags` para escolher o que rodar |
| Pergunta “reiniciar?” no final | Reinicie manualmente (`sudo reboot`) |

O `--check` do Ansible permite simular a maior parte das mudanças. Tarefas de
instalação/download e comandos interativos podem aparecer como `skipped`.

> Apps Flatpak que falharem são tentados de novo uma vez. Se continuarem
> falhando, o playbook apenas avisa e segue; use
> `-e kubuntu_flatpak_fail_on_error=true` para abortar nesse caso.

> O diretório `~/.postinstall` era o estado do antigo `recover.sh` (marcadores
> de etapas e logs). **O Ansible não o utiliza** — a idempotência vem dos
> módulos. As roles ainda o excluem do backup/restore apenas para snapshots
> antigos não reintroduzirem esse lixo legado. Se ele existir na máquina, pode
> ser removido:
>
> ```bash
> sudo rm -rf ~/.postinstall
> ```

## Mapa das etapas antigas → roles

| Etapa antiga | Role/tarefa Ansible |
|---|---|
| `01_restore` | `restore` |
| `00_snap` | `snap` |
| `02_apt_base` | `apt_base` |
| `03_apt_packages` | `apt_packages` |
| `04_nvidia` | `nvidia` |
| `05_codecs` | `codecs` |
| `06_fonts` | `fonts` |
| `09_flatpak` | `flatpak` |
| `10_vscode` | `vscode` |
| `11_nvim` | `nvim` |
| `12_android_studio` + `13_android_sdk` | `android` (`studio.yml` + `sdk.yml`) |
| `14_scrcpy` | `scrcpy` |
| `15_virtualbox` | `virtualbox` |
| `16_antigravity` | `antigravity` |
| `17_teamviewer_ohmyposh` | `cli_apps` |
| `18_desktop_env` | `desktop_env` |
| `19_tailscale` | `tailscale` |
| `20_ssh` | `ssh_config` |
| `21_docker` | `docker` |
| `22_shell` | `shell` |
| `23_cleanup` | `cleanup` |
| `24_udev` | `udev` |
| `25_network` | `network` |
| — (extra) VMs KVM/libvirt: GPU no host × VFIO por boot | `kvm_gpu_profile` |
| `26_wallpaper` | `wallpaper` |
| `27_certificado` | `certificates` |
| `28_audio_fuxi` | `audio_fuxi` |
| `29_gtk_theme` | `gtk_theme` |
| `30_plasma_panels` | `plasma_panels` |
| `31_ipv6_auto` | `ipv6` |
| `32_rustdesk` + `33_rustdesk_guard` | `rustdesk` (`main.yml` + `guard.yml`) |
| `34_audio_bt_soft_volume` | `audio_bt` |
| — (extra) detector + VLM das câmeras (`seccam_vision`, systemd `--user`) | `seccam_vision` |
| — (extra) rotina de pós-formatação (clone + restore completo) | `post-format.sh` |

## seccam_vision (detector + VLM das câmeras na quantux)

A role **`seccam_vision`** (tags `seccam_vision,seccam,vision,vlm`), executada
no `site.yml` logo após a role `docker`, garante o serviço de análise de
eventos das câmeras:

- instala `python3-venv`, `python3-tk`, `ffmpeg`, `libnotify-bin` (notificação
  KDE via `notify-send`) e `git`;
- garante `~/workspace/seccam_vision` (clona
  `git@github.com:quantux/seccam_vision.git` se o restore não trouxe);
- baixa `models/yolo11n.pt` se faltar;
- cria/valida o venv `~/.custom/python3-venv` com
  `ultralytics`, `opencv`, `pyyaml` e `requests` (usa `uv` se existir, senão
  `python3 -m venv`);
- garante `~/.config/seccam_vision/env` (`0600`): se não veio do restic, tenta
  copiar `NTFY_TOPIC`, `TELEGRAM_BOT_TOKEN` e `TELEGRAM_CHAT_ID` do
  `~/homelab-docker-apps/.env` do Pi via SSH (chave `~/.ssh/homelab`); se o Pi
  não responder, cria só com `NTFY_URL` e avisa;
- garante o modelo `qwen2.5vl:3b` no Ollama (lista em
  `kubuntu_seccam_vision_ollama_models`) quando o container `ollama` está
  ativo, avisando se a API não responder;
- instala `~/.config/systemd/user/seccam-vision.service` (a partir de
  `deploy/seccam-vision.service`), habilita e inicia via `systemd --user`
  (`graphical-session.target`, junto com a sessão KDE) e reinicia se a unit
  mudar.

Uso isolado depois do restore:

```bash
./run.sh tags seccam_vision
systemctl --user status seccam-vision
journalctl --user -u seccam-vision -f
```

Variáveis em `group_vars/all.yml` (`kubuntu_seccam_vision_*`). O backup restic
já cobre `~/.config/seccam_vision/env`, `~/.config/systemd/user/` e o checkout
`~/workspace/seccam_vision`; os artefatos ignorados pelo git (`data/`,
`models/yolo11n.pt`) são recriados pela role.

## Backup

O backup pode ser feito pelo `run.sh`, pelo `backup.yml` ou pelo script Bash:

```bash
./run.sh backup
./run.sh check-backup

# alternativas
sudo ./backup.sh
RESTIC_PASSWORD_FILE=~/.restic-pass ansible-playbook backup.yml \
  -e kubuntu_restic_password=
```

O `backup.yml` (e o `backup.sh`):

- verifica o repositório e o binário `restic`;
- **pergunta** se deve rodar também o `homelab backup` (backup do appdata do
  Pi) antes do backup do sistema; respondendo `s`, executa
  `~/.local/bin/homelab backup` como o usuário `mths` (pode levar ~30 min);
- o `.tar.gz` gerado fica em `~/.custom/homelab/backups/` (só a versão mais
  nova) e, por estar na home, entra no `restic backup` junto com o restante do
  sistema;
- avisa se o `plasmashell` está aberto e sincroniza os buffers;
- registra o wallpaper do Plasma;
- para os containers com `docker compose down`;
- aplica as exclusões dos `.gitignore` de `~/workspace`;
- executa `restic backup` com as tags `mths` e `kubuntu`;
- **sempre** sobe de novo os containers (`stirling-pdf`, `ollama`), mesmo se o
  backup falhar.

Resposta ao prompt do homelab backup:

- interativo: padrão `N` (só roda com `s`/`sim`);
- `./run.sh backup` com `KUBUNTU_HOMELAB_BACKUP=s` (ou `n`) evita a pergunta
  (repassa `-e kubuntu_homelab_backup=...`);
- `ansible-playbook backup.yml -e kubuntu_homelab_backup=s`;
- `kubuntu_backup_yes=true` pula o prompt e não roda o homelab backup, a menos
  que `kubuntu_homelab_backup=s` seja passado;
- `sudo ./backup.sh` pergunta no terminal; use
  `sudo env KUBUNTU_HOMELAB_BACKUP=s ./backup.sh` para responder direto.
- Se o `homelab backup` falhar, o backup do sistema continua e o aviso aparece
  no final.

Caminhos incluídos: a home do usuário e, se existirem, `/etc/xdg`,
`/etc/sddm.conf`, `/etc/sddm.conf.d`, `/etc/default/keyboard`,
`/etc/environment`, `/etc/machine-id` e `/var/lib/tailscale`.

> O `backup.sh` mantém a pergunta interativa quando o Plasma está aberto. O
> `backup.yml` apenas avisa (use `-e kubuntu_backup_yes=true` para silenciar).
> Ambos verificam se o caminho existe e se é um repositório restic válido
> (`restic cat config`/próprio backup); não exigem mountpoint.

## RustDesk, IPv6 e rede

- `rustdesk`: instala o `.deb` oficial pinado (versão/SHA em
  `group_vars/all.yml`), habilita o `rustdesk.service` e restaura o dono de
  `~/.config/rustdesk`.
- `rustdesk`/`guard.yml`: instala a regra nftables que permite o Direct IP
  (TCP 21118) só na LAN `192.168.1.0/24`, em `tailscale0` e no loopback.
- `ipv6`: garante `ipv6.method=auto` nas conexões Ethernet/Wi-Fi do
  NetworkManager (gateway Huawei em modo 3).
- `network`: desliga o power save do Wi-Fi, o ASPM do MT7921, o bgscan e o
  source Wi-Fi do geoclue; fixa `pcie_aspm.policy=performance` e o TLP.
- `shell`: define o `zsh` como shell padrão.
- `certificates`: instala o certificado do Caddy (Notesnook) na store do
  sistema; o caminho está em `group_vars/all.yml` (`kubuntu_caddy_cert`).

## Logs e diagnóstico

O `run.sh` grava em `/var/log/kubuntu-workstation/`:

- `run-AAAAMMDD-HHMMSS.log` — saída do wrapper;
- `ansible-AAAAMMDD-HHMMSS.log` — log completo do Ansible.

```bash
# executar com detalhes e acompanhar o log
./run.sh tags docker -vvv
tail -f /var/log/kubuntu-workstation/ansible-*.log

# definindo outro diretório de logs
KUBUNTU_LOG_DIR=/tmp/kubuntu-logs ./run.sh
```

Se uma tarefa falhar, corrija o problema e rode de novo. As roles são
idempotentes; para repetir downloads/instaladores já presentes, use
`-e kubuntu_force=true`.

## VMs KVM/libvirt com GPU (host × VFIO) — role `kvm_gpu_profile`

A role `kvm_gpu_profile` (tags `kvm,kvm_gpu_profile,libvirt,vfio,gpu,vm`) configura:
- pacotes `libvirt-daemon-system`, `libvirt-clients`, `virt-manager`, `virtinst`,
  `qemu-system-x86`, `qemu-utils`, `ovmf`, `swtpm`, `swtpm-tools`, `python3-gi`
  e `bridge-utils`; usuário nos grupos `kvm`/`libvirt`; `libvirtd` e rede
  `default` ativos com autostart;
- módulos `vfio`, `vfio_iommu_type1`, `vfio-pci` no initramfs;
- entry **`Kubuntu (GPU para VM - VFIO)`** em `/etc/grub.d/40_custom`, gerado a
  partir do root/boot/UUID e do `GRUB_CMDLINE_LINUX_DEFAULT` atuais (sem
  hardcode de UUID), com `intel_iommu=on iommu=pt`, os IDs PCI da RTX 4050 +
  áudio e blacklist dos módulos NVIDIA;
- serviço **`vm-gpu-profile.service`** + `/usr/local/sbin/vm-gpu-profile.sh` +
  hostdevs em `/etc/vm-gpu-profile/` (managed=no).

No boot o serviço lê o cmdline:
- **entry normal** → remove os `<hostdev>` das VMs (`win11-secure-kvm`,
  `win11-insecure-kvm` e `bazzite-kvm`): NVIDIA fica no host e as VMs usam QXL;
- **entry VFIO** → re-anexa GPU+áudio nas três VMs (`managed='no'`; só uma usa a
  GPU por vez). A `bazzite-kvm` inicia sem GPU no boot normal (QXL) sem tentar
  desanexar a NVIDIA do host.

Uso após reinstalar:
```bash
./run.sh tags kvm_gpu_profile
# ou no play completo: ./run.sh
```

## Sunshine na Bazzite: DNAT para todas as interfaces (`sunshine_dnat`)

A role `sunshine_dnat` (tags `sunshine,sunshine_dnat,nat`) expõe o Sunshine
que roda na VM `bazzite-kvm` (NAT libvirt `192.168.122.91`) em **qualquer
endereço local do host** — Wi-Fi, Ethernet, Tailscale e loopback:

- instala `/etc/sunshine-dnat.nft`, `/usr/local/sbin/sunshine-dnat.sh` e a unit
  `sunshine-dnat.service` **desabilitada no boot**;
- instala o hook `/etc/libvirt/hooks/qemu` (Games + Sunshine): o hook liga o
  `sunshine-dnat.service` no evento `started` da `bazzite-kvm` e desliga/limpa
  as regras em `stopped/release`. Assim, com a VM desligada não há DNAT ativo
  e o Sunshine do próprio Kubuntu funciona sem parar serviço manualmente; ao
  iniciar a Bazzite o DNAT entra sozinho;
- regras nftables na tabela `ip sunshine_dnat` (hooks `prerouting` e `output`):
  DNAT dos TCP `47984,47989,47990,48010` e UDP `47998-48010` para
  `192.168.122.91`, apenas quando o destino é um IP local do host
  (`fib daddr type local`) e fora da própria rede `192.168.122.0/24`;
- chain `SUNSHINE_FORWARD` no topo do `FORWARD` do iptables (via
  `/usr/local/sbin/sunshine-dnat.sh`): libera as conexões novas para o
  Sunshine na VM e o retorno `ESTABLISHED,RELATED` da `virbr0` antes do
  `reject` das chains `LIBVIRT_FWI/FWO` do libvirt;
- reserva o DHCP do libvirt `mac 52:54:00:7c:7c:e2` →
  `192.168.122.91` para a Bazzite;
- variáveis em `roles/sunshine_dnat/defaults/main.yml`.

Teste: `https://192.168.1.3:47990` (Web UI), `https://100.123.8.18:47990`
(Tailscale) e `https://192.168.122.91:47990` devem responder igualmente.
`/etc/sunshine-dnat.nft`, `/usr/local/sbin/sunshine-dnat.sh` e
`/etc/systemd/system/sunshine-dnat.service` também entram no backup/restore.
Depois faça logout/login (para valer o grupo `libvirt`) e reinicie para testar
os dois entries do GRUB. As VMs (`qcow2`, NVRAM e definições) continuam sendo
restauradas/manuseadas à parte em `~/VMs/<nome-da-vm>/`.

## Backup/restore das VMs libvirt (KVM)

O backup (`./run.sh backup` / `backup.yml` / `backup.sh`) inclui, além da home:
- `~/VMs/` (qcow2, overlays, NVRAM, XMLs e READMEs das VMs; caminho real não oculto porque o AppArmor do libvirt bloqueia `@{HOME}/.*`; a pasta fica em caminho não oculto e os overlays qcow2 usam backing file relativo, deixando cada pasta de VM autocontida);
- `/etc/libvirt/` (XML canônico dos domínios e redes);
- `/var/lib/libvirt/` (metadados de snapshots, estado do vTPM/swtpm, dnsmasq);
- `/etc/vm-gpu-profile/`, `/usr/local/sbin/vm-gpu-profile.sh` e
  `vm-gpu-profile.service`.

As VMs libvirt em execução são **desligadas graciosamente** antes do restic e
religadas no fim (como os containers Docker). Voláteis de
`/var/lib/libvirt/qemu/{domain-*,ram,save,dump,checkpoint}` e
`dnsmasq/*.{status,leases}` são sempre excluídos.

No restore (`./run.sh` com `KUBUNTU_RESTORE=s`), o restic devolve home +
`/etc/libvirt` + `/var/lib/libvirt`. Depois a role `kvm_gpu_profile`:
1. corrige donos/permissões de `/var/lib/libvirt` (libvirt-qemu/kvm, swtpm,
   snapshot metadata);
2. aplica ACL `u:libvirt-qemu:x` no home e garante dono/permissão dos arquivos
   `*.qcow2`, `*.snapshot*` e `*_VARS.fd` em `~/VMs`;
3. faz `virsh define` das VMs restauradas que ainda não estejam definidas;
4. instala/reinicia o `vm-gpu-profile`, que ajusta os hostdev da GPU conforme o
   entry do GRUB (normal × VFIO) e recria rede/GRUB/initramfs VFIO.

Requisitos: backup com as VMs desligadas (o playbook já desliga/religa), mesmo
caminho de home (`/home/mths/VMs`) no restore e backup externo
criptografado (os qcow2 contêm contas/tokens/saves).
