#!/bin/bash

# Цвета для вывода
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Логирование
LOG_FILE="/var/log/server-setup.log"
exec > >(tee -a $LOG_FILE) 2>&1

print_status() { echo -e "${GREEN}[✓]${NC} $1"; }
print_error() { echo -e "${RED}[✗]${NC} $1"; }
print_warning() { echo -e "${YELLOW}[!]${NC} $1"; }
print_info() { echo -e "${BLUE}[i]${NC} $1"; }

# Генерация безопасных паролей
generate_password() {
    tr -dc 'A-Za-z0-9!@#$%^&*()' < /dev/urandom | head -c 16
}

# Проверка root
[ "$EUID" -ne 0 ] && { print_error "Запустите с sudo"; exit 1; }

print_status "Начало профессиональной установки сервера..."

## Конфигурация
SERVER_IP=$(hostname -I | awk '{print $1}')
MYSQL_ROOT_PASSWORD=$(generate_password)
ADMIN_PASSWORD=$(generate_password)
APP_DOMAIN="server.$(hostname)"

## 1. Базовая система
print_status "Базовая настройка системы..."
export DEBIAN_FRONTEND=noninteractive
apt update && apt full-upgrade -y
apt install -y curl wget git vim htop ufw unzip fail2ban unattended-upgrades \
    software-properties-common apt-transport-https ca-certificates gnupg

## 2. Безопасность
print_status "Настройка безопасности..."
# UFW
ufw allow ssh
ufw allow http
ufw allow https
ufw --force enable

# Fail2Ban
cp /etc/fail2ban/jail.conf /etc/fail2ban/jail.local
systemctl enable fail2ban

# SSH hardening
sed -i 's/#PasswordAuthentication yes/PasswordAuthentication no/' /etc/ssh/sshd_config
sed -i 's/#PermitRootLogin prohibit-password/PermitRootLogin no/' /etc/ssh/sshd_config
echo "AllowUsers serveradmin" >> /etc/ssh/sshd_config

## 3. Современные версии ПО
print_status "Установка современного ПО..."

# Node.js 20.x
curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
apt install -y nodejs

# PHP 8.3
add-apt-repository ppa:ondrej/php -y
apt update
apt install -y php8.3-fpm php8.3-mysql php8.3-mbstring php8.3-xml \
    php8.3-curl php8.3-zip php8.3-gd php8.3-intl php8.3-bcmath \
    php8.3-opcache php8.3-redis

# Python
apt install -y python3.11 python3.11-venv python3.11-dev

# Database
apt install -y mysql-server redis-server

## 4. Веб-сервер с оптимизацией
print_status "Установка и оптимизация Nginx..."
apt install -y nginx

# Оптимизация Nginx
CPU_CORES=$(nproc)
cat > /etc/nginx/nginx.conf << EOL
user www-data;
worker_processes auto;
worker_rlimit_nofile 100000;
pid /run/nginx.pid;

events {
    worker_connections 4096;
    multi_accept on;
    use epoll;
}

http {
    sendfile on;
    tcp_nopush on;
    tcp_nodelay on;
    keepalive_timeout 30;
    keepalive_requests 1000;
    reset_timedout_connection on;
    
    types_hash_max_size 2048;
    server_tokens off;
    
    gzip on;
    gzip_vary on;
    gzip_min_length 1024;
    gzip_types text/plain text/css application/json application/javascript text/xml application/xml application/xml+rss text/javascript;
    
    open_file_cache max=200000 inactive=20s;
    open_file_cache_valid 30s;
    open_file_cache_min_uses 2;
    open_file_cache_errors on;
    
    include /etc/nginx/mime.types;
    default_type application/octet-stream;
    include /etc/nginx/conf.d/*.conf;
    include /etc/nginx/sites-enabled/*;
}
EOL

## 5. Безопасная настройка MySQL
print_status "Безопасная настройка MySQL..."
mysql -e "ALTER USER 'root'@'localhost' IDENTIFIED WITH mysql_native_password BY '${MYSQL_ROOT_PASSWORD}';"
mysql -e "DELETE FROM mysql.user WHERE User='';"
mysql -e "DELETE FROM mysql.user WHERE User='root' AND Host NOT IN ('localhost', '127.0.0.1', '::1');"
mysql -e "DROP DATABASE IF EXISTS test;"
mysql -e "FLUSH PRIVILEGES;"

# Создание пользователя для приложений
mysql -e "CREATE USER 'app_user'@'localhost' IDENTIFIED BY '$(generate_password)';"
mysql -e "GRANT ALL PRIVILEGES ON *.* TO 'app_user'@'localhost' WITH GRANT OPTION;"

## 6. Современная панель управления - CasaOS
print_status "Установка CasaOS..."
curl -fsSL https://get.casaos.io | bash

## 7. Альтернатива - CloudPanel
print_status "Установка CloudPanel..."
wget -O cloudpanel.sh https://installer.cloudpanel.io/ce/latest/ubuntu-22.04.sh
bash cloudpanel.sh

## 8. Docker для изоляции приложений
print_status "Установка Docker..."
curl -fsSL https://get.docker.com | sh
usermod -aG docker www-data

# Docker Compose
curl -L "https://github.com/docker/compose/releases/download/v2.23.0/docker-compose-$(uname -s)-$(uname -m)" -o /usr/local/bin/docker-compose
chmod +x /usr/local/bin/docker-compose

## 9. Мониторинг
print_status "Установка системы мониторинга..."
# Netdata
bash <(curl -Ss https://my-netdata.io/kickstart.sh) --non-interactive

## 10. Резервное копирование
print_status "Настройка резервного копирования..."
apt install -y borgbackup

## 11. Создание структуры
print_status "Создание структуры каталогов..."
mkdir -p /opt/{apps,backups,scripts,configs}
mkdir -p /var/www/{html,apps,logs}

## 12. Пример приложения в Docker
print_status "Создание примеров приложений..."

# Docker Compose для Node.js
cat > /opt/apps/node-app/docker-compose.yml << EOL
version: '3.8'
services:
  app:
    image: node:18-alpine
    container_name: node-app
    working_dir: /app
    volumes:
      - ./app:/app
      - /var/www/logs/node-app:/app/logs
    ports:
      - "3000:3000"
    environment:
      - NODE_ENV=production
    restart: unless-stopped
    networks:
      - app-network

networks:
  app-network:
    driver: bridge
EOL

# Docker Compose для Python
cat > /opt/apps/python-app/docker-compose.yml << EOL
version: '3.8'
services:
  app:
    image: python:3.11-slim
    container_name: python-app
    working_dir: /app
    volumes:
      - ./app:/app
      - /var/www/logs/python-app:/app/logs
    ports:
      - "8000:8000"
    environment:
      - PYTHONUNBUFFERED=1
    restart: unless-stopped
    networks:
      - app-network

networks:
  app-network:
    driver: bridge
EOL

## 13. Nginx Proxy Manager
print_status "Установка Nginx Proxy Manager..."
docker run -d \
    --name nginx-proxy-manager \
    -p 80:80 \
    -p 81:81 \
    -p 443:443 \
    -v /opt/nginx-proxy-manager/data:/data \
    -v /opt/nginx-proxy-manager/letsencrypt:/etc/letsencrypt \
    --restart unless-stopped \
    jc21/nginx-proxy-manager:latest

## 14. Скрипты управления
print_status "Создание скриптов управления..."

# Скрипт мониторинга
cat > /usr/local/bin/server-status << 'EOL'
#!/bin/bash
echo "=== SYSTEM STATUS ==="
echo "Uptime: $(uptime -p)"
echo "Load: $(cat /proc/loadavg | awk '{print $1", "$2", "$3}')"
echo "Memory: $(free -h | awk '/Mem:/ {print $3"/"$2}')"
echo "Disk: $(df -h / | awk 'NR==2 {print $3"/"$2}')"
echo ""
echo "=== SERVICES ==="
systemctl is-active nginx mysql docker
echo ""
echo "=== CONTAINERS ==="
docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
EOL

chmod +x /usr/local/bin/server-status

## 15. Финальная настройка
print_status "Финальная настройка..."
# Автоматические обновления
dpkg-reconfigure -plow unattended-upgrades

# Оптимизация ядра
cat >> /etc/sysctl.conf << EOL
net.core.somaxconn = 65536
net.ipv4.tcp_max_syn_backlog = 65536
net.core.netdev_max_backlog = 65536
vm.swappiness = 10
vm.vfs_cache_pressure = 50
EOL

sysctl -p

## 16. Запуск сервисов
print_status "Запуск сервисов..."
systemctl enable nginx mysql docker
systemctl start nginx mysql docker

## 17. Вывод информации
print_status "Установка завершена!"
echo ""
echo "=== ДОСТУП К ПАНЕЛЯМ ==="
echo "🌐 CasaOS: http://${SERVER_IP}"
echo "☁️ CloudPanel: https://${SERVER_IP}:8443"
echo "🔧 Nginx Proxy Manager: http://${SERVER_IP}:81"
echo "📊 Netdata: http://${SERVER_IP}:19999"
echo ""
echo "=== УЧЕТНЫЕ ДАННЫЕ ==="
echo "MySQL Root: root / ${MYSQL_ROOT_PASSWORD}"
echo "CloudPanel: admin / admin (сменить при первом входе)"
echo "NPM Manager: admin@example.com / changeme"
echo ""
echo "=== РЕКОМЕНДАЦИИ ==="
echo "1. Сразу смените все пароли по умолчанию"
echo "2. Настройте SSL сертификаты"
echo "3. Настройте регулярные бэкапы"
echo "4. Включите мониторинг"
echo ""
echo "Лог установки: ${LOG_FILE}"