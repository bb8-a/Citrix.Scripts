function Dismount-UserProfile
{
<#
    .SYNOPSIS
        Unloads user profiles that are in use, by signing out the user and, with -Force, stopping what is left.

    .DESCRIPTION
        A profile stays loaded while anything runs as its user, and a loaded profile can't be removed. The function works in two steps:
        1. It signs out the user's disconnected sessions and waits for Windows to unload the profile.
        2. If the profile is still loaded, it reports the processes that are holding it. With -Force it stops them, and stops a service through the service manager instead of ending its process.
        Without -Force, a user with an active session is left alone. With -Force, active sessions are signed out too. The user loses any unsaved work.
        It never signs out a session that belongs to someone else, and refuses system profiles and the account you are running as.
        It asks for confirmation before each step, also with -Force. Use -WhatIf to see what would happen, or -Confirm:$false to skip the questions.
        Remote computers are reached with PowerShell remoting over WinRM and need administrator rights. Run it elevated on the local computer.

    .PARAMETER ComputerName
        One or more computers to unload the profiles on. Defaults to the local computer.

    .PARAMETER UserName
        One or more profile folder names, for example jsmith or jsmith.DOMAIN. The name must match exactly, and wildcards are not supported.

    .PARAMETER SID
        One or more security identifiers of the profile owners. Used automatically when you pipe in objects from Get-UserProfile.

    .PARAMETER Credential
        Account to connect with. Defaults to the current user.

    .PARAMETER TimeoutSeconds
        How long to wait for the profile to unload after each step. Defaults to 60 seconds.

    .PARAMETER Force
        Also signs out active sessions, and stops the processes and services that keep the profile loaded after the sign-out.

    .EXAMPLE
        PS C:\> Dismount-UserProfile -ComputerName 'VDA01' -UserName 'jsmith'

        Signs out the disconnected sessions of jsmith on VDA01 and waits for the profile to unload.

    .EXAMPLE
        PS C:\> Dismount-UserProfile -ComputerName 'VDA01' -UserName 'jsmith' -Force -WhatIf

        Shows which sessions would be signed out and which processes would be stopped, without doing it.

    .EXAMPLE
        PS C:\> Dismount-UserProfile -ComputerName 'VDA01' -UserName 'jsmith' | Remove-UserProfile

        Unloads the profile and then removes it. Remove-UserProfile refuses the profile if it is still loaded.

    .INPUTS
        System.String
        System.Management.Automation.PSCustomObject

    .OUTPUTS
        System.Management.Automation.PSCustomObject
        One object per user profile, with these properties:

        ComputerName       Text     Name of the computer, as you entered it.
        UserName           Text     Name of the profile folder.
        LocalPath          Text     Path of the profile folder on the computer.
        SID                Text     Security identifier of the profile owner.
        Loaded             Boolean  True when the profile is still in use.
        SessionsSignedOut  Number   Number of sessions signed out.
        ProcessesStopped   Number   Number of processes and services stopped.

    .NOTES
        Licensed under the MIT License; see the LICENSE file in the repository root.
        A stopped service can start again at the next restart or through its recovery settings. Change or disable it if the profile must stay unloaded.

    .LINK
        https://learn.microsoft.com/en-us/previous-versions/windows/desktop/usm/win32-userprofile
#>
    [CmdletBinding(DefaultParameterSetName = 'BySid', SupportsShouldProcess = $true, ConfirmImpact = 'High', PositionalBinding = $false, HelpUri = 'https://learn.microsoft.com/en-us/previous-versions/windows/desktop/usm/win32-userprofile')]
    [OutputType([System.Management.Automation.PSCustomObject])]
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
        [System.Management.Automation.PSCredential]$Credential,
        [Parameter()]
        [ValidateRange(5, 600)]
        [int]$TimeoutSeconds = 60,
        [Parameter()]
        [switch]$Force
    )
    begin
    {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $cmdName = $PSCmdlet.MyInvocation.MyCommand.Name
        $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Information,Start $cmdName (ParameterSet: $($PSCmdlet.ParameterSetName)).")
        try
        {
            $timeout = [TimeSpan]::FromSeconds($TimeoutSeconds)
            $localName = @($env:COMPUTERNAME, 'localhost', '.')
            # The scriptblocks below run on the target computer and return flat objects, because remoting flattens nested ones
            $getProfile = {
                $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
                $isAdmin = ([System.Security.Principal.WindowsPrincipal]$identity).IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
                foreach ($item in @(Get-CimInstance -ClassName 'Win32_UserProfile' -Filter 'Special = FALSE' -ErrorAction Stop))
                {
                    [pscustomobject]@{LocalPath = $item.LocalPath; SID = $item.SID; Loaded = $item.Loaded; IsCaller = $item.SID -eq $identity.User.Value; IsAdmin = $isAdmin}
                }
            }
            $getLoaded = {
                param($Sid)
                [bool](Get-CimInstance -ClassName 'Win32_UserProfile' -Filter "SID = '$Sid'" -ErrorAction Stop).Loaded
            }
            $getProcess = {
                param($Sid)
                $ErrorActionPreference = 'Continue'
                # A disconnected session has no session name in quser, which holds in every display language
                $sessions = @{}
                if (Get-Command -Name 'quser' -ErrorAction SilentlyContinue)
                {
                    foreach ($line in @(quser 2>$null))
                    {
                        if ($line -match '^[ >]?(?<User>\S+)\s+(?:(?<Name>\S+)\s+)?(?<Id>\d+)\s+\S+')
                        {
                            $sessions[[int]$Matches['Id']] = @{User = $Matches['User']; State = if ($Matches['Name']) {'Active'} else {'Disconnected'}}
                        }
                    }
                }
                foreach ($process in @(Get-CimInstance -ClassName 'Win32_Process' -ErrorAction Stop))
                {
                    $owner = Invoke-CimMethod -InputObject $process -MethodName 'GetOwnerSid' -ErrorAction SilentlyContinue
                    if ($owner.Sid -eq $Sid)
                    {
                        $sessionId = [int]$process.SessionId
                        $session = $sessions[$sessionId]
                        $account = (Invoke-CimMethod -InputObject $process -MethodName 'GetOwner' -ErrorAction SilentlyContinue).User
                        # A process started with "run as" can sit in another user's session, which must not be signed out
                        $state = if ($sessionId -eq 0) {'Service'} elseif ($null -eq $session) {'Unknown'} elseif ($session.User -ne $account) {'OtherUser'} else {$session.State}
                        [pscustomobject]@{ProcessId = [int]$process.ProcessId; Name = $process.Name; SessionId = $sessionId; SessionState = $state}
                    }
                }
            }
            $signOut = {
                param($Id)
                $ErrorActionPreference = 'Continue'
                $null = logoff $Id 2>&1
                $LASTEXITCODE
            }
            $stopProcess = {
                param($Sid, $Id)
                # Check the owner again, because Windows can reuse a process ID
                $process = Get-CimInstance -ClassName 'Win32_Process' -Filter "ProcessId = $Id" -ErrorAction Stop
                if ($null -ne $process -and (Invoke-CimMethod -InputObject $process -MethodName 'GetOwnerSid' -ErrorAction SilentlyContinue).Sid -eq $Sid)
                {
                    $services = @(Get-CimInstance -ClassName 'Win32_Service' -Filter "ProcessId = $Id" -ErrorAction Stop)
                    if ($services.Count -gt 0)
                    {
                        Stop-Service -Name $services.Name -Confirm:$false -ErrorAction Stop
                    }
                    else
                    {
                        Stop-Process -Id $Id -Force -Confirm:$false -ErrorAction Stop
                    }
                    $true
                }
            }
            # Runs a scriptblock on the target, through the remote session when there is one
            $invoke = {
                param([scriptblock]$Block, [object[]]$Arguments = @())
                if ($null -ne $session)
                {
                    Invoke-Command -Session $session -ScriptBlock $Block -ArgumentList $Arguments -ErrorAction Stop
                }
                else
                {
                    & $Block @Arguments
                }
            }
            # Waits until the profile is unloaded or the timeout passes, and returns whether it is still loaded
            $waitUnload = {
                param([string]$TargetSid)
                $deadline = [DateTime]::UtcNow.Add($timeout)
                do
                {
                    Start-Sleep -Seconds 2
                    $stillLoaded = & $invoke -Block $getLoaded -Arguments @($TargetSid)
                }
                while ($stillLoaded -and [DateTime]::UtcNow -lt $deadline)
                [bool]$stillLoaded
            }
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
                    if ($computer -notin $localName -or $null -ne $Credential)
                    {
                        $sessionParams = @{ComputerName = $computer; ErrorAction = 'Stop'}
                        if ($null -ne $Credential)
                        {
                            $sessionParams['Credential'] = $Credential
                        }
                        $session = New-PSSession @sessionParams
                    }
                    $userProfiles = @(& $invoke -Block $getProfile)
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
                            $loaded = [bool]$userProfile.Loaded
                            $signedOut = 0
                            $stopped = 0
                            $problem = $null
                            $declined = $false
                            if ($loaded -and $userProfile.IsCaller)
                            {
                                $problem = 'It belongs to the account you are running as. Use a different administrator account.'
                            }
                            elseif ($loaded -and -not $userProfile.IsAdmin)
                            {
                                $problem = 'Administrator rights are needed. Run PowerShell as administrator.'
                            }
                            elseif ($loaded)
                            {
                                # Step 1: sign out the user's own sessions
                                $states = if ($Force) {@('Disconnected', 'Active')} else {@('Disconnected')}
                                $processes = @(& $invoke -Block $getProcess -Arguments @($userProfile.SID))
                                $inUse = @($processes | Where-Object -FilterScript {$_.SessionState -in @('Active', 'Unknown')})
                                if ($inUse.Count -gt 0 -and -not $Force)
                                {
                                    $problem = "The user has an active session, or its state could not be read (session $(@($inUse.SessionId | Sort-Object -Unique) -join ', ')). Ask the user to sign out, or use -Force."
                                }
                                else
                                {
                                    $sessionIds = @(($processes | Where-Object -FilterScript {$_.SessionState -in $states}).SessionId | Sort-Object -Unique)
                                    if ($sessionIds.Count -gt 0)
                                    {
                                        $labels = foreach ($sessionId in $sessionIds)
                                        {
                                            "$sessionId ($(($processes | Where-Object -FilterScript {$_.SessionId -eq $sessionId} | Select-Object -First 1).SessionState))"
                                        }
                                        if ($PSCmdlet.ShouldProcess($description, "Sign out session $($labels -join ', '), unsaved work is lost"))
                                        {
                                            # The user may have reconnected while the question was open, so check again
                                            $current = @(& $invoke -Block $getProcess -Arguments @($userProfile.SID))
                                            foreach ($sessionId in $sessionIds)
                                            {
                                                $match = $current | Where-Object -FilterScript {$_.SessionId -eq $sessionId -and $_.SessionState -in $states} | Select-Object -First 1
                                                if ($null -eq $match)
                                                {
                                                    $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Information,Session $sessionId on $computer changed, so it was not signed out.")
                                                }
                                                elseif ((& $invoke -Block $signOut -Arguments @($sessionId)) -eq 0)
                                                {
                                                    $signedOut++
                                                    $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Success,Signed out session $sessionId on $computer.")
                                                }
                                                else
                                                {
                                                    $errorRecord = [System.Management.Automation.ErrorRecord]::new([System.InvalidOperationException]::new("Unable to sign out session $sessionId on $computer."),'SignOutFailed',[System.Management.Automation.ErrorCategory]::InvalidResult,$sessionId)
                                                    $PSCmdlet.WriteError($errorRecord)
                                                }
                                            }
                                            $loaded = & $waitUnload -TargetSid $userProfile.SID
                                        }
                                        else
                                        {
                                            $declined = $true
                                        }
                                    }
                                    # Step 2: deal with what is left. A declined sign-out stops here, but -WhatIf goes on to show this step too
                                    if ($loaded -and (-not $declined -or ($WhatIfPreference -and $Force)))
                                    {
                                        $processes = @(& $invoke -Block $getProcess -Arguments @($userProfile.SID))
                                        $names = @($processes | ForEach-Object -Process {"$($_.Name) [$($_.ProcessId)]"}) -join ', '
                                        if ($processes.Count -gt 0 -and -not $Force)
                                        {
                                            $problem = "These processes still run as the user: $names. Use -Force to stop them."
                                        }
                                        elseif ($processes.Count -gt 0)
                                        {
                                            if ($PSCmdlet.ShouldProcess($description, "Stop $($processes.Count) processes: $names"))
                                            {
                                                foreach ($process in $processes)
                                                {
                                                    try
                                                    {
                                                        if (& $invoke -Block $stopProcess -Arguments @($userProfile.SID, $process.ProcessId))
                                                        {
                                                            $stopped++
                                                            $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Success,Stopped $($process.Name) [$($process.ProcessId)] on $computer.")
                                                        }
                                                    }
                                                    catch
                                                    {
                                                        $errorRecord = [System.Management.Automation.ErrorRecord]::new([System.InvalidOperationException]::new("Unable to stop $($process.Name) [$($process.ProcessId)] on ${computer}: $($_.Exception.Message)", $_.Exception),'ProcessStopFailed',[System.Management.Automation.ErrorCategory]::CloseError,$process.ProcessId)
                                                        $PSCmdlet.WriteError($errorRecord)
                                                    }
                                                }
                                                $loaded = & $waitUnload -TargetSid $userProfile.SID
                                                if ($loaded)
                                                {
                                                    $problem = 'It is still loaded after stopping the processes. Check whether something restarted them, or restart the computer.'
                                                }
                                            }
                                        }
                                        else
                                        {
                                            $problem = 'Nothing runs as the user, so something else holds the registry open, such as antivirus or a monitoring agent. Restart the computer.'
                                        }
                                    }
                                }
                            }
                            if ($null -ne $problem)
                            {
                                $errorRecord = [System.Management.Automation.ErrorRecord]::new([System.InvalidOperationException]::new("The user profile $description was not unloaded. $problem"),'UserProfileStillLoaded',[System.Management.Automation.ErrorCategory]::ResourceBusy,$target)
                                $PSCmdlet.WriteError($errorRecord)
                            }
                            elseif (-not $loaded)
                            {
                                $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Success,$description is not loaded.")
                            }
                            $PSCmdlet.WriteObject([pscustomobject]@{
                                ComputerName = $computer
                                UserName = ($userProfile.LocalPath -split '\\')[-1]
                                LocalPath = $userProfile.LocalPath
                                SID = $userProfile.SID
                                Loaded = $loaded
                                SessionsSignedOut = $signedOut
                                ProcessesStopped = $stopped
                            })
                        }
                    }
                }
                catch
                {
                    $errorRecord = [System.Management.Automation.ErrorRecord]::new([System.InvalidOperationException]::new("Unable to process the user profiles on ${computer}: $($_.Exception.Message)", $_.Exception),'UserProfileUnloadFailed',[System.Management.Automation.ErrorCategory]::NotSpecified,$computer)
                    $PSCmdlet.WriteError($errorRecord)
                }
                finally
                {
                    if ($null -ne $session)
                    {
                        # Close the session even under -WhatIf
                        Remove-PSSession -Session $session -WhatIf:$false -Confirm:$false -ErrorAction SilentlyContinue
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
