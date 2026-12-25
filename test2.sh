$ip = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.InterfaceAlias -like 'Ethernet*' } | Select-Object -First 1).IPAddress
$ip                                  # should be the private IP, e.g. 172.31.x.x
netsh interface portproxy add v4tov4 listenport=8585 listenaddress=$ip connectport=8585 connectaddress=127.0.0.1
New-NetFirewallRule -DisplayName 'OpenMetadata UI 8585' -Direction Inbound -Protocol TCP -LocalPort 8585 -Action Allow
Get-Service iphlpsvc | Start-Service   # the port proxy depends on this service

netsh interface portproxy show all
curl.exe -s http://${ip}:8585/api/v1/system/version
