function Get-UserProfile
{
<#
    .SYNOPSIS
        Lists the user profiles on one or more computers, with their size and last use time.

    .DESCRIPTION
        Reads the Win32_UserProfile class on each computer and returns one object per user profile. System profiles are left out.
        The size is the total of all files in the profile folder. Remote folders are read through the administrative share of the drive, for example \\COMPUTER\C$.
        Remote computers are queried over WinRM, and need administrator rights and access to the administrative share. Run it elevated on the local computer to read other users' folders.
        A computer that can't be read writes a non-terminating error, so the rest still run. The function only reads information and changes nothing.

    .PARAMETER ComputerName
        One or more computers to query. Defaults to the local computer.

    .EXAMPLE
        PS C:\> Get-UserProfile | Format-Table

        Lists the user profiles on the local computer as a table.

    .EXAMPLE
        PS C:\> Get-UserProfile -ComputerName 'VDA01' | Sort-Object -Property SizeInGB -Descending

        Lists the user profiles on VDA01, largest first.

    .EXAMPLE
        PS C:\> Get-UserProfile -ComputerName 'VDA01' | Where-Object -FilterScript {$null -ne $_.LastUpdated -and $_.LastUpdated -lt (Get-Date).AddDays(-90)} | Remove-UserProfile -WhatIf

        Shows which profiles unused for 90 days would be removed from VDA01, without removing them.

    .INPUTS
        System.String

    .OUTPUTS
        System.Management.Automation.PSCustomObject
        One object per user profile, with these properties:

        ComputerName     Text      Name of the computer, as you entered it.
        UserName         Text      Name of the profile folder. It can differ from the account name, for example jsmith.DOMAIN.
        SizeInGB         Number    Total size of the readable files, rounded to 2 decimals. Empty when nothing in the folder could be read.
        RoamingSizeInGB  Number    Size without the folders that do not roam by default: AppData\Local, AppData\LocalLow, $Recycle.Bin, OneDrive and Work Folders. Close to the size in the Windows User Profiles dialog.
        LastUpdated      DateTime  When Windows last recorded the profile as used.
        LocalPath        Text      Path of the profile folder on the computer.
        SID              Text      Security identifier of the profile owner.
        Loaded           Boolean   True when the profile is in use.

    .NOTES
        Licensed under the MIT License; see the LICENSE file in the repository root.
        RoamingSizeInGB uses the default Windows exclusion list, so it can differ from the dialog when a policy or the user's registry changes that list.
        LastUpdated comes from Windows and background processes can refresh it, so check it before using it to decide what to remove.

    .LINK
        https://learn.microsoft.com/en-us/previous-versions/windows/desktop/usm/win32-userprofile
#>
    [CmdletBinding(PositionalBinding = $false, HelpUri = 'https://learn.microsoft.com/en-us/previous-versions/windows/desktop/usm/win32-userprofile')]
    [Alias('Get-UserProfiles')]
    [OutputType([System.Management.Automation.PSCustomObject])]
    param
    (
        [Parameter(Position = 0, ValueFromPipeline = $true, ValueFromPipelineByPropertyName = $true)]
        [ValidateNotNullOrEmpty()]
        [string[]]$ComputerName = $env:COMPUTERNAME
    )
    begin
    {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $cmdName = $PSCmdlet.MyInvocation.MyCommand.Name
        $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Information,Start $cmdName.")
        try
        {
            $localName = @($env:COMPUTERNAME, 'localhost', '.')
            # Folders Windows leaves out of roaming profiles by default
            $nonRoamingPattern = '^[\\/](AppData[\\/]Local|AppData[\\/]LocalLow|\$Recycle\.Bin|OneDrive|Work Folders)[\\/]'
        }
        catch
        {
            $PSCmdlet.ThrowTerminatingError($_)
        }
        finally
        {
            $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Information,End begin block ($($sw.ElapsedMilliseconds) ms).")
        }
    }
    process
    {
        $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Information,Start process block.")
        try
        {
            foreach ($computer in $ComputerName)
            {
                $session = $null
                # One failed computer must not stop the others, so errors in here are non-terminating
                try
                {
                    $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Information,Connecting to $computer.")
                    $isLocal = $computer -in $localName
                    $sessionParams = @{ErrorAction = 'Stop'}
                    if (-not $isLocal)
                    {
                        $sessionParams['ComputerName'] = $computer
                    }
                    $session = New-CimSession @sessionParams
                    $userProfiles = @(Get-CimInstance -CimSession $session -ClassName 'Win32_UserProfile' -Filter 'Special = FALSE' -ErrorAction Stop)
                    foreach ($userProfile in $userProfiles)
                    {
                        $localPath = $userProfile.LocalPath
                        $size = $null
                        $roamingSize = $null
                        if (-not [string]::IsNullOrEmpty($localPath))
                        {
                            $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Information,Calculating the size of $localPath on $computer.")
                            $folder = if ($isLocal) {$localPath} else {"\\$computer\$($localPath -replace '^([A-Za-z]):', '$1$')"}
                            # Some profile folders always deny access, so count the unreadable items instead of failing
                            $readErrors = $null
                            # Compare against the resolved path, because it can be written differently from LocalPath
                            $rootLength = ([string](Get-Item -LiteralPath $folder -Force -ErrorAction SilentlyContinue).FullName).TrimEnd('\').Length
                            $fileCount = 0
                            $totalBytes = [long]0
                            $roamingBytes = [long]0
                            Get-ChildItem -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue -ErrorVariable 'readErrors' | Where-Object -FilterScript {-not $_.PSIsContainer} | ForEach-Object -Process {
                                $fileCount++
                                $totalBytes += $_.Length
                                if ($_.FullName.Substring($rootLength) -notmatch $nonRoamingPattern)
                                {
                                    $roamingBytes += $_.Length
                                }
                            }
                            $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Information,Read $fileCount files in $localPath on $computer, $(@($readErrors).Count) items could not be read.")
                            # The sizes stay empty when nothing was readable, so they can't be mistaken for an empty profile
                            if ($fileCount -gt 0 -or @($readErrors).Count -eq 0)
                            {
                                $size = [Math]::Round($totalBytes / 1GB, 2)
                                $roamingSize = [Math]::Round($roamingBytes / 1GB, 2)
                            }
                        }
                        $PSCmdlet.WriteObject([pscustomobject]@{
                            ComputerName = $computer
                            UserName = if ([string]::IsNullOrEmpty($localPath)) {$null} else {Split-Path -Path $localPath -Leaf}
                            SizeInGB = $size
                            RoamingSizeInGB = $roamingSize
                            LastUpdated  = $userProfile.LastUseTime
                            LocalPath = $localPath
                            SID = $userProfile.SID
                            Loaded = $userProfile.Loaded
                        })
                    }
                    $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Success,Read $($userProfiles.Count) user profiles on $computer.")
                }
                catch
                {
                    $errorRecord = [System.Management.Automation.ErrorRecord]::new([System.InvalidOperationException]::new("Unable to read the user profiles on ${computer}: $($_.Exception.Message)", $_.Exception),'UserProfileQueryFailed',[System.Management.Automation.ErrorCategory]::ReadError,$computer)
                    $PSCmdlet.WriteError($errorRecord)
                }
                finally
                {
                    if ($null -ne $session)
                    {
                        Remove-CimSession -CimSession $session -ErrorAction SilentlyContinue
                    }
                }
            }
        }
        catch
        {
            $PSCmdlet.ThrowTerminatingError($_)
        }
        finally
        {
            $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Information,End process block ($($sw.ElapsedMilliseconds) ms).")
        }
    }
    end
    {
        $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Information,Start end block.")
        try
        {
            # Sessions are already closed per computer
        }
        catch
        {
            $PSCmdlet.ThrowTerminatingError($_)
        }
        finally
        {
            $sw.Stop()
            $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Information,End $cmdName ($($sw.ElapsedMilliseconds) ms).")
        }
    }
}
