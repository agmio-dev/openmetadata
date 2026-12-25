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


0--------------

cd /opt/openmetadata
sudo rm -f docker-compose.override.yml
sudo tee docker-compose.override.yml >/dev/null <<'EOF'
services:
  mysql:
    volumes:
      - type: bind
        source: /mnt/mysql-data/db
        target: /var/lib/mysql
        bind:
          create_host_path: false
      - type: bind
        source: /opt/openmetadata/mysql-disk.cnf
        target: /etc/mysql/conf.d/mysql-disk.cnf
        read_only: true
EOF
cat -A docker-compose.override.yml | head -6   # spaces only, no ^I
