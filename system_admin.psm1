# =============================================================================
# ITWorks System Administration Automation Module
# File: system_admin.psm1
# Author: Salar Hashemian Esfahani
#
# Project Context:
# Developed as part of a practical assessment at TAFE SA,
# based on the ITWorks scenario in a simulated IT environment.
#
# Purpose:
# Automating Windows Server administration tasks using PowerShell.
# =============================================================================

# TASK 1: Activity Logging Function
function Write-ActivityLog {
    param (
        [Parameter(Mandatory = $true)]
        [string]$TaskDescription,

        [Parameter(Mandatory = $false)]
        [string]$LogPath = "C:\logs.txt"
    )
    try {
        $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        $logEntry = "$timestamp - $TaskDescription"
        Add-Content -Path $LogPath -Value $logEntry -ErrorAction Stop
        Write-Host "Logged: $logEntry" -ForegroundColor Green
    }
    catch {
        Write-Error "Failed to write activity log: $_"
    }
}

# TASK 2: Promote Server to Domain Controller (SHmicksandmacks.local)
function Promote-ServerToDC {
    param (
        [Parameter(Mandatory = $false)]
        [string]$DomainName = "SHmicksandmacks.local"
    )
    try {
        Write-ActivityLog -TaskDescription "Initiating Domain Controller promotion for $DomainName"
        $adminCred = Get-Credential -Message "Enter Directory Services Restore Mode (DSRM) Password"

        Write-Host "Installing Active Directory Domain Services Role..." -ForegroundColor Cyan
        Install-WindowsFeature -Name AD-Domain-Services -IncludeManagementTools -ErrorAction Stop

        Import-Module ADDSDeployment -ErrorAction Stop

        Write-Host "Promoting server to Domain Controller..." -ForegroundColor Cyan
        Install-ADDSForest `
            -CreateDnsDelegation:$false `
            -DatabasePath "C:\Windows\NTDS" `
            -DomainMode "winThreshold" `
            -DomainName $DomainName `
            -DomainNetbiosName "SHMICKSANDMACKS" `
            -ForestMode "winThreshold" `
            -InstallDns:$true `
            -LogPath "C:\Windows\NTDS" `
            -NoRebootOnCompletion:$false `
            -SysvolPath "C:\Windows\SYSVOL" `
            -Force:$true `
            -SafeModeAdministratorPassword $adminCred.Password `
            -ErrorAction Stop

        Write-ActivityLog -TaskDescription "Promoted Server to Domain Controller $DomainName"
    }
    catch {
        Write-Error "Failed to promote Server to DC: $_"
    }
}

# TASK 3: Establish Remote Session
function Connect-DomainComputer {
    param (
        [Parameter(Mandatory = $true)]
        [string]$ComputerName
    )
    try {
        Write-ActivityLog -TaskDescription "Establishing PSSession to $ComputerName"
        $cred = Get-Credential -Message "Enter Domain Admin Credentials for $ComputerName"
        Enter-PSSession -ComputerName $ComputerName -Credential $cred
    }
    catch {
        Write-Error "Failed to establish remote session: $_"
    }
}

# TASK 4: Add AD OUs & Import Users from CSV
function Add-ADOUAndUsers {
    param (
        [Parameter(Mandatory = $true)]
        [string]$CsvPath = "C:\Assessment2\users.csv"
    )
    try {
        Import-Module ActiveDirectory -ErrorAction Stop
        $usersData = Import-Csv -Path $CsvPath

        foreach ($row in $usersData) {
            $ouName = $row.OU
            $domainDN = (Get-ADDomain).DistinguishedName
            $ouDN = "OU=$ouName,$domainDN"

            # 4a: Create OU if missing
            if (-not (Get-ADOrganizationalUnit -Filter "Name -eq '$ouName'" -ErrorAction SilentlyContinue)) {
                New-ADOrganizationalUnit -Name $ouName -Path $domainDN -ProtectedFromAccidentalDeletion $true
                Write-ActivityLog -TaskDescription "Created Organizational Unit: $ouName"
            }

            # 4b: Create AD User inside OU
            $sam = $row.SamAccountName
            if (-not (Get-ADUser -Filter "SamAccountName -eq '$sam'" -ErrorAction SilentlyContinue)) {
                $securePassword = Read-Host "Enter password for $sam" -AsSecureString
                New-ADUser `
                    -Name "$($row.FirstName) $($row.LastName)" `
                    -GivenName $row.FirstName `
                    -Surname $row.LastName `
                    -SamAccountName $sam `
                    -UserPrincipalName "$sam@$((Get-ADDomain).DNSRoot)" `
                    -Path $ouDN `
                    -AccountPassword $securePassword `
                    -Enabled $true
                Write-ActivityLog -TaskDescription "Added AD User '$sam' to OU '$ouName'"
            }
        }
    }
    catch {
        Write-Error "Failed during AD OU/User creation: $_"
    }
}

# TASK 5: Join Computer to Domain with Ping Check
function Join-ClientToDomain {
    param (
        [Parameter(Mandatory = $true)]
        [string]$TargetComputer,

        [Parameter(Mandatory = $false)]
        [string]$DomainName = "SHmicksandmacks.local"
    )
    try {
        Write-Host "Testing network contactability to $TargetComputer..." -ForegroundColor Cyan
        if (Test-Connection -ComputerName $TargetComputer -Count 2 -Quiet) {
            Write-Host "Target machine '$TargetComputer' is reachable." -ForegroundColor Green
            $adminCred = Get-Credential -Message "Enter Domain Administrator Credentials"
            
            Invoke-Command -ComputerName $TargetComputer -Credential $adminCred -ScriptBlock {
                param($domain, $cred)
                Add-Computer -DomainName $domain -Credential $cred -Restart -Force
            } -ArgumentList $DomainName, $adminCred

            Write-ActivityLog -TaskDescription "Joined computer '$TargetComputer' to domain '$DomainName'"
        } else {
            throw "Target computer '$TargetComputer' is not contactable over the network."
        }
    }
    catch {
        Write-Error "Failed to join computer to domain: $_"
    }
}

# TASK 6: Configure DHCP Scope 10.1.1.0/24
function Configure-DHCPServer {
    param (
        [Parameter(Mandatory = $false)]
        [string]$ScopeID = "10.1.1.0",

        [Parameter(Mandatory = $false)]
        [string]$SubnetMask = "255.255.255.0",

        [Parameter(Mandatory = $false)]
        [string]$StartIP = "10.1.1.10",

        [Parameter(Mandatory = $false)]
        [string]$EndIP = "10.1.1.200"
    )
    try {
        if (-not (Get-WindowsFeature -Name DHCP).Installed) {
            Install-WindowsFeature -Name DHCP -IncludeManagementTools -ErrorAction Stop
            Write-ActivityLog -TaskDescription "Installed DHCP Server Role"
        }

        Add-DhcpServerInDC -ErrorAction SilentlyContinue

        if (-not (Get-DhcpServerv4Scope -ScopeId $ScopeID -ErrorAction SilentlyContinue)) {
            Add-DhcpServerv4Scope `
                -Name "MickAndMacks-DHCP" `
                -StartRange $StartIP `
                -EndRange $EndIP `
                -SubnetMask $SubnetMask `
                -State Active `
                -ErrorAction Stop
            
            Set-DhcpServerv4OptionValue -ScopeId $ScopeID -Router "10.1.1.1" -DnsDomain "SHmicksandmacks.local"
            Write-ActivityLog -TaskDescription "Configured DHCP Scope $ScopeID/24 ($StartIP - $EndIP)"
        }

        Get-DhcpServerv4Scope
    }
    catch {
        Write-Error "Failed to configure DHCP service: $_"
    }
}

# TASK 7: Top 10 Event Log System Errors
function Get-TopTenSystemErrors {
    param (
        [Parameter(Mandatory = $false)]
        [string]$TargetIP = "localhost",

        [Parameter(Mandatory = $false)]
        [string]$OutputPath = "C:\myLogs\toptenerrors.txt"
    )
    try {
        if (-not (Test-Path "C:\myLogs")) {
            New-Item -ItemType Directory -Path "C:\myLogs" -Force
        }

        $errors = Get-WinEvent -ComputerName $TargetIP -FilterHashtable @{
            LogName = 'System'
            Level   = 2
        } -MaxEvents 10 -ErrorAction Stop

        $errors | Format-Table -AutoSize | Out-File -FilePath $OutputPath
        Write-ActivityLog -TaskDescription "Exported Top 10 System Errors from $TargetIP to $OutputPath"
    }
    catch {
        Write-Error "Failed to retrieve system errors: $_"
    }
}

# TASK 8: Scheduled Disk Cleanup Task (6:00 AM Daily)
function Register-DiskCleanupTask {
    param (
        [Parameter(Mandatory = $false)]
        [string]$TargetIP = "localhost"
    )
    try {
        $action = New-ScheduledTaskAction -Execute "cleanmgr.exe" -Argument "/sagerun:1"
        $trigger = New-ScheduledTaskTrigger -Daily -At "06:00AM"
        $principal = New-ScheduledTaskPrincipal -UserId "NT AUTHORITY\SYSTEM" -LogonType ServiceAccount -RunLevel Highest

        if ($TargetIP -eq "localhost" -or $TargetIP -eq "127.0.0.1") {
            Register-ScheduledTask -TaskName "DailyDiskCleanup" -Action $action -Trigger $trigger -Principal $principal -Force
        } else {
            $cimSession = New-CimSession -ComputerName $TargetIP
            Register-ScheduledTask -TaskName "DailyDiskCleanup" -Action $action -Trigger $trigger -Principal $principal -CimSession $cimSession -Force
            Remove-CimSession $cimSession
        }

        Write-ActivityLog -TaskDescription "Registered Daily Disk Cleanup Scheduled Task (6:00 AM) on $TargetIP"
    }
    catch {
        Write-Error "Failed to register scheduled task: $_"
    }
}

# TASK 9: Deploy GPO Mapped Drive (S: Drive)
function Set-MapDriveGPO {
    param (
        [Parameter(Mandatory = $false)]
        [string]$GPOName = "Map_Shared_Drive_S",

        [Parameter(Mandatory = $false)]
        [string]$SharePath = "\\localhost\mickandmacks_share"
    )
    try {
        Import-Module GroupPolicy -ErrorAction Stop

        if (-not (Get-GPO -Name $GPOName -ErrorAction SilentlyContinue)) {
            $gpo = New-GPO -Name $GPOName
            $domainDN = (Get-ADDomain).DistinguishedName
            New-GPLink -Name $GPOName -Target $domainDN -LinkEnabled Yes

            Set-GPRegistryValue `
                -Name $GPOName `
                -Key "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\MountPoints2\S" `
                -ValueName "RemotePath" `
                -Type String `
                -Value $SharePath

            Write-ActivityLog -TaskDescription "Created GPO '$GPOName' mapping drive S: to $SharePath"
        }
    }
    catch {
        Write-Error "Failed to deploy Mapped Drive GPO: $_"
    }
}

Export-ModuleMember -Function `
    Write-ActivityLog, `
    Promote-ServerToDC, `
    Connect-DomainComputer, `
    Add-ADOUAndUsers, `
    Join-ClientToDomain, `
    Configure-DHCPServer, `
    Get-TopTenSystemErrors, `
    Register-DiskCleanupTask, `
    Set-MapDriveGPO
# Comment for Tasks 1-3 
# Comment for Tasks 4-5 
# Comment for Tasks 4-5 
# Comment for Tasks 6-8 
