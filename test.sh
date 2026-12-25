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
