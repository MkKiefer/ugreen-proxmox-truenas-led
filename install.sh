#!/usr/bin/env bash
# =============================================================================
#  UGREEN NAS disk LEDs for Proxmox + TrueNAS (SATA controller passthrough)
#  https://github.com/MkKiefer/ugreen-proxmox-truenas-led
#
#  Run on the Proxmox host as root:
#    bash -c "$(curl -fsSL https://raw.githubusercontent.com/MkKiefer/ugreen-proxmox-truenas-led/main/install.sh)"
# =============================================================================
set -o pipefail
: >"/tmp/ugreen-led-install.log" 2>/dev/null

REPO="MkKiefer/ugreen-proxmox-truenas-led"
REF="${UGREEN_LED_REF:-main}"
RAW="https://raw.githubusercontent.com/${REPO}/${REF}"
LEDS_REPO="https://github.com/miskcoo/ugreen_leds_controller.git"
LEDS_REF="v0.4-beta"                       # first release with DXP4800 GT support

R="${UGREEN_LED_TEST_ROOT:-}"              # only used by the test suite
LEDS_DIR="$R/opt/ugreen_leds_controller"
CLI="$R/usr/local/bin/ugreen_leds_cli"
BIN="$R/usr/local/sbin/ugreen-disk-health"
CONF="$R/etc/ugreen-disk-health.conf"
UNIT="$R/etc/systemd/system/ugreen-disk-health.service"
MODLOAD="$R/etc/modules-load.d/ugreen-leds.conf"
BLACKLIST="$R/etc/modprobe.d/ugreen-led-blacklist.conf"
STATE_DIR="$R/var/lib/ugreen-disk-health"
SERVICE="ugreen-disk-health"
LOG="/tmp/ugreen-led-install.log"
DISKS=(disk1 disk2 disk3 disk4)

export UGREEN_LEDS_WRITE_PROTOCOL=smbus-block
BACKTITLE="UGREEN NAS LEDs for Proxmox + TrueNAS"

# ----------------------------------------------------------------------------- output
YW=$'\033[33m'; GN=$'\033[1;92m'; RD=$'\033[01;31m'; BL=$'\033[36m'; CL=$'\033[m'
msg_info() { printf " %s…%s %s\n" "$YW" "$CL" "$1"; }
msg_ok()   { printf " %s✓%s %s\n" "$GN" "$CL" "$1"; }
msg_err()  { printf " %s✗%s %s\n" "$RD" "$CL" "$1"; }
die()      { msg_err "$1"; [[ -s $LOG ]] && echo "   details: $LOG"; exit 1; }

header() {
  clear 2>/dev/null
  cat <<EOF
${BL}
   _   _  ___ ___ ___ ___ _  _   _    ___ ___
  | | | |/ __| _ \\ __| __| \\| | | |  | __|   \\  ___
  | |_| | (_ |   / _|| _|| .\` | | |__| _|| |) |(_-<
   \\___/ \\___|_|_\\___|___|_|\\_| |____|___|___/ /__/
${CL}
   Disk health on the NAS bay LEDs - Proxmox + TrueNAS (controller passthrough)

EOF
}

# ----------------------------------------------------------------------------- dialogs
wt()      { whiptail --backtitle "$BACKTITLE" --title "${TITLE:-UGREEN LEDs}" "$@" 3>&1 1>&2 2>&3; }
ask()     { wt --yesno "$1" "${2:-14}" 74; }                 # default: Yes
ask_no()  { wt --defaultno --yesno "$1" "${2:-14}" 74; }     # default: No
msgbox()  { wt --msgbox "$1" "${2:-14}" 74; }
textbox() { wt --scrolltext --msgbox "$1" "${2:-22}" 90; }

# ----------------------------------------------------------------------------- helpers
leds()          { "$CLI" "$@" >>"$LOG" 2>&1; }
vm_name()       { qm config "$1" 2>/dev/null | sed -n 's/^name: //p'; }
vm_running()    { qm status "$1" 2>/dev/null | grep -q running; }
agent_enabled() { qm config "$1" 2>/dev/null | grep -qE '^agent:[[:space:]]*(1|enabled=1)(,|$)'; }
agent_ok()      { qm agent "$1" ping >/dev/null 2>&1; }
svc_active()    { systemctl is-active --quiet "$SERVICE" 2>/dev/null; }

set_conf() {     # set_conf KEY VALUE  - replace value (may be empty), keep trailing comment
  sed -i -E -e "s|^(${1}[[:space:]]*=)[[:space:]]*[^;#[:space:]]*|\1 ${2}|" \
            -e "s|^(${1}[[:space:]]*=.*[^[:space:]])([;#])|\1 \2|" "$CONF"
}

fetch_file() {   # fetch_file NAME DEST - local copy next to this script, else GitHub
  if [[ -n $SRC_DIR && -f $SRC_DIR/$1 ]]; then
    cp "$SRC_DIR/$1" "$2"
  else
    curl -fsSL "$RAW/$1" -o "$2"
  fi
}

SRC_DIR=""
if [[ -n ${BASH_SOURCE[0]:-} && -f ${BASH_SOURCE[0]} ]]; then
  SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

# ============================================================================= checks
preflight() {
  [[ $EUID -eq 0 ]] || die "Please run as root."
  [[ -t 0 || -n $R ]] || die "Please run interactively (bash -c \"\$(curl ...)\")."
  command -v qm >/dev/null && command -v pveversion >/dev/null \
    || die "This must run on a Proxmox VE host."
  if ! command -v whiptail >/dev/null; then
    apt-get install -y whiptail >>"$LOG" 2>&1 || die "Could not install whiptail."
  fi


  local vendor model
  vendor=$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null)
  model=$(cat /sys/class/dmi/id/product_name 2>/dev/null)
  if [[ $model != "DXP4800 GT" ]]; then
    TITLE="Untested hardware" ask_no \
"This system reports:  ${vendor:-?} ${model:-?}

This installer was made and tested for the UGREEN DXP4800 GT only.
Other models use other LED chips, bay counts and SATA controllers, so it
may not work or may light the wrong bays.

Continue anyway?" 15 || exit 0
  else
    msg_ok "Detected UGREEN DXP4800 GT"
  fi

  ASM_ADDR=$(lspci -D -d 1b21:1164 2>/dev/null | awk 'NR==1{print $1}')
  [[ -n $ASM_ADDR ]] || die "No ASMedia ASM1164 SATA controller found on this host."
  ASM_BUS=${ASM_ADDR#0000:}; ASM_BUS=${ASM_BUS%.*}          # e.g. 01:00
  msg_ok "SATA controller ASM1164 at $ASM_ADDR"
}

# ============================================================================= menu
main_menu() {
  [[ -e $BIN ]] || return 0
  local c
  c=$(TITLE="Already installed" wt --menu \
"The LED service is already installed. What do you want to do?" 15 74 4 \
      "1" "Reconfigure / update to the latest version" \
      "2" "Switch all LEDs off (stops the service)" \
      "3" "Uninstall" \
      "4" "Exit") || exit 0
  case $c in
    1) return 0 ;;
    2) systemctl stop "$SERVICE" 2>/dev/null; leds all -off
       msg_ok "All LEDs off. Turn them back on with: systemctl start $SERVICE"; exit 0 ;;
    3) uninstall; exit 0 ;;
    *) exit 0 ;;
  esac
}

uninstall() {
  TITLE="Uninstall" ask_no "Remove the LED service and its files from this host?" 8 || exit 0
  systemctl disable --now "$SERVICE" >>"$LOG" 2>&1
  [[ -x $CLI ]] && leds all -off
  rm -f "$BIN" "$UNIT"; rm -rf "$STATE_DIR"
  systemctl daemon-reload
  msg_ok "Service removed"
  if TITLE="Uninstall" ask "Also delete the config file $CONF?" 8; then
    rm -f "$CONF" "$CONF.bak"; msg_ok "Config removed"
  fi
  if TITLE="Uninstall" ask "Also remove the LED tool (ugreen_leds_cli, $LEDS_DIR) and the I2C autoload file?" 9; then
    rm -rf "$LEDS_DIR" "$CLI" "$MODLOAD" "$BLACKLIST"; msg_ok "LED tool removed"
  fi
  echo
  echo "  The QEMU guest agent of the TrueNAS VM was left enabled (harmless)."
  echo "  To switch it off:  qm set <VMID> --agent enabled=0"
}

# ============================================================================= steps
intro() {
  TITLE="Welcome" ask \
"This installer sets up a small service on this Proxmox host that shows the
health of your TrueNAS disks on the NAS bay LEDs:

  green = healthy     orange = warning     red blinking = failed/missing
  white = not in pool purple = resilvering blue = TrueNAS not answering
  slow green breathing = healthy, spun down

The LAN LED shows a network card of this host: green = link up,
orange = gateway not answering, red = no link.

It will ask before every change:
  1. pick your TrueNAS VM and enable its QEMU guest agent
  2. install build tools and build the LED tool (ugreen_leds_cli)
  3. test the LEDs and match the bays
  4. install and start the service

Continue?" 23 || exit 0
}

pick_vm() {
  local ids=() items=() id name status mark found=""
  while read -r id name status _; do
    [[ $id =~ ^[0-9]+$ ]] || continue
    ids+=("$id")
    mark=""
    if qm config "$id" 2>/dev/null | grep -E '^hostpci[0-9]+:' \
         | grep -qE "(^|[ =;])(0000:)?${ASM_BUS}(\.[0-7])?([,;]|$)"; then
      mark="  <- has the SATA controller"; [[ -z $found ]] && found=$id
    fi
    items+=("$id" "${name} (${status})${mark}" "OFF")
  done < <(qm list 2>/dev/null)
  ((${#ids[@]})) || die "No virtual machines found on this host."

  local default=${found:-${ids[0]}} i
  for ((i = 0; i < ${#items[@]}; i += 3)); do
    [[ ${items[i]} == "$default" ]] && items[i+2]="ON"
  done

  VMID=$(TITLE="TrueNAS VM" wt --radiolist \
"Select your TrueNAS VM (space to select, enter to confirm).
The VM marked with '<- has the SATA controller' has the ASM1164 passed through." \
        18 74 8 "${items[@]}") || exit 0
  VM_NAME=$(vm_name "$VMID")
  msg_ok "TrueNAS VM: $VMID ($VM_NAME)"

  if [[ $VMID != "$found" ]]; then
    TITLE="No controller passthrough" ask_no \
"VM $VMID ($VM_NAME) does not have the ASM1164 SATA controller
($ASM_ADDR) passed through.

The LEDs can only show disks that TrueNAS sees through that controller.
Continue anyway?" 13 || exit 0
  fi
}

setup_agent() {
  local just_enabled=""
  if agent_enabled "$VMID"; then
    msg_ok "QEMU guest agent is enabled for VM $VMID"
  else
    TITLE="QEMU guest agent" ask \
"The QEMU guest agent is not enabled for VM $VMID ($VM_NAME).

The LED service asks TrueNAS for the disk status through this agent.
No network, SSH or firewall rules are needed, and TrueNAS already
includes the agent.

Enable the guest agent for VM $VMID now?" 15 || die "The guest agent is required."
    qm set "$VMID" --agent enabled=1 >>"$LOG" 2>&1 || die "qm set failed."
    msg_ok "Guest agent enabled for VM $VMID"
    just_enabled=1
  fi

  if vm_running "$VMID"; then
    if ! agent_ok "$VMID"; then
      local why="The guest agent of VM $VMID is not answering."
      [[ -n $just_enabled ]] && why="The new guest agent setting only takes effect after the VM is shut down and started again (a reboot inside TrueNAS is not enough)."
      TITLE="Restart TrueNAS VM" ask_no \
"$why

Shut down VM $VMID ($VM_NAME) and start it again now?

TrueNAS will be offline for about 1-3 minutes: shares, apps and
anything using the pool stop during that time." 15 \
        || die "Restart later with: qm shutdown $VMID && qm start $VMID - then run this installer again."
      restart_vm
    fi
  else
    TITLE="Start TrueNAS VM" ask "VM $VMID ($VM_NAME) is not running.

Start it now?" 9 || die "The TrueNAS VM must be running."
    msg_info "Starting VM $VMID"
    qm start "$VMID" >>"$LOG" 2>&1 || die "qm start failed."
  fi
  wait_agent
}

restart_vm() {
  msg_info "Shutting down VM $VMID (up to 5 minutes)"
  if ! qm shutdown "$VMID" --timeout 300 >>"$LOG" 2>&1; then
    TITLE="Shutdown timed out" ask_no \
"VM $VMID did not shut down within 5 minutes.

Force stop it? This is like pulling the power cord - only do this
if TrueNAS is hanging." 12 || die "VM not restarted."
    qm stop "$VMID" >>"$LOG" 2>&1 || die "qm stop failed."
  fi
  msg_ok "VM $VMID stopped"
  msg_info "Starting VM $VMID"
  qm start "$VMID" >>"$LOG" 2>&1 || die "qm start failed."
}

wait_agent() {
  local i
  {
    for ((i = 1; i <= 60; i++)); do
      agent_ok "$VMID" && { echo 100; exit 0; }
      echo $((i * 100 / 60)); sleep 5
    done
  } | TITLE="Waiting for TrueNAS" wt --gauge \
      "Waiting for TrueNAS to boot and the guest agent to answer (up to 5 min)..." 8 74 0
  agent_ok "$VMID" || die "The guest agent of VM $VMID does not answer. Check: qm agent $VMID ping"
  msg_ok "Guest agent answers"

  local out
  out=$(qm guest exec "$VMID" --timeout 60 -- midclt call system.info 2>>"$LOG")
  echo "$out" | python3 -c 'import json,sys; sys.exit(json.load(sys.stdin).get("exitcode",1))' 2>>"$LOG" \
    || die "Could not run 'midclt' inside VM $VMID - is it TrueNAS SCALE 24.10 or newer?"
  msg_ok "TrueNAS API reachable through the guest agent"
}

install_deps() {
  local need=() p
  for p in git build-essential i2c-tools python3 curl; do
    dpkg -s "$p" >/dev/null 2>&1 || need+=("$p")
  done
  if ((${#need[@]})); then
    TITLE="Packages" ask \
"These Debian packages are needed to build the LED tool:

  ${need[*]}

Install them now?" 12 || die "Packages are required."
    msg_info "Installing ${need[*]}"
    { apt-get update && apt-get install -y "${need[@]}"; } >>"$LOG" 2>&1 \
      || die "Package installation failed."
    msg_ok "Packages installed"
  else
    msg_ok "Build tools already installed"
  fi
}

build_cli() {
  TITLE="LED tool" ask \
"Next: download and build ugreen_leds_cli (${LEDS_REF}) from
  github.com/miskcoo/ugreen_leds_controller
into $LEDS_DIR and install it as $CLI.

Continue?" 12 || exit 0
  msg_info "Building ugreen_leds_cli ($LEDS_REF)"
  rm -rf "$LEDS_DIR"
  git clone -q --depth 1 --branch "$LEDS_REF" "$LEDS_REPO" "$LEDS_DIR" >>"$LOG" 2>&1 \
    || die "Download of ugreen_leds_controller failed."
  make -C "$LEDS_DIR/cli" >>"$LOG" 2>&1 || die "Build failed."
  install -D -m 755 "$LEDS_DIR/cli/ugreen_leds_cli" "$CLI"
  grep -q write-protocol <<<"$("$CLI" -h 2>&1)" || die "This ugreen_leds_cli has no DXP4800 GT support."
  msg_ok "ugreen_leds_cli installed"

  if lsmod | grep -q '^led_ugreen'; then
    TITLE="Kernel module conflict" ask \
"The led-ugreen kernel module is loaded. It talks to the same LED chip
and conflicts with this service.

Unload it and stop it from loading at boot?" 11 || die "led-ugreen must not be loaded."
    modprobe -r led_ugreen >>"$LOG" 2>&1
    mkdir -p "$(dirname "$BLACKLIST")"; echo "blacklist led_ugreen" >"$BLACKLIST"
    msg_ok "led-ugreen unloaded and blacklisted"
  fi

  modprobe i2c-dev >>"$LOG" 2>&1
  modprobe i2c-designware-platform >>"$LOG" 2>&1
  mkdir -p "$(dirname "$MODLOAD")"
  printf "i2c-dev\ni2c-designware-platform\n" >"$MODLOAD"
  msg_ok "I2C drivers loaded (and set to load at boot)"
}

test_leds() {
  svc_active && systemctl stop "$SERVICE"
  leds all -off
  leds "${DISKS[@]}" -color 0 80 255 -brightness 128 -on
  if ! TITLE="LED test" ask "All FOUR disk LEDs on the front should now light up BLUE.

Do they?" 10; then
    leds "${DISKS[@]}" -off
    msgbox \
"The LED chip did not react. Things to check:

  - i2cdetect -l   should list a 'Synopsys DesignWare I2C adapter'
  - $CLI disk1 -color 255 0 0 -on    (look for errors)
  - details in $LOG

Please open an issue at github.com/$REPO with that output." 15
    exit 1
  fi
  leds "${DISKS[@]}" -off
  msg_ok "LED test passed"
}

setup_lan() {    # sets LAN_IFACE (empty = LAN LED off)
  LAN_IFACE=""
  leds netdev -color 0 80 255 -brightness 128 -on
  TITLE="LAN LED" ask "The LAN (network) LED on the front should now light up BLUE.

Does it?" 10
  local ok=$?
  leds netdev -off
  if ((ok)); then
    msg_ok "LAN LED not used"; return
  fi

  local items=() n state def=""
  for n in /sys/class/net/*; do
    [[ -e $n/device ]] || continue                     # physical cards only
    n=${n##*/}
    if [[ $(cat "/sys/class/net/$n/carrier" 2>/dev/null) == 1 ]]; then
      state="link up, $(cat "/sys/class/net/$n/speed" 2>/dev/null) Mb/s"
      [[ -z $def ]] && def=$n
    else
      state="no link"
    fi
    items+=("$n" "$state")
  done
  items+=("off" "don't use the LAN LED")
  LAN_IFACE=$(TITLE="LAN LED" wt --default-item "${def:-off}" --menu \
"Which network card should the LAN LED show?" 16 74 6 "${items[@]}") || exit 0
  if [[ $LAN_IFACE == off ]]; then
    LAN_IFACE=""; msg_ok "LAN LED not used"; return
  fi

  msg_ok "LAN LED: $LAN_IFACE"
}

install_files() {
  local tmp f
  tmp=$(mktemp -d)
  msg_info "Installing service files"
  for f in ugreen-disk-health ugreen-disk-health.conf ugreen-disk-health.service; do
    fetch_file "$f" "$tmp/$f" || die "Could not download $f."
    sed -i 's/\r$//' "$tmp/$f"
  done
  python3 -m py_compile "$tmp/ugreen-disk-health" 2>>"$LOG" || die "Downloaded script is broken."
  install -D -m 755 "$tmp/ugreen-disk-health" "$BIN"
  install -D -m 644 "$tmp/ugreen-disk-health.service" "$UNIT"
  if [[ -f $CONF ]]; then
    cp "$CONF" "$CONF.bak"          # keep the user's settings, only update below
  else
    install -D -m 644 "$tmp/ugreen-disk-health.conf" "$CONF"
  fi
  set_conf vmid "$VMID"
  set_conf interface "$LAN_IFACE"
  rm -rf "$tmp"
  systemctl daemon-reload
  msg_ok "Service files installed ($BIN, $CONF)"
}

# --- bay mapping --------------------------------------------------------------
read_ports() {   # fills PORTS[] with "port|disk|serial|model" for each controller port
  local json
  json=$("$BIN" -c "$CONF" --show --json 2>>"$LOG") || die "Could not read the disks from TrueNAS."
  mapfile -t PORTS < <(echo "$json" | python3 -c '
import json, sys
d = json.load(sys.stdin)
for p in d["ports"]:
    print("{}|{}|{}|{}".format(p["port"], p["disk"] or "", p["serial"], p["model"]))')
  ((${#PORTS[@]})) || die "TrueNAS does not see the ASM1164 controller - is it passed through to VM $VMID?"
}

show_mapping_leds() {   # light the bays that hold a disk under the current mapping
  local map=(${1//,/ }) line port disk
  leds "${DISKS[@]}" -off
  for line in "${PORTS[@]}"; do
    IFS='|' read -r port disk _ <<<"$line"
    [[ -n $disk && -n ${map[port-1]:-} ]] && leds "disk${map[port-1]}" -color 0 255 0 -brightness 128 -on
  done
}

manual_mapping() {
  local used=() map=() line port disk serial model choice opts b
  for line in "${PORTS[@]}"; do
    IFS='|' read -r port disk serial model <<<"$line"
    [[ -n $disk ]] || continue
    opts=()
    for b in 1 2 3 4; do
      [[ " ${used[*]} " == *" $b "* ]] || opts+=("$b" "slot $b")
    done
    choice=$(TITLE="Match disk to slot" wt --default-item "$port" --menu \
"SATA port $port:  $disk
  serial: ${serial:-unknown}
  model:  ${model:-unknown}

In which slot is this disk?  (slot 1 = leftmost, looking at the front)
Tip: the serial is on the drive label and under Storage > Disks in TrueNAS." \
      18 74 4 "${opts[@]}") || exit 0
    map[port-1]=$choice; used+=("$choice")
  done
  for ((port = 1; port <= 4; port++)); do       # ports without disk: free slots in order
    if [[ -z ${map[port-1]:-} ]]; then
      for b in 1 2 3 4; do
        [[ " ${used[*]} " == *" $b "* ]] || { map[port-1]=$b; used+=("$b"); break; }
      done
    fi
  done
  MAPPING=$(IFS=,; echo "${map[*]}")
}

map_bays() {
  set_conf port_to_bay "1,2,3,4"
  read_ports
  local n=0 line disk
  for line in "${PORTS[@]}"; do IFS='|' read -r _ disk _ <<<"$line"; [[ -n $disk ]] && ((n++)); done
  msg_ok "TrueNAS sees $n disk(s) on the ASM1164"

  MAPPING="1,2,3,4"
  local c
  c=$(TITLE="Bay order" wt --menu \
"How should the SATA ports be matched to the slots?

The default (port 1 = slot 1 ... port 4 = slot 4) is the factory wiring
and is right in almost every case. 'Manual' lets you match each disk by
its serial number." 15 74 2 \
      "1" "Default order (recommended)" \
      "2" "Manual - match each disk by serial") || exit 0
  [[ $c == 2 ]] && manual_mapping

  if ((n)); then
    show_mapping_leds "$MAPPING"
    if ! TITLE="Check" ask "The slots that contain a disk should now light up GREEN,
and empty slots should stay dark.

Is that correct?" 11; then
      manual_mapping
      show_mapping_leds "$MAPPING"
      TITLE="Check" ask "Are now exactly the slots with a disk lit green?" 8 \
        || die "Bay mapping not confirmed - please open an issue at github.com/$REPO."
    fi
    leds "${DISKS[@]}" -off
  fi
  set_conf port_to_bay "$MAPPING"
  rm -f "$STATE_DIR/state.json"               # forget bays from an older mapping
  msg_ok "Bay order: port_to_bay = $MAPPING"
}

finish() {
  local show
  show=$("$BIN" -c "$CONF" --show 2>&1)
  textbox "Current status read from TrueNAS:

$show"

  if TITLE="Start service" ask "Start the LED service now and at every boot?" 8; then
    systemctl enable --now "$SERVICE" >>"$LOG" 2>&1 || die "Service failed to start."
    sleep 2
    svc_active || die "Service is not running - see: journalctl -u $SERVICE"
    msg_ok "Service started and enabled"
  else
    msg_ok "Service installed but not started (systemctl enable --now $SERVICE)"
  fi

  cat <<EOF

  ${GN}Done.${CL} The bay LEDs now show your TrueNAS disk health:
    green  healthy          orange  warning / errors      red blinking  failed / missing
    white  not in a pool    purple  resilvering           blue          TrueNAS not answering
    slow green breathing    healthy, spun down (standby)
  The LAN LED shows the network card: green link up, orange gateway not answering, red no link.

  Useful commands:
    ugreen-disk-health --show          status of all bays
    ugreen-disk-health --locate 2      blink slot 2
    journalctl -u $SERVICE -f   live log
    nano $CONF          settings (then: systemctl restart $SERVICE)

  Run this installer again to reconfigure, switch the LEDs off or uninstall.

EOF
}

# ============================================================================= main
header
preflight
main_menu
intro
pick_vm
setup_agent
install_deps
build_cli
test_leds
setup_lan
install_files
map_bays
finish
