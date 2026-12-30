# Citrix.Scripts

A collection of PowerShell scripts I use to support Citrix environments, from master image preparation to everyday support. I add to it as I update my older scripts and write new ones.

## Scripts

| Script | What it does | Changes anything? |
|---|---|---|
| [Get-PvsTargetvDiskStatus](Get-PvsTargetvDiskStatus.ps1) | Reports the virtual disk, write cache, boot statistics and uptime of Citrix Provisioning (PVS) target devices | No |
| [Get-UserProfile](Get-UserProfile.ps1) | Lists user profiles with their size, last use time and whether they are in use | No |
| [Dismount-UserProfile](Dismount-UserProfile.ps1) | Unloads profiles that are in use by signing out the user and, with `-Force`, stopping what is left | **Yes** |
| [Remove-UserProfile](Remove-UserProfile.ps1) | Deletes the user profiles you name, including their registry entries | **Yes, can't be undone** |

## Requirements

- Windows PowerShell 5.1 or PowerShell 7
- Administrator rights on the computers you query or change
- An elevated PowerShell session when you work on the local computer
- WinRM enabled on remote computers
- Access to the administrative shares, such as `C$`, for profile sizes on remote computers
- PVS target device software on the computers you check with `Get-PvsTargetvDiskStatus`

## Getting started

Clone the repository:

```powershell
git clone https://github.com/bb8-a/Citrix.Scripts.git
Set-Location -Path .\Citrix.Scripts
```

Each file contains one function. Running the file on its own does nothing visible, so load it first by putting a dot and a space before the path:

```powershell
. .\Get-UserProfile.ps1
Get-UserProfile
```

To load every script in the folder:

```powershell
Get-ChildItem -Path .\*.ps1 | ForEach-Object -Process {. $_.FullName}
```

If you downloaded a ZIP file and Windows blocks the scripts, review them and then unblock them:

```powershell
Get-ChildItem -Path .\*.ps1 | Unblock-File
```

## Examples

### Check PVS target devices

```powershell
Get-Content -Path .\targets.txt | Get-PvsTargetvDiskStatus | Export-Csv -Path .\pvs-status.csv -NoTypeInformation
```

### Find the largest profiles

```powershell
Get-UserProfile -ComputerName 'VDA01' |
    Sort-Object -Property SizeInGB -Descending |
    Format-Table -Property UserName, SizeInGB, RoamingSizeInGB, LastUpdated, Loaded
```

`SizeInGB` is the full profile. `RoamingSizeInGB` leaves out folders such as `AppData\Local`, and is close to the size in the Windows User Profiles dialog.

### Preview a cleanup of old profiles

```powershell
Get-UserProfile -ComputerName 'VDA01' |
    Where-Object -FilterScript {-not $_.Loaded -and $null -ne $_.LastUpdated -and $_.LastUpdated -lt (Get-Date).AddDays(-90)} |
    Remove-UserProfile -WhatIf
```

Check the list, then remove `-WhatIf` to delete the profiles. Background processes can refresh `LastUpdated`, so don't rely on the date alone.

### Unload and remove a profile that is in use

```powershell
Dismount-UserProfile -ComputerName 'VDA01' -UserName 'jsmith' | Remove-UserProfile
```

This signs out disconnected sessions only. Add `-Force` to `Dismount-UserProfile` to sign out active sessions and stop leftover processes too. The user loses any unsaved work.

## Using the scripts safely

- Run anything that makes changes with `-WhatIf` first, and try it on a test machine before production.
- These functions ask for confirmation before each change. `-Confirm:$false` skips the questions, so use it with care.
- Back up any profile data you may need. `Remove-UserProfile` doesn't keep a copy.

## Help and troubleshooting

After loading a function, open its full help:

```powershell
Get-Help Get-UserProfile -Full
```

Add `-Verbose` to any command to see timestamped progress messages.

## License

Released under the [MIT License](LICENSE). Copyright (c) 2017-2026 Oort Cloud Systems.

Not affiliated with or endorsed by Cloud Software Group or Citrix. The scripts are provided as is, without warranty.
