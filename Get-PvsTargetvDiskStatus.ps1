function Get-PvsTargetvDiskStatus
{
<#
    .SYNOPSIS
        Reports the virtual disk, write cache, boot statistics and uptime of Citrix Provisioning (PVS) target devices.

    .DESCRIPTION
        Connects to each target device and reports which virtual disk it is running, whether that disk is read-only or read/write, how much write cache it is using, how its last boot performed, which PVS server it is streaming from, and how long it has been up. 
        Use it to find targets on the wrong disk or version, with a large write cache, or overdue for a restart. The function only reads information and changes nothing on the target device. 
        The information comes from the PVS_VDisk and PVS_Target objects installed with the PVS target device software, plus Windows for the boot time, memory use and cache file size. 
        All queries for a computer share one CIM session. Remote computers are queried over WinRM and need administrator rights. The local computer is queried without WinRM.
        Returns one object per computer. A computer that can't be read writes a non-terminating error and still returns an object, with Status set to Failed, so the rest still run.

    .PARAMETER ComputerName
        One or more target devices to query. Defaults to the local computer.

    .EXAMPLE
        PS C:\> Get-PvsTargetvDiskStatus -ComputerName 'ctxpvs001.domain.sfx'

        Gets the virtual disk status of one target device.

    .EXAMPLE
        PS C:\> Get-Content -Path '.\targets.txt' | Get-PvsTargetvDiskStatus | Export-Csv -Path '.\pvs-status.csv' -NoTypeInformation

        Queries every computer in the list and saves the results. Every row has the same columns, including failed computers.

    .INPUTS
        System.String

    .OUTPUTS
        System.Management.Automation.PSCustomObject (PVS_Target_Status)
        One object per computer, with these properties:

        ComputerName        Text      Name of the target device, as you entered it.
        LastBootTime        DateTime  When Windows last started, in the time zone of the computer running this function.
        Uptime              TimeSpan  Time since the last boot, shown as days.hours:minutes:seconds. 1.02:30:00 is 1 day, 2 hours and 30 minutes. The days part is left out when it is under a day.
        BootFrom            Text      What the device booted from, for example vDisk.
        VirtualDisk         Text      File name of the virtual disk in use, for example W11.vhdx.
        Mode                Text      ReadOnly when a write cache is in use, or ReadWrite when the cache type is None.
        RamCacheMB          Number    Estimated RAM cache in use, in whole MB. N/A when Mode is ReadWrite.
        CacheType           Text      Write cache type, for example Device RAM with overflow on local hard drive.
        CacheSizeMB         Number    Configured size of the write cache volume, in MB.
        CacheUsedMB         Number    Size of the vdiskdif.vhdx overflow file, in whole MB. N/A when Mode is ReadWrite, and empty when the file isn't found.
        CacheDrive          Text      Drive letter of the write cache volume. Read from the registry when the target software does not report it.
        BootTimeInSec       Number    Seconds the operating system took to boot.
        BootRetryCount      Number    Number of retries during boot.
        BootBytesReadMB     Number    Data read during boot, in MB.
        BootBytesWrittenMB  Number    Data written during boot, in MB.
        ServerAddress       Text      IP address of the PVS server streaming the virtual disk, as reported by the target software.
        ServerPort          Number    Port of the PVS server streaming the virtual disk.
        Version             Text      Version of the PVS target device software.
        Status              Text      Success, or Failed when the computer could not be read completely. Properties that could not be read are empty.

    .NOTES
        Licensed under the MIT License; see the LICENSE file in the repository root.
        RamCacheMB is the nonpaged pool of the whole system, so treat it as an estimate of the PVS RAM cache and not an exact figure.

    .LINK
        https://docs.citrix.com/en-us/provisioning/current-release/configure/configure-targets.html
#>
    [CmdletBinding(PositionalBinding = $false, HelpUri = 'https://docs.citrix.com/en-us/provisioning/current-release/configure/configure-targets.html')]
    [OutputType([pscustomobject])]
    param
    (
        [Parameter(Position = 0, ValueFromPipeline = $true, ValueFromPipelineByPropertyName = $true)]
        [Alias('DNSName', 'DNSHostName')]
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
            $pvsNamespace = 'root\citrix\pvs'
            $localName = @($env:COMPUTERNAME, 'localhost', '.')
            $registryArguments = @{
                hDefKey     = [uint32]2147483650
                sSubKeyName = 'SYSTEM\CurrentControlSet\Services\bnistack\PvsAgent'
                sValueName  = 'WriteCacheDrive'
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
            foreach ($computer in $ComputerName)
            {
                $session = $null
                $result = [ordered]@{
                    ComputerName = $computer
                    LastBootTime = $null
                    Uptime = $null
                    BootFrom = $null
                    VirtualDisk = $null
                    Mode = $null
                    RamCacheMB = $null
                    CacheType = $null
                    CacheSizeMB = $null
                    CacheUsedMB = $null
                    CacheDrive = $null
                    BootTimeInSec = $null
                    BootRetryCount = $null
                    BootBytesReadMB = $null
                    BootBytesWrittenMB = $null
                    ServerAddress = $null
                    ServerPort = $null
                    Version = $null
                    Status = 'Failed'
                }
                # One failed computer must not stop the others, so errors in here are non-terminating
                try
                {
                    $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Information,Connecting to $computer.")
                    $sessionParams = @{ErrorAction = 'Stop'}
                    if ($computer -notin $localName)
                    {
                        $sessionParams['ComputerName'] = $computer
                    }
                    $session = New-CimSession @sessionParams
                    $os = Get-CimInstance -CimSession $session -ClassName 'Win32_OperatingSystem' -Property 'LastBootUpTime', 'LocalDateTime' -ErrorAction Stop
                    $result['LastBootTime'] = $os.LastBootUpTime
                    $result['Uptime'] = $os.LocalDateTime - $os.LastBootUpTime
                    $vDisk = Get-CimInstance -CimSession $session -Namespace $pvsNamespace -ClassName 'PVS_VDisk' -ErrorAction Stop | Select-Object -First 1
                    if ($null -eq $vDisk)
                    {
                        $errorRecord = [System.Management.Automation.ErrorRecord]::new([System.InvalidOperationException]::new("$computer returned no PVS virtual disk. It may not be a PVS target device."),'VirtualDiskNotFound',[System.Management.Automation.ErrorCategory]::ObjectNotFound,$computer)
                        $PSCmdlet.WriteError($errorRecord)
                    }
                    else
                    {
                        $isReadWrite = $vDisk.Write_Cache_Type -match 'None'
                        $result['BootFrom'] = $vDisk.Boot_From
                        $result['VirtualDisk'] = $vDisk.VDisk_Name
                        $result['Mode'] = if ($isReadWrite) {'ReadWrite'} else {'ReadOnly'}
                        $result['CacheType'] = $vDisk.Write_Cache_Type
                        $result['CacheSizeMB'] = $vDisk.Write_Cache_Volume_Size
                        $result['CacheDrive'] = $vDisk.Write_Cache_Volume_Drive_Letter
                        $target = Get-CimInstance -CimSession $session -Namespace $pvsNamespace -ClassName 'PVS_Target' -ErrorAction Stop | Select-Object -First 1
                        $result['Version'] = $target.Target_Software_Version
                        $result['BootTimeInSec'] = $target.Boot_Time_In_Sec
                        $result['BootRetryCount'] = $target.Boot_Retry_Count
                        $result['BootBytesReadMB'] = $target.Boot_Bytes_Read_MB
                        # Citrix documents this property as Boot_Retry_Written_MB, so accept the Boot_Bytes_Written_MB spelling too
                        $result['BootBytesWrittenMB'] = if ($null -ne $target.Boot_Retry_Written_MB) {$target.Boot_Retry_Written_MB} else {$target.Boot_Bytes_Written_MB}
                        $result['ServerAddress'] = $target.Server_Address
                        $result['ServerPort'] = $target.Server_Port
                        if ($isReadWrite)
                        {
                            # A read/write disk has no write cache
                            $result['RamCacheMB'] = 'N/A'
                            $result['CacheUsedMB'] = 'N/A'
                        }
                        else
                        {
                            $memory = Get-CimInstance -CimSession $session -ClassName 'Win32_PerfRawData_PerfOS_Memory' -Property 'PoolNonpagedBytes' -ErrorAction Stop
                            $result['RamCacheMB'] = [int][Math]::Round($memory.PoolNonpagedBytes / 1MB)
                            # Older target software may not report the drive letter, so fall back to the registry
                            $cacheDrive = $vDisk.Write_Cache_Volume_Drive_Letter
                            if ($cacheDrive -notmatch '^[A-Za-z]')
                            {
                                $cacheDrive = (Invoke-CimMethod -CimSession $session -Namespace 'root\default' -ClassName 'StdRegProv' -MethodName 'GetStringValue' -Arguments $registryArguments -ErrorAction Stop).sValue
                            }
                            # CacheUsedMB stays empty when there is no overflow file, so it can't be mistaken for zero
                            if ($cacheDrive -match '^[A-Za-z]')
                            {
                                $result['CacheDrive'] = $cacheDrive
                                $cacheFile = Get-CimInstance -CimSession $session -ClassName 'CIM_DataFile' -Filter "Name='$($cacheDrive.Substring(0, 1)):\\vdiskdif.vhdx'" -ErrorAction Stop
                                if ($null -ne $cacheFile)
                                {
                                    $result['CacheUsedMB'] = [int][Math]::Round($cacheFile.FileSize / 1MB)
                                }
                            }
                        }
                        $result['Status'] = 'Success'
                        $PSCmdlet.WriteVerbose("$([DateTime]::Now.ToString('yyyy-MM-dd hh:mm:ss tt zzz')),$cmdName,Success,Read the virtual disk status of $computer.")
                    }
                }
                catch
                {
                    $errorRecord = [System.Management.Automation.ErrorRecord]::new([System.InvalidOperationException]::new("Unable to read the virtual disk status of ${computer}: $($_.Exception.Message)", $_.Exception),'TargetDeviceQueryFailed',[System.Management.Automation.ErrorCategory]::ReadError,$computer)
                    $PSCmdlet.WriteError($errorRecord)
                }
                finally
                {
                    if ($null -ne $session)
                    {
                        Remove-CimSession -CimSession $session -ErrorAction SilentlyContinue
                    }
                }
                $psObject = [pscustomobject]$result
                $psObject.PSObject.TypeNames.Insert(0, 'PVS_Target_Status')
                $PSCmdlet.WriteObject($psObject)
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
