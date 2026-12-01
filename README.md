# windows-admin-toolkit

[![CI](https://github.com/swattyy/windows-admin-toolkit/actions/workflows/ci.yml/badge.svg)](https://github.com/swattyy/windows-admin-toolkit/actions/workflows/ci.yml)

`WinAdminToolkit` is a PowerShell module for routine Windows endpoint auditing: endpoint health,
RDP exposure and local Administrators membership. Each command runs locally or fans out over
PowerShell remoting with nothing installed on the targets, returns plain objects, and reports
unreachable computers instead of dropping them.

## Functions

| Function | What it does | Changes state |
| --- | --- | --- |
| `Get-EndpointHealth` | BitLocker protection on the system drive, free space, physical disk health, most recent installed update, pending reboot (servicing, Windows Update, computer rename, domain join) and uptime. Status: `OK`, `Attention`, `Incomplete` or `Unreachable`. | No |
| `Export-EndpointHealthReport` | Writes health results to CSV and to a standalone HTML page. | Writes report files only; supports `-WhatIf` |
| `Test-RdpExposure` | RDP enabled state, NLA, security layer, port and listener, Group Policy values, Windows Firewall profiles and the built-in Remote Desktop rules. Risk: `None`, `Low`, `Medium` or `High`, or `Unknown` / `Unreachable` when the state cannot be read. | No |
| `Get-LocalAdminAudit` | Local Administrators members checked against an allowlist. Status: `Allowed`, `Unexpected`, `Orphaned` or `Unresolved`, or `Error` / `Unreachable` when the group cannot be read. Falls back to ADSI and then `net localgroup` when `Get-LocalGroupMember` fails on unresolvable SIDs. | No |
| `Set-RdpHardening` | Requires NLA and/or disables RDP where needed, then reads the state back. Result: `Applied`, `AlreadyCompliant`, `PolicyManaged`, `PartiallyApplied`, `NotEffective` or `Unverified`. | Yes; see [Safety](#safety) |

Full help is built in, for example `Get-Help Set-RdpHardening -Full`.

## Quick start

```powershell
git clone https://github.com/swattyy/windows-admin-toolkit.git
cd windows-admin-toolkit
Import-Module .\src\WinAdminToolkit\WinAdminToolkit.psd1
```

The examples below show illustrative output for fictional computers.

### Endpoint health

```powershell
PS> Get-EndpointHealth -ComputerName WKS-01, WKS-02, WKS-03

ComputerName Status      BitLocker Free% DiskHealth LastUpdate RebootPending UptimeDays
------------ ------      --------- ----- ---------- ---------- ------------- ----------
WKS-01       OK          On         62.4 Healthy    2026-11-12 False                2.1
WKS-02       Attention   Off        11.8 Healthy    2026-09-09 True                41.7
WKS-03       Unreachable

PS> (Get-EndpointHealth -ComputerName WKS-02).Issues
BitLocker protection is off on C:.
System drive free space is 11.8% (minimum 15%).
Last update was installed 83 days ago (maximum 35).
Reboot pending: Windows Update.
Uptime is 41.7 days (maximum 30).
```

Thresholds are parameters (`-MinimumFreePercent`, `-MaximumPatchAgeDays`, `-MaximumUptimeDays`).
Checks that cannot run, such as BitLocker without elevation, are listed in `Notes` and the
computer is marked `Incomplete` rather than failed. `PendingFileRenameOperations` is reported in
`PendingFileRename` but only counts as a pending reboot with `-IncludePendingFileRename`, because
installers and antivirus leave entries there on most machines.

A daily report for a list of computers:

```powershell
Get-Content .\computers.txt |
    Get-EndpointHealth |
    Export-EndpointHealthReport -Path D:\Reports -BaseName ('health-{0:yyyy-MM-dd}' -f (Get-Date))
```

### RDP exposure

```powershell
PS> Test-RdpExposure -ComputerName WKS-01, WKS-02, WKS-04

ComputerName Risk RdpEnabled NlaRequired FirewallAllows RemoteAddress Port Listening
------------ ---- ---------- ----------- -------------- ------------- ---- ---------
WKS-01       None False      True        False                        3389 False
WKS-02       High True       False       True           Any           3389 True
WKS-04       Low  True       True        True           LocalSubnet   3389 True

PS> (Test-RdpExposure -ComputerName WKS-02).Findings
RDP is enabled.
Network Level Authentication is not required.
Firewall allows RDP from any remote address.
```

A firewall profile that is off or allows all inbound traffic by default also rates `Medium` and
sets `FirewallEnforced` to `False`. Only rules that open the configured listener port count, so a
custom port is not judged by the 3389 rules.

Preview and then apply a fix:

```powershell
Test-RdpExposure -ComputerName WKS-02 | Set-RdpHardening -RequireNla -WhatIf
Test-RdpExposure -ComputerName WKS-02 | Set-RdpHardening -RequireNla     # prompts before changing
```

### Local administrators

```powershell
PS> Get-LocalAdminAudit -ComputerName WKS-01 -Allowlist 'CONTOSO\Workstation Admins' -UnexpectedOnly |
        Select-Object ComputerName, Member, Status, Method

ComputerName Member                                         Status     Method
------------ ------                                         ------     ------
WKS-01       CONTOSO\jdoe                                   Unexpected ADSI
WKS-01       S-1-5-21-1004336348-1177238915-682003330-1107  Orphaned   ADSI
```

Here `Get-LocalGroupMember` failed on the unresolvable SID, so the audit fell back to ADSI.
`Orphaned` means an account SID that no longer resolves, usually a deleted account; confirm that
before removing it. Other unresolvable SIDs, such as the Entra ID role SIDs on Entra-joined
devices, are `Unresolved` because they are often legitimate. The built-in Administrator (RID 500)
and Domain Admins (RID 512) are allowed by default (`-NoDefaultAllowlist` turns that off).
Allowlist entries support wildcards, `.\name` for local accounts, and SIDs.

## Requirements

- Windows 10 or 11, or Windows Server 2016 or later.
- Windows PowerShell 5.1 or PowerShell 7. CI runs the full suite on both.
- Elevation (or administrative rights on remote targets) for BitLocker status. The other checks
  work as a standard user locally.
- For `-ComputerName`: PowerShell remoting (WinRM) enabled on the targets and an account that is
  an administrator there. Pass `-Credential` to use a different account; `-ThrottleLimit` caps
  concurrent connections (default 32).

## Safety

- **Prompts and previews.** `Set-RdpHardening` declares `ConfirmImpact = 'High'`, so PowerShell
  asks before each change unless you pass `-Confirm:$false`; `-WhatIf` previews. It reads the
  current state first, skips compliant computers, and reads the state again afterwards, so
  `Applied` means the effective setting changed.
- **Group Policy.** A value under `HKLM\SOFTWARE\Policies` takes precedence over the local value
  for as long as the policy applies. When a policy sets a conflicting value, `Set-RdpHardening`
  writes nothing and returns `PolicyManaged`; fix the GPO instead.
- **Lockout guard.** `-DisableRdp` refuses to run from a Remote Desktop session against a target
  that is, or cannot be ruled out as, the same computer: `.`, localhost, loopback addresses, its
  names (with any DNS suffix) and local IP addresses, and DNS names that resolve to them. Use
  `-IgnoreActiveRdpSession` to override. The session check only sees the current PowerShell
  process, so treat it as a guard against mistakes, not a guarantee.
- **Reports.** HTML values are encoded, and CSV text that starts with `=`, `+`, `-`, `@`, a tab
  or a carriage return is prefixed with `'` so spreadsheet programs do not run it as a formula.
- **Imaging.** The answer file template has no product key, uses `PLACEHOLDER_` values for every
  credential and does not partition disks. `.gitignore` excludes filled-in answer files.

## Imaging

[`docs/imaging.md`](docs/imaging.md) walks through building Windows 11 installation media with
DISM and the Windows ADK: exporting an edition, offline driver and update servicing in
Microsoft's documented order, storage drivers for Setup, a WinPE with PowerShell, FAT32 image
splitting, and validating the answer file in Windows System Image Manager.

## Development

```powershell
./build.ps1 -Bootstrap   # installs the pinned Pester 5.9.1 and PSScriptAnalyzer 1.25.0 if missing
./build.ps1              # PSScriptAnalyzer (fails on errors and warnings) and the Pester suite
./build.ps1 -Task Test   # tests only
```

The tests mock every call that reads or changes system configuration (`Get-CimInstance`,
`Get-ItemProperty`, `Set-ItemProperty`, `Get-NetFirewallRule`, `Get-LocalGroupMember`,
`Invoke-Command` and others), so they need no administrator rights and change nothing. A few
read-only tests read the machine's own names and IP addresses or run `git check-ignore` against
the answer file rules.

```text
src/WinAdminToolkit/      module manifest, format views, Public/ and Private/ functions
tests/                    Pester 5 tests
imaging/                  answer file template
docs/imaging.md           DISM and WinPE build guide
build.ps1                 analyzer and test runner used locally and in CI
.github/workflows/ci.yml  Windows PowerShell 5.1 and PowerShell 7 jobs on windows-latest
```

## License

[MIT](LICENSE)
