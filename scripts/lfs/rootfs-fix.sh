#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
# 固化 systemd 启动所需的最小 rootfs 修复到 $LFS（幂等）。
#
# 配置目标根文件系统的 systemd 多用户串口登录、网络解析与基础运行环境，
# 现固化到脚本，供 chapter10-image 阶段及后续复测复用：
#   - systemd 运行账号/组（network/resolve/timesync/oom/journal-access）
#   - /etc/fstab、/etc/machine-id、/etc/hostname
#   - /sbin/init、/usr/sbin/init、/usr/sbin/agetty 符号链接
#   - serial-getty@ttyS0 login drop-in（agetty -> /bin/login；root/linx）
#   - /etc/shadow（root 密码）、/etc/securetty、/etc/nsswitch.conf、/etc/resolv.conf
#   - /etc/systemd/network/10-eth0.network（QEMU user-net 静态 IPv4）
#   - mask systemd-journal-flush.service（规避 varlink flush 挂起）
#   - 刷新 /etc/.updated、/usr/.updated（避免 Update is Completed 超时）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=./00-env.sh
source "$ROOT/scripts/lfs/00-env.sh"

TARGET="${1:-$LFS}"
require_dir "$TARGET"

write_if_missing() {
  local path="$1"
  if [[ ! -e "$path" ]]; then
    mkdir -p "$(dirname "$path")"
    cat >"$path"
    log "created $path"
  fi
}

append_missing_user() {
  local file="$1" name="$2" entry="$3"
  if ! grep -q "^${name}:" "$file"; then
    printf '%s\n' "$entry" >>"$file"
    log "appended user $name to $file"
  fi
}

append_missing_group() {
  local file="$1" name="$2" entry="$3"
  if ! grep -q "^${name}:" "$file"; then
    printf '%s\n' "$entry" >>"$file"
    log "appended group $name to $file"
  fi
}

# --- 1. systemd 账号与组 ---------------------------------------------------
write_if_missing "$TARGET/etc/passwd" <<'EOF'
root:x:0:0:root:/root:/bin/bash
EOF
write_if_missing "$TARGET/etc/group" <<'EOF'
root:x:0:
EOF

append_missing_user "$TARGET/etc/passwd" systemd-network \
  'systemd-network:x:192:192:systemd Network Management:/:/bin/false'
append_missing_user "$TARGET/etc/passwd" systemd-resolve \
  'systemd-resolve:x:193:193:systemd Resolver:/:/bin/false'
append_missing_user "$TARGET/etc/passwd" systemd-timesync \
  'systemd-timesync:x:194:194:systemd Time Synchronization:/:/bin/false'
append_missing_user "$TARGET/etc/passwd" systemd-oom \
  'systemd-oom:x:195:195:systemd Userspace OOM Killer:/:/bin/false'
append_missing_user "$TARGET/etc/passwd" systemd-journal-access \
  'systemd-journal-access:x:196:190:systemd Journal Access:/:/bin/false'

append_missing_group "$TARGET/etc/group" systemd-journal 'systemd-journal:x:190:'
append_missing_group "$TARGET/etc/group" systemd-network 'systemd-network:x:192:'
append_missing_group "$TARGET/etc/group" systemd-resolve 'systemd-resolve:x:193:'
append_missing_group "$TARGET/etc/group" systemd-timesync 'systemd-timesync:x:194:'
append_missing_group "$TARGET/etc/group" systemd-oom 'systemd-oom:x:195:'

# D-Bus system bus user (dbus-daemon --system and dbus.service run as messagebus).
append_missing_user "$TARGET/etc/passwd" messagebus \
  'messagebus:x:100:101:System Message Bus:/run/dbus:/bin/false'
append_missing_group "$TARGET/etc/group" messagebus 'messagebus:x:101:'

# --- 2. 基础 /etc 文件 -----------------------------------------------------
write_if_missing "$TARGET/etc/fstab" <<'EOF'
/dev/vda / ext4 defaults 0 0
proc /proc proc defaults 0 0
sysfs /sys sysfs defaults 0 0
devpts /dev/pts devpts gid=5,mode=620 0 0
tmpfs /tmp tmpfs defaults 0 0
tmpfs /run tmpfs mode=0755 0 0
EOF
# Existing LFS fstab may predate the root entry; systemd-remount-fs needs it
# to reach "running" instead of "degraded".
if ! awk '!/^[[:space:]]*#/ && $2 == "/" { f = 1 } END { exit !f }' \
    "$TARGET/etc/fstab"; then
  printf '/dev/vda / ext4 defaults 0 0\n' >> "$TARGET/etc/fstab"
fi
write_if_missing "$TARGET/etc/machine-id" <<'EOF'
0123456789abcdef0123456789abcdef
EOF
HOSTNAME_SHORT="${TARGET_OS_ID%-lfs}"
HOSTNAME_SHORT="${HOSTNAME_SHORT//_/-}"
write_if_missing "$TARGET/etc/hostname" <<EOF
$HOSTNAME_SHORT
EOF
write_if_missing "$TARGET/etc/hosts" <<EOF
127.0.0.1 localhost $HOSTNAME_SHORT
::1       localhost
EOF
# Normalize legacy hostnames containing '_' (invalid for systemd hostnamed /
# resolved myhostname) from earlier stages.
if grep -q '_' "$TARGET/etc/hostname" 2>/dev/null; then
  printf '%s\n' "$HOSTNAME_SHORT" > "$TARGET/etc/hostname"
fi
if ! grep -q "^127\.0\.0\.1 localhost $HOSTNAME_SHORT\$" "$TARGET/etc/hosts" 2>/dev/null; then
  awk -v h="$HOSTNAME_SHORT" '
    /^127\.0\.0\.1[[:space:]]+localhost/ { print "127.0.0.1 localhost " h; next }
    { print }
  ' "$TARGET/etc/hosts" > "$TARGET/etc/hosts.tmp" &&
    mv "$TARGET/etc/hosts.tmp" "$TARGET/etc/hosts"
fi

# --- 3. 启动/登录符号链接 --------------------------------------------------
mkdir -p "$TARGET/sbin" "$TARGET/usr/sbin"
ln -sfn ../usr/lib/systemd/systemd "$TARGET/sbin/init"
ln -sfn ../lib/systemd/systemd "$TARGET/usr/sbin/init"
ln -sfn ../../sbin/agetty "$TARGET/usr/sbin/agetty"
# 开发环境：make 等构建系统默认调用 cc，提供标准 cc -> gcc 符号链接。
if [[ -e "$TARGET/usr/bin/gcc" ]]; then
  ln -sfn gcc "$TARGET/usr/bin/cc"
fi
# vim 安装默认提供 vim/vimdiff；补齐 LFS 标准 vi 符号链接。
if [[ -e "$TARGET/usr/bin/vim" ]]; then
  ln -sfn vim "$TARGET/usr/bin/vi"
fi

# 早期启动库与部分包会安装到 /lib、/usr/lib（或 loongarch 的 /usr/lib64）。
# 非 linx 架构的动态加载器只搜索 /lib64 + /usr/lib（x86/aarch64/riscv）
# 或 /lib64 + /usr/lib64（loongarch）；在 TARGET_LIBDIR 建立相对符号链接
# 保证 systemd 运行时 dlopen(libmount.so.1) 及各库依赖可解析。
if [[ "${TARGET_HAS_LINX_OVERLAY:-0}" != 1 ]]; then
  search_lib="$TARGET$TARGET_LIBDIR"
  mkdir -p "$search_lib"
  for srcdir in "$TARGET/lib" "$TARGET/usr/lib" "$TARGET/usr/lib64"; do
    [[ -d "$srcdir" ]] || continue
    [[ "$srcdir" == "$search_lib" ]] && continue
    for solib in "$srcdir"/*.so*; do
      [[ -e "$solib" || -L "$solib" ]] || continue
      base="$(basename "$solib")"
      [[ -e "$search_lib/$base" || -L "$search_lib/$base" ]] && continue
      rel="$(realpath --relative-to="$search_lib" "$srcdir" 2>/dev/null || true)"
      [[ -n "$rel" ]] || continue
      ln -sfn "$rel/$base" "$search_lib/$base"
    done
  done
fi

# ncurses' pkg-config generator copies LDFLAGS (-pie) into Libs;
# strip it so target builds using ncursesw.pc do not pass -pie to -shared.
for pc_dir in "$TARGET/usr/lib/pkgconfig" "$TARGET/usr/lib64/pkgconfig"; do
  [[ -d "$pc_dir" ]] || continue
  for pc in "$pc_dir"/*.pc; do
    [[ -e "$pc" ]] || continue
    sed -i 's/ -pie//g' "$pc"
  done
done

# --- 3.1 D-Bus 系统总线运行目录/机器 ID -----------------------------------
mkdir -p "$TARGET/run/dbus" "$TARGET/var/lib/dbus"
chmod 0755 "$TARGET/run/dbus" "$TARGET/var/lib/dbus"
ln -sfn /etc/machine-id "$TARGET/var/lib/dbus/machine-id"

# --- 4. 串口登录 drop-in（agetty -> /bin/login，root/linx）----------------
# root 口令为测试口令 "linx"（sha512-crypt，libxcrypt 验证通过）。
for tty in ttyS0 ttyAMA0; do
  dropin_dir="$TARGET/etc/systemd/system/serial-getty@$tty.service.d"
  mkdir -p "$dropin_dir"
  rm -f "$dropin_dir/autologin.conf"
  cat >"$dropin_dir/login.conf" <<'EOF'
[Service]
ExecStart=
ExecStart=-/usr/sbin/agetty --noreset --noclear --keep-baud 115200,57600,38400,9600 - ${TERM}
EOF
done

# --- 4.1 登录账号与认证文件 ------------------------------------------------
if [[ ! -e "$TARGET/etc/shadow" ]] || ! grep -q '^root:' "$TARGET/etc/shadow"; then
  mkdir -p "$TARGET/etc"
  printf '%s\n' 'root:$6$linxsalt$ETOlDIoDjWO95OMNiq.CCefQuOO3Z64yk4miILdYZpLEfTZ9KI6XohJ3DiYPdqgaekkTypHhNFm6hecK9owzl0:20809:0:99999:7:::' >"$TARGET/etc/shadow"
  chmod 0640 "$TARGET/etc/shadow"
  log "created $TARGET/etc/shadow (root password: linx)"
fi
write_if_missing "$TARGET/etc/securetty" <<'EOF'
console
tty0
ttyS0
ttyAMA0
EOF
# Ensure serial consoles commonly used by QEMU virt are permitted for root.
if [[ -f "$TARGET/etc/securetty" ]]; then
  for tty in ttyS0 ttyAMA0; do
    grep -qx "$tty" "$TARGET/etc/securetty" || printf '%s\n' "$tty" >>"$TARGET/etc/securetty"
  done
fi
write_if_missing "$TARGET/etc/nsswitch.conf" <<'EOF'
passwd: files
group: files
shadow: files
hosts: files dns
networks: files
protocols: files
services: files
ethers: files
rpc: files
EOF
# systemd-resolved owns DNS resolution; /etc/resolv.conf points at the stub
# resolver file it writes at runtime (127.0.0.53).  The file is created by
# systemd-resolved.service before sysinit.target completes.
mkdir -p "$TARGET/etc"
ln -sfn ../run/systemd/resolve/stub-resolv.conf "$TARGET/etc/resolv.conf"
# /etc/protocols 与 /etc/services：ping/ss 等依赖协议号解析（缺 /etc/protocols
# 时 ping 报 unknown protocol icmp）；LFS 精简镜像未带这两个文件，这里补齐。
write_if_missing "$TARGET/etc/protocols" <<'EOF'
ip	0	IP		# internet protocol
icmp	1	ICMP		# internet control message protocol
igmp	2	IGMP		# internet group management protocol
tcp	6	TCP		# transmission control protocol
udp	17	UDP		# user datagram protocol
ipv6	41	IPv6		# IPv6
ipv6-icmp 58	IPv6-ICMP	# ICMP for IPv6
EOF
write_if_missing "$TARGET/etc/services" <<'EOF'
echo		7/tcp
echo		7/udp
ssh		22/tcp
ssh		22/udp
telnet		23/tcp
telnet		23/udp
domain		53/tcp		nameserver dns
domain		53/udp		nameserver dns
bootps		67/udp
bootpc		68/udp
http		80/tcp		www		# WorldWideWeb HTTP
http		80/udp		www
https		443/tcp
https		443/udp
EOF

# --- 4.2 网络配置（QEMU user net：guest 10.0.2.15/24，gw 10.0.2.2，DNS 10.0.2.3）
mkdir -p "$TARGET/etc/systemd/network"
cat >"$TARGET/etc/systemd/network/10-eth0.network" <<'EOF'
[Match]
Type=ether

[Network]
Address=10.0.2.15/24
Gateway=10.0.2.2
DNS=10.0.2.3
EOF
# systemd-resolved 的 stub 监听 127.0.0.53:53，需由 networkd 拉起 lo。
cat >"$TARGET/etc/systemd/network/10-lo.network" <<'EOF'
[Match]
Name=lo

[Network]
Address=127.0.0.1/8
EOF
# 静态 DNS 兜底：networkd 在 D-Bus 就绪前配置链路时可能未能把链路 DNS
# 推送给 resolved；在 resolved.conf.d 里显式配置全局 DNS，保证离线/早启动
# 阶段 stub 解析也能转发到 QEMU user-net DNS。
mkdir -p "$TARGET/etc/systemd/resolved.conf.d"
cat >"$TARGET/etc/systemd/resolved.conf.d/linx.conf" <<'EOF'
[Resolve]
DNS=10.0.2.3
DNSSEC=no
EOF

# --- 4.3 启用 systemd-networkd 与 systemd-resolved -------------------------
# 离线建立与 `systemctl enable ...` 等价的 want/alias 符号链接。
# 说明：systemd-resolved 261.2 编译时带 DNS-over-TLS 支持，运行时 dlopen
# libcrypto.so.4/libssl.so.4；若 OpenSSL 仅构建静态库会导致
# dnstls_manager_init() 返回 -EOPNOTSUPP，resolved 以退出码 1 反复重启，
# systemd 显示 "A start job is running for Network Name Resolution"。
# chapter08-system.sh 现在同时安装 OpenSSL 共享库，resolved 可正常启动，
# 由它提供 127.0.0.53 stub 解析器，DNS 配置来自 networkd（10-eth0.network）。
if [[ -f "$TARGET/usr/lib/systemd/system/systemd-networkd.service" ]]; then
  mkdir -p "$TARGET/etc/systemd/system/multi-user.target.wants" \
           "$TARGET/etc/systemd/system/sockets.target.wants" \
           "$TARGET/etc/systemd/system/sysinit.target.wants"
  ln -sfn /usr/lib/systemd/system/systemd-networkd.service \
    "$TARGET/etc/systemd/system/multi-user.target.wants/systemd-networkd.service"
  for sock in systemd-networkd.socket systemd-networkd-varlink.socket \
              systemd-networkd-varlink-metrics.socket; do
    if [[ -f "$TARGET/usr/lib/systemd/system/$sock" ]]; then
      ln -sfn "/usr/lib/systemd/system/$sock" \
        "$TARGET/etc/systemd/system/sockets.target.wants/$sock"
    fi
  done
  if [[ -f "$TARGET/usr/lib/systemd/system/systemd-network-generator.service" ]]; then
    ln -sfn /usr/lib/systemd/system/systemd-network-generator.service \
      "$TARGET/etc/systemd/system/sysinit.target.wants/systemd-network-generator.service"
  fi
fi
if [[ -f "$TARGET/usr/lib/systemd/system/systemd-resolved.service" ]]; then
  mkdir -p "$TARGET/etc/systemd/system/sysinit.target.wants" \
           "$TARGET/etc/systemd/system/sockets.target.wants"
  ln -sfn /usr/lib/systemd/system/systemd-resolved.service \
    "$TARGET/etc/systemd/system/sysinit.target.wants/systemd-resolved.service"
  ln -sfn /usr/lib/systemd/system/systemd-resolved.service \
    "$TARGET/etc/systemd/system/dbus-org.freedesktop.resolve1.service"
  for sock in systemd-resolved-varlink.socket systemd-resolved-monitor.socket; do
    if [[ -f "$TARGET/usr/lib/systemd/system/$sock" ]]; then
      ln -sfn "/usr/lib/systemd/system/$sock" \
        "$TARGET/etc/systemd/system/sockets.target.wants/$sock"
    fi
  done
fi

# --- 4.4 LFS/GNU ecosystem metadata and shell defaults ---------------------
# Standard LFS/GNU files expected by tools and users; managed files are
# rewritten so phase updates are deterministic.
LOCAL_PREFIX="/usr/local"
mkdir -p "$TARGET/etc" "$TARGET/etc/ld.so.conf.d" "$TARGET/etc/profile.d"
cat >"$TARGET/etc/lfs-release" <<'EOF'
13.1-systemd
EOF
cat >"$TARGET/etc/issue" <<EOF
MultiISA LFS 13.1-systemd ($TARGET_NAME) \\n \\l
EOF
cat >"$TARGET/etc/shells" <<'EOF'
/bin/sh
/bin/bash
EOF
cat >"$TARGET/etc/ld.so.conf" <<EOF
$LOCAL_PREFIX/lib
$TARGET_LIBDIR
$TARGET_SLIBDIR
EOF
cat >"$TARGET/etc/inputrc" <<'EOF'
set bell-style none
set completion-ignore-case on
"\e[A": history-search-backward
"\e[B": history-search-forward
EOF
cat >"$TARGET/etc/profile" <<EOF
# /etc/profile for MultiISA LFS ($TARGET_NAME)
export PATH=$LOCAL_PREFIX/sbin:$LOCAL_PREFIX/bin:/usr/sbin:/usr/bin
EOF
if [[ -f "$TARGET/etc/os-release" && ! -e "$TARGET/usr/lib/os-release" ]]; then
  mkdir -p "$TARGET/usr/lib"
  install -m 0644 "$TARGET/etc/os-release" "$TARGET/usr/lib/os-release"
fi
if [[ -f "$TARGET/usr/share/zoneinfo/UTC" && ! -e "$TARGET/etc/localtime" ]]; then
  ln -sfn /usr/share/zoneinfo/UTC "$TARGET/etc/localtime"
fi

# --- 5. mask systemd-journal-flush（varlink flush 挂起）--------------------
mkdir -p "$TARGET/etc/systemd/system"
ln -sfn /dev/null "$TARGET/etc/systemd/system/systemd-journal-flush.service"
# systemd-remount-fs crashes with SIGILL on the rebuilt Linx image; the root
# filesystem is already mounted rw from the kernel command line, so mask it
# to keep the boot state "running" instead of "degraded".
ln -sfn /dev/null "$TARGET/etc/systemd/system/systemd-remount-fs.service"

# --- 6. 刷新 .updated 时间戳（避免 systemd Update is Completed 等待）-------
touch -d '2030-01-01 00:00:00 UTC' "$TARGET/etc/.updated" "$TARGET/usr/.updated"

log "rootfs fixes applied to $TARGET"
