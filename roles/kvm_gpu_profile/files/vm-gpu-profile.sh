#!/bin/bash
# Ajusta os XMLs das VMs conforme o modo de boot:
#   - boot normal (NVIDIA no host): remove hostdev PCI passado
#   - boot VFIO (vfio-pci.ids=... no cmdline): adiciona hostdev GPU+audio (managed=no)
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

LOG_TAG=vm-gpu-profile
VMS=(win11-secure-kvm win11-insecure-kvm bazzite-kvm)
GPU_DIR=/etc/vm-gpu-profile

MODE=host
if tr '\0' ' ' </proc/cmdline | grep -q 'vfio-pci.ids=10de:28a1,10de:22be'; then
    MODE=vfio
fi
logger -t "$LOG_TAG" "modo de boot detectado: $MODE"

for vm in "${VMS[@]}"; do
    if ! virsh -c qemu:///system dominfo "$vm" >/dev/null 2>&1; then
        logger -t "$LOG_TAG" "$vm: domínio não existe; ignorando"
        continue
    fi
    state=$(virsh -c qemu:///system domstate "$vm" 2>/dev/null | tr -d '\r' || true)
    if [ "$state" = "executando" ] || [ "$state" = "running" ]; then
        logger -t "$LOG_TAG" "$vm: está rodando; não alterando definição"
        continue
    fi

    tmp=$(mktemp /tmp/vm-gpu-profile.XXXXXX.xml)
    clean="${tmp}.clean"
    virsh -c qemu:///system dumpxml "$vm" > "$tmp"

    python3 - "$tmp" "$clean" <<'PY'
import sys
import xml.etree.ElementTree as ET

ET.register_namespace('qemu', 'http://libvirt.org/schemas/domain/qemu/1.0')
tree = ET.parse(sys.argv[1])
root = tree.getroot()
devices = root.find('devices')
if devices is not None:
    for h in list(devices.findall('hostdev')):
        devices.remove(h)
tree.write(sys.argv[2], encoding='utf-8', xml_declaration=True)
PY

    virsh -c qemu:///system define "$clean" >/dev/null

    if [ "$MODE" = "vfio" ]; then
        virsh -c qemu:///system attach-device "$vm" "$GPU_DIR/gpu-01:00.0.xml" --config >/dev/null
        virsh -c qemu:///system attach-device "$vm" "$GPU_DIR/gpu-01:00.1.xml" --config >/dev/null
        logger -t "$LOG_TAG" "$vm: hostdev GPU+audio adicionados (VFIO)"
    else
        logger -t "$LOG_TAG" "$vm: hostdev removidos (host GPU)"
    fi
    rm -f "$tmp" "$clean"
done
