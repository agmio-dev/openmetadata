netsh interface portproxy reset
netsh interface portproxy add v4tov4 listenport=8585 listenaddress=172.31.47.6 connectport=8585 connectaddress=127.0.0.1
netsh advfirewall firewall add rule name="OpenMetadata UI 8585" dir=in action=allow protocol=TCP localport=8585
sc config iphlpsvc start= auto
net start iphlpsvc
netsh interface portproxy show all
curl.exe -s http://localhost:8585/api/v1/system/version
curl.exe -s http://172.31.47.6:8585/api/v1/system/version
