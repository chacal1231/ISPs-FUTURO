# Monitoreo de BIND9 con Prometheus + bind_exporter + Grafana

Probado en **Ubuntu 26.10** con **BIND 9.20**, **Prometheus 3.5**, **bind_exporter 0.8.0** y **Grafana 13.4**.

Diferencias con la versión anterior de este tutorial:

- Prometheus y bind_exporter se instalan desde los **paquetes de Ubuntu** (`apt`), no descargando binarios a mano: ya traen su servicio systemd y se actualizan con el sistema.
- Grafana se instala desde el **repositorio APT oficial de Grafana**, así se actualiza con `apt upgrade`.
- Se usa el dashboard **20723 "Bind9 Exporter DNS (2024)"**, que reemplaza al 12309 y ya no usa paneles Angular (Grafana los está retirando).
- En BIND 9.20 se quita el grupo de estadísticas `tasks`, que ya no existe y hace fallar al exporter.
- Prometheus y los exporters escuchan **solo en localhost**. Solo Grafana queda accesible desde fuera.

## Arquitectura

```
BIND (127.0.0.1:8053) → bind_exporter (127.0.0.1:9119) → Prometheus (127.0.0.1:9090) → Grafana (0.0.0.0:3000)
                         node_exporter (127.0.0.1:9100) ↗
```

| Servicio | Puerto | Escucha en |
|---|---|---|
| Grafana | 3000 | todas las interfaces |
| Prometheus | 9090 | solo 127.0.0.1 |
| node_exporter | 9100 | solo 127.0.0.1 |
| bind_exporter | 9119 | solo 127.0.0.1 |
| Canal de estadísticas de BIND | 8053 | solo 127.0.0.1 |

## 0. Preparación

Entramos como root y actualizamos los repositorios:
```
sudo su -
apt update
```

Verificamos que BIND fue compilado con libxml2 (bind_exporter lee las estadísticas en XML):
```
named -V | grep libxml2
```
Si no devuelve nada, el exporter no podrá leer las estadísticas.

## 1. Activar el canal de estadísticas de BIND

Hacemos una copia de seguridad y editamos las opciones:
```
cp -a /etc/bind/named.conf.options /etc/bind/named.conf.options.bak
nano /etc/bind/named.conf.options
```

Añadimos al final del archivo, **fuera** del bloque `options { ... };`:
```
statistics-channels {
    inet 127.0.0.1 port 8053 allow { 127.0.0.1; };
};
```

> No expongas este canal a internet: revela información interna del servidor. Por eso queda limitado a 127.0.0.1.

Comprobamos la configuración (no debe mostrar nada) y recargamos BIND sin reiniciarlo:
```
named-checkconf
rndc reconfig
```

Probamos que responde (debe mostrar `200`):
```
curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:8053/xml/v3/server
```

## 2. Instalar Prometheus y bind_exporter

```
apt install -y prometheus prometheus-bind-exporter
```

El paquete `prometheus` instala también **node_exporter**, que da las métricas del propio servidor (CPU, RAM, disco, red).

## 3. Configurar bind_exporter

```
nano /etc/default/prometheus-bind-exporter
```

Dejamos la línea `ARGS` así:
```
ARGS="--bind.stats-url=http://127.0.0.1:8053 --bind.stats-groups=server,view --web.listen-address=127.0.0.1:9119"
```

> **Importante en BIND 9.20:** no incluyas `tasks` en `--bind.stats-groups`. BIND 9.20 ya no tiene esa sección, responde `404 No such URL` y el exporter marca `bind_up 0`.

Reiniciamos y verificamos (debe salir `bind_up 1`):
```
systemctl restart prometheus-bind-exporter
curl -s 127.0.0.1:9119/metrics | grep -E '^bind_up'
```

## 4. Configurar Prometheus

Hacemos que Prometheus y node_exporter escuchen solo en localhost:
```
sed -i 's|^ARGS=""|ARGS="--web.listen-address=127.0.0.1:9090"|' /etc/default/prometheus
sed -i 's|^ARGS=""|ARGS="--web.listen-address=127.0.0.1:9100"|' /etc/default/prometheus-node-exporter
```

Editamos la configuración de Prometheus:
```
nano /etc/prometheus/prometheus.yml
```

En los jobs `prometheus` y `node` que trae el paquete, cambiamos `localhost:9090` por `127.0.0.1:9090` y `localhost:9100` por `127.0.0.1:9100`. Después añadimos el job de BIND al final de `scrape_configs`, **respetando la indentación** (2 espacios antes del guion):
```
  - job_name: bind
    static_configs:
      - targets: ['127.0.0.1:9119']
```

Validamos y reiniciamos:
```
promtool check config /etc/prometheus/prometheus.yml
systemctl restart prometheus-node-exporter prometheus
```

Verificamos que los 3 targets están arriba (valor `"1"` en cada uno):
```
curl -s 'http://127.0.0.1:9090/api/v1/query?query=up' | grep -o '"job":"[a-z]*"},"value":\[[0-9.]*,"[01]"'
```

Como Prometheus ya no escucha hacia fuera, su interfaz web solo se ve desde el propio servidor. Si la necesitas desde tu PC, usa un túnel SSH: `ssh -L 9090:127.0.0.1:9090 usuario@IP_del_servidor` y abre `http://localhost:9090`.

## 5. Instalar Grafana

Añadimos el repositorio oficial de Grafana e instalamos:
```
apt install -y apt-transport-https wget gnupg
mkdir -p /etc/apt/keyrings
wget -q -O - https://apt.grafana.com/gpg.key | gpg --dearmor --yes -o /etc/apt/keyrings/grafana.gpg
echo "deb [signed-by=/etc/apt/keyrings/grafana.gpg] https://apt.grafana.com stable main" > /etc/apt/sources.list.d/grafana.list
apt update
apt install -y grafana
systemctl enable --now grafana-server
```

## 6. Datasource y dashboard automáticos (provisioning)

En vez de crear el datasource e importar el dashboard a mano, los dejamos en archivos y Grafana los carga solo cada vez que arranca.

Datasource de Prometheus:
```
cat > /etc/grafana/provisioning/datasources/prometheus.yaml <<'EOF'
apiVersion: 1
datasources:
  - name: Prometheus
    uid: prometheus
    type: prometheus
    access: proxy
    url: http://127.0.0.1:9090
    isDefault: true
EOF
```

Proveedor de dashboards (aparecerán en la carpeta **DNS**):
```
cat > /etc/grafana/provisioning/dashboards/bind.yaml <<'EOF'
apiVersion: 1
providers:
  - name: bind
    folder: DNS
    type: file
    options:
      path: /var/lib/grafana/dashboards/bind
EOF
```

Descargamos el dashboard 20723 y lo adaptamos para que use el datasource anterior:
```
mkdir -p /var/lib/grafana/dashboards/bind
wget -q -O /tmp/20723.json https://grafana.com/api/dashboards/20723/revisions/latest/download
python3 - <<'EOF'
import json
s = open('/tmp/20723.json').read().replace('${DS_PROMETHEUS}', 'prometheus')
d = json.loads(s)
d.pop('__inputs', None); d.pop('__requires', None); d['id'] = None
for t in d['templating']['list']:
    if t['name'] == 'DS_PROMETHEUS':
        t['current'] = {'text': 'Prometheus', 'value': 'prometheus'}
json.dump(d, open('/var/lib/grafana/dashboards/bind/bind9-20723.json', 'w'), indent=1)
EOF
chown -R grafana:grafana /var/lib/grafana/dashboards
systemctl restart grafana-server
```

> **Alternativa manual:** en Grafana ve a *Connections → Add new connection → Prometheus*, pon la URL `http://127.0.0.1:9090` y dale *Save & test*. Luego ve a *Dashboards → New → Import*, escribe el ID **20723**, dale *Load*, selecciona el datasource Prometheus y dale *Import*.

## 7. Cambiar la contraseña de admin

Grafana viene con `admin/admin`. Si va a quedar accesible desde internet, **cámbiala antes de abrir el puerto**:
```
grafana cli --homepath /usr/share/grafana --config /etc/grafana/grafana.ini admin reset-admin-password 'TU_CONTRASEÑA_SEGURA'
```

Para generar una aleatoria: `openssl rand -base64 18`.

## 8. Entrar al dashboard

Abrimos `http://IP_del_servidor:3000` en el navegador, entramos con `admin` y la contraseña nueva, y vamos a **Dashboards → DNS → Bind9 Exporter DNS (2024)**.

En las variables de arriba del dashboard deben aparecer `job = bind`, `node = 127.0.0.1` y `port = 9119`.

Y listo, ¡ya tenemos nuestro dashboard funcionando!

## 9. Recomendaciones de seguridad

- Comprueba qué puertos quedan abiertos hacia fuera. Solo debe aparecer `*:3000`, además de los puertos de DNS y SSH:
  ```
  ss -ltn | grep -E ':(3000|9090|9100|9119|8053)\b'
  ```
- Grafana va por **HTTP sin cifrar**: la contraseña viaja en texto plano. Si lo vas a usar desde internet, ponle delante un proxy inverso (nginx o Caddy) con certificado de Let's Encrypt y deja Grafana escuchando solo en localhost.
- Si activas un firewall (`ufw`), permite **antes** SSH (22) y DNS (53 TCP/UDP) para no cortarte el acceso ni el servicio.

## 10. Solución de problemas

| Síntoma | Causa | Solución |
|---|---|---|
| `bind_up 0` y en `journalctl -u prometheus-bind-exporter` aparece `/json/v1/tasks: 404 No such URL` | BIND 9.20 ya no tiene el grupo `tasks` | Quita `tasks` de `--bind.stats-groups` (paso 3) |
| `bind_up 0` con *connection refused* | El canal de estadísticas no está activo | Revisa el paso 1 y ejecuta `rndc reconfig` |
| El dashboard sale vacío | El datasource no tiene el uid `prometheus` o Prometheus no responde | En Grafana, *Connections → Data sources → Prometheus → Save & test* |
| La variable *node* muestra `localhost` y `127.0.0.1` | Cambiaste la dirección de los targets y quedan datos viejos | Elige `127.0.0.1`; el valor viejo desaparece cuando el rango de tiempo deja de incluir esos datos |

