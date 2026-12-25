# OpenMetadata on Windows EC2 — manual install and security hardening guide

Dec 24, 2026 · @Sree

## Overview

This guide installs OpenMetadata 2.1.2 on one Windows Server 2022 EC2 instance for testing. Part A covers the manual install and Part B the security controls needed before an enterprise uses it. OpenMetadata ships only as Linux containers, so the stack runs inside WSL2 on Windows:

1. **EC2 instance:** m7i-flex.xlarge (4 vCPU, 16 GiB) with nested virtualization enabled.
2. **Windows Server 2022:** hosts RDP, the firewall and a port proxy for 8585.
3. **WSL2 VM:** Ubuntu 24.04 with systemd, capped at 12 GB RAM and 4 CPUs.
4. **Docker Engine:** runs the official OpenMetadata compose file — MySQL, Elasticsearch, a one-shot migration job, the OpenMetadata server (8585/8586) and Airflow ingestion (8080).

WSL2 needs hardware virtualization. On AWS that means a nested-virtualization family: M7i, M7i-flex, M8i, C7i, C8i, R7i or R8i. The CPU option `NestedVirtualization=enabled` must be set at launch.

| Item | Value for this test box |
| --- | --- |
| Region | ap-south-1 (Mumbai) |
| Instance type | m7i-flex.xlarge — 4 vCPU, 16 GiB |
| OS | Windows Server 2022 Full Base (latest AWS AMI) |
| Disk | C: 40 GB gp3 (Windows, WSL, images, search index) + D: 50 GB gp3 holding a fixed 40 GB MySQL disk; both encrypted |
| OpenMetadata | 2.1.2 (docker-compose, MySQL variant) |
| Approx. cost | \~USD 0.38/hr on-demand (≈0.20 compute + ≈0.18 Windows licence); spot is much cheaper |
| Free space for metadata | MySQL: 40 GB dedicated (Step 7); search index and logs: \~8–12 GB on C: (estimate) |
| Practical test range | \~10–20k tables across a few sources (estimate; measure with `om-capacity`) |

**Prerequisites:** an AWS account with EC2 permissions, a recent AWS CLI v2 (only for the CLI parts), your public IP from https://checkip.amazonaws.com, and an RDP client. The instance needs outbound HTTPS to GitHub, Docker Hub, download.docker.com, the Ubuntu archive and Microsoft’s WSL download servers.

The official sizing for one production server is 4 vCPU, 16 GiB RAM and 100 GiB storage, plus separate database and search nodes. This box is for evaluation only.

## Part A — Manual installation

The install takes about 45–60 minutes. Most of that is waiting on the WSL download and the container image pulls. Run each step in order; every step ends with a check.a

### Step 1 — Create the security group

EC2 console → **Security Groups** → **Create security group** in the default VPC:

- Name: `openmetadata-test-sg`
- Inbound: TCP **3389** (RDP) from `<your-ip>/32` only
- Inbound: TCP **8585** (OpenMetadata UI) from `<your-ip>/32` only
- Outbound: leave the default (all), or limit to 443/80 once the install is done

Never open 3389, 8585, 8080 or 9200 to `0.0.0.0/0`.

### Step 2 — Launch the instance

In the console: **EC2 → Launch instance**.

1. Name: `openmetadata-test`.
2. AMI: **Microsoft Windows Server 2022 Base** (Quick Start).
3. Instance type: **m7i-flex.xlarge**.
4. Key pair: create an RSA `.pem` pair and keep it safe. You need it to decrypt the Administrator password.
5. Network: default VPC, public subnet, **Auto-assign public IP: Enable**, security group from Step 1.
6. Storage: **40 GiB gp3**, **Encrypted: Yes**, Delete on termination: Yes.
7. Advanced details:
   - **Nested virtualization: Enabled** (under CPU options). If the console does not show it, use the CLI command below.
   - **Metadata version: V2 only (token required)**.
   - Purchasing option: tick **Spot** for the cheapest test, with interruption behaviour **Stop**.
8. Launch.

The same launch from the CLI:

```bash
AMI=$(aws ssm get-parameter --region ap-south-1 \
  --name /aws/service/ami-windows-latest/Windows_Server-2022-English-Full-Base \
  --query Parameter.Value --output text)

aws ec2 run-instances --region ap-south-1 \
  --image-id "$AMI" --instance-type m7i-flex.xlarge \
  --key-name <your-key> --security-group-ids <sg-id> --subnet-id <subnet-id> \
  --associate-public-ip-address \
  --cpu-options "NestedVirtualization=enabled" \
  --metadata-options "HttpTokens=required,HttpEndpoint=enabled" \
  --block-device-mappings '[{"DeviceName":"/dev/sda1","Ebs":{"VolumeSize":40,"VolumeType":"gp3","Encrypted":true,"DeleteOnTermination":true}}]' \
  --tag-specifications 'ResourceType=instance,Tags=[{Key=Name,Value=openmetadata-test}]'
```

**Check:** `aws ec2 describe-instances --instance-ids <id> --query "Reservations[0].Instances[0].CpuOptions"` shows `"NestedVirtualization": "enabled"`.

### Step 3 — Connect over RDP

Wait about 5 minutes after launch. In the console choose **Connect → RDP client → Get password**, upload the `.pem` and decrypt. RDP to the public IP as `Administrator`.

In the session, change the Administrator password at once (Ctrl+Alt+End → Change a password).

### Step 4 — Enable WSL2 on Windows

Open **PowerShell as Administrator**:

```powershell
Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Windows-Subsystem-Linux -All -NoRestart
Enable-WindowsOptionalFeature -Online -FeatureName VirtualMachinePlatform -All -NoRestart
Restart-Computer
```

Reconnect after the reboot, open PowerShell as Administrator again, then:

```powershell
wsl --update --web-download
wsl --set-default-version 2
```

Create `C:\Users\Administrator\.wslconfig` so the WSL VM leaves about 4 GB for Windows:

```ini
[wsl2]
memory=12GB
processors=4
swap=4GB
vmIdleTimeout=-1
kernelCommandLine=sysctl.vm.max_map_count=262144
```

**Check:** `wsl --status` reports default version 2 and no virtualization error.

### Step 5 — Install Ubuntu 24.04

```powershell
wsl --install -d Ubuntu-24.04 --web-download
```

Create a UNIX username and password when prompted. Then enable systemd inside Ubuntu:

```bash
sudo tee /etc/wsl.conf >/dev/null <<'EOF'
[boot]
systemd=true

[automount]
options = "metadata,case=force"
EOF
exit
```

Back in PowerShell, restart the distro: `wsl --shutdown`, then `wsl -d Ubuntu-24.04`.

**Check:** `systemctl is-system-running` returns `running` or `degraded` (both are fine), not an error.

### Step 6 — Install Docker Engine in Ubuntu

Use Docker Engine from Docker's own apt repository, not Docker Desktop. Docker Desktop is not supported on Windows Server and needs a paid licence above Docker's size limits.

```bash
sudo apt-get update && sudo apt-get install -y ca-certificates curl
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" | sudo tee /etc/apt/sources.list.d/docker.list
sudo apt-get update
sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
sudo systemctl enable --now docker
echo 'vm.max_map_count=262144' | sudo tee /etc/sysctl.d/99-openmetadata.conf && sudo sysctl --system
```

Avoid adding your user to the `docker` group on a shared box: membership is equivalent to root. Use `sudo docker …`.

**Check:** `sudo docker run --rm hello-world` prints the hello message.

### Step 7 — Give MySQL a dedicated 40 GB disk

MySQL gets its own fixed-size 40 GB ext4 disk, separate from Windows and WSL on C:. A full database then cannot fill the system drive, and Windows or Docker growth cannot starve MySQL. Do this before Step 8 so the database is created on the new disk from the start.

The layout is a 50 GB EBS volume mounted as D: holding a 40 GB fixed VHDX. The VHDX is attached to WSL as a raw disk, formatted ext4 and mounted at `/mnt/mysql-data`. The extra 10 GB on D: covers NTFS overhead and headroom.

**7.1 Create and attach the EBS volume.** Use the same Availability Zone as the instance. In the console: EC2 → Volumes → Create volume → gp3, 50 GiB, Encrypted, then Actions → Attach volume. Or with the CLI:

```bash
VOL=$(aws ec2 create-volume --region ap-south-1 --availability-zone <instance-az> \
  --size 50 --volume-type gp3 --encrypted \
  --tag-specifications 'ResourceType=volume,Tags=[{Key=Name,Value=openmetadata-mysql}]' \
  --query VolumeId --output text)
aws ec2 wait volume-available --region ap-south-1 --volume-ids "$VOL"
aws ec2 attach-volume --region ap-south-1 --volume-id "$VOL" --instance-id <instance-id> --device xvdf
```

**7.2 Bring it online as D:** (PowerShell as Administrator):

```powershell
Get-Disk | Where-Object PartitionStyle -eq 'RAW' |
  Initialize-Disk -PartitionStyle GPT -PassThru |
  New-Partition -DriveLetter D -UseMaximumSize |
  Format-Volume -FileSystem NTFS -NewFileSystemLabel OMDATA -Confirm:$false
```

**7.3 Create the fixed 40 GB virtual disk.** Fixed allocation reserves the full 40 GB up front, so MySQL always has it. Creation takes a few minutes.

```powershell
New-Item -ItemType Directory -Force D:\wsl | Out-Null
'create vdisk file="D:\wsl\mysql-data.vhdx" maximum=40960 type=fixed' |
  Out-File -Encoding ascii $env:TEMP\vdisk.txt
diskpart /s $env:TEMP\vdisk.txt
wsl --mount --vhd D:\wsl\mysql-data.vhdx --bare
```

**7.4 Format and mount it in Ubuntu:**

```bash
lsblk -o NAME,SIZE,TYPE,MOUNTPOINT        # find the new 40G disk with no partitions, e.g. sdd
sudo mkfs.ext4 -L omdata /dev/sdX         # replace sdX with that name - this erases it
sudo mkdir -p /mnt/mysql-data
echo 'LABEL=omdata /mnt/mysql-data ext4 defaults,nofail 0 2' | sudo tee -a /etc/fstab
sudo mount -a && sudo mkdir -p /mnt/mysql-data/db

# Docker must not start unless the disk is mounted
sudo mkdir -p /etc/systemd/system/docker.service.d
printf '[Unit]\nRequiresMountsFor=/mnt/mysql-data\n' | sudo tee /etc/systemd/system/docker.service.d/mysql-disk.conf
sudo systemctl daemon-reload && sudo systemctl restart docker
```

**7.5 Point MySQL at the disk.** Create `/opt/openmetadata/docker-compose.override.yml`. `docker compose` loads it automatically next to `docker-compose.yml`:

```yaml
services:
  mysql:
    volumes:
      - type: bind
        source: /mnt/mysql-data/db
        target: /var/lib/mysql
        bind:
          create_host_path: false   # refuse to start if the disk is missing
      - type: bind
        source: /opt/openmetadata/mysql-disk.cnf
        target: /etc/mysql/conf.d/mysql-disk.cnf
        read_only: true
```

And `/opt/openmetadata/mysql-disk.cnf`, so binary logs don’t slowly fill the disk:

```ini
[mysqld]
binlog_expire_logs_seconds=259200
```

Confirm the MySQL service name before starting: `sudo docker compose config --services` must list `mysql`. If it shows another name, use that name in the override.

**7.6 Keep the disk attached after reboots.** `wsl --mount` does not persist, so attach the disk before starting the distro on each logon (see “Keeping it running” below). Without it, Docker stays down instead of creating an empty database on C:.

**Already ran Step 8?** Move the existing data across:

```bash
cd /opt/openmetadata
sudo docker inspect openmetadata_mysql --format '{{range .Mounts}}{{.Source}} -> {{.Destination}}{{"\n"}}{{end}}'
sudo docker compose stop
sudo rsync -aHAX <source-shown-for-/var/lib/mysql>/ /mnt/mysql-data/db/
# add docker-compose.override.yml and mysql-disk.cnf as above, then:
sudo docker compose up -d
```

**Check:** `sudo docker exec openmetadata_mysql df -h /var/lib/mysql` shows a \~39 GB filesystem (ext4 reserves a little). Alert when it passes 80%. For production, the cleaner option is an external Amazon RDS for MySQL instance with 40 GB of allocated storage and storage autoscaling; OpenMetadata supports an external database.

### Step 8 — Deploy OpenMetadata

```bash
sudo mkdir -p /opt/openmetadata && cd /opt/openmetadata
sudo curl -fsSL -o docker-compose.yml \
  https://github.com/open-metadata/OpenMetadata/releases/download/2.1.2-release/docker-compose.yml
sha256sum docker-compose.yml        # record it in your change ticket
sudo docker compose pull
sudo docker compose up -d
```

For PostgreSQL instead of MySQL, download `docker-compose-postgres.yml` from the same release.

Before exposing it to anyone, apply the OpenMetadata hardening in Part B (new JWT keys, new Fernet key, new database passwords). These settings go in an `.env` file next to the compose file.

Wait until the server answers (5–15 minutes on first start):

```bash
until curl -sf http://localhost:8585/api/v1/system/version; do sleep 20; done
sudo docker compose ps
```

Set the long-running containers to restart after a reboot. Run this after the migration container has exited:

```bash
sudo docker update --restart unless-stopped $(sudo docker ps -q)
```

**Check:** `docker compose ps` shows mysql, elasticsearch, openmetadata\_server and ingestion as running/healthy, and `execute_migrate_all` as exited (0).

### Step 9 — Make the UI reachable

Inside the RDP session, http://localhost:8585 works straight away through WSL's localhost forwarding.

To reach it from your laptop, add a port proxy on the instance's **private** IP and open the Windows firewall (PowerShell as Administrator):

```powershell
$ip = (Get-NetIPAddress -AddressFamily IPv4 -InterfaceAlias 'Ethernet*' | Select-Object -First 1).IPAddress
netsh interface portproxy add v4tov4 listenport=8585 listenaddress=$ip connectport=8585 connectaddress=127.0.0.1
New-NetFirewallRule -DisplayName 'OpenMetadata UI 8585' -Direction Inbound -Protocol TCP -LocalPort 8585 -Action Allow
```

Better for anything beyond a demo: skip the public port and use an SSM port-forwarding session or a VPN.

### Step 10 — First login and verification

1. Open `http://<public-ip>:8585` and log in as `admin@open-metadata.org` / `admin`.
2. Change the admin password immediately (profile → Change password).
3. Settings → Bots → `ingestion-bot`: confirm a token exists.
4. Add one test database service and run a metadata ingestion. Confirm tables appear in Explore and in search.

### Keeping it running after logout or reboot

WSL stops when no Windows process holds it open. Keep it alive while the Administrator session exists, or register a logon task:

```powershell
wsl --mount --vhd D:\wsl\mysql-data.vhdx --bare   # attach the MySQL disk first (Step 7)
Start-Process wsl.exe -ArgumentList '-d Ubuntu-24.04 -- sleep infinity' -WindowStyle Hidden
```

When leaving RDP, close the window (disconnect). Do not sign out.

## Operations

Stop the instance whenever it is idle; you then pay only for the 40 GB disk.

| Task | Command |
| --- | --- |
| Stop the box | `aws ec2 stop-instances --instance-ids <id>` |
| Start it again | `aws ec2 start-instances --instance-ids <id>`, then RDP in and run `wsl -d Ubuntu-24.04` once |
| Container status | `sudo docker compose -f /opt/openmetadata/docker-compose.yml ps` |
| Server logs | `sudo docker logs --tail 200 openmetadata_server` |
| Disk used by Docker | `sudo docker system df` |
| Free space on C: | `df -h /mnt/c` (inside Ubuntu) |
| Delete everything | `aws ec2 terminate-instances --instance-ids <id>`, then delete the security group and key pair |

### Capacity check

Run this inside Ubuntu after a test ingestion to see the real footprint per table:

```bash
M="sudo docker exec openmetadata_mysql mysql -uroot -p<root-password> -N -s"
$M -e "SELECT COUNT(*) FROM openmetadata_db.table_entity"
$M -e "SELECT ROUND(SUM(data_length+index_length)/1048576,1) FROM information_schema.tables WHERE table_schema='openmetadata_db'"
curl -s 'http://localhost:9200/_cat/indices?v&s=store.size:desc' | head
df -h /mnt/c
```

Space per table ≈ (database MB + search-index MB) ÷ table count. Divide the free space on C: (minus 5 GB headroom) by that figure for the remaining capacity. Profiling, sample data and query-usage history increase the footprint sharply.

### Backup

```bash
sudo docker exec openmetadata_mysql mysqldump -uroot -p<root-password> \
  --single-transaction openmetadata_db | gzip > /mnt/c/OpenMetadata/om-$(date +%F).sql.gz
```

Copy the dump to an encrypted, versioned S3 bucket. Store the Fernet key separately from the backups: a restore cannot decrypt stored connection credentials without it. For a test box, an EBS snapshot before each upgrade is also enough.

### Upgrade

1. Back up the database and take an EBS snapshot.
2. Read the release notes for the target version.
3. Download the new release’s compose file and compare it with the current one (`diff`), keeping your `.env`.
4. `sudo docker compose pull && sudo docker compose up -d`. The migration container runs schema migrations.
5. Re-check the UI, search and one ingestion pipeline.

## Part B — Security measures for open-source software in the enterprise

Treat OpenMetadata as a high-value target. It holds a map of every data source, connector credentials for each, and often samples of the data itself. Its defaults are for quick starts, not enterprise use.

It has also been attacked in practice. In March 2024 five CVEs (CVE-2024-28255, -28847, -28253, -28848, -28254) allowed authentication bypass and remote code execution in versions before 1.3.1. Microsoft then saw attackers use them against internet-exposed OpenMetadata workloads to install cryptominers ([Microsoft Security blog](https://microsoft.com/en-us/security/blog/2024/04/17/attackers-exploiting-new-critical-openmetadata-vulnerabilities-on-kubernetes-clusters)). The lesson for any open-source tool: no public exposure, fast patching, real authentication.

The controls below are grouped into seven layers.

### 1. Intake and approval of the open-source component

- **Approval record:** register the tool in the software inventory/CMDB with a business owner, technical owner, data classification and an end date for the test.
- **Licence review:** OpenMetadata is Apache 2.0. Also check the licences of the bundled images (MySQL, Elasticsearch, Airflow) and of every connector you enable. Elasticsearch’s licence differs from Apache 2.0; use OpenSearch if your policy requires OSI licences.
- **Project health:** check release cadence, time to fix security advisories, the security policy (`SECURITY.md`) and the maintainer base. OpenMetadata releases about monthly and publishes CVE fixes in its release notes.
- **Risk assessment:** record the threat model (data it reaches, who uses it, exposure) and get sign-off before it connects to production sources.

### 2. Software supply chain

- **Pin versions:** use a release tag, never `latest`. Better still, pin each image by digest (`image: openmetadata/server@sha256:…`) so a re-tagged image cannot slip in.
- **Verify downloads:** record the SHA-256 of the compose file and of each image digest in the change ticket.
- **Private registry mirror:** pull approved images into Amazon ECR (or Harbor/Artifactory) with scan-on-push. The host then pulls only from the mirror, and outbound access to Docker Hub can be closed.
- **Scan before use and continuously:** run Trivy or Grype on every image and keep an SBOM (Syft, CycloneDX/SPDX). Block on critical vulnerabilities that have a fix. Re-scan weekly; new CVEs appear in images that have not changed.
- **Patch SLA:** subscribe to the OpenMetadata GitHub security advisories and releases. Set targets, e.g. critical in 7 days and high in 30 days.

### 3. OpenMetadata application hardening

- **Default admin:** change the `admin@open-metadata.org` password on first login, and delete the default account once SSO works. The official docs require this for production with basic auth.
- **SSO and MFA:** switch authentication to OIDC/SAML through your identity provider (Entra ID, Okta, Keycloak) so MFA, joiner-mover-leaver and conditional access apply. Map IdP groups to OpenMetadata roles.
- **JWT signing keys:** generate a new RSA key pair and a new key ID. The shipped keys are for quick start and testing only and must never be used in production. Make `private_key.der` readable only by the server process, rotate on a schedule (the docs suggest monthly) and regenerate bot tokens after each rotation.
- **Fernet key:** set your own `FERNET_KEY`; it encrypts stored connection credentials. Keep it outside the backups, as a restore needs the same key.
- **Secrets manager:** for anything beyond a test, store connector credentials in AWS Secrets Manager or Parameter Store (supported by OpenMetadata) instead of the application database.
- **Change every default credential:** MySQL root and `openmetadata_user`, Airflow `admin/admin`, and any Elasticsearch user. Put them in an `.env` file with owner-only permissions, never in Git.
- **Least-privilege connectors:** give each ingestion connector a dedicated read-only service account with metadata (catalog) rights only. Turn off sample data and profiling for sources holding personal or regulated data unless the data owner approves.
- **Roles and policies:** use OpenMetadata’s RBAC. Keep Admin to two or three people and give data stewards and consumers narrower roles.
- **Bot tokens:** treat the `ingestion-bot` token as a privileged secret, set an expiry and rotate it.
- **TLS:** put the UI behind HTTPS — an internal ALB with an ACM certificate, or Nginx — and never send logins over plain HTTP outside a test.
- **Keep internal services internal:** MySQL, Elasticsearch (9200/9300), Airflow (8080) and the admin port 8586 should never be reachable from outside the host.

### 4. Host, network and cloud

- **No public exposure:** for anything beyond this test, use a private subnet with no public IP. Reach it through AWS Systems Manager Session Manager port forwarding, a VPN, or an internal ALB behind your SSO. Close RDP from the internet.
- **Security groups:** allow only the needed ports from named CIDRs or source security groups. Restrict egress to the mirror, the data sources and update servers.
- **Instance metadata:** require IMDSv2 (hop limit 1) so a compromised container cannot steal the instance role’s credentials. Give the instance role only SSM and the secrets it needs.
- **Encryption:** encrypt the EBS volume and snapshots with a customer-managed KMS key; encrypt backups in S3.
- **Windows hardening:** apply the CIS benchmark for Windows Server 2022 and automatic patching (SSM Patch Manager). Rename or rotate the local Administrator password and keep Defender/EDR on.
- **WSL is a blind spot:** many EDR tools do not see processes inside WSL. Enable your EDR’s WSL support (for example the Microsoft Defender for Endpoint WSL plug-in), or run production on a Linux host or EKS instead.
- **Docker daemon:** never expose the Docker API on TCP. Don’t run containers as privileged or mount the Docker socket into them, and keep the `docker` group empty.

### 5. Data protection and privacy

- **Classify the catalogue itself:** schema names, column tags, lineage, query logs and sample rows can reveal personal or confidential data. Treat the OpenMetadata database and search index at the classification of the most sensitive source.
- **Privacy obligations:** where a source holds personal data (for example under India’s DPDP Act), document why the catalogue processes it. Minimise sample data, and set retention for query and usage history.
- **Use the tool’s own controls:** apply PII tags and auto-classification, and restrict who can view sample data.

### 6. Logging, monitoring and response

- **Cloud logs:** enable CloudTrail, VPC Flow Logs and GuardDuty, including runtime and malware protection where licensed. GuardDuty flags crypto-mining and unusual outbound traffic.
- **Host and app logs:** ship Windows event logs, container logs (`docker logs`) and the OpenMetadata server logs to your SIEM with the CloudWatch agent or Fluent Bit.
- **Alerts:** failed and successful admin logins, new admin users, bot token creation, policy changes, new outbound destinations, CPU spikes (a classic miner symptom) and containers that are not on your approved list.
- **Incident playbook:** if compromise is suspected, isolate the security group, snapshot the disk for forensics, and rotate the JWT keys, Fernet key, bot tokens and every connector credential. Then rebuild from a clean image.

### 7. Lifecycle and exit

- **Change control:** route upgrades and new connectors through change management, with a rollback plan (snapshot + DB dump).
- **Periodic review:** review access every quarter and re-check that the project is still maintained and patched.
- **Decommission:** when the test ends, revoke every connector credential and bot token, delete the instance, volumes, snapshots and backups, and close the inventory record.

## Go-live security checklist

Tick every item before the box connects to a production data source.

- [ ] Tool registered in the inventory with owners, classification and end date
- [ ] Licences reviewed (OpenMetadata, images, enabled connectors)
- [ ] Images pinned by digest, mirrored to the private registry, scanned with no open critical findings; SBOM stored
- [ ] RDP and 8585 reachable only from approved CIDRs, or through SSM/VPN; 8080, 8586, 9200 and 3306 not reachable from outside
- [ ] IMDSv2 required; EBS and backups encrypted
- [ ] Windows patched and CIS-hardened; EDR active, including WSL coverage
- [ ] Default admin password changed; SSO with MFA enabled; default account removed
- [ ] New JWT key pair and key ID; new Fernet key stored outside backups
- [ ] All default database, Airflow and search passwords changed and kept in `.env` or a secrets manager
- [ ] Each connector uses a read-only, metadata-only service account; sample data and profiling off for sensitive sources
- [ ] Roles assigned, with Admin limited to named people
- [ ] HTTPS in front of the UI
- [ ] Logs flowing to the SIEM, with alerts on admin and token changes, CPU spikes and new outbound destinations
- [ ] Daily backup with a tested restore; patch SLA and advisory subscription in place

## Sources

- [OpenMetadata — Local Docker deployment](https://docs.open-metadata.org/latest/quick-start/local-docker-deployment)
- [OpenMetadata — Production-ready requirements](https://docs.open-metadata.org/v2.1.x/deployment/production-ready-requirements)
- [OpenMetadata — Security best practices](https://docs.open-metadata.org/v2.1.x/deployment/security/best-practices)
- [OpenMetadata — Enable JWT tokens](https://docs.open-metadata.org/v2.1.x/deployment/security/enable-jwt-tokens.md)
- [OpenMetadata — Rotate the JWT signing keys](https://docs.open-metadata.org/v2.1.x/deployment/security/keys-rotation.md)

sudo rm -f /etc/apt/keyrings/docker.asc /etc/apt/keyrings/docker.gpg
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc

# check the key is Docker's before trusting it
gpg --show-keys /etc/apt/keyrings/docker.asc
# expected fingerprint: 9DC8 5822 9FC7 DD38 854A  E2D8 8D81 803C 0EBF CD88

echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu noble stable" \
  | sudo tee /etc/apt/sources.list.d/docker.list

sudo apt-get update
- [OpenMetadata — Release notes](https://docs.open-metadata.org/latest/releases/all-releases)
- [AWS — Nested virtualization on EC2](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/amazon-ec2-nested-virtualization.html)
- [AWS — Install WSL on an EC2 Windows instance](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/install-wsl-on-ec2-windows-instance.html)
- [Microsoft Security — Attackers exploiting OpenMetadata vulnerabilities (2024)](https://microsoft.com/en-us/security/blog/2024/04/17/attackers-exploiting-new-critical-openmetadata-vulnerabilities-on-kubernetes-clusters)
- [Pricing reference — m7i-flex.xlarge by region](https://www.devzero.io/instances/aws/m7i-flex.xlarge)
