#!/usr/bin/env bash
# =============================================================================
#  Instalador automático de phpIPAM 1.8.x
#  Ubuntu Server 24.04 / 26.04 LTS — Apache + mod_php + MariaDB
#
#  Uso:
#    sudo bash instalar-phpipam.sh -d ipam.example.com [-e admin@example.com] [-v v1.8.3]
#
#  Opciones:
#    -d  FQDN del servidor (obligatorio). Usa la IP si no tienes dominio.
#    -e  Email para Let's Encrypt. Si se indica, activa HTTPS con certbot.
#    -v  Tag/rama de phpIPAM (por defecto v1.8.3; usa "1.8" para la rama de mantenimiento).
#    -z  Zona horaria (por defecto America/Bogota).
#
#  Es re-ejecutable: reutiliza la contraseña de BD guardada y no reimporta el esquema.
# =============================================================================
set -Eeuo pipefail

# ----------------------------- Parámetros ------------------------------------
PHPIPAM_VERSION="v1.8.3"
FQDN=""
LE_EMAIL=""
TZ_NAME="America/Bogota"
INSTALL_DIR="/var/www/phpipam"
DB_NAME="phpipam"
DB_USER="phpipam"
CRED_FILE="/root/phpipam-credenciales.txt"
BACKUP_DIR="/var/backups/phpipam"
BACKUP_CNF="/etc/phpipam-backup.cnf"

usage() { sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

while getopts ":d:e:v:z:h" opt; do
  case "$opt" in
    d) FQDN="$OPTARG" ;;
    e) LE_EMAIL="$OPTARG" ;;
    v) PHPIPAM_VERSION="$OPTARG" ;;
    z) TZ_NAME="$OPTARG" ;;
    *) usage ;;
  esac
done

# ----------------------------- Utilidades ------------------------------------
log()  { echo -e "\e[1;32m[+]\e[0m $*"; }
warn() { echo -e "\e[1;33m[!]\e[0m $*"; }
die()  { echo -e "\e[1;31m[x]\e[0m $*" >&2; exit 1; }
trap 'die "Falló en la línea $LINENO: $BASH_COMMAND"' ERR

# ----------------------------- Validaciones ----------------------------------
[[ $EUID -eq 0 ]] || die "Ejecuta como root (sudo)."
[[ -n "$FQDN" ]]  || usage
. /etc/os-release
[[ "${ID:-}" == "ubuntu" ]] || die "Este script es para Ubuntu (detectado: ${ID:-desconocido})."
case "${VERSION_ID:-}" in
  24.04|26.04) ;;
  *) warn "Ubuntu ${VERSION_ID} no probado; se continúa de todas formas." ;;
esac

export DEBIAN_FRONTEND=noninteractive

# ----------------------------- 1. Sistema ------------------------------------
log "Actualizando sistema y fijando zona horaria ($TZ_NAME)..."
apt-get update -qq
apt-get -y -qq full-upgrade
timedatectl set-timezone "$TZ_NAME" || warn "No se pudo fijar la zona horaria del sistema."

# ----------------------------- 2. Paquetes -----------------------------------
log "Instalando MariaDB, Apache, PHP y utilidades..."
apt-get -y -qq install \
  mariadb-server mariadb-client \
  apache2 libapache2-mod-php php-cli \
  php-mysql php-gmp php-ldap php-mbstring php-xml php-curl \
  php-intl php-gd php-snmp php-pear \
  git fping openssl cron

systemctl enable --now mariadb apache2 cron

PHPV=$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')
log "PHP detectado: $PHPV"
php -r 'exit(version_compare(PHP_VERSION, "7.2.0", ">=") && version_compare(PHP_VERSION, "8.6.0", "<") ? 0 : 1);' \
  || die "PHP $PHPV fuera del rango soportado por phpIPAM 1.8.x (7.2 – 8.5)."

# Módulos requeridos
MISSING=()
for m in pdo_mysql gmp ldap mbstring sockets openssl pcntl SimpleXML gettext json session filter; do
  php -m | grep -qix "$m" || MISSING+=("$m")
done
[[ ${#MISSING[@]} -eq 0 ]] || die "Faltan módulos PHP: ${MISSING[*]}"

log "Configurando date.timezone en php.ini (apache2 y cli)..."
for SAPI in apache2 cli; do
  INI="/etc/php/$PHPV/$SAPI/php.ini"
  [[ -f "$INI" ]] && sed -i "s|^;*\s*date.timezone\s*=.*|date.timezone = $TZ_NAME|" "$INI"
done

# ----------------------------- 3. MariaDB ------------------------------------
# Reutiliza la contraseña si el script ya se ejecutó antes
if [[ -f "$CRED_FILE" ]] && grep -q '^DB_PASS=' "$CRED_FILE"; then
  DB_PASS=$(grep '^DB_PASS=' "$CRED_FILE" | cut -d= -f2-)
  log "Reutilizando contraseña de BD existente en $CRED_FILE"
else
  DB_PASS=$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 32)
fi

log "Asegurando MariaDB (equivalente no interactivo a mariadb-secure-installation)..."
mariadb <<'SQL'
DELETE FROM mysql.global_priv WHERE User='';
DELETE FROM mysql.global_priv WHERE User='root' AND Host NOT IN ('localhost','127.0.0.1','::1');
DROP DATABASE IF EXISTS test;
DELETE FROM mysql.db WHERE Db='test' OR Db='test\\_%';
FLUSH PRIVILEGES;
SQL

log "Creando base de datos y usuario '$DB_USER'..."
mariadb <<SQL
CREATE DATABASE IF NOT EXISTS \`$DB_NAME\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '$DB_USER'@'localhost' IDENTIFIED BY '$DB_PASS';
ALTER USER '$DB_USER'@'localhost' IDENTIFIED BY '$DB_PASS';
GRANT ALL PRIVILEGES ON \`$DB_NAME\`.* TO '$DB_USER'@'localhost';
FLUSH PRIVILEGES;
SQL

# ----------------------------- 4. phpIPAM ------------------------------------
GIT="git -c safe.directory=$INSTALL_DIR"
if [[ -d "$INSTALL_DIR/.git" ]]; then
  log "phpIPAM ya existe; actualizando a $PHPIPAM_VERSION..."
  $GIT -C "$INSTALL_DIR" fetch --tags --quiet origin
else
  log "Clonando phpIPAM en $INSTALL_DIR..."
  git clone --quiet --recursive https://github.com/phpipam/phpipam.git "$INSTALL_DIR"
fi

if $GIT -C "$INSTALL_DIR" rev-parse -q --verify "refs/tags/$PHPIPAM_VERSION" >/dev/null; then
  $GIT -C "$INSTALL_DIR" checkout --quiet "$PHPIPAM_VERSION"
else
  $GIT -C "$INSTALL_DIR" checkout --quiet -B "$PHPIPAM_VERSION" "origin/$PHPIPAM_VERSION" \
    || die "No existe el tag/rama '$PHPIPAM_VERSION'."
fi
$GIT -C "$INSTALL_DIR" submodule --quiet update --init --recursive

# ----------------------------- 5. config.php ---------------------------------
CFG="$INSTALL_DIR/config.php"
[[ -f "$CFG" ]] || cp "$INSTALL_DIR/config.dist.php" "$CFG"

log "Configurando $CFG..."
sed -i -E \
  -e "s|^(\s*\\\$db\['host'\]\s*=\s*).*|\1'127.0.0.1';|" \
  -e "s|^(\s*\\\$db\['user'\]\s*=\s*).*|\1'$DB_USER';|" \
  -e "s|^(\s*\\\$db\['pass'\]\s*=\s*).*|\1'$DB_PASS';|" \
  -e "s|^(\s*\\\$db\['name'\]\s*=\s*).*|\1'$DB_NAME';|" \
  -e "s|^(\s*\\\$db\['port'\]\s*=\s*).*|\13306;|" \
  "$CFG"

# El esquema se importa por CLI: el instalador web no hace falta
if grep -qE '^\s*\$disable_installer\s*=' "$CFG"; then
  sed -i -E 's|^(\s*\$disable_installer\s*=\s*).*|\1true;|' "$CFG"
else
  printf '\n/* Instalador web deshabilitado (instalación automática) */\n$disable_installer = true;\n' >> "$CFG"
fi

grep -q "'$DB_PASS'" "$CFG" || die "No se pudo escribir la contraseña en config.php; revísalo manualmente."

# ----------------------------- 6. Esquema ------------------------------------
if mariadb -N -e "SELECT 1 FROM information_schema.tables WHERE table_schema='$DB_NAME' AND table_name='settings';" | grep -q 1; then
  log "El esquema ya existe; no se reimporta."
else
  log "Importando db/SCHEMA.sql..."
  mariadb "$DB_NAME" < "$INSTALL_DIR/db/SCHEMA.sql"
fi

# Usar fping si la columna existe en esta versión del esquema
if mariadb -N -e "SELECT 1 FROM information_schema.columns WHERE table_schema='$DB_NAME' AND table_name='settings' AND column_name='scanPingType';" | grep -q 1; then
  mariadb "$DB_NAME" -e "UPDATE settings SET scanPingType='fping' WHERE id=1;"
  mariadb -N -e "SELECT 1 FROM information_schema.columns WHERE table_schema='$DB_NAME' AND table_name='settings' AND column_name='scanFPingPath';" | grep -q 1 \
    && mariadb "$DB_NAME" -e "UPDATE settings SET scanFPingPath='/usr/bin/fping' WHERE id=1;"
  log "Escaneo configurado con fping."
fi

# ----------------------------- 7. Apache -------------------------------------
log "Configurando VirtualHost de Apache..."
cat > /etc/apache2/sites-available/phpipam.conf <<EOF
<VirtualHost *:80>
    ServerName $FQDN
    DocumentRoot $INSTALL_DIR

    <Directory $INSTALL_DIR>
        Options -Indexes +FollowSymLinks
        AllowOverride All
        Require all granted
    </Directory>

    ErrorLog  \${APACHE_LOG_DIR}/phpipam-error.log
    CustomLog \${APACHE_LOG_DIR}/phpipam-access.log combined
</VirtualHost>
EOF

a2enmod -q rewrite
a2dissite -q 000-default 2>/dev/null || true
a2ensite -q phpipam

# ----------------------------- 8. Permisos -----------------------------------
log "Aplicando permisos..."
chown -R www-data:www-data "$INSTALL_DIR"
find "$INSTALL_DIR" -type d -exec chmod 750 {} +
find "$INSTALL_DIR" -type f -exec chmod 640 {} +

apache2ctl configtest
systemctl reload apache2

# ----------------------------- 9. Cron ---------------------------------------
log "Creando tareas programadas en /etc/cron.d/phpipam..."
cat > /etc/cron.d/phpipam <<EOF
# phpIPAM - generado por instalar-phpipam.sh
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
*/15 * * * * www-data /usr/bin/php $INSTALL_DIR/functions/scripts/pingCheck.php > /dev/null 2>&1
*/15 * * * * www-data /usr/bin/php $INSTALL_DIR/functions/scripts/discoveryCheck.php > /dev/null 2>&1
4 3 * * *    www-data /usr/bin/php $INSTALL_DIR/functions/scripts/remove_offline_addresses.php > /dev/null 2>&1
EOF
chmod 644 /etc/cron.d/phpipam

log "Configurando respaldo diario de la BD en $BACKUP_DIR..."
install -d -m 700 "$BACKUP_DIR"
cat > "$BACKUP_CNF" <<EOF
[mysqldump]
user=$DB_USER
password=$DB_PASS
EOF
chmod 600 "$BACKUP_CNF"

cat > /etc/cron.d/phpipam-backup <<EOF
# phpIPAM - respaldo diario, retención 10 días
15 2 * * * root /usr/bin/mysqldump --defaults-extra-file=$BACKUP_CNF --single-transaction $DB_NAME | gzip > $BACKUP_DIR/phpipam_\$(date +\%F).sql.gz && find $BACKUP_DIR -name '*.sql.gz' -mtime +10 -delete
EOF
chmod 644 /etc/cron.d/phpipam-backup

# Prueba rápida del script de ping como www-data
if ! sudo -u www-data /usr/bin/php "$INSTALL_DIR/functions/scripts/pingCheck.php" >/dev/null 2>&1; then
  warn "pingCheck.php devolvió error como www-data (normal si aún no hay subredes con ping check)."
fi

# ----------------------------- 10. HTTPS -------------------------------------
URL="http://$FQDN"
if [[ -n "$LE_EMAIL" ]]; then
  log "Solicitando certificado Let's Encrypt para $FQDN..."
  apt-get -y -qq install certbot python3-certbot-apache
  if certbot --apache -d "$FQDN" --redirect --agree-tos -m "$LE_EMAIL" --non-interactive; then
    URL="https://$FQDN"
  else
    warn "certbot falló (¿DNS apuntando al servidor y puerto 80 abierto?). Queda en HTTP."
  fi
fi

# ----------------------------- 11. Credenciales ------------------------------
cat > "$CRED_FILE" <<EOF
# phpIPAM - $(date '+%F %T')
URL=$URL
VERSION=$PHPIPAM_VERSION
WEB_USER=Admin
WEB_PASS_INICIAL=ipamadmin
DB_NAME=$DB_NAME
DB_USER=$DB_USER
DB_PASS=$DB_PASS
EOF
chmod 600 "$CRED_FILE"

echo
log "phpIPAM $PHPIPAM_VERSION instalado."
echo "    URL:          $URL"
echo "    Usuario web:  Admin / ipamadmin  (cámbiala en el primer inicio de sesión)"
echo "    Credenciales: $CRED_FILE"
echo "    Backups:      $BACKUP_DIR (diario 02:15, 10 días)"
