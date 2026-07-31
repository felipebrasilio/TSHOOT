<#
.SYNOPSIS
    Tshoot de Rede - Ferramenta Profissional de Diagnostico de Rede para Windows.
.DESCRIPTION
    Ferramenta corporativa em PowerShell 5.1+ projetada para equipes de Service Desk N1, N2 e Infraestrutura.
    Realiza troubleshooting completo de conectividade com timeouts ultra-rapidos (1s), identifica erros exatos,
    captura telas de FileServer.png e PrintServer.png SOMENTE QUANDO ACESSIVEIS (pula a captura se inacessivel),
    e gera o relatorio unico Tshoot_<HOSTNAME>.txt.
.PARAMETER DataFile
    Caminho do servidor de arquivos para teste. Se nao informado, utiliza o valor configurado no TshootConfig.json.
.PARAMETER PrintServer
    Caminho do servidor de impressao para teste. Se nao informado, utiliza o valor configurado no TshootConfig.json.
.PARAMETER NoOpen
    Evita abrir automaticamente o Windows Explorer e capturar prints ao testar compartilhamentos.
.PARAMETER Silent
    Modo silencioso. Suprime saidas no console.
.PARAMETER NoColor
    Desativa mensagens coloridas no console.
.PARAMETER OutputPath
    Diretorio de destino dos arquivos. Padrao: Pasta de origem do script.
.EXAMPLE
    .\TshootProHSP.ps1
.EXAMPLE
    .\TshootProHSP.ps1 -DataFile "\\servidor01\dados" -PrintServer "\\servidor01"
.NOTES
    Versao: 1.8.0
    Autor: HSP Infrastructure & Network Team
    Compatibilidade: Windows 10 / Windows 11 / PowerShell 5.1 / PowerShell 7+
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$DataFile,

    [Parameter(Mandatory = $false)]
    [string]$PrintServer,

    [Parameter(Mandatory = $false)]
    [switch]$NoOpen,

    [Parameter(Mandatory = $false)]
    [switch]$Silent,

    [Parameter(Mandatory = $false)]
    [switch]$NoColor,

    [Parameter(Mandatory = $false)]
    [string]$OutputPath
)

# ==============================================================================
# CONFIGURACOES GERAIS E CONSTANTES
# ==============================================================================
$Script:Version      = "1.8.0"
$Script:ToolName     = "Tshoot de Rede"
$Script:StartTime    = Get-Date
$Script:Timestamp    = $Script:StartTime.ToString("yyyyMMdd_HHmmss")
$Script:Computer     = $env:COMPUTERNAME
$Script:User         = $env:USERNAME
$Script:Domain       = $env:USERDOMAIN
$Script:BaseFileName = "Tshoot_${Script:Computer}"
$Script:ScriptDir    = Split-Path -Parent $MyInvocation.MyCommand.Path

if (-not $Script:ScriptDir) {
    $Script:ScriptDir = Get-Location
}

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $OutputPath = $Script:ScriptDir
}

$Script:ConfigFile = Join-Path -Path $Script:ScriptDir -ChildPath "TshootConfig.json"

if (-not (Test-Path -Path $OutputPath)) {
    New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
}

# Limpeza de capturas antigas residuais no inicio do teste
$oldFileServerPng  = Join-Path -Path $OutputPath -ChildPath "FileServer.png"
$oldPrintServerPng = Join-Path -Path $OutputPath -ChildPath "PrintServer.png"
if (Test-Path -Path $oldFileServerPng)  { Remove-Item -Path $oldFileServerPng -Force -ErrorAction SilentlyContinue }
if (Test-Path -Path $oldPrintServerPng) { Remove-Item -Path $oldPrintServerPng -Force -ErrorAction SilentlyContinue }

# Carregar Assemblies do .NET para Captura de Tela (Print Screen)
try {
    Add-Type -AssemblyName System.Drawing -ErrorAction SilentlyContinue
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
} catch {}

# ==============================================================================
# FUNCOES AUXILIARES DE INTERFACE, SOCKETS E PRINT SCREEN
# ==============================================================================

function Write-TshootColor {
    param(
        [string]$Text,
        [string]$Type = "INFO"
    )

    if ($Silent) { return }

    $fgColor = switch ($Type.ToUpper()) {
        "OK"     { [ConsoleColor]::Green }
        "WARN"   { [ConsoleColor]::Yellow }
        "ERROR"  { [ConsoleColor]::Red }
        "INFO"   { [ConsoleColor]::Cyan }
        "HEADER" { [ConsoleColor]::Magenta }
        default  { [ConsoleColor]::White }
    }

    if ($NoColor) {
        Write-Host $Text
    } else {
        Write-Host $Text -ForegroundColor $fgColor
    }
}

function Save-ScreenCapture {
    param(
        [string]$FilePath
    )
    try {
        Start-Sleep -Milliseconds 1500
        $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $bitmap = [System.Drawing.Bitmap]::new($bounds.Width, $bounds.Height)
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
        $bitmap.Save($FilePath, [System.Drawing.Imaging.ImageFormat]::Png)
        $graphics.Dispose()
        $bitmap.Dispose()
        Write-TshootColor -Text "[+] Print Screen salvo com sucesso: $FilePath" -Type "OK"
    } catch {
        Write-TshootColor -Text "[!] Nao foi possivel tirar o Print Screen: $($_.Exception.Message)" -Type "WARN"
    }
}

function Test-TcpPortFast {
    param(
        [string]$ComputerName,
        [int]$Port,
        [int]$TimeoutMS = 1000
    )
    if ([string]::IsNullOrWhiteSpace($ComputerName)) { return $false }
    try {
        $client = [System.Net.Sockets.TcpClient]::new()
        $asyncResult = $client.BeginConnect($ComputerName, $Port, $null, $null)
        $waitHandle = $asyncResult.AsyncWaitHandle
        $connected = $waitHandle.WaitOne($TimeoutMS, $false)
        if ($connected) {
            $client.EndConnect($asyncResult)
            $client.Close()
            return $true
        } else {
            $client.Close()
            return $false
        }
    } catch {
        return $false
    }
}

# ==============================================================================
# GERENCIAMENTO DE SERVIDORES ALVO
# ==============================================================================

function Resolve-TargetServers {
    $selectedDataFile = "\\datafile-hsp.hsp.local\File_Server"
    $selectedPrintServer = "\\printserver-hsp.hsp.local"

    if (Test-Path $Script:ConfigFile) {
        try {
            $jsonConfig = Get-Content -Path $Script:ConfigFile -Raw -Encoding utf8 -ErrorAction Stop | ConvertFrom-Json
            if ($jsonConfig.DataFile) { $selectedDataFile = $jsonConfig.DataFile }
            if ($jsonConfig.PrintServer) { $selectedPrintServer = $jsonConfig.PrintServer }
            
            if ($jsonConfig.Units -and $jsonConfig.DefaultUnit -and $jsonConfig.Units.$($jsonConfig.DefaultUnit)) {
                $unitObj = $jsonConfig.Units.$($jsonConfig.DefaultUnit)
                if ($unitObj.DataFile) { $selectedDataFile = $unitObj.DataFile }
                if ($unitObj.PrintServer) { $selectedPrintServer = $unitObj.PrintServer }
            }
        } catch {}
    }

    if ($DataFile) { $selectedDataFile = $DataFile }
    if ($PrintServer) { $selectedPrintServer = $PrintServer }

    return [PSCustomObject]@{
        DataFile    = $selectedDataFile
        PrintServer = $selectedPrintServer
    }
}

# ==============================================================================
# FUNCOES DE COLETA DE INFORMACOES
# ==============================================================================

function Get-SystemInfo {
    try {
        $cs   = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        $os   = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $cpu  = Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop | Select-Object -First 1
        $bios = Get-CimInstance -ClassName Win32_BIOS -ErrorAction Stop

        $userFullName = try {
            ([adsi]"WinNT://$($env:USERDOMAIN)/$($env:USERNAME),user").FullName
        } catch {
            $env:USERNAME
        }
        if ([string]::IsNullOrWhiteSpace($userFullName)) { $userFullName = $env:USERNAME }

        $uptimeSpan = (Get-Date) - $os.LastBootUpTime
        $uptimeStr  = "{0} dias, {1} horas, {2} minutos" -f $uptimeSpan.Days, $uptimeSpan.Hours, $uptimeSpan.Minutes
        $totalRamGB = [math]::Round($cs.TotalPhysicalMemory / 1GB, 2)

        return [PSCustomObject]@{
            ComputerName   = $env:COMPUTERNAME
            Hostname       = $env:COMPUTERNAME
            LoggedUser     = $env:USERNAME
            UserFullName   = $userFullName
            Domain         = $cs.Domain
            OSName         = $os.Caption
            WindowsVersion = $os.Version
            BuildNumber    = $os.BuildNumber
            Architecture   = $os.OSArchitecture
            SerialNumber   = $bios.SerialNumber
            Manufacturer   = $cs.Manufacturer
            Model          = $cs.Model
            BIOSVersion    = "$($bios.Manufacturer) $($bios.SMBIOSBIOSVersion)"
            Uptime         = $uptimeStr
            RAM_GB         = $totalRamGB
            Processor      = $cpu.Name.Trim()
            SystemTime     = (Get-Date).ToString("dd/MM/yyyy HH:mm:ss")
        }
    } catch {
        return [PSCustomObject]@{ Error = $_.Exception.Message }
    }
}

function Get-NetworkInfo {
    $netList = [System.Collections.Generic.List[PSCustomObject]]::new()

    try {
        $adapters = Get-NetAdapter -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' -or $_.State -eq 'Up' }
        if (-not $adapters) {
            $adapters = Get-NetAdapter -ErrorAction SilentlyContinue | Select-Object -First 1
        }

        foreach ($adapter in $adapters) {
            $ipConfig = Get-NetIPConfiguration -InterfaceIndex $adapter.InterfaceIndex -ErrorAction SilentlyContinue
            
            $ipv4 = ($ipConfig.IPv4Address | Select-Object -ExpandProperty IPAddress) -join ", "
            $ipv6 = ($ipConfig.IPv6Address | Select-Object -ExpandProperty IPAddress) -join ", "
            $gateway = ($ipConfig.IPv4DefaultGateway | Select-Object -ExpandProperty NextHop) -join ", "
            $dns = ($ipConfig.DNSServer | Select-Object -ExpandProperty ServerAddresses) -join ", "

            $mask = try {
                (Get-NetIPAddress -InterfaceIndex $adapter.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1).PrefixLength
            } catch { "" }

            $dhcpInfo = try {
                Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -Filter "InterfaceIndex = $($adapter.InterfaceIndex)" -ErrorAction SilentlyContinue
            } catch { $null }

            $dhcpEnabled = if ($dhcpInfo) { $dhcpInfo.DHCPEnabled } else { $false }
            $leaseObtained = if ($dhcpInfo -and $dhcpInfo.DHCPLeaseObtained) { $dhcpInfo.DHCPLeaseObtained.ToString("dd/MM/yyyy HH:mm:ss") } else { "N/A" }
            $leaseExpires  = if ($dhcpInfo -and $dhcpInfo.DHCPLeaseExpires) { $dhcpInfo.DHCPLeaseExpires.ToString("dd/MM/yyyy HH:mm:ss") } else { "N/A" }

            $netProfile = try {
                (Get-NetConnectionProfile -InterfaceIndex $adapter.InterfaceIndex -ErrorAction SilentlyContinue).NetworkCategory
            } catch { "Desconhecido" }

            $ssid = "N/A"
            if ($adapter.MediaType -like "*Wireless*" -or $adapter.Name -like "*Wi-Fi*" -or $adapter.Description -like "*Wireless*") {
                try {
                    $wlanOutput = netsh wlan show interfaces
                    $ssidLine = $wlanOutput | Where-Object { $_ -match '^\s*SSID\s*:' }
                    if ($ssidLine) { $ssid = ($ssidLine -split ':')[1].Trim() }
                } catch {}
            }

            $mtu = try {
                (Get-NetIPInterface -InterfaceIndex $adapter.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).NlMtu
            } catch { "1500" }

            $netList.Add([PSCustomObject]@{
                Name            = $adapter.Name
                Description     = $adapter.InterfaceDescription
                Status          = $adapter.Status
                LinkSpeed       = $adapter.LinkSpeed
                MACAddress      = $adapter.MacAddress
                IPv4            = if ($ipv4) { $ipv4 } else { "N/A" }
                IPv6            = if ($ipv6) { $ipv6 } else { "N/A" }
                SubnetPrefix    = $mask
                Gateway         = if ($gateway) { $gateway } else { "N/A" }
                DNSServers      = if ($dns) { $dns } else { "N/A" }
                DHCPEnabled     = $dhcpEnabled
                LeaseObtained   = $leaseObtained
                LeaseExpires    = $leaseExpires
                NetworkProfile  = $netProfile
                SSID            = $ssid
                MTU             = $mtu
            })
        }
    } catch {}

    return $netList
}

# ==============================================================================
# FUNCOES DE TESTES AUTOMATICOS E CAPTURA CONDICIONAL DE TELAS
# ==============================================================================

function Test-Gateway {
    param([string]$GatewayIP)
    if ([string]::IsNullOrWhiteSpace($GatewayIP) -or $GatewayIP -eq "N/A") {
        return [PSCustomObject]@{
            Status       = "ERRO"
            Target       = "Gateway"
            IP           = "N/A"
            LossPercent  = 100
            AvgLatencyMS = 0
            Message      = "Gateway Padrao nao configurado ou inacessivel."
        }
    }

    try {
        $ping = Test-Connection -ComputerName $GatewayIP -Count 2 -TimeToLive 128 -ErrorAction SilentlyContinue
        if ($ping) {
            $success = ($ping | Where-Object { $_.ResponseTime -ne $null -or $_.StatusCode -eq 0 }).Count
            $loss = [math]::Round(((2 - $success) / 2) * 100, 2)
            $avgLat = [math]::Round(($ping | Measure-Object -Property ResponseTime -Average).Average, 2)

            return [PSCustomObject]@{
                Status       = if ($loss -eq 0) { "OK" } elseif ($loss -lt 100) { "ATENCAO" } else { "ERRO" }
                Target       = "Gateway Padrao"
                IP           = $GatewayIP
                LossPercent  = $loss
                AvgLatencyMS = $avgLat
                Message      = "Gateway respondeu com $loss% de perda de pacotes e latencia de ${avgLat}ms."
            }
        }
    } catch {}

    return [PSCustomObject]@{
        Status       = "ERRO"
        Target       = "Gateway Padrao"
        IP           = $GatewayIP
        LossPercent  = 100
        AvgLatencyMS = 0
        Message      = "Sem resposta do Gateway Padrao ($GatewayIP)."
    }
}

function Test-DNS {
    param([string[]]$DnsServers, [string]$InternalHostName)
    $results = [System.Collections.Generic.List[PSCustomObject]]::new()
    $testHosts = @("google.com", "microsoft.com")
    if ($InternalHostName) { $testHosts += $InternalHostName }

    $resolvedCount = 0
    $totalCount = $testHosts.Count

    foreach ($h in $testHosts) {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $resolve = Resolve-DnsName -Name $h -ErrorAction SilentlyContinue -QuickTimeout
            $sw.Stop()
            if ($resolve) {
                $resolvedCount++
                $ipResolved = ($resolve | Select-Object -ExpandProperty IPAddress -ErrorAction SilentlyContinue) -join ", "
                $results.Add([PSCustomObject]@{
                    Host   = $h
                    Status = "OK"
                    IP     = $ipResolved
                    TimeMS = $sw.ElapsedMilliseconds
                })
            } else {
                $results.Add([PSCustomObject]@{
                    Host   = $h
                    Status = "ERRO"
                    IP     = "Falha de Resolucao"
                    TimeMS = $sw.ElapsedMilliseconds
                })
            }
        } catch {
            $sw.Stop()
            $results.Add([PSCustomObject]@{
                Host   = $h
                Status = "ERRO"
                IP     = $_.Exception.Message
                TimeMS = $sw.ElapsedMilliseconds
            })
        }
    }

    $overallStatus = if ($resolvedCount -eq $totalCount) { "OK" } elseif ($resolvedCount -gt 0) { "ATENCAO" } else { "ERRO" }
    
    return [PSCustomObject]@{
        Status   = $overallStatus
        Target   = "Servidores DNS ($(($DnsServers -join ', ')))"
        Details  = $results
        Resolved = "$resolvedCount / $totalCount"
        Message  = "Resolucao de nomes: $resolvedCount de $totalCount alvos resolvidos com sucesso."
    }
}

function Test-Internet {
    $googlePing = try { Test-Connection -ComputerName "8.8.8.8" -Count 1 -ErrorAction SilentlyContinue } catch { $null }
    $msPing     = try { Test-Connection -ComputerName "13.107.42.14" -Count 1 -ErrorAction SilentlyContinue } catch { $null }

    $googleOk = $googlePing -and ($googlePing.StatusCode -contains 0 -or $googlePing.ResponseTime -ne $null)
    $msOk     = $msPing -and ($msPing.StatusCode -contains 0 -or $msPing.ResponseTime -ne $null)

    $port80  = Test-TcpPortFast -ComputerName "google.com" -Port 80 -TimeoutMS 1000
    $port443 = Test-TcpPortFast -ComputerName "microsoft.com" -Port 443 -TimeoutMS 1000

    $status = if ($googleOk -and $msOk -and $port443) { "OK" } elseif ($googleOk -or $msOk) { "ATENCAO" } else { "ERRO" }

    return [PSCustomObject]@{
        Status      = $status
        Target      = "WAN Internet"
        GooglePing  = if ($googleOk) { "OK" } else { "ERRO" }
        MSPing      = if ($msOk) { "OK" } else { "ERRO" }
        Port80      = if ($port80) { "Aberto" } else { "Fechado/Bloqueado" }
        Port443     = if ($port443) { "Aberto" } else { "Fechado/Bloqueado" }
        Message     = "Conectividade externa: Google Ping ($googleOk), MS Ping ($msOk), HTTPS Port 443 ($port443)."
    }
}

function Test-DataFile {
    param([string]$Path)

    $serverName = ""
    if ($Path -match '^\\\\([^\\]+)') { $serverName = $matches[1] } else { $serverName = $Path }

    # 1. Resolucao DNS ultra-rapida
    $dnsResolved = $false
    try {
        $res = Resolve-DnsName -Name $serverName -ErrorAction Stop -QuickTimeout
        if ($res) { $dnsResolved = $true }
    } catch {}

    if (-not $dnsResolved) {
        Write-TshootColor -Text "[*] File Server inacessivel (DNS). Pulando captura FileServer.png." -Type "WARN"
        return [PSCustomObject]@{
            Status      = "ERRO"
            Target      = "DataFile ($Path)"
            Server      = $serverName
            DNS         = "FALHA"
            Ping        = "N/A"
            SMBPort445  = "N/A"
            PathAccess  = "N/A"
            Message     = "ERRO: DNS nao resolveu o nome do servidor '$serverName'."
        }
    }

    # 2. Teste de Porta 445 (SMB)
    $smbOpen = Test-TcpPortFast -ComputerName $serverName -Port 445 -TimeoutMS 1000
    if (-not $smbOpen) {
        Write-TshootColor -Text "[*] File Server inacessivel (SMB 445). Pulando captura FileServer.png." -Type "WARN"
        return [PSCustomObject]@{
            Status      = "ERRO"
            Target      = "DataFile ($Path)"
            Server      = $serverName
            DNS         = "OK"
            Ping        = "FALHA"
            SMBPort445  = "FALHA"
            PathAccess  = "N/A"
            Message     = "ERRO: Servidor '$serverName' inacessivel ou Porta 445 (SMB) bloqueada/sem resposta."
        }
    }

    # 3. Test-Path
    $pathAccess = $false
    $exactError = ""
    try {
        if (Test-Path -Path $Path -ErrorAction Stop) {
            $pathAccess = $true
        } else {
            $exactError = "ERRO: Compartilhamento '$Path' inexistente ou Sem permissao de acesso do usuario."
        }
    } catch {
        $exactError = "ERRO: Falha ao acessar compartilhamento '$Path': $($_.Exception.Message)"
    }

    $overall = if ($pathAccess) { "OK" } else { "ERRO" }

    # REGRA RIGIDA: Tirar print SOMENTE E EXCLUSIVAMENTE se o File Server estiver 100% OK e acessivel
    if ($overall -eq "OK" -and -not $NoOpen) {
        try {
            Invoke-Item -Path $Path -ErrorAction SilentlyContinue
            $fileServerPrintPath = Join-Path -Path $OutputPath -ChildPath "FileServer.png"
            Save-ScreenCapture -FilePath $fileServerPrintPath
        } catch {}
    } else {
        Write-TshootColor -Text "[*] File Server nao acessivel. Captura de imagem FileServer.png ignorada." -Type "WARN"
    }

    return [PSCustomObject]@{
        Status      = $overall
        Target      = "DataFile ($Path)"
        Server      = $serverName
        DNS         = "OK"
        Ping        = "OK"
        SMBPort445  = "OK"
        PathAccess  = if ($pathAccess) { "OK" } else { "FALHA" }
        Message     = if ($overall -eq "OK") { "Compartilhamento acessado com sucesso." } else { $exactError }
    }
}

function Test-PrintServer {
    param([string]$Path)
    
    $serverName = ""
    if ($Path -match '^\\\\([^\\]+)') { $serverName = $matches[1] } else { $serverName = $Path }

    # 1. DNS Resolve
    $dnsResolved = $false
    try {
        $res = Resolve-DnsName -Name $serverName -ErrorAction Stop -QuickTimeout
        if ($res) { $dnsResolved = $true }
    } catch {}

    if (-not $dnsResolved) {
        Write-TshootColor -Text "[*] Print Server inacessivel (DNS). Pulando captura PrintServer.png." -Type "WARN"
        return [PSCustomObject]@{
            Status   = "ERRO"
            Target   = "PrintServer ($Path)"
            Server   = $serverName
            DNS      = "FALHA"
            Ping     = "N/A"
            RPC135   = "N/A"
            SMB445   = "N/A"
            Message  = "ERRO: DNS nao resolveu o nome do Print Server '$serverName'."
        }
    }

    # 2. Ports 135 (RPC) & 445 (SMB)
    $rpcOpen = Test-TcpPortFast -ComputerName $serverName -Port 135 -TimeoutMS 1000
    $smbOpen = Test-TcpPortFast -ComputerName $serverName -Port 445 -TimeoutMS 1000

    $overall = if ($rpcOpen -or $smbOpen) { "OK" } else { "ERRO" }

    # REGRA RIGIDA: Tirar print SOMENTE E EXCLUSIVAMENTE se o Print Server estiver 100% OK e acessivel
    if ($overall -eq "OK" -and -not $NoOpen) {
        try {
            Invoke-Item -Path "\\$serverName" -ErrorAction SilentlyContinue
            $printServerPrintPath = Join-Path -Path $OutputPath -ChildPath "PrintServer.png"
            Save-ScreenCapture -FilePath $printServerPrintPath
        } catch {}
    } else {
        Write-TshootColor -Text "[*] Print Server nao acessivel. Captura de imagem PrintServer.png ignorada." -Type "WARN"
    }

    return [PSCustomObject]@{
        Status   = $overall
        Target   = "PrintServer ($Path)"
        Server   = $serverName
        DNS      = "OK"
        Ping     = if ($rpcOpen -or $smbOpen) { "OK" } else { "FALHA" }
        RPC135   = if ($rpcOpen) { "OK" } else { "FALHA" }
        SMB445   = if ($smbOpen) { "OK" } else { "FALHA" }
        Message  = if ($overall -eq "OK") { "Servidor de Impressao acessivel." } else { "ERRO: Print Server '$serverName' inacessivel (Portas RPC 135 e SMB 445 sem resposta)." }
    }
}

function Test-Ports {
    $portsToTest = @(
        @{ Port = 445;  Name = "SMB / File Sharing" },
        @{ Port = 135;  Name = "RPC Endpoint Mapper" },
        @{ Port = 139;  Name = "NetBIOS Session Service" },
        @{ Port = 53;   Name = "DNS Service" },
        @{ Port = 80;   Name = "HTTP Web" },
        @{ Port = 443;  Name = "HTTPS Secure Web" },
        @{ Port = 3389; Name = "RDP Remote Desktop" }
    )

    $results = [System.Collections.Generic.List[PSCustomObject]]::new()

    foreach ($p in $portsToTest) {
        $targetHost = if ($p.Port -eq 53) { "8.8.8.8" } elseif ($p.Port -in 80, 443) { "google.com" } else { "127.0.0.1" }
        $isOpen = Test-TcpPortFast -ComputerName $targetHost -Port $p.Port -TimeoutMS 1000
        $stateStr = if ($isOpen) { "ABERTA" } else { "FECHADA/FILTRADA" }
        
        $results.Add([PSCustomObject]@{
            Port        = $p.Port
            ServiceName = $p.Name
            Target      = $targetHost
            State       = $stateStr
        })
    }

    return $results
}

function Test-Traceroute {
    param([string]$Target = "8.8.8.8")
    $hops = [System.Collections.Generic.List[PSCustomObject]]::new()

    try {
        $trace = Test-Connection -ComputerName $Target -Trace -HopLimit 8 -ErrorAction SilentlyContinue
        $hopNum = 1
        foreach ($h in $trace) {
            $hops.Add([PSCustomObject]@{
                Hop     = $hopNum
                IP      = $h.Address
                Latency = if ($h.ResponseTime) { "$($h.ResponseTime) ms" } else { "*" }
            })
            $hopNum++
        }
    } catch {
        try {
            $raw = tracert -d -h 8 $Target 2>&1
            foreach ($line in $raw) {
                if ($line -match '^\s*(\d+)\s+([\d\*\s\<ms]+)\s+([\d\.]+)') {
                    $hops.Add([PSCustomObject]@{
                        Hop     = $matches[1]
                        IP      = $matches[3]
                        Latency = $matches[2].Trim()
                    })
                }
            }
        } catch {}
    }

    return $hops
}

# ==============================================================================
# MECANISMO DE DIAGNOSTICO INTELIGENTE (CAUSA RAIZ)
# ==============================================================================

function Invoke-IntelligentDiagnosis {
    param(
        [PSCustomObject]$GatewayRes,
        [PSCustomObject]$DnsRes,
        [PSCustomObject]$InternetRes,
        [PSCustomObject]$DataFileRes,
        [PSCustomObject]$PrintServerRes
    )

    $causes = [System.Collections.Generic.List[string]]::new()
    $recommendations = [System.Collections.Generic.List[string]]::new()

    $gwOk   = ($GatewayRes.Status -eq "OK")
    $dnsOk  = ($DnsRes.Status -eq "OK")
    $inetOk = ($InternetRes.Status -eq "OK")
    $dfOk   = ($DataFileRes.Status -eq "OK")
    $psOk   = ($PrintServerRes.Status -eq "OK")

    if (-not $gwOk) {
        $causes.Add("FALHA DE CAMADA FISICA OU CONEXAO LOCAL: O Gateway Padrao da rede nao esta respondendo.")
        $recommendations.Add("Verifique o cabo de rede, adaptador Wi-Fi, ou a conectividade com o switch/roteador local.")
    }

    if ($gwOk -and -not $dnsOk) {
        $causes.Add("FALHA NO SERVICO DE DNS: O Gateway local responde, mas a resolucao de nomes de dominio falhou.")
        $recommendations.Add("Verifique as configuracoes de DNS no adaptador IP ou valide se os servidores DNS corporativos estao ativos.")
    }

    if ($gwOk -and $dnsOk -and -not $inetOk) {
        $causes.Add("BLOQUEIO DE SAIDA PARA A INTERNET / FIREWALL / PROXY: A rede local e DNS funcionam, porem a comunicacao WAN externa falhou.")
        $recommendations.Add("Verifique as regras de Firewall corporativo, Proxy do navegador, gateway de seguranca ou link do provedor ISP.")
    }

    if ($inetOk -and -not $dfOk) {
        $causes.Add("PROBLEMA INTERNO NO RECURSO SMB (DATAFILE): A Internet esta funcional, contudo o servidor de arquivos especificado esta inacessivel.")
        $recommendations.Add("Motivo detectado: $($DataFileRes.Message)")
    }

    if ($inetOk -and -not $psOk) {
        $causes.Add("FALHA NO SERVIDOR DE IMPRESSAO (PRINT SERVER): O servidor de impressao especificado apresentou indisponibilidade de RPC/SMB.")
        $recommendations.Add("Motivo detectado: $($PrintServerRes.Message)")
    }

    if ($gwOk -and $dnsOk -and $inetOk -and $dfOk -and $psOk) {
        $causes.Add("DIAGNOSTICO SAUDAVEL: Todos os testes de conectividade local, gateway, DNS, WAN e recursos corporativos retornaram com sucesso.")
        $recommendations.Add("Nenhuma acao corretiva necessaria na camada de rede da estacao de trabalho.")
    }

    return [PSCustomObject]@{
        Conclusion      = ($causes -join " ")
        Causes          = $causes
        Recommendations = $recommendations
    }
}

# ==============================================================================
# EXPORTACAO EXCLUSIVA EM RELATORIO UNICO TXT (Tshoot_<HOSTNAME>.txt)
# ==============================================================================

function Export-SingleTXTReport {
    param(
        [PSCustomObject]$SysInfo,
        [array]$NetInfo,
        [string]$TargetDataFile,
        [string]$TargetPrintServer,
        [PSCustomObject]$GatewayRes,
        [PSCustomObject]$DnsRes,
        [PSCustomObject]$InternetRes,
        [PSCustomObject]$DataFileRes,
        [PSCustomObject]$PrintServerRes,
        [array]$PortRes,
        [array]$TracerouteRes,
        [PSCustomObject]$Diagnosis
    )

    $txtPath = Join-Path -Path $OutputPath -ChildPath "${Script:BaseFileName}.txt"

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine("================================================================================")
    [void]$sb.AppendLine("                    TSHOOT DE REDE - RELATORIO TECNICO                         ")
    [void]$sb.AppendLine("================================================================================")
    [void]$sb.AppendLine("Ferramenta: $Script:ToolName v$Script:Version")
    [void]$sb.AppendLine("Data/Hora:  $((Get-Date).ToString('dd/MM/yyyy HH:mm:ss'))")
    [void]$sb.AppendLine("Estacao:    $($SysInfo.ComputerName) | Dominio: $($SysInfo.Domain)")
    [void]$sb.AppendLine("Usuario:    $($SysInfo.LoggedUser) ($($SysInfo.UserFullName))")
    [void]$sb.AppendLine("OS:         $($SysInfo.OSName) ($($SysInfo.Architecture)) Build $($SysInfo.BuildNumber)")
    [void]$sb.AppendLine("Processador: $($SysInfo.Processor)")
    [void]$sb.AppendLine("Memoria RAM: $($SysInfo.RAM_GB) GB | Uptime: $($SysInfo.Uptime)")
    [void]$sb.AppendLine("Serial:     $($SysInfo.SerialNumber) | Fabricante: $($SysInfo.Manufacturer) $($SysInfo.Model)")
    [void]$sb.AppendLine("================================================================================")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("--- 1. INVENTARIO E PLACAS DE REDE ---")
    foreach ($adapter in $NetInfo) {
        [void]$sb.AppendLine(" Placa:          $($adapter.Name) ($($adapter.Description))")
        [void]$sb.AppendLine(" MAC / Status:   $($adapter.MACAddress) | $($adapter.Status) | Vel: $($adapter.LinkSpeed)")
        [void]$sb.AppendLine(" IPv4 / IPv6:    $($adapter.IPv4) / $($adapter.IPv6)")
        [void]$sb.AppendLine(" Mask / Gateway: Prefix /$($adapter.SubnetPrefix) | Gateway: $($adapter.Gateway)")
        [void]$sb.AppendLine(" DNS Servers:    $($adapter.DNSServers)")
        [void]$sb.AppendLine(" DHCP / Lease:   DHCP $($adapter.DHCPEnabled) | Lease: $($adapter.LeaseObtained) ate $($adapter.LeaseExpires)")
        [void]$sb.AppendLine(" Profile / SSID: Perfil: $($adapter.NetworkProfile) | SSID: $($adapter.SSID) | MTU: $($adapter.MTU)")
        [void]$sb.AppendLine("--------------------------------------------------------------------------------")
    }
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("--- 2. MATRIZ DE TESTES DE CONECTIVIDADE ---")
    [void]$sb.AppendLine(" Gateway Padrao............. [$($GatewayRes.Status)] - $($GatewayRes.Message)")
    [void]$sb.AppendLine(" Servidores DNS.............. [$($DnsRes.Status)] - $($DnsRes.Message)")
    [void]$sb.AppendLine(" Internet WAN............... [$($InternetRes.Status)] - $($InternetRes.Message)")
    [void]$sb.AppendLine(" DataFile ($TargetDataFile).... [$($DataFileRes.Status)] - $($DataFileRes.Message)")
    [void]$sb.AppendLine(" PrintServer ($TargetPrintServer)... [$($PrintServerRes.Status)] - $($PrintServerRes.Message)")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("--- 3. TESTE DE PORTAS CORPORATIVAS ---")
    foreach ($p in $PortRes) {
        [void]$sb.AppendLine(" Porta $($p.Port) ($($p.ServiceName)) -> Alvo: $($p.Target) | Estado: $($p.State)")
    }
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("--- 4. RASTREAMENTO DE ROTA / TRACEROUTE (8.8.8.8) ---")
    foreach ($h in $TracerouteRes) {
        [void]$sb.AppendLine(" Hop $($h.Hop): $($h.IP) ($($h.Latency))")
    }
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("================================================================================")
    [void]$sb.AppendLine("                     DIAGNOSTICO E CAUSA RAIZ AUTOMATICA                       ")
    [void]$sb.AppendLine("================================================================================")
    [void]$sb.AppendLine($Diagnosis.Conclusion)
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("Recomendacoes de Acao:")
    foreach ($rec in $Diagnosis.Recommendations) {
        [void]$sb.AppendLine(" - $rec")
    }
    [void]$sb.AppendLine("================================================================================")

    $sb.ToString() | Out-File -FilePath $txtPath -Encoding utf8 -Force
    return $txtPath
}

# ==============================================================================
# INTERFACE DE USUARIO E RESUMO
# ==============================================================================

function Show-Header {
    if ($Silent) { return }
    Clear-Host
    $asciiLogo = @"
  ==========================================================================
   _____ ____ _  _ ____ ____ _____   ____  ____   ____  _____ 
  |_   _/ ___| || |  _ \  _ \_   _| |  _ \|  _ \ / __ \|  ___|
    | | \___ \ || | |_) | |_) || |   | | | | |_) | |  | | |___ 
    | |  ___) |__   _|  __/  _ < | |   | |_| |  _ <| |__| |  ___|
    |_| |____/   |_| |_|  |_| \_\|_|   |____/|_| \_\\____/|_____|
  ==========================================================================
"@
    Write-TshootColor -Text $asciiLogo -Type "HEADER"
    Write-TshootColor -Text "                       TSHOOT DE REDE - DIAGNOSTICO CORPORATIVO" -Type "INFO"
    Write-TshootColor -Text "============================================================================" -Type "INFO"
    Write-TshootColor -Text " Versao:     $Script:Version" -Type "INFO"
    Write-TshootColor -Text " Data/Hora:  $((Get-Date).ToString('dd/MM/yyyy HH:mm:ss'))" -Type "INFO"
    Write-TshootColor -Text " Estacao:    $env:COMPUTERNAME" -Type "INFO"
    Write-TshootColor -Text " Usuario:    $env:USERNAME" -Type "INFO"
    Write-TshootColor -Text " Dominio:    $env:USERDOMAIN" -Type "INFO"
    Write-TshootColor -Text "============================================================================" -Type "INFO"
    Write-Host ""
}

function Show-Summary {
    param(
        [PSCustomObject]$GatewayRes,
        [PSCustomObject]$DnsRes,
        [PSCustomObject]$InternetRes,
        [PSCustomObject]$DataFileRes,
        [PSCustomObject]$PrintServerRes,
        [PSCustomObject]$Diagnosis,
        [timespan]$Duration,
        [string]$TxtFileGenerated
    )

    if ($Silent) { return }

    Write-Host ""
    Write-TshootColor -Text "============================================================================" -Type "HEADER"
    Write-TshootColor -Text "                         RESUMO FINAL DOS TESTES                            " -Type "HEADER"
    Write-TshootColor -Text "============================================================================" -Type "HEADER"

    $printRow = {
        param([string]$Label, [string]$Status)
        $dots = "." * (35 - $Label.Length)
        $colorType = switch ($Status) {
            "OK"      { "OK" }
            "ATENCAO" { "WARN" }
            default   { "ERROR" }
        }
        $line = "$Label$dots $Status"
        Write-TshootColor -Text $line -Type $colorType
    }

    & $printRow "Gateway" $GatewayRes.Status
    & $printRow "DNS" $DnsRes.Status
    & $printRow "Internet" $InternetRes.Status
    & $printRow "DataFile" $DataFileRes.Status
    & $printRow "PrintServer" $PrintServerRes.Status

    Write-TshootColor -Text "----------------------------------------------------------------------------" -Type "INFO"
    Write-TshootColor -Text " CONCLUSAO DE DIAGNOSTICO:" -Type "HEADER"
    Write-TshootColor -Text " $($Diagnosis.Conclusion)" -Type "INFO"
    Write-TshootColor -Text "----------------------------------------------------------------------------" -Type "INFO"
    Write-TshootColor -Text " Tempo Total de Execucao: $($Duration.TotalSeconds.ToString('F2')) segundos" -Type "INFO"
    Write-TshootColor -Text "============================================================================" -Type "HEADER"
    Write-Host ""
    Write-TshootColor -Text "[+] Relatorio TXT gerado com sucesso na pasta de origem:" -Type "OK"
    Write-TshootColor -Text "  - $TxtFileGenerated" -Type "INFO"
}

# ==============================================================================
# FLUXO PRINCIPAL DE EXECUCAO DIRETA
# ==============================================================================

try {
    $targetConfig = Resolve-TargetServers
    $targetDataFile    = $targetConfig.DataFile
    $targetPrintServer = $targetConfig.PrintServer

    Show-Header
    Write-TshootColor -Text "[*] DataFile Target:    $targetDataFile" -Type "INFO"
    Write-TshootColor -Text "[*] PrintServer Target: $targetPrintServer" -Type "INFO"
    Write-Host ""

    if (-not $Silent) { Write-Progress -Activity "Tshoot de Rede" -Status "Coletando Dados do Sistema..." -PercentComplete 15 }
    $sysInfo = Get-SystemInfo

    if (-not $Silent) { Write-Progress -Activity "Tshoot de Rede" -Status "Coletando Dados de Rede..." -PercentComplete 30 }
    $netInfo = Get-NetworkInfo

    $primaryGw = ($netInfo | Where-Object { $_.Gateway -and $_.Gateway -ne "N/A" } | Select-Object -ExpandProperty Gateway -First 1)
    if ($primaryGw -and $primaryGw -contains ",") { $primaryGw = ($primaryGw -split ",")[0].Trim() }

    $primaryDns = ($netInfo | Where-Object { $_.DNSServers -and $_.DNSServers -ne "N/A" } | Select-Object -ExpandProperty DNSServers -First 1)
    $dnsArray = if ($primaryDns) { $primaryDns -split "," } else { @("8.8.8.8") }

    $internalServerHost = ""
    if ($targetDataFile -match '^\\\\([^\\]+)') { $internalServerHost = $matches[1] }

    if (-not $Silent) { Write-Progress -Activity "Tshoot de Rede" -Status "Testando Gateway..." -PercentComplete 45 }
    $gwResult = Test-Gateway -GatewayIP $primaryGw

    if (-not $Silent) { Write-Progress -Activity "Tshoot de Rede" -Status "Testando Servidores DNS..." -PercentComplete 60 }
    $dnsResult = Test-DNS -DnsServers $dnsArray -InternalHostName $internalServerHost

    if (-not $Silent) { Write-Progress -Activity "Tshoot de Rede" -Status "Testando Conectividade Internet..." -PercentComplete 70 }
    $inetResult = Test-Internet

    if (-not $Silent) { Write-Progress -Activity "Tshoot de Rede" -Status "Testando Servidor DataFile ($targetDataFile)..." -PercentComplete 80 }
    $dfResult = Test-DataFile -Path $targetDataFile

    if (-not $Silent) { Write-Progress -Activity "Tshoot de Rede" -Status "Testando Servidor PrintServer ($targetPrintServer)..." -PercentComplete 88 }
    $psResult = Test-PrintServer -Path $targetPrintServer

    if (-not $Silent) { Write-Progress -Activity "Tshoot de Rede" -Status "Testando Portas e Traceroute..." -PercentComplete 94 }
    $portResults = Test-Ports
    $tracerouteResults = Test-Traceroute -Target "8.8.8.8"

    if (-not $Silent) { Write-Progress -Activity "Tshoot de Rede" -Status "Executando Diagnostico Inteligente..." -PercentComplete 97 }
    $diagnosis = Invoke-IntelligentDiagnosis -GatewayRes $gwResult -DnsRes $dnsResult -InternetRes $inetResult -DataFileRes $dfResult -PrintServerRes $psResult

    # Gerar APENAS o relatorio Tshoot_<HOSTNAME>.txt
    if (-not $Silent) { Write-Progress -Activity "Tshoot de Rede" -Status "Gerando Relatorio TXT..." -PercentComplete 99 }
    $singleTxtFile = Export-SingleTXTReport -SysInfo $sysInfo -NetInfo $netInfo -TargetDataFile $targetDataFile -TargetPrintServer $targetPrintServer -GatewayRes $gwResult -DnsRes $dnsResult -InternetRes $inetResult -DataFileRes $dfResult -PrintServerRes $psResult -PortRes $portResults -TracerouteRes $tracerouteResults -Diagnosis $diagnosis

    if (-not $Silent) { Write-Progress -Activity "Tshoot de Rede" -Status "Concluido" -Completed }

    $endTime  = Get-Date
    $duration = $endTime - $Script:StartTime

    Show-Summary -GatewayRes $gwResult -DnsRes $dnsResult -InternetRes $inetResult -DataFileRes $dfResult -PrintServerRes $psResult -Diagnosis $diagnosis -Duration $duration -TxtFileGenerated $singleTxtFile

} catch {
    Write-TshootColor -Text "[!] ERRO CRITICO: $($_.Exception.Message)" -Type "ERROR"
}
