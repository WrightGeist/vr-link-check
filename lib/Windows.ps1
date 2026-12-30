function Read-EventSource([string]$Log, [hashtable]$Filter) {
    try {
        $oldest = (Get-WinEvent -LogName $Log -Oldest -MaxEvents 1 -ErrorAction Stop).TimeCreated
        $Filter.LogName = $Log
        $items = @(Get-WinEvent -FilterHashtable $Filter -ErrorAction Stop | ForEach-Object {
            $record = $_
            try {
                [pscustomobject]@{
                    Time=$record.TimeCreated
                    Id=$record.Id
                    Profile=if ($record.Id -in 10000,10001) { [string]$record.Properties[2].Value }
                }
            } finally { $record.Dispose() }
        })
        return @{Since=$oldest; Items=$items}
    } catch {
        if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') {
            return @{Since=$oldest; Items=@()}
        }
        return @{Since=$null; Items=@()}
    }
}

function Get-WindowsHistory {
    $profiles = Read-EventSource 'Microsoft-Windows-NetworkProfile/Operational' @{Id=10000,10001}
    $kernel = Read-EventSource System @{ProviderName='Microsoft-Windows-Kernel-General';Id=12,13}
    $power = Read-EventSource System @{ProviderName='Microsoft-Windows-Kernel-Power';Id=109}
    $since = if ($kernel.Since -and $power.Since) {
        @($kernel.Since,$power.Since | Sort-Object)[-1]
    }
    [pscustomobject]@{
        NetworkSince=$profiles.Since
        SystemSince=$since
        Events=@(($profiles.Items + $kernel.Items + $power.Items) | Sort-Object Time)
    }
}

function Get-DefaultLink {
    $links = @(foreach ($nic in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($nic.OperationalStatus -ne 'Up') { continue }
        $props = $nic.GetIPProperties()
        foreach ($address in $props.GatewayAddresses) {
            if ($address.Address.AddressFamily -eq 'InterNetwork') {
                [pscustomobject]@{Nic=$nic; Gateway=$address.Address; Index=$props.GetIPv4Properties().Index}
            }
        }
    })
    if ($links.Count -eq 1) { return $links[0] }
    if ($links.Count -gt 1) {
        try {
            $routes = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop |
                Sort-Object { [int]$_.RouteMetric + [int]$_.InterfaceMetric })
            foreach ($route in $routes) {
                foreach ($link in $links) {
                    if ($link.Index -eq $route.InterfaceIndex -and $link.Gateway.ToString() -eq $route.NextHop) {
                        return $link
                    }
                }
            }
        } catch { return $null }
    }
}

function Get-AdapterInfo($Link) {
    if (!$Link) { return }
    $nic = $Link.Nic
    $settings = [ordered]@{}
    $date = $null
    $pattern = 'green.?ethernet|power.?sav|giga(bit)?.?lite|energy.?efficient|eee'
    try {
        $adapter = Get-NetAdapter -InterfaceIndex $Link.Index -ErrorAction Stop
        $date = $adapter.DriverDate
        $props = Get-NetAdapterAdvancedProperty -Name ([WildcardPattern]::Escape($nic.Name)) -ErrorAction Stop
        foreach ($p in $props) {
            if ("$($p.DisplayName) $($p.RegistryKeyword)" -match $pattern) {
                $settings[$p.DisplayName] = $p.DisplayValue
            }
        }
    } catch {
        # Some user sessions cannot read CIM. Match by instance ID, never by model alone.
        $root = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}'
        foreach ($key in Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue) {
            if ($key.GetValue('NetCfgInstanceId') -ne $nic.Id) { continue }
            $date = $key.GetValue('DriverDate')
            foreach ($item in Get-ChildItem -LiteralPath "$($key.PSPath)\Ndi\Params" -ErrorAction SilentlyContinue) {
                $name = $item.GetValue('ParamDesc')
                if ("$name $($item.PSChildName)" -notmatch $pattern) { continue }
                $value = $key.GetValue($item.PSChildName)
                if ($null -eq $value) { continue }
                $enum = Get-Item -LiteralPath "$($item.PSPath)\enum" -ErrorAction SilentlyContinue
                if ($enum) { $value = $enum.GetValue([string]$value,$value) }
                if (!$name) { $name = $item.PSChildName }
                $settings[$name] = $value
            }
            break
        }
    }
    [pscustomobject]@{
        Name=$nic.Name; Model=$nic.Description; Type=$nic.NetworkInterfaceType.ToString()
        DriverDate=$date; Settings=$settings; Gateway=$Link.Gateway
    }
}
