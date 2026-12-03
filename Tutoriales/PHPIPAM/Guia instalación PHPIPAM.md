# Guía de instalación de phpIPAM 1.8.x en Ubuntu (Apache + MariaDB)

> Actualizada para **phpIPAM v1.8.3** (última estable, rama `1.8`), según la documentación oficial y el README del repositorio.
> Probada como referencia para **Ubuntu Server 26.04 LTS** (PHP 8.5, MariaDB 11.8) y **24.04 LTS** (PHP 8.3).

## Compatibilidad

| Componente | Requisito |
|---|---|
| phpIPAM | 1.8.x (rama `1.8` / tag `v1.8.3`) |
| PHP | 7.2 a 8.5 (soportado oficialmente en 1.8.x) |
| Base de datos | MariaDB 10.2.1+ o MySQL 8.0+ (CTE recomendado; utf8mb4 obligatorio desde 1.6) |
| Web | Apache2 + mod_php (esta guía) o Nginx + php-fpm |

> ⚠️ phpIPAM 1.7.x solo soporta hasta PHP 8.3. En Ubuntu 26.04 (PHP 8.5) **hay que usar 1.8.x**.

## Requisitos

- Ubuntu Server 24.04 LTS o 26.04 LTS.
- Usuario con privilegios `sudo`.
- Un FQDN apuntando al servidor (ej. `ipam.example.com`) si se va a usar HTTPS.

---

## 1. Preparar el sistema

```bash
sudo apt update && sudo apt -y full-upgrade
sudo timedatectl set-timezone America/Bogota
```

## 2. Instalar MariaDB

```bash
sudo apt -y install mariadb-server mariadb-client
sudo systemctl enable --now mariadb
sudo mariadb-secure-installation
```

Crear base de datos y usuario dedicado (solo con permisos sobre `phpipam.*`):

```bash
sudo mariadb
```

```sql
CREATE DATABASE phpipam CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER 'phpipam'@'localhost' IDENTIFIED BY 'CAMBIAR_PASSWORD_DB';
GRANT ALL PRIVILEGES ON phpipam.* TO 'phpipam'@'localhost';
FLUSH PRIVILEGES;
EXIT;
```

## 3. Instalar Apache, PHP y extensiones

```bash
sudo apt -y install apache2 libapache2-mod-php php-cli \
  php-mysql php-gmp php-ldap php-mbstring php-xml php-curl \
  php-intl php-gd php-snmp php-pear \
  git fping
```

> Cambios frente a la guía anterior:
> - Se elimina `php-xmlrpc` (no existe desde PHP 8.0 y phpIPAM no lo requiere).
> - Se agregan `php-ldap` (módulo requerido por phpIPAM), `php-snmp` (descubrimiento SNMP), `php-cli` (scripts de cron) y `fping` (escaneo más rápido).
> - `pdo`, `session`, `sockets`, `openssl`, `json`, `gettext`, `filter` y `pcntl` ya vienen incluidos en `php-common`/`php-cli` de Ubuntu.

Verificar módulos:

```bash
php -v
php -m | grep -Ei 'pdo_mysql|gmp|ldap|mbstring|sockets|openssl|pcntl|simplexml|gettext|json'
```

Ajustar zona horaria de PHP (Apache y CLI):

```bash
PHPV=$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')
for SAPI in apache2 cli; do
  sudo sed -i 's|^;*date.timezone =.*|date.timezone = America/Bogota|' /etc/php/$PHPV/$SAPI/php.ini
done
```

## 4. Descargar phpIPAM

Se instala en `/var/www/phpipam` (ruta de la documentación oficial) y se fija la versión estable:

```bash
sudo git clone --recursive https://github.com/phpipam/phpipam.git /var/www/phpipam
cd /var/www/phpipam
sudo git checkout v1.8.3
sudo git submodule update --init --recursive
```

> Para seguir parches de mantenimiento en lugar de un tag fijo: `sudo git checkout -b 1.8 origin/1.8`.

## 5. Configurar `config.php`

```bash
sudo cp /var/www/phpipam/config.dist.php /var/www/phpipam/config.php
sudo nano /var/www/phpipam/config.php
```

```php
$db['host'] = '127.0.0.1';
$db['user'] = 'phpipam';
$db['pass'] = 'CAMBIAR_PASSWORD_DB';
$db['name'] = 'phpipam';
$db['port'] = 3306;
```

Si phpIPAM se sirve en un subdirectorio (ej. `http://servidor/phpipam/`), definir:

```php
define('BASE', "/phpipam/");
```

Si se usa en la raíz del vhost (como en esta guía), dejar `BASE` por defecto.

## 6. Importar el esquema de base de datos

Opción CLI (recomendada, no requiere dar credenciales de root al instalador web):

```bash
sudo mariadb phpipam < /var/www/phpipam/db/SCHEMA.sql
```

> Alternativa: usar el instalador web (`/install`) con una cuenta que pueda crear bases de datos. Si se importa por CLI, este paso se omite.

## 7. VirtualHost de Apache

```bash
sudo a2dissite 000-default
sudo a2enmod rewrite
sudo nano /etc/apache2/sites-available/phpipam.conf
```

```apache
<VirtualHost *:80>
    ServerName ipam.example.com
    DocumentRoot /var/www/phpipam

    <Directory /var/www/phpipam>
        Options -Indexes +FollowSymLinks
        AllowOverride All
        Require all granted
    </Directory>

    ErrorLog  ${APACHE_LOG_DIR}/phpipam-error.log
    CustomLog ${APACHE_LOG_DIR}/phpipam-access.log combined
</VirtualHost>
```

> `AllowOverride All` es necesario: phpIPAM usa `.htaccess` con `mod_rewrite` para las URLs.

## 8. Permisos

Solo sobre el directorio de phpIPAM (no todo `/var/www/html`):

```bash
sudo chown -R www-data:www-data /var/www/phpipam
sudo find /var/www/phpipam -type d -exec chmod 750 {} \;
sudo find /var/www/phpipam -type f -exec chmod 640 {} \;
```

```bash
sudo a2ensite phpipam
sudo apache2ctl configtest && sudo systemctl reload apache2
```

## 9. HTTPS (recomendado)

```bash
sudo apt -y install certbot python3-certbot-apache
sudo certbot --apache -d ipam.example.com --redirect
```

Si phpIPAM queda detrás de un proxy inverso que termina TLS, revisar en `config.php` la opción `$trust_x_forwarded_headers` (solo activarla si el proxy es de confianza).

## 10. Primer acceso

Abrir `https://ipam.example.com` (o la IP del servidor).

- Usuario: `Admin`
- Contraseña: `ipamadmin`

**Cambiar la contraseña en el primer inicio de sesión.**

Luego, en **Administración → Configuración del servidor**:
- Activar *Ping check* / *Discovery* según necesidad.
- En **Administración → Configuración → Scan**, seleccionar `fping` como tipo de escaneo y ruta `/usr/bin/fping`.

## 11. Deshabilitar el instalador

Una vez operativo, bloquear los scripts de `/install` en `config.php`:

```php
$disable_installer = true;
```

## 12. Tareas programadas (cron)

Ejecutar como `www-data` (no como root) usando `/etc/cron.d`:

```bash
sudo tee /etc/cron.d/phpipam > /dev/null <<'EOF'
# phpIPAM - estado de hosts (ping) cada 15 min
*/15 * * * * www-data /usr/bin/php /var/www/phpipam/functions/scripts/pingCheck.php > /dev/null 2>&1
# phpIPAM - descubrimiento de nuevos hosts cada 15 min
*/15 * * * * www-data /usr/bin/php /var/www/phpipam/functions/scripts/discoveryCheck.php > /dev/null 2>&1
# phpIPAM - limpieza de direcciones offline (opcional, diario)
4 3 * * * www-data /usr/bin/php /var/www/phpipam/functions/scripts/remove_offline_addresses.php > /dev/null 2>&1
EOF
```

Probar manualmente:

```bash
sudo -u www-data /usr/bin/php /var/www/phpipam/functions/scripts/pingCheck.php
sudo -u www-data /usr/bin/php /var/www/phpipam/functions/scripts/discoveryCheck.php
```

> Si los scripts no corren como `www-data` por permisos de ICMP, verificar `sysctl net.ipv4.ping_group_range` o ejecutarlos como root.

## 13. Respaldo diario de la base de datos

```bash
sudo mkdir -p /var/backups/phpipam && sudo chmod 700 /var/backups/phpipam
sudo tee /root/.my.cnf > /dev/null <<'EOF'
[mysqldump]
user=phpipam
password=CAMBIAR_PASSWORD_DB
EOF
sudo chmod 600 /root/.my.cnf

sudo tee /etc/cron.d/phpipam-backup > /dev/null <<'EOF'
15 2 * * * root /usr/bin/mysqldump --single-transaction phpipam | gzip > /var/backups/phpipam/phpipam_$(date +\%F).sql.gz && find /var/backups/phpipam -name '*.sql.gz' -mtime +10 -delete
EOF
```

## 14. Actualizar phpIPAM (versiones futuras 1.8.x)

```bash
sudo mysqldump --single-transaction phpipam > /root/phpipam_pre_upgrade.sql
cd /var/www/phpipam
sudo git fetch --tags
sudo git checkout v1.8.X          # nueva versión
sudo git submodule update --init --recursive
```

Ingresar a la web: phpIPAM detecta el cambio de esquema y pide ejecutar la actualización de base de datos. Leer siempre la guía oficial de upgrade antes de saltar de rama mayor.

---

## Referencias

- Instalación oficial: https://phpipam.net/documents/installation/
- Repositorio y versiones de PHP soportadas: https://github.com/phpipam/phpipam
- Releases: https://github.com/phpipam/phpipam/releases
- Actualización: https://phpipam.net/documents/upgrade/
