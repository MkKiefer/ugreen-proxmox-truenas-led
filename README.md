# UGREEN NAS LEDs for Proxmox + TrueNAS

Run Proxmox on a UGREEN NAS, pass the SATA controller through to a TrueNAS VM,
and the front bay LEDs go dark - the host no longer sees the disks.
This brings them back: a small service on the Proxmox host asks TrueNAS for the
disk health and shows it on the bay LEDs.

| LED | Meaning |
|---|---|
| green | disk healthy |
| green breathing (slow) | disk healthy, spun down (standby) |
| white | disk present, not in a pool |
| orange | errors, offline, or SMART warning |
| red blinking | disk failed or missing |
| purple breathing | resilvering |
| blue breathing | TrueNAS not answering |
| off | empty slot |

The **LAN LED** shows one network card of the Proxmox host (picked during install):

| LED | Meaning |
|---|---|
| cyan | link up, default gateway answers ping |
| orange | link up, gateway not answering |
| red | no link (cable / switch) |

Change it with `[lan] interface = ...` in the config (empty = LED off).

## Requirements

- UGREEN **DXP4800 GT** (the only model tested so far)
- Proxmox VE with the **ASM1164 SATA controller passed through** to a TrueNAS SCALE VM (24.10 or newer)

## Install

On the Proxmox host, as root:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/MkKiefer/ugreen-proxmox-truenas-led/main/install.sh)"
```

The installer asks before every change. It will:

1. let you pick the TrueNAS VM and enable its QEMU guest agent (one VM restart)
2. build the LED tool from [miskcoo/ugreen_leds_controller](https://github.com/miskcoo/ugreen_leds_controller)
3. test the LEDs and match the disks to the slots
4. install and start the service

No network access, SSH or anything inside TrueNAS is needed - it talks to
TrueNAS through the guest agent.

## Use

```bash
ugreen-disk-health --show        # status of every slot and the LAN
ugreen-disk-health --locate 2    # blink slot 2
journalctl -u ugreen-disk-health -f
```

Settings: `/etc/ugreen-disk-health.conf` (then `systemctl restart ugreen-disk-health`).

Run the installer again to **reconfigure**, **switch all LEDs off** or **uninstall**.

## Credits

LED control: [miskcoo/ugreen_leds_controller](https://github.com/miskcoo/ugreen_leds_controller) (MIT).
Not affiliated with UGREEN. Use at your own risk.
