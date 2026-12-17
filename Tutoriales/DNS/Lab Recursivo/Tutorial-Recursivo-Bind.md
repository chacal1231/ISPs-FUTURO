# Instalar DNS recursivo con BIND9

Probado en **Ubuntu 26.10** con **BIND 9.20**.

Diferencias con la versión anterior de este tutorial:

- Los paquetes ahora se llaman `bind9-utils` (antes `bind9utils`) y el servicio es `named` (antes `bind9`).
- Las redes permitidas se definen en una **ACL con nombre** y se aplican a `allow-query`, `allow-recursion` y `allow-query-cache`. Antes solo se usaba `allow-query`.
- Se añaden las **IPs públicas de NAT/CGNAT** del ISP a la ACL. Si los clientes salen por NAT, el DNS ve la IP pública y no la privada, y sin esto rechaza las consultas de tus propios clientes.
- Se bloquean las transferencias de zona (`allow-transfer { none; }`).
- Los rechazos se guardan en un **log propio con rotación**, para que no llenen el journal ni el disco.
- Los cambios se aplican con `rndc reconfig`, sin reiniciar el servicio.
- Se añaden pruebas de DNSSEC y una sección de solución de problemas.

## 1. Instalación

Abrimos la consola de Ubuntu, entramos como root y actualizamos los repositorios:
```
sudo su -
apt update
```

Instalamos BIND y sus herramientas:
```
apt install -y bind9 bind9-utils bind9-doc dnsutils
```

## 2. Definir quién puede usar el DNS (ACL)

Toda la configuración está en `/etc/bind`. Hacemos una copia de seguridad del archivo de opciones y lo editamos:
```
cd /etc/bind
cp -a named.conf.options named.conf.options.bak
nano named.conf.options
```

**Lo más importante de un recursivo es que solo responda a tus clientes.** Un DNS recursivo abierto a todo internet se usa para ataques de amplificación DDoS contra terceros.

Al **inicio** del archivo, antes de `options`, creamos la ACL con las redes de tus clientes:
```
acl "CLIENTES" {
    localhost;

    // Redes privadas
    10.0.0.0/8;
    172.16.0.0/12;
    192.168.0.0/16;

    // CGNAT
    100.64.0.0/10;

    // IPv6 privadas (ULA) y link-local
    fc00::/7;
    fe80::/10;

    // IPs públicas del ISP (NAT/CGNAT y clientes con IP pública)
    // CAMBIA ESTOS EJEMPLOS POR TUS BLOQUES REALES
    203.0.113.0/24;
    2001:db8::/32;
};
```

> **Muy importante: las IPs públicas.** Si tus clientes navegan a través de NAT o CGNAT (en el BRAS, en un MikroTik o en el router del cliente), al DNS no le llega la IP privada del cliente sino **la IP pública del NAT**. Si esa IP pública no está en la ACL, BIND rechaza todas las consultas de tus clientes. Los clientes "funcionan" igual porque su equipo recurre al DNS secundario, así que el problema pasa desapercibido. Añade **todos** tus bloques públicos (IPv4 e IPv6). Los puedes ver en tu asignación de LACNIC.

## 3. Configurar el recursivo

En el mismo archivo, dejamos el bloque `options` así:
```
options {
    directory "/var/cache/bind";

    // Valida DNSSEC. BIND trae y mantiene solo las llaves de la raíz.
    dnssec-validation auto;

    // Envía a cada servidor solo la parte del nombre que necesita (más privacidad).
    qname-minimization relaxed;

    // Escucha en el puerto 53 en todas las interfaces, IPv4 e IPv6.
    listen-on port 53 { any; };
    listen-on-v6 port 53 { any; };

    // Funciona como recursivo...
    recursion yes;

    // ...pero solo para las redes de la ACL.
    allow-query { CLIENTES; };
    allow-recursion { CLIENTES; };
    allow-query-cache { CLIENTES; };

    // Nadie puede transferir zonas desde este servidor.
    allow-transfer { none; };
};
```

> **Ojo con los comentarios:** en la configuración de BIND los comentarios se escriben con `//`. La versión anterior de este tutorial usaba notas con `<---` dentro de las líneas; si se copian tal cual, BIND no arranca.

Se usan las tres opciones `allow-query`, `allow-recursion` y `allow-query-cache` porque, si solo pones `allow-query`, BIND aplica sus propios valores por defecto a las otras dos. Poniendo las tres con la misma ACL no hay sorpresas.

## 4. Log de consultas rechazadas (sin llenar el disco)

Por defecto, cada consulta rechazada se escribe en el journal del sistema. Si llegan miles por segundo (escaneos, o tus propios clientes si falta un bloque en la ACL), el journal crece muy rápido. Las mandamos a un archivo propio que BIND rota solo.

Creamos la carpeta de logs (Ubuntu ya permite esta ruta en AppArmor):
```
install -d -o bind -g bind -m 750 /var/log/named
```

Creamos el archivo de logging:
```
nano /etc/bind/named.conf.logging
```

Y pegamos:
```
// Consultas rechazadas (categoría security) a archivo propio.
// BIND rota solo: 5 archivos de 20 MB => máximo ~120 MB en disco.
logging {
    channel security_file {
        file "/var/log/named/security.log" versions 5 size 20m;
        severity info;
        print-time yes;
        print-category yes;
        print-severity yes;
    };
    category security { security_file; };
};
```

Lo incluimos en la configuración principal:
```
echo 'include "/etc/bind/named.conf.logging";' >> /etc/bind/named.conf
```

## 5. Validar y aplicar

Validamos la configuración. Si no devuelve nada, no hay errores:
```
named-checkconf
```

Reiniciamos el servicio (la primera vez) y comprobamos su estado:
```
systemctl restart named
systemctl status named
```

Debemos ver `active (running)`:
```
● named.service - BIND Domain Name Server
     Loaded: loaded (/usr/lib/systemd/system/named.service; enabled; preset: enabled)
     Active: active (running) since ...
       Docs: man:named(8)
   Main PID: 1422 (named)
```

> **Para cambios posteriores** (por ejemplo, añadir un bloque a la ACL) no hace falta reiniciar. Usa `named-checkconf && rndc reconfig`: aplica los cambios sin cortar el servicio ni vaciar la caché.

## 6. Pruebas

Consultamos los servidores raíz:
```
dig @127.0.0.1 . NS
```
Debe responder con `status: NOERROR` y los 13 servidores raíz (`a.root-servers.net` a `m.root-servers.net`).

Preguntamos por google.com:
```
dig @127.0.0.1 google.com
```

Nos dará una respuesta como esta:
```
; <<>> DiG 9.20.24-1ubuntu3.1-Ubuntu <<>> @127.0.0.1 google.com
; (1 server found)
;; global options: +cmd
;; Got answer:
;; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 25774
;; flags: qr rd ra; QUERY: 1, ANSWER: 1, AUTHORITY: 0, ADDITIONAL: 1

;; OPT PSEUDOSECTION:
; EDNS: version: 0, flags:; udp: 1232
; COOKIE: 35c4d3344db82ef5010000006b242ba00858c37ff58ef8dd (good)
;; QUESTION SECTION:
;google.com.			IN	A

;; ANSWER SECTION:
google.com.		81	IN	A	172.217.28.110

;; Query time: 0 msec
;; SERVER: 127.0.0.1#53(127.0.0.1) (UDP)
;; MSG SIZE  rcvd: 83
```

- **qr:** es un mensaje de respuesta.
- **rd:** la consulta pidió recursión.
- **ra:** el servidor permite y ha hecho la recursión.

Probamos que DNSSEC valida. Un dominio firmado correctamente debe traer el flag **ad** (datos autenticados):
```
dig @127.0.0.1 isc.org +dnssec | grep flags
;; flags: qr rd ra ad; QUERY: 1, ANSWER: 5, AUTHORITY: 0, ADDITIONAL: 1
```

Y un dominio con la firma rota a propósito debe dar **SERVFAIL**:
```
dig @127.0.0.1 dnssec-failed.org | grep status
;; ->>HEADER<<- opcode: QUERY, status: SERVFAIL, id: 12734
```

Por último, la prueba más importante: desde **un equipo de un cliente** (y no desde el propio servidor) hacemos una consulta:
```
dig @IP_del_DNS google.com
```

- Debe responder `status: NOERROR`.
- Si responde `status: REFUSED`, la IP con la que llega ese cliente no está en la ACL. Revisa la sección 7.

## 7. Revisar qué se está rechazando

Las 10 IPs que más consultas rechazadas generan:
```
awk '{split($6,a,"#"); print a[1]}' /var/log/named/security.log | sort | uniq -c | sort -rn | head
```

Cómo interpretar el resultado:

- **Pocas IPs con muchísimas consultas a dominios normales** (Google, Netflix, `time.windows.com`, Roku, etc.): casi seguro son **tus IPs de NAT/CGNAT**. Confirma que el bloque es tuyo con `whois IP` o en LACNIC, añádelo a la ACL y aplica con `named-checkconf && rndc reconfig`.
- **IPs de otros ISP u otros países**: es correcto rechazarlas. No las añadas.

## 8. Monitoreo

Para ver consultas, respuestas, caché y rechazos en tiempo real, sigue el tutorial **Monitoreo DNS → Grafana + Prometheus bind9** de este repositorio.

## 9. Solución de problemas

| Síntoma | Causa | Solución |
|---|---|---|
| Los clientes reciben `REFUSED` y el log muestra `allow-query-cache did not match` | La IP de origen (normalmente la pública del NAT) no está en la ACL | Añade el bloque a la ACL y ejecuta `rndc reconfig` (sección 7) |
| `named-checkconf` da error en la línea de un comentario | Se copiaron notas con `<---` u otro texto dentro de la configuración | Usa solo comentarios con `//` |
| `Unit bind9.service not found` | En versiones nuevas de Ubuntu el servicio se llama `named` | Usa `systemctl ... named` |
| `E: Package 'bind9utils' has no installation candidate` | El paquete cambió de nombre | Instala `bind9-utils` |
| El journal o `/var/log` crecen sin parar | Las consultas rechazadas se están escribiendo en el journal | Configura la sección 4 |

Con esto hemos terminado el laboratorio de servidor DNS recursivo en Ubuntu con BIND9.
