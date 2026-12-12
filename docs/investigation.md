# Investigation notes: getting MOTOTRBO CPS 2.0 to see an R7 on Windows ARM

These are the notes behind the [README](../README.md), roughly in the order things happened. The dead ends are included because they explain why the final solution looks the way it does.

## The starting point

- MOTOTRBO CPS 2.0 and Radio Management are Windows-only.
- CPS itself runs fine in a Windows 11 ARM VM thanks to x64 emulation.
- The USB driver that ships with CPS installs only on x86/x64. Windows on ARM can emulate x64 *applications*, but not x64 *drivers*.
- First attempt: pass the radio through to the VM and manually select Microsoft's generic "Remote NDIS Compatible Device" driver in Device Manager. **Didn't work.** The reason only became clear much later (see "The serial-port trap").

## Finding 1: macOS can already talk to the radio

I connected the radio directly to the Mac and dumped its USB descriptors (`pyusb`, `ioreg`):

```
idVendor  0x0cad  (Motorola Solutions)
idProduct 0x1022
bDeviceClass 0x02 (Communications), 2 configurations

descriptor index 0 => bConfigurationValue 2: RNDIS
    IF0  class 02 / subclass 02 / proto FF  "RNDIS Communications Control"
    IF1  class 0A (CDC Data)                "RNDIS Ethernet Data"

descriptor index 1 => bConfigurationValue 1: CDC-ECM
    IF0  class 02 / subclass 06 / proto 00  "CDC Ethernet Control Model (ECM)"
    IF1  class 0A, alt 1                    "CDC Ethernet Data"
```

The radio offers **two USB networking flavours**: Microsoft's RNDIS and the standard CDC-ECM. macOS has a built-in ECM driver (`AppleUserECM`) and picked that configuration on its own. A new interface `en12` appeared, the radio's DHCP server gave the Mac `192.168.10.2`, and:

- `ping 192.168.10.1`: replies in about 2 ms
- TCP ports **8002** and **8501** on the radio: open

So the transport works natively on the Mac without any driver. This explains the cable: it isn't a serial cable at all. MOTOTRBO radios are network devices over USB, and CPS talks IP to `192.168.10.1`.

**Side effect:** the radio's DHCP also hands out `192.168.10.1` as the *default gateway*. macOS had ranked the new network service above Wi-Fi, so the whole Mac's internet traffic went into the radio. The fix is to move the service to the bottom of the network service order.

## Dead end: route the VM's traffic through the Mac

The idea: leave the radio on the Mac, and let the Windows VM reach `192.168.10.1` through Parallels' shared (NAT) network. Ping from the VM even worked.

CPS, however, failed **immediately** with:

> `[#1001687] Unable to detect applicable device(s). Check to see if a compatible programming cable is used.`

"Immediately" was the clue: CPS wasn't trying the network at all. It decides locally whether a radio is present.

## Finding 2: Motorola's driver is just an INF

The CPS installer drops `C:\Program Files (x86)\Motorola\MOTOTRBO Drivers\RNDIS\mototrbo.inf`. Its essence:

```ini
[Manufacturer]
%MOT% = MotoTrboDevice,NTx86.5.1,NTamd64.5.2,NTx86.6.1,NTamd64.6.1   ; no ARM64

[MotoTrboDevice.NTamd64.6.1]
%MOTDevice% = mot.rndis6, USB\VID_0cad&PID_1022   ; ...PIDs 1020-102D

[mot.rndis6]
include = netrndis.inf          ; Microsoft's in-box RNDIS INF
needs   = usbrndis6.ndi
```

The INF itself references no Motorola driver code: it binds **Microsoft's in-box RNDIS miniport** to Motorola's USB IDs and calls the result "MOTOTRBO Radio". Only the ARM64 section is missing, and Windows 11 ARM ships `netrndis.inf` with a `usbrndis6.ndi` section for ARM64.

## Finding 3: how CPS detects a radio

CPS 2.0 is a .NET application, so I decompiled the device discovery assembly (`Common.Communication.DeviceDiscovery.dll`) with ILSpy to understand it for interoperability. The code is obfuscated: string constants are encrypted with a simple XOR routine and control flow is scrambled. The Windows API calls and the logic are still readable, and once the strings were decrypted the detector's behaviour was clear:

1. Listen for Plug and Play arrival of **network-class devices** (class GUID `{4D36E972-E325-11CE-BFC1-08002BE10318}`).
2. Enumerate them with SetupAPI, restricted to the **`USB` enumerator**.
3. Parse `VID_` / `PID_` from the device instance ID and require **`VID == 0CAD`** (log message: *"Detected a motorola rndis radio - PID : ..."*).
4. From the device's `NetCfgInstanceId`, find the network adapter and read its TCP/IP settings from the registry (`DhcpServer`, `DhcpIPAddress`, gateway). The DHCP server / gateway **is** the radio's IP.
5. Connect to that IP on TCP port **8002**.

Consequences:

- Routing through the Mac can **never** pass step 2-3, and neither can a loopback/TAP/VPN adapter. Their instance IDs start with `ROOT\...`, not `USB\VID_0CAD...`.
- The radio **must** be a real USB network adapter inside Windows.

## The serial-port trap (why the first attempt failed)

After passing the radio through to the ARM VM, Windows showed it as:

```
FriendlyName : USB Serial Device (COM3)
Class        : Ports
InstanceId   : USB\VID_0CAD&PID_1022\...
```

Windows selected the RNDIS configuration (descriptor index 0, as expected). But the RNDIS control interface is class 02 / subclass 02, which is also the signature of a CDC-ACM serial device, so Windows' in-box `usbser.sys` grabbed it.

Switching manually to Microsoft's RNDIS driver isn't possible either: on this Windows 11 ARM build, both `netrndis.inf` and `rndiscmp.inf` contain

```ini
[ControlFlags]
ExcludeFromSelect=*
```

which hides "Remote NDIS Compatible Device" from Device Manager's manual driver list. That's why attempt #1 went nowhere.

## The fix: an ARM64 copy of the INF

[`windows-arm64-driver/mototrbo_arm64.inf`](../windows-arm64-driver/mototrbo_arm64.inf) is the same idea as Motorola's INF with an `NTarm64` models section. It contains no driver binaries.

Getting Windows to accept it:

| Attempt | Result |
|---|---|
| Self-signed catalog, cert trusted in `Root` + `TrustedPublisher`, test signing **off** | Failed: "...terminated in a root certificate which is not trusted by the trust provider." Since Windows 10, driver package installation only trusts Microsoft-rooted signatures in normal mode. |
| Same, after `bcdedit /set testsigning on` but **before rebooting** | Failed: "The publisher of an Authenticode(tm) signed catalog has not yet been established as trusted." |
| Same, after reboot (test mode active) | Works: Package added as `oem12.inf` and bound to `USB\VID_0CAD&PID_1022` |

The catalog is created with PowerShell's built-in `New-FileCatalog` and signed with `Set-AuthenticodeSignature`, so you don't need the Windows Driver Kit (`Inf2Cat`, `signtool`). With Secure Boot on, `bcdedit /set testsigning on` failed. Secure Boot had to be disabled with the Parallels boot flag `vm.efi.secureboot=0` (VM Configuration > Hardware > Boot Order > Advanced > Boot flags). Confusingly, `prlctl list -i` keeps reporting `EFI Secure boot: on` because it shows the configuration window setting, not the effective one.

## Last hurdle: Parallels USB assignment

The device stayed `CM_PROB_PHANTOM` (Windows knew it, but it wasn't attached) because the radio was still on the macOS side. It turns out:

- Even with the device permanently assigned to the VM (`prlsrvctl usb set <id> <vm>`), Parallels logged `Connect device ... ignored, reservation not found (reason=1)` and macOS kept it.
- Connecting it **manually** through the VM menu (Devices > USB & Bluetooth) worked immediately:

```
FriendlyName : MOTOTRBO Radio
Status       : OK
Class        : Net
```

`ipconfig` showed the radio adapter with DHCP server `192.168.10.1`, CPS detected the radio and read the codeplug.

## Back to normal security

Test mode and disabled Secure Boot are only needed to get the package into the driver store. Afterwards I reverted both, in this order:

1. `bcdedit /set testsigning off`, reboot: the radio still binds as `MOTOTRBO Radio` and CPS reads it.
2. Removed the `vm.efi.secureboot=0` boot flag, so Secure Boot is on again: still detected and read correctly.

This makes sense: the signature of the driver *package* is checked when it is installed, while the code that loads at runtime (`rndismp6.sys`) is Microsoft's own, properly signed driver. The remaining risk is that Windows re-installs the device (for example on a new USB port) and checks the package again. In that case you need the temporary test mode once more.

## Things I'd still like to verify

- Do other MOTOTRBO models (PIDs `1020`-`102D`, repeaters at `102B`) behave the same way? The INF covers the same PID range as Motorola's.
- Does Radio Management's Device Programmer work the same way? It uses the same discovery library, so probably.
- Firmware upgrades through a VM USB passthrough: untested, and I wouldn't risk it.

## Tooling used

- `system_profiler`, `ioreg`, `pyusb` + `libusb` (Homebrew) for USB descriptors on macOS
- `networksetup`, `route`, `ping`, `nc` for the network side
- `ilspycmd` (.NET SDK installed per-user via `dotnet-install.sh`) to decompile, plus a ~15-line Python port of the string decryption
- `pnputil`, `Get-PnpDevice`, `New-FileCatalog`, `Set-AuthenticodeSignature`, `bcdedit` on Windows
- `prlsrvctl` / `prlctl` and the VM's `parallels.log` for Parallels USB issues
