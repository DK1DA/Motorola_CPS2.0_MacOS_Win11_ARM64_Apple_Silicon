# Programming a Motorola R7 (MOTOTRBO) on an Apple Silicon Mac

How to run **MOTOTRBO CPS 2.0** in a **Windows 11 ARM** virtual machine under **Parallels Desktop** on an Apple Silicon Mac, and actually get it to talk to a **Motorola R7** over its USB programming cable.

> While this has been developed using a Motorola R7, it should work with any devices connected using a compatible cable and the CPS 2.0.

**Short version:** Motorola's USB "driver" for MOTOTRBO radios is only an INF file. It binds Microsoft's built-in RNDIS (USB networking) driver to Motorola's USB IDs, and it only has x86/x64 sections. Windows on ARM ships the same Microsoft RNDIS driver. An ARM64 copy of the INF, installed once with Windows test signing enabled, makes the radio show up as `MOTOTRBO Radio` and CPS reads it normally. Test mode and the Secure Boot change are only needed for the installation; afterwards both can be reverted and the radio keeps working.

> **Disclaimer:** This is an unofficial community workaround. It is not supported by or affiliated with Motorola Solutions. You need a legitimately licensed copy of CPS 2.0. Always read and **save a backup of the codeplug** before writing anything. Firmware updates through this setup are untested; don't do them here.

---

## What you need

| Item | Notes |
|---|---|
| Apple Silicon Mac | M-series |
| Parallels Desktop | Tested with Parallels Desktop 27.1 |
| Windows 11 ARM VM | Created via Parallels' "Get Windows 11 from Microsoft" |
| MOTOTRBO CPS 2.0 | Installs and runs fine under Windows' x64 emulation |
| R7 + programming cable | The radio enumerates as USB `VID_0CAD&PID_1022` |
| The files in [`windows-arm64-driver/`](windows-arm64-driver/) | ARM64 INF, install and uninstall scripts |

---

## Step by step

### 1. Install CPS 2.0 in the Windows ARM VM
Install CPS normally. The bundled Motorola driver installs but never binds on ARM64, which is the problem this guide solves.

### 2. Temporarily disable Secure Boot and enable test signing
Windows only installs driver packages signed through Microsoft. Our INF can only be self-signed, so Windows has to run in test mode **while the INF is installed**. Test mode in turn requires Secure Boot to be off; with Secure Boot on, `bcdedit` refuses with a Secure Boot policy error.

Both changes are **temporary**. Step 7 reverts them.

**2a. Disable Secure Boot in Parallels**

1. Shut down the VM.
2. VM Configuration > Hardware > Boot Order > Advanced > **Boot flags**: add `vm.efi.secureboot=0`.
3. Start the VM.

Note: `prlctl list -i <vm>` still reports `EFI Secure boot: on` afterwards. That line only reflects the setting in the configuration window; the boot flag overrides it.

If BitLocker/device encryption is active in the VM (check with `manage-bde -status`), have the recovery key ready. Changing Secure Boot can trigger a recovery prompt at startup.

**2b. Enable test signing**

In an **elevated PowerShell**:

```powershell
bcdedit /set testsigning on
```

**Reboot.** Afterwards "Test Mode" (German: "Testmodus") appears in the bottom-right corner of the desktop.

### 3. Copy the driver folder into the VM
Copy [`windows-arm64-driver/`](windows-arm64-driver/) to `C:\R7Driver` in the VM. A shared folder or drag-and-drop both work.

### 4. Install the ARM64 INF
In an **elevated PowerShell**:

```powershell
powershell -ExecutionPolicy Bypass -File C:\R7Driver\install.ps1
```

The script:
1. creates a local code-signing certificate (`CN=R7 Local Driver Signing`) and trusts it in the VM (`Root` and `TrustedPublisher` stores),
2. builds a catalog file (`.cat`) for the INF with `New-FileCatalog` and signs it,
3. adds and installs the INF with `pnputil`.

Expected output: `Catalog signature: Valid` and "driver package added successfully" (German: "Das Treiberpaket wurde erfolgreich hinzugefügt").

### 5. Connect the radio to Windows
With the VM in front, use the Mac menu bar: **Devices > USB & Bluetooth > Motorola Solutions LTD Device**, so it gets a check mark.

Check in PowerShell:

```powershell
Get-PnpDevice | ? InstanceId -like '*VID_0CAD*' | fl FriendlyName,Status,Class,Problem
ipconfig /all
```

You want:

```
FriendlyName : MOTOTRBO Radio
Status       : OK
Class        : Net
```

`ipconfig` should show an adapter "MOTOTRBO Radio" with a `192.168.10.x` address and DHCP server `192.168.10.1`, which is the radio itself.

**If it still says "USB Serial Device (COM3)"** (German: "Serielles USB-Gerät (COM3)"): Device Manager > Ports (COM & LPT) > right-click the device > **Update driver > Browse my computer > Let me pick from a list** and choose **MOTOTRBO Radio**.

### 6. Read the radio in CPS
Restart CPS, then **Read**, then **save the codeplug** before changing anything.

### 7. Restore normal security (test mode off, Secure Boot on)
Once the radio works, undo the temporary changes from step 2. The order matters: test mode off first, then Secure Boot back on.

1. In an **elevated PowerShell**: `bcdedit /set testsigning off`, then reboot. The "Test Mode" text disappears.
2. Shut down the VM and remove `vm.efi.secureboot=0` from the boot flags (VM Configuration > Hardware > Boot Order > Advanced > Boot flags).
3. Start the VM, connect the radio (step 5) and read it in CPS again.

**Verified:** with test mode off and Secure Boot back on, the radio is still detected as `MOTOTRBO Radio` and CPS reads it. Test mode is only needed while installing the package. The driver that actually loads (`rndismp6.sys`) is Microsoft's own and properly signed.

Possible catch: Windows may check the package again if the radio shows up as a new device, e.g. on a different USB port. If it falls back to "USB Serial Device (COM3)" or Device Manager shows Code 52, repeat step 2 temporarily, run `install.ps1` again, and then step 7.

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| CPS: `[#1001687] Unable to detect applicable device(s). Check to see if a compatible programming cable is used.` | Windows has no network adapter with VID `0CAD`. | Follow steps 2-5. |
| Device shows as **USB Serial Device (COM3)**, class `Ports` | Windows' in-box serial driver claims it. The RNDIS interface (class 02 / subclass 02) looks like a serial device to Windows. | Install the ARM64 INF (step 4), then pick "MOTOTRBO Radio" manually if needed. |
| `pnputil`: *"A certificate chain processed, but terminated in a root certificate which is not trusted by the trust provider"* | Test signing is off. | Step 2. |
| `bcdedit /set testsigning on` fails with a Secure Boot policy error | Secure Boot is on. | Step 2a: boot flag `vm.efi.secureboot=0`. |
| `pnputil`: *"The publisher of an Authenticode(tm) signed catalog has not yet been established as trusted"* | `bcdedit` was run, but Windows hasn't been **rebooted** yet. | Reboot, then run `install.ps1` again. |
| Device status `Unknown`, problem `CM_PROB_PHANTOM` | The radio isn't actually attached to Windows. Windows only remembers it from earlier. | Connect it through **Devices > USB & Bluetooth** (step 5). Parallels' automatic USB assignment did **not** work for this device. Its log said `Connect device ... ignored, reservation not found`. |
| Mac loses internet while the radio is attached to macOS | The radio's DHCP server hands out `192.168.10.1` as the default gateway. If the "Motorola Solutions LTD Device" network service is ranked above Wi-Fi/Ethernet, macOS routes everything into the radio. | Move it to the bottom: System Settings > Network > ... (three dots) > Set Service Order, or use `networksetup -ordernetworkservices ...`. |

---

## Undo / cleanup

- Remove the INF and the local certificate (elevated PowerShell): `powershell -ExecutionPolicy Bypass -File C:\R7Driver\uninstall.ps1`
- If you stopped before step 7: turn test mode off (`bcdedit /set testsigning off`, reboot), then remove `vm.efi.secureboot=0` from the boot flags.

---

## How this was figured out

See [`docs/investigation.md`](docs/investigation.md) for the full story: dead ends, USB descriptors, how CPS detects radios, and why routing traffic through the Mac can't work.
