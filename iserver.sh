#!/bin/bash

# Complete High-Performance Server Deployment Script for 34766.ru
# Ubuntu 22.04 LTS | All requested features | Production Ready

set -euo pipefail
IFS=$'\n\t'

# Configuration
readonly DOMAIN="34766.ru"
readonly EMAIL="admin@${DOMAIN}"
readonly SERVER_IP=$(hostname -I | awk '{print $1}')
readonly TIMESTAMP=$(date +%Y%m%d_%H%M%S)
readonly LOG_FILE="/var/log/server-deployment-${TIMESTAMP}.log"
readonly CPU_CORES=$(nproc)
readonly TOTAL_MEM=$(grep MemTotal /proc/meminfo | awk '{print $2}')
readonly MEMORY_MB=$((TOTAL_MEM / 1024))

# Colors and formatting
readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly NC='\033[0m'
readonly BOLD='\033[1m'

# Generate secure passwords
readonly MYSQL_ROOT_PASSWORD=$(openssl rand -base64 32 | tr -dc 'a-zA-Z0-9!@#$%^&*()_+-=' | head -c 24)
readonly REDIS_PASSWORD=$(openssl rand -base64 32 | tr -dc 'a-zA-Z0-9' | head -c 32)
readonly WEBMIN_PASSWORD=$(openssl rand -base64 32 | tr -dc 'a-zA-Z0-9' | head -c 16)
readonly POSTFIX_DB_PASSWORD=$(openssl rand -base64 32 | tr -dc 'a-zA-Z0-9' | head -c 24)

# Logging functions
log() { echo -e "${BLUE}[INFO]${NC} $1" | tee -a "$LOG_FILE"; }
success() { echo -e "${GREEN}[SUCCESS]${NC} $1" | tee -a "$LOG_FILE"; }
warning() { echo -e "${YELLOW}[WARNING]${NC} $1" | tee -a "$LOG_FILE"; }
error() { echo -e "${RED}[ERROR]${NC} $1" | tee -a "$LOG_FILE"; exit 1; }

# Check root
check_root() {
    if [[ $EUID -ne 0 ]]; then
        error "This script must be run as root"
    fi
}

# System setup
system_setup() {
    log "Starting system setup..."
    apt update -y && apt upgrade -y
    apt install -y curl wget git unzip build-essential software-properties-common ufw fail2ban
}

# Add repositories
add_repositories() {
    log "Adding repositories..."
    add-apt-repository ppa:ondrej/php -y
    add-apt-repository ppa:ondrej/nginx -y
    curl -fsSL https://deb.nodesource.com/setup_18.x | bash -
    
    # Webmin repository
    wget -q -O- http://www.webmin.com/jcameron-key.asc | gpg --dearmor > /etc/apt/trusted.gpg.d/webmin.gpg
    echo "deb [signed-by=/etc/apt/trusted.gpg.d/webmin.gpg] http://download.webmin.com/download/repository sarge contrib" > /etc/apt/sources.list.d/webmin.list
    
    apt update -y
}

# Kernel optimization
optimize_kernel() {
    log "Optimizing kernel parameters..."
    
    cat > /etc/sysctl.d/99-optimization.conf <<EOF
net.core.rmem_max = 134217728
net.core.wmem_max = 134217728
net.ipv4.tcp_rmem = 4096 87380 134217728
net.ipv4.tcp_wmem = 4096 65536 134217728
net.ipv4.tcp_window_scaling = 1
net.ipv4.tcp_timestamps = 1
net.ipv4.tcp_sack = 1
net.core.somaxconn = 3240000
net.core.netdev_max_backlog = 5000
vm.swappiness = 10
vm.vfs_cache_pressure = 50
fs.file-max = 2097152
EOF

    sysctl -p /etc/sysctl.d/99-optimization.conf
}

# Install PHP with optimization
install_php() {
    log "Installing and optimizing PHP..."
    
    apt install -y php8.2 php8.2-fpm php8.2-cli php8.2-mysql php8.2-curl \
    php8.2-gd php8.2-mbstring php8.2-xml php8.2-zip php8.2-bcmath \
    php8.2-opcache php8.2-redis php8.2-memcached

    # PHP-FPM optimization
    local pm_max_children=$((MEMORY_MB / 80))
    cat > /etc/php/8.2/fpm/pool.d/www.conf <<EOF
[www]
pm = dynamic
pm.max_children = $pm_max_children
pm.start_servers = $((CPU_CORES * 4))
pm.min_spare_servers = $((CPU_CORES * 2))
pm.max_spare_servers = $((CPU_CORES * 6))
pm.max_requests = 1000
php_admin_value[memory_limit] = 256M
php_admin_value[max_execution_time] = 300
EOF

    # OPcache optimization
    cat > /etc/php/8.2/fpm/conf.d/10-opcache.ini <<EOF
opcache.enable=1
opcache.memory_consumption=256
opcache.interned_strings_buffer=16
opcache.max_accelerated_files=20000
opcache.jit=1255
opcache.jit_buffer_size=256M
EOF

    systemctl restart php8.2-fpm
}

# Install MySQL with optimization
install_mysql() {
    log "Installing and optimizing MySQL..."
    
    apt install -y mysql-server mysql-client

    # MySQL optimization
    local innodb_buffer_pool_size=$((MEMORY_MB * 70 / 100))M
    cat > /etc/mysql/mysql.conf.d/optimization.cnf <<EOF
[mysqld]
innodb_buffer_pool_size = $innodb_buffer_pool_size
innodb_log_file_size = $((MEMORY_MB / 16))M
innodb_flush_log_at_trx_commit = 2
innodb_flush_method = O_DIRECT
max_connections = 1000
query_cache_type = 0
query_cache_size = 0
EOF

    # Secure MySQL
    mysql --user=root <<EOF
ALTER USER 'root'@'localhost' IDENTIFIED WITH mysql_native_password BY '${MYSQL_ROOT_PASSWORD}';
DELETE FROM mysql.user WHERE User='';
DELETE FROM mysql.user WHERE User='root' AND Host NOT IN ('localhost', '127.0.0.1', '::1');
DROP DATABASE IF EXISTS test;
DELETE FROM mysql.db WHERE Db='test' OR Db='test\\_%';
FLUSH PRIVILEGES;
EOF

    systemctl restart mysql
}

# Install Nginx with optimization
install_nginx() {
    log "Installing and optimizing Nginx..."
    
    apt install -y nginx

    # Nginx optimization
    cat > /etc/nginx/nginx.conf <<EOF
user www-data;
worker_processes $CPU_CORES;
worker_rlimit_nofile 1048576;

events {
    worker_connections 65536;
    multi_accept on;
    use epoll;
}

http {
    sendfile on;
    tcp_nopush on;
    tcp_nodelay on;
    keepalive_timeout 65;
    keepalive_requests 100000;
    server_tokens off;
    
    gzip on;
    gzip_vary on;
    gzip_comp_level 6;
    gzip_types text/plain text/css application/json application/javascript text/xml application/xml application/xml+rss text/javascript;
    
    include /etc/nginx/conf.d/*.conf;
    include /etc/nginx/sites-enabled/*;
}
EOF

    # Create domain configuration
    cat > /etc/nginx/sites-available/${DOMAIN} <<EOF
server {
    listen 80;
    server_name ${DOMAIN} www.${DOMAIN};
    root /var/www/${DOMAIN}/public;
    index index.php index.html index.htm;
    
    location / {
        try_files \$uri \$uri/ /index.php?\$args;
    }
    
    location ~ \.php\$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/var/run/php/php8.2-fpm.sock;
    }
    
    location /ws {
        proxy_pass http://127.0.0.1:3000;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
    }
}
EOF

    ln -sf /etc/nginx/sites-available/${DOMAIN} /etc/nginx/sites-enabled/
    rm -f /etc/nginx/sites-enabled/default
    nginx -t
    systemctl restart nginx
}

# Install Certbot and get SSL
install_certbot() {
    log "Installing Certbot and obtaining SSL..."
    
    apt install -y certbot python3-certbot-nginx
    
    # Create web directory
    mkdir -p /var/www/${DOMAIN}/public
    echo "<h1>${DOMAIN} is working!</h1>" > /var/www/${DOMAIN}/public/index.html
    chown -R www-data:www-data /var/www/${DOMAIN}
    
    # Obtain SSL certificate
    certbot --nginx -d ${DOMAIN} -d www.${DOMAIN} \
        --non-interactive --agree-tos \
        --email ${EMAIL} --redirect
    
    # Auto-renewal
    (crontab -l 2>/dev/null; echo "0 3 * * * /usr/bin/certbot renew --quiet --post-hook \"systemctl reload nginx\"") | crontab -
}

# Install Webmin control panel
install_webmin() {
    log "Installing Webmin control panel..."
    
    apt install -y webmin
    
    # Set Webmin password
    /usr/share/webmin/changepass.pl /etc/webmin root "${WEBMIN_PASSWORD}"
    
    # Configure Webmin
    sed -i 's/ssl=0/ssl=1/' /etc/webmin/miniserv.conf
    systemctl restart webmin
}

# Install Postfix mail server with PostfixAdmin
install_postfix() {
    log "Installing Postfix mail server with management panel..."
    
    # Install packages
    apt install -y \
        postfix postfix-mysql \
        dovecot-core dovecot-imapd dovecot-lmtpd \
        dovecot-mysql postfixadmin roundcube \
        roundcube-mysql roundcube-plugins-extra \
        opendkim opendkim-tools
    
    # Configure Postfix for MySQL
    postconf -e "myhostname = mail.${DOMAIN}"
    postconf -e "mydestination = localhost"
    postconf -e "mynetworks = 127.0.0.0/8 [::ffff:127.0.0.0]/104 [::1]/128"
    postconf -e "inet_interfaces = all"
    postconf -e "message_size_limit = 52428800"
    
    # Create PostfixAdmin database
    mysql -u root -p${MYSQL_ROOT_PASSWORD} <<EOF
CREATE DATABASE postfixadmin CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER 'postfixadmin'@'localhost' IDENTIFIED BY '${POSTFIX_DB_PASSWORD}';
GRANT ALL PRIVILEGES ON postfixadmin.* TO 'postfixadmin'@'localhost';
FLUSH PRIVILEGES;
EOF

    # Configure PostfixAdmin
    cat > /etc/postfixadmin/config.inc.php <<EOF
<?php
\$CONF['database_type'] = 'mysqli';
\$CONF['database_host'] = 'localhost';
\$CONF['database_user'] = 'postfixadmin';
\$CONF['database_password'] = '${POSTFIX_DB_PASSWORD}';
\$CONF['database_name'] = 'postfixadmin';
\$CONF['setup_password'] = '$(openssl rand -base64 24)';
\$CONF['default_aliases'] = array (
    'abuse'      => 'abuse@${DOMAIN}',
    'hostmaster' => 'hostmaster@${DOMAIN}',
    'postmaster' => 'postmaster@${DOMAIN}',
    'webmaster'  => 'webmaster@${DOMAIN}'
);
\$CONF['domain_path'] = 'YES';
\$CONF['domain_in_mailbox'] = 'NO';
?>
EOF

    # Configure Roundcube
    cat > /etc/roundcube/config.inc.php <<EOF
<?php
\$config['db_dsnw'] = 'mysql://roundcube:$(openssl rand -base64 24)@localhost/roundcubemail';
\$config['default_host'] = 'ssl://localhost';
\$config['smtp_server'] = 'ssl://localhost';
\$config['smtp_port'] = 465;
\$config['product_name'] = '${DOMAIN} Webmail';
\$config['plugins'] = array('archive', 'zipdownload');
?>
EOF

    systemctl restart postfix dovecot
}

# Install Redis with optimization
install_redis() {
    log "Installing Redis..."
    
    apt install -y redis-server
    
    # Secure Redis
    sed -i "s/^# requirepass .*/requirepass ${REDIS_PASSWORD}/" /etc/redis/redis.conf
    sed -i 's/^supervised no/supervised systemd/' /etc/redis/redis.conf
    
    systemctl restart redis
}

# Install Node.js and WebSocket example
install_nodejs() {
    log "Installing Node.js and WebSocket server..."
    
    apt install -y nodejs npm
    npm install -g pm2
    
    # Create WebSocket server
    mkdir -p /opt/websocket-server
    cat > /opt/websocket-server/package.json <<EOF
{
  "name": "websocket-server",
  "version": "1.0.0",
  "dependencies": {
    "ws": "^8.13.0"
  }
}
EOF

    cat > /opt/websocket-server/server.js <<EOF
const WebSocket = require('ws');
const wss = new WebSocket.Server({ port: 3000 });

wss.on('connection', function connection(ws) {
    console.log('Client connected');
    ws.on('message', function incoming(message) {
        console.log('Received:', message.toString());
        ws.send('Echo: ' + message);
    });
    ws.send('Welcome to WebSocket server!');
});
console.log('WebSocket server running on port 3000');
EOF

    cd /opt/websocket-server
    npm install
    pm2 start server.js --name "websocket-${DOMAIN}"
    pm2 save
    pm2 startup
}

# Configure firewall
configure_firewall() {
    log "Configuring firewall..."
    
    ufw --force reset
    ufw default deny incoming
    ufw default allow outgoing
    
    ufw allow 22/tcp comment 'SSH'
    ufw allow 80/tcp comment 'HTTP'
    ufw allow 443/tcp comment 'HTTPS'
    ufw allow 10000/tcp comment 'Webmin'
    ufw allow 25/tcp comment 'SMTP'
    ufw allow 587/tcp comment 'SMTP Submission'
    ufw allow 465/tcp comment 'SMTPS'
    ufw allow 993/tcp comment 'IMAPS'
    ufw allow 995/tcp comment 'POP3S'
    ufw allow 3000/tcp comment 'WebSocket'
    
    ufw --force enable
}

# Configure fail2ban
configure_fail2ban() {
    log "Configuring fail2ban..."
    
    cat > /etc/fail2ban/jail.local <<EOF
[DEFAULT]
bantime = 3600
findtime = 600
maxretry = 5

[sshd]
enabled = true

[nginx-http-auth]
enabled = true

[postfix]
enabled = true

[dovecot]
enabled = true

[webmin-auth]
enabled = true
EOF

    systemctl enable fail2ban
    systemctl restart fail2ban
}

# Create admin scripts and info
create_admin_tools() {
    log "Creating administration tools..."
    
    # Server status script
    cat > /usr/local/bin/server-status <<EOF
#!/bin/bash
echo "=== Server Status ==="
echo "Uptime: \$(uptime)"
echo "Load: \$(cat /proc/loadavg)"
echo "Memory: \$(free -h | awk '/Mem:/ {print \$3"/"\$2}')"
echo "Disk: \$(df -h / | awk 'NR==2 {print \$3"/"\$2}')"
echo ""
echo "=== Services ==="
systemctl status nginx php8.2-fpm mysql redis postfix dovecot webmin --no-pager -l
EOF

    chmod +x /usr/local/bin/server-status

    # Create info file
    cat > /root/server-info.txt <<EOF
=== SERVER DEPLOYMENT COMPLETE ===
Domain: ${DOMAIN}
Server IP: ${SERVER_IP}
Deployment Time: $(date)

=== CREDENTIALS ===
MySQL Root: root / ${MYSQL_ROOT_PASSWORD}
Webmin: https://${SERVER_IP}:10000 (root / ${WEBMIN_PASSWORD})
Redis Password: ${REDIS_PASSWORD}
PostfixAdmin DB: postfixadmin / ${POSTFIX_DB_PASSWORD}

=== ACCESS URLs ===
Webmin Panel: https://${SERVER_IP}:10000
Roundcube Webmail: https://${SERVER_IP}/roundcube
PostfixAdmin: https://${SERVER_IP}/postfixadmin
Website: https://${DOMAIN}

=== SERVICES ===
- Nginx with PHP 8.2 FPM
- MySQL with optimization
- Redis with authentication
- Postfix + Dovecot Mail Server
- Webmin Control Panel
- Certbot SSL with auto-renewal
- Node.js + WebSocket server
- Fail2ban protection

=== NEXT STEPS ===
1. Configure DNS for ${DOMAIN}
2. Setup PostfixAdmin at https://${SERVER_IP}/postfixadmin
3. Configure Roundcube webmail
4. Create mail domains and accounts
5. Deploy your applications

EOF

    chmod 600 /root/server-info.txt
}

# Main execution
main() {
    check_root
    
    echo -e "${BOLD}${GREEN}=== Complete Server Deployment ===${NC}"
    echo -e "${BOLD}Domain:${NC} ${DOMAIN}"
    echo -e "${BOLD}Start time:${NC} $(date)\n"
    
    local steps=(
        system_setup
        add_repositories
        optimize_kernel
        install_php
        install_mysql
        install_nginx
        install_certbot
        install_webmin
        install_postfix
        install_redis
        install_nodejs
        configure_firewall
        configure_fail2ban
        create_admin_tools
    )
    
    for step in "${steps[@]}"; do
        log "Executing: ${step}"
        if $step; then
            success "Completed: ${step}"
        else
            error "Failed: ${step}"
        fi
    done
    
    success "Server deployment completed successfully!"
    echo -e "\n${BOLD}=== DEPLOYMENT SUMMARY ===${NC}"
    echo -e "Check complete details: /root/server-info.txt"
    echo -e "Webmin panel: ${BOLD}https://${SERVER_IP}:10000${NC}"
    echo -e "PostfixAdmin: ${BOLD}https://${SERVER_IP}/postfixadmin${NC}"
    echo -e "Webmail: ${BOLD}https://${SERVER_IP}/roundcube${NC}"
    echo -e "\n${YELLOW}Remember to:${NC}"
    echo -e "1. Configure DNS records"
    echo -e "2. Setup mail accounts in PostfixAdmin"
    echo -e "3. Change default passwords"
    echo -e "4. Setup monitoring and backups\n"
}

# Run main function
main "$@" 2>&1 | tee -a "$LOG_FILE"
