# Windows 11 imaging with DISM, WinPE and an answer file

This guide describes a repeatable way to build Windows 11 installation media from Microsoft's
own ISO: service the image offline with DISM (drivers, updates, optional cleanup), add storage
drivers to Setup, optionally build a WinPE with PowerShell for troubleshooting, and drive Setup
with an answer file based on [`imaging/autounattend.template.xml`](../imaging/autounattend.template.xml).

Nothing here runs on its own. Every command is meant to be run deliberately on a build
workstation from an elevated **Deployment and Imaging Tools Environment** prompt, and the
example paths (`C:\Build`, drive `E:`) should be adjusted to yours.

## Prerequisites

- **Windows ADK** (Deployment Tools) and the **WinPE add-on**, matching the Windows 11 release
  you are deploying.
- A **Windows 11 ISO** from Microsoft: volume-licensed media from the Volume Licensing section
  of the Microsoft 365 admin center (which replaced the Volume Licensing Service Center), or
  the Windows 11 download page on microsoft.com. Mount or extract it.
- **Driver packs in INF format** for the hardware models you support. At minimum: storage
  (for example Intel RST/VMD) and network.
- The latest **cumulative update** (`.msu`) from the Microsoft Update Catalog. Some Windows 11
  updates depend on an earlier checkpoint update; the catalog entry says so. Download every
  required `.msu` into the same folder.
- Only if you enable .NET Framework 3.5: the matching **.NET Framework cumulative update**
  (`.msu`) from the Microsoft Update Catalog.
- **Windows System Image Manager (WSIM)**, installed with the ADK, to validate the answer file.
- A USB drive of 16 GB or more. **Formatting it erases everything on it.**

Suggested layout:

```text
C:\Build\
  ISO\            files copied from the Windows 11 ISO
  Drivers\        one subfolder per model, plus Storage\ for Setup
  Updates\        cumulative update .msu file(s), and nothing else
  DotNet\         .NET Framework cumulative update .msu (only with .NET 3.5)
  Mount\          empty folder, mount point for install.wim
  PEMount\        empty folder, mount point for boot.wim
```

## 1. Export the edition you deploy

`install.wim` holds several editions. Export only the one you need into a new file so that
servicing is faster and the result is smaller.

```cmd
dism /Get-WimInfo /WimFile:C:\Build\ISO\sources\install.wim
dism /Export-Image /SourceImageFile:C:\Build\ISO\sources\install.wim /SourceIndex:<index of Windows 11 Pro> ^
     /DestinationImageFile:C:\Build\install.wim /Compress:max /CheckIntegrity
```

If the ISO contains `install.esd` instead, use it as the source; the export converts it to WIM.

## 2. Service the image offline

The order follows Microsoft's guidance in
[Update Windows installation media with Dynamic Update](https://learn.microsoft.com/windows/deployment/update/media-dynamic-update):
cumulative update, then component cleanup, then .NET Framework 3.5 with its cumulative update,
then export. Enabling .NET 3.5 offline leaves operations pending until the first boot, and
component cleanup fails while operations are pending, so .NET comes after the cleanup.

```cmd
dism /Mount-Image /ImageFile:C:\Build\install.wim /Index:1 /MountDir:C:\Build\Mount

rem Drivers for every supported model
dism /Image:C:\Build\Mount /Add-Driver /Driver:C:\Build\Drivers /Recurse

rem Latest cumulative update (with any checkpoint updates in the same folder)
dism /Image:C:\Build\Mount /Add-Package /PackagePath:C:\Build\Updates\<cumulative-update>.msu
```

Optional, in PowerShell: remove provisioned Store apps you do not want for new users. Review the
list first; removing the wrong package (for example the Store itself) is hard to undo.

```powershell
Get-AppxProvisionedPackage -Path C:\Build\Mount | Select-Object DisplayName
$remove = @('<PackageDisplayName1>', '<PackageDisplayName2>')
Get-AppxProvisionedPackage -Path C:\Build\Mount |
    Where-Object DisplayName -In $remove |
    Remove-AppxProvisionedPackage -Path C:\Build\Mount
```

Clean up, add .NET 3.5 if you need it, and save:

```cmd
rem Remove superseded components. Adding /ResetBase also makes the installed updates permanent
rem (they can no longer be uninstalled) and shrinks the image further.
dism /Image:C:\Build\Mount /Cleanup-Image /StartComponentCleanup

rem Optional: .NET Framework 3.5 for older line-of-business applications, then the .NET
rem Framework cumulative update so the newly enabled feature is patched too.
dism /Image:C:\Build\Mount /Enable-Feature /FeatureName:NetFx3 /All /LimitAccess /Source:C:\Build\ISO\sources\sxs
dism /Image:C:\Build\Mount /Add-Package /PackagePath:C:\Build\DotNet\<dotnet-cumulative-update>.msu

dism /Unmount-Image /MountDir:C:\Build\Mount /Commit

rem Re-export to drop space left by superseded files
dism /Export-Image /SourceImageFile:C:\Build\install.wim /SourceIndex:1 ^
     /DestinationImageFile:C:\Build\install-final.wim /Compress:max
```

If a build is interrupted, `dism /Get-MountedImageInfo` shows stale mounts and
`dism /Cleanup-Mountpoints` releases them. Use `/Discard` instead of `/Commit` to abandon changes.

An image with .NET 3.5 enabled this way still has pending operations, so next month start again
from the original `install.wim` rather than re-servicing `install-final.wim`.

## 3. Let Setup see the disk

Windows Setup runs from `boot.wim` index 2. If a model's storage controller needs a driver that
Windows does not include, Setup shows no disks. Add only storage (and, if needed, network)
drivers here:

```cmd
dism /Mount-Image /ImageFile:C:\Build\ISO\sources\boot.wim /Index:2 /MountDir:C:\Build\PEMount
dism /Image:C:\Build\PEMount /Add-Driver /Driver:C:\Build\Drivers\Storage /Recurse
dism /Unmount-Image /MountDir:C:\Build\PEMount /Commit
```

## 4. Optional: a WinPE with PowerShell

A separate WinPE is useful for troubleshooting, collecting logs, or applying images directly with
`dism /Apply-Image`. Optional components must be added in this order, each with its language pack.

```cmd
copype amd64 C:\Build\WinPE_amd64
dism /Mount-Image /ImageFile:C:\Build\WinPE_amd64\media\sources\boot.wim /Index:1 /MountDir:C:\Build\WinPE_amd64\mount

set OC=C:\Program Files (x86)\Windows Kits\10\Assessment and Deployment Kit\Windows Preinstallation Environment\amd64\WinPE_OCs
for %P in (WinPE-WMI WinPE-NetFx WinPE-Scripting WinPE-PowerShell WinPE-StorageWMI WinPE-DismCmdlets) do (
  dism /Image:C:\Build\WinPE_amd64\mount /Add-Package /PackagePath:"%OC%\%P.cab" /PackagePath:"%OC%\en-us\%P_en-us.cab"
)

dism /Unmount-Image /MountDir:C:\Build\WinPE_amd64\mount /Commit

rem ISO for virtual machines, or a bootable USB. /UFD ERASES the target drive.
MakeWinPEMedia /ISO C:\Build\WinPE_amd64 C:\Build\WinPE.iso
MakeWinPEMedia /UFD C:\Build\WinPE_amd64 E:
```

## 5. Assemble the installation USB

UEFI firmware boots from FAT32, which cannot hold files larger than 4 GB, so a large
`install.wim` is split into `.swm` parts that Setup reads automatically.

1. Format the USB drive as FAT32 (this erases it), then copy everything from `C:\Build\ISO`
   except the original image, which is usually larger than 4 GB. This includes the `boot.wim`
   updated in step 3. Robocopy exit codes below 8 mean success.

   ```cmd
   robocopy C:\Build\ISO E:\ /E /XF install.wim install.esd
   ```

2. Add the serviced image. If it is smaller than 4 GB, copy it as `E:\sources\install.wim`;
   otherwise split it:

   ```cmd
   dism /Split-Image /ImageFile:C:\Build\install-final.wim /SWMFile:E:\sources\install.swm /FileSize:3800
   ```

3. Copy the completed answer file to the root of the drive as `E:\autounattend.xml`.

## 6. Prepare and validate the answer file

Copy `imaging/autounattend.template.xml` to `imaging/autounattend.xml` and replace every value
that starts with `PLACEHOLDER_`. The repository's `.gitignore` excludes `*[Uu]nattend*.xml` and
`*.local.xml` at any depth, except the template. Where `core.ignorecase` is off (the Linux
default) a name such as `AUTOUNATTEND.XML` does not match, so check `git status` before you commit
anything.

| Placeholder | Meaning |
| --- | --- |
| `PLACEHOLDER_OWNER_NAME`, `PLACEHOLDER_ORGANIZATION` | Registered owner and organization |
| `PLACEHOLDER_TIME_ZONE_ID` | A Windows time zone ID; list them with `tzutil /l` |
| `PLACEHOLDER_ADMIN_USERNAME`, `PLACEHOLDER_ADMIN_DISPLAY_NAME` | The initial local administrator |
| `PLACEHOLDER_ADMIN_PASSWORD` | Its initial password; rotate it after deployment |
| `PLACEHOLDER_POST_INSTALL.ps1` | Only if you enable the commented FirstLogonCommands block |

Also check the image name (`Windows 11 Pro`) against `dism /Get-WimInfo` from step 1.

What the template does on purpose:

- **No product key.** The edition is selected by image name. Activate after deployment with
  KMS, MAK, or subscription activation.
- **No automatic partitioning.** Setup stops at disk selection. A commented UEFI/GPT layout is
  included for dedicated imaging benches; enabling it wipes disk 0 without asking.
- **RDP off, NLA on.** RDP is disabled, and Network Level Authentication is already required if
  RDP is enabled later.
- **No hardware-requirement bypasses.** TPM 2.0 and Secure Boot checks stay in place.

Validate before use: open WSIM, choose **File > Select Windows Image**, point it at
`install-final.wim` (WSIM creates a catalog file the first time), open your `autounattend.xml`,
and run **Tools > Validate Answer File**. Fix every error; warnings about unused components are
expected for a minimal file.

The template sets `<PlainText>true</PlainText>`, so the password you enter is stored in clear
text. In WSIM, **Tools > Hide Sensitive Data** before saving rewrites it with `PlainText`
false, which keeps it from being read at a glance, but it is only Base64 encoding: anyone with
the file can decode it. Setup also caches the answer file under `%WINDIR%\Panther`. Treat every
completed copy and the USB drive as secret, never commit one, rotate the local administrator
password with Windows LAPS after deployment, and disable the account if your management tooling
provides another way in.

## 7. Test, then verify

Test in a Hyper-V Generation 2 virtual machine with a virtual TPM and Secure Boot enabled before
using a physical pilot device. After the first sign-in, check the result with this module:

```powershell
Import-Module .\src\WinAdminToolkit\WinAdminToolkit.psd1

Get-EndpointHealth                     # update date, free space, disk health, pending reboot
Test-RdpExposure                       # expect Risk None: the template disables RDP
Get-LocalAdminAudit -Allowlist '.\<initial admin account>'
```

BitLocker is normally turned on afterwards by management tooling (Intune, Group Policy, or
`manage-bde`), so `Get-EndpointHealth` reports it as Off until that policy applies.
