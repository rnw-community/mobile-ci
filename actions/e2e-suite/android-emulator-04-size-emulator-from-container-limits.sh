#!/usr/bin/env bash
set -euo pipefail
cgroup_root="${CGROUP_ROOT:-/sys/fs/cgroup}"
v1_unbounded_bytes=1125899906842624
limit_source='no cgroup limits found'
memory_bytes=''
cpu_millis=''

fail() {
  echo "::error::$1"
  exit 1
}

is_uint() {
  case "$1" in
    '' | *[!0-9]*) return 1 ;;
  esac
  return 0
}

if [ -f "$cgroup_root/cgroup.controllers" ]; then
  limit_source='cgroup v2'
  if [ -f "$cgroup_root/memory.max" ]; then
    value="$(cat "$cgroup_root/memory.max")"
    if [ "$value" != max ]; then
      is_uint "$value" || fail "Unparseable $cgroup_root/memory.max '$value'; expected a byte count or 'max'. Refusing to size the emulator from a limit this step cannot read."
      memory_bytes="$value"
    fi
  fi
  if [ -f "$cgroup_root/cpu.max" ]; then
    quota=''
    period=''
    read -r quota period < "$cgroup_root/cpu.max" || true
    if [ "$quota" != max ]; then
      if ! is_uint "$quota" || ! is_uint "$period" || [ "$period" -eq 0 ]; then
        fail "Unparseable $cgroup_root/cpu.max '$quota $period'; expected '<quota> <period>' or 'max <period>'. Refusing to size the emulator from a quota this step cannot read."
      fi
      cpu_millis=$((quota * 1000 / period))
    fi
  fi
elif [ -f "$cgroup_root/memory/memory.limit_in_bytes" ] || [ -f "$cgroup_root/cpu/cpu.cfs_quota_us" ]; then
  limit_source='cgroup v1'
  if [ -f "$cgroup_root/memory/memory.limit_in_bytes" ]; then
    value="$(cat "$cgroup_root/memory/memory.limit_in_bytes")"
    is_uint "$value" || fail "Unparseable $cgroup_root/memory/memory.limit_in_bytes '$value'; expected a byte count."
    if [ "$value" -lt "$v1_unbounded_bytes" ]; then
      memory_bytes="$value"
    fi
  fi
  if [ -f "$cgroup_root/cpu/cpu.cfs_quota_us" ]; then
    quota="$(cat "$cgroup_root/cpu/cpu.cfs_quota_us")"
    if [ "$quota" != -1 ]; then
      period="$(cat "$cgroup_root/cpu/cpu.cfs_period_us" 2>/dev/null || true)"
      if ! is_uint "$quota" || ! is_uint "$period" || [ "$period" -eq 0 ]; then
        fail "Unparseable cgroup v1 CPU quota '$quota' / period '$period' under $cgroup_root/cpu; expected non-negative integers or a quota of -1."
      fi
      cpu_millis=$((quota * 1000 / period))
    fi
  fi
fi

memory_detected='unbounded'
ram_size="$RAM_SIZE"
ram_basis='ram-size input'
if [ -n "$memory_bytes" ]; then
  memory_mib=$((memory_bytes / 1048576))
  memory_detected="$memory_mib MiB"
fi
if [ -z "$ram_size" ]; then
  if [ -n "$memory_bytes" ]; then
    ram_size=$((memory_mib / 1024 * 256))
    [ "$ram_size" -lt 1536 ] && ram_size=1536
    [ "$ram_size" -gt 4096 ] && ram_size=4096
    ram_basis='derived: 256 MB per GiB of limit, clamped to 1536-4096'
    if [ "$memory_mib" -lt 6144 ]; then
      echo "::warning::This runner's memory limit is $memory_mib MiB; below 6 GiB even the 1536 MB emulator floor leaves little room for the test driver's JVM and the runner, and the kernel will kill qemu rather than report it. Move this Android job to a larger pool."
    fi
  else
    ram_basis='hardware profile default (no memory limit detected)'
  fi
fi

cpu_detected='unbounded'
cores="$CORES"
cores_basis='cores input'
if [ -n "$cpu_millis" ]; then
  cpu_detected="$(printf '%d.%02d CPUs' $((cpu_millis / 1000)) $((cpu_millis % 1000 / 10)))"
fi
if [ -z "$cores" ]; then
  if [ -n "$cpu_millis" ]; then
    cores=$((cpu_millis / 2000))
    [ "$cores" -lt 2 ] && cores=2
    [ "$cores" -gt 4 ] && cores=4
    cores_basis='derived: half the CPU quota, clamped to 2-4'
  else
    cores_basis='profile default (no CPU quota detected)'
  fi
fi

echo "Emulator budget ($limit_source): memory $memory_detected -> ram-size '${ram_size}' ($ram_basis); CPU $cpu_detected -> cores '${cores}' ($cores_basis)."
{
  echo "ram-size=$ram_size"
  echo "cores=$cores"
} >> "$GITHUB_OUTPUT"
{
  echo '### Emulator budget'
  echo
  echo "Limits read from: $limit_source"
  echo
  echo '| Resource | Detected limit | Emulator | Basis |'
  echo '| --- | --- | --- | --- |'
  echo "| Memory | $memory_detected | ${ram_size:-profile default} MB | $ram_basis |"
  echo "| CPU | $cpu_detected | ${cores:-profile default} cores | $cores_basis |"
} >> "$GITHUB_STEP_SUMMARY"
