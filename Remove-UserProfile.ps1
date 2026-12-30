function Remove-UserProfile
{
<#
    .SYNOPSIS
        Removes named user profiles from one or more computers.

    .DESCRIPTION
        Deletes the user profiles you name, by profile folder name or SID, through the Win32_UserProfile class. This removes both the profile folder and its registry entry, and can't be undone.
        You must always say which profiles to remove. The function never removes every profile on a computer by default, and it refuses system profiles and profiles that are in use.
        It asks for confirmation before each removal. Use -WhatIf to see what would be removed, or -Confirm:$false to skip the questions.
        Remote computers are reached over WinRM and need administrator rights. Run it elevated on the local computer.
        A profile that can't be removed writes a non-terminating error, so the rest still run.

    .PARAMETER ComputerName
        One or more computers to remove the profiles from. Defaults to the local computer.

    .PARAMETER UserName
        One or more profile folder names, for example jsmith or jsmith.DOMAIN. The name must match exactly, and wildcards are not supported.

    .PARAMETER SID
        One or more security identifiers of the profile owners. Used automatically when you pipe in objects from Get-UserProfile.

    .PARAMETER Credential
        Account to connect with. Defaults to the current user.

    .EXAMPLE
        PS C:\> Remove-UserProfile -ComputerName 'VDA01' -UserName 'jsmith' -WhatIf

        Shows what would be removed for jsmith on VDA01, without removing it.

    .EXAMPLE
        PS C:\> 'VDA01', 'VDA02' | Remove-UserProfile -UserName 'jsmith' -Credential (Get-Credential)

        Removes the jsmith profile from two computers with another account, asking for confirmation each time.

    .EXAMPLE
        PS C:\> Get-UserProfile -ComputerName 'VDA01' | Where-Object -FilterScript {-not $_.Loaded -and $null -ne $_.LastUpdated -and $_.LastUpdated -lt (Get-Date).AddDays(-90)} | Remove-UserProfile

        Removes the profiles on VDA01 that are not in use and were last used more than 90 days ago.

    .INPUTS
        System.String
        System.Management.Automation.PSCustomObject

    .OUTPUTS
        None

    .NOTES
        Licensed under the MIT License; see the LICENSE file in the repository root.

    .LINK
        https://learn.microsoft.com/en-us/previous-versions/windows/desktop/usm/win32-userprofile
#>
    [CmdletBinding(DefaultParameterSetName = 'BySid', SupportsShouldProcess = $true, ConfirmImpact = 'High', PositionalBinding = $false, HelpUri = 'https://learn.microsoft.com/en-us/previous-versions/windows/desktop/usm/win32-userprofile')]
    [OutputType([void])]
    param
    (
        [Parameter(Position = 0, ValueFromPipeline = $true, ValueFromPipelineByPropertyName = $true)]
        [ValidateNotNullOrEmpty()]
        [string[]]$ComputerName = $env:COMPUTERNAME,
        [Parameter(Mandatory = $true, ParameterSetName = 'ByUserName')]
        [ValidateNotNullOrEmpty()]
        [string[]]$UserName,
        [Parameter(Mandatory = $true, ParameterSetName = 'BySid', ValueFromPipelineByPropertyName = $true)]
        [ValidatePattern('^S-1-\d+(-\d+)+$')]
        [string[]]$SID,
        [Parameter()]
        [ValidateNotNull()]
        [System.Management.Automation.PSCredential]$Credential
    )
    begin
    {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $cmdName = $PSCmdlet.MyInvocation.MyCommand.Name
        $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Information,Start $cmdName (ParameterSet: $($PSCmdlet.ParameterSetName)).")
        try
        {
            $localName = @($env:COMPUTERNAME, 'localhost', '.')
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
            $targets = if ($PSCmdlet.ParameterSetName -eq 'BySid') {$SID} else {$UserName}
            foreach ($computer in $ComputerName)
            {
                $session = $null
                # One failed computer must not stop the others, so errors in here are non-terminating
                try
                {
                    $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Information,Connecting to $computer.")
                    $sessionParams = @{ErrorAction = 'Stop'}
                    if ($null -ne $Credential)
                    {
                        $sessionParams['Credential'] = $Credential
                    }
                    # A local connection only accepts another account when it goes through WinRM
                    if ($computer -notin $localName -or $null -ne $Credential)
                    {
                        $sessionParams['ComputerName'] = $computer
                    }
                    $session = New-CimSession @sessionParams
                    $userProfiles = @(Get-CimInstance -CimSession $session -ClassName 'Win32_UserProfile' -Filter 'Special = FALSE' -ErrorAction Stop)
                    foreach ($target in $targets)
                    {
                        $found = @(foreach ($userProfile in $userProfiles)
                        {
                            $profileKey = if ($PSCmdlet.ParameterSetName -eq 'BySid') {$userProfile.SID} else {($userProfile.LocalPath -split '\\')[-1]}
                            if ($profileKey -eq $target)
                            {
                                $userProfile
                            }
                        })
                        if ($found.Count -eq 0)
                        {
                            $errorRecord = [System.Management.Automation.ErrorRecord]::new([System.Management.Automation.ItemNotFoundException]::new("No user profile matches '$target' on $computer."),'UserProfileNotFound',[System.Management.Automation.ErrorCategory]::ObjectNotFound,$target)
                            $PSCmdlet.WriteError($errorRecord)
                        }
                        foreach ($userProfile in $found)
                        {
                            $description = "$($userProfile.LocalPath) ($($userProfile.SID)) on $computer"
                            if ($userProfile.Loaded)
                            {
                                $errorRecord = [System.Management.Automation.ErrorRecord]::new([System.InvalidOperationException]::new("The user profile $description is in use. Sign the user out first."),'UserProfileInUse',[System.Management.Automation.ErrorCategory]::ResourceBusy,$target)
                                $PSCmdlet.WriteError($errorRecord)
                            }
                            elseif ($PSCmdlet.ShouldProcess($description, 'Remove user profile'))
                            {
                                try
                                {
                                    # Already confirmed above, so don't let the cmdlet ask again
                                    Remove-CimInstance -InputObject $userProfile -CimSession $session -Confirm:$false -ErrorAction Stop
                                    $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Success,Removed $description.")
                                }
                                catch
                                {
                                    $errorRecord = [System.Management.Automation.ErrorRecord]::new([System.InvalidOperationException]::new("Unable to remove the user profile ${description}: $($_.Exception.Message)", $_.Exception),'UserProfileRemoveFailed',[System.Management.Automation.ErrorCategory]::WriteError,$target)
                                    $PSCmdlet.WriteError($errorRecord)
                                }
                            }
                        }
                    }
                }
                catch
                {
                    $errorRecord = [System.Management.Automation.ErrorRecord]::new([System.InvalidOperationException]::new("Unable to process the user profiles on ${computer}: $($_.Exception.Message)", $_.Exception),'UserProfileQueryFailed',[System.Management.Automation.ErrorCategory]::NotSpecified,$computer)
                    $PSCmdlet.WriteError($errorRecord)
                }
                finally
                {
                    if ($null -ne $session)
                    {
                        # Close the session even under -WhatIf
                        Remove-CimSession -CimSession $session -WhatIf:$false -Confirm:$false -ErrorAction SilentlyContinue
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
