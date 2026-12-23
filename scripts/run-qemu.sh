#!/usr/bin/env bash
set -euo pipefail

ARCH="x64"
ISO=""
DISK=""
SIZE="8G"
RAM="1G"
CPUS="4"
HEADLESS=0
LIVE_ONLY=0
FIRMWARE=""

while [ $# -gt 0 ]; do
  case "$1" in
    --arch)
      ARCH="${2:?missing value for --arch}"
      shift 2
      ;;
    --iso)
      ISO="${2:?missing value for --iso}"
      shift 2
      ;;
    --disk)
      DISK="${2:?missing value for --disk}"
      shift 2
      ;;
    --size)
      SIZE="${2:?missing value for --size}"
      shift 2
      ;;
    --ram)
      RAM="${2:?missing value for --ram}"
      shift 2
      ;;
    --cpus)
      CPUS="${2:?missing value for --cpus}"
      shift 2
      ;;
    --firmware)
      FIRMWARE="${2:?missing value for --firmware}"
      shift 2
      ;;
    --headless)
      HEADLESS=1
      shift
      ;;
    --live-only)
      LIVE_ONLY=1
      shift
      ;;
    -h|--help)
      echo "Usage: $0 [--arch x64|arm64] [--iso PATH] [--disk PATH] [--size 8G] [--ram 1G] [--cpus 4] [--firmware PATH] [--headless] [--live-only]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

case "$ARCH" in
  x64)
    QEMU_BIN="qemu-system-x86_64"
    [ -n "$ISO" ] || ISO="artifacts/basalt-base-x64.iso"
    [ -n "$DISK" ] || DISK="artifacts/basalt-x64-disk.qcow2"
    FW_CANDIDATES=(
      "/usr/share/edk2/x64/OVMF_CODE.4m.fd"
      "/usr/share/edk2/ovmf/OVMF_CODE.fd"
      "/usr/share/OVMF/OVMF_CODE_4M.fd"
      "/usr/share/OVMF/OVMF_CODE.fd"
      "/usr/share/qemu/edk2-x86_64-code.fd"
      "/opt/homebrew/share/qemu/edk2-x86_64-code.fd"
      "/usr/local/share/qemu/edk2-x86_64-code.fd"
    )
    ;;
  arm64)
    QEMU_BIN="qemu-system-aarch64"
    [ -n "$ISO" ] || ISO="artifacts/basalt-arm64-base.iso"
    [ -n "$DISK" ] || DISK="artifacts/basalt-arm64-disk.qcow2"
    FW_CANDIDATES=(
      "/usr/share/edk2/aarch64/QEMU_EFI.fd"
      "/usr/share/AAVMF/AAVMF_CODE.fd"
      "/usr/share/qemu-efi-aarch64/QEMU_EFI.fd"
      "/usr/share/qemu/edk2-aarch64-code.fd"
      "/opt/homebrew/share/qemu/edk2-aarch64-code.fd"
      "/usr/local/share/qemu/edk2-aarch64-code.fd"
    )
    ;;
  *)
    echo "Unsupported --arch: $ARCH (expected x64 or arm64)" >&2
    exit 1
    ;;
esac

if [ ! -f "$ISO" ]; then
  echo "ISO not found: $ISO" >&2
  exit 1
fi

if [ -z "$FIRMWARE" ]; then
  for cand in "${FW_CANDIDATES[@]}"; do
    if [ -f "$cand" ]; then
      FIRMWARE="$cand"
      break
    fi
  done
fi
if [ -z "$FIRMWARE" ] || [ ! -f "$FIRMWARE" ]; then
  echo "UEFI firmware not found for $ARCH. Pass --firmware PATH." >&2
  exit 1
fi

ACCEL="tcg"
if [ "$(uname -s)" = "Linux" ] && [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
  if { [ "$ARCH" = "x64" ] && [ "$(uname -m)" = "x86_64" ]; } || \
     { [ "$ARCH" = "arm64" ] && [ "$(uname -m)" = "aarch64" ]; }; then
    ACCEL="kvm"
  fi
elif [ "$(uname -s)" = "Darwin" ]; then
  if { [ "$ARCH" = "x64" ] && [ "$(uname -m)" = "x86_64" ]; } || \
     { [ "$ARCH" = "arm64" ] && [ "$(uname -m)" = "arm64" ]; }; then
    ACCEL="hvf"
  fi
fi

ARGS=(
  -nodefaults
  -no-reboot
  -smp "$CPUS"
  -m "$RAM"
  -accel "$ACCEL"
  -netdev user,id=net0
  -device e1000e,netdev=net0,rombar=0
  -device qemu-xhci,id=xhci,msix=on
  -device usb-kbd,bus=xhci.0
  -device virtio-rng-pci
)

if [ "$HEADLESS" -eq 1 ]; then
  ARGS+=(-display none -vga none -serial stdio)
else
  if [ "$ARCH" = "x64" ]; then
    ARGS+=(-vga std -serial stdio)
  else
    ARGS+=(-device ramfb -serial stdio)
  fi
fi

if [ "$ARCH" = "x64" ]; then
  ARGS+=(-machine q35,kernel-irqchip=split,i8042=off -device intel-iommu,intremap=on,caching-mode=on,eim=on)
  if [ "$ACCEL" = "kvm" ]; then
    ARGS+=(-cpu host,+x2apic,+tsc-deadline)
  else
    ARGS+=(-cpu max)
  fi
  ARGS+=(-drive "if=pflash,format=raw,readonly=on,file=$FIRMWARE")
  VARS_FILE="${DISK}.vars.fd"
  if [ "$LIVE_ONLY" -eq 1 ]; then
    VARS_FILE="$(mktemp "${TMPDIR:-/tmp}/basalt-ovmf-vars.XXXXXX")"
    trap 'rm -f "$VARS_FILE"' EXIT
  fi
  if [ ! -f "$VARS_FILE" ] || [ "$LIVE_ONLY" -eq 1 ]; then
    for vcand in "${FIRMWARE/CODE/VARS}" "/usr/share/edk2/x64/OVMF_VARS.4m.fd" "/usr/share/OVMF/OVMF_VARS_4M.fd" "/usr/share/OVMF/OVMF_VARS.fd"; do
      if [ -f "$vcand" ]; then
        cp "$vcand" "$VARS_FILE"
        break
      fi
    done
  fi
  if [ -f "$VARS_FILE" ]; then
    ARGS+=(-drive "if=pflash,format=raw,file=$VARS_FILE")
  fi
  ARGS+=(-drive "if=none,id=cd0,media=cdrom,readonly=on,file=$ISO" -device ide-cd,drive=cd0,bootindex=2)
else
  ARGS+=(-machine virt,gic-version=3,its=on,iommu=smmuv3 -bios "$FIRMWARE")
  if [ "$ACCEL" = "kvm" ] || [ "$ACCEL" = "hvf" ]; then
    ARGS+=(-cpu host)
  else
    ARGS+=(-cpu cortex-a57)
  fi
  ARGS+=(-drive "if=none,id=cd0,media=cdrom,readonly=on,file=$ISO" -device usb-storage,drive=cd0,bus=xhci.0,bootindex=2)
fi

if [ "$LIVE_ONLY" -eq 0 ]; then
  mkdir -p "$(dirname "$DISK")"
  if [ ! -f "$DISK" ]; then
    qemu-img create -f qcow2 "$DISK" "$SIZE"
  fi
  ARGS+=(-drive "if=none,id=nvme0,format=qcow2,file=$DISK" -device nvme,drive=nvme0,serial=BASALT01,bootindex=1)
fi

exec "$QEMU_BIN" "${ARGS[@]}"
