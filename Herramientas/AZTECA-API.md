# Conexión al Portal de Autogestión de Azteca

Este documento explica cómo nos conectamos a la plataforma de Azteca
Comunicaciones. No incluye credenciales: los valores sensibles aparecen como
`<PLACEHOLDER>`.

## Cómo funciona

Azteca no ofrece una API con token. Lo que existe es el **Portal de
Autogestión**, una aplicación web que maneja sesión con cookies. Para
integrarnos replicamos lo que hace el navegador:

1. Iniciar sesión con usuario y contraseña y guardar las cookies que devuelve.
2. Enviar esas cookies en cada petición siguiente.
3. Leer las respuestas, que pueden ser JSON o HTML según el endpoint.

URL base: `https://apps.azteca-comunicaciones.com/PortalAutogestion`

| Paso | Método | Ruta | Respuesta |
|---|---|---|---|
| Login | `POST` | `/Login/Autenticacion` | JSON + cookies de sesión |
| Formulario de tickets (servicios) | `GET` | `/Ticket/CreateTicket` | HTML |
| Crear ticket | `POST` | `/Ticket/CrearTicketFile` | JSON |
| Listado de tickets | `GET` | `/Ticket/TicketsCliente` | HTML |
| Acciones (avances) de un ticket | `GET` | `/Ticket/AccionesTicket` | HTML |

## Encabezados comunes

El portal espera peticiones parecidas a las del navegador:

```
Accept: */*
X-Requested-With: XMLHttpRequest
Origin: https://apps.azteca-comunicaciones.com
Referer: <URL de la página desde la que "se navega">
User-Agent: <User-Agent de un navegador real>
Cookie: <cookies obtenidas en el login>
```

El certificado TLS se valida normalmente; no hay que desactivar la
verificación.

## 1. Login

```http
POST /PortalAutogestion/Login/Autenticacion
Content-Type: application/json
Origin: https://apps.azteca-comunicaciones.com
Referer: https://apps.azteca-comunicaciones.com/PortalAutogestion
X-Requested-With: XMLHttpRequest

{
  "data": {
    "CorreoElectronico": "<USUARIO_PORTAL_AZTECA>",
    "Password": "<CLAVE_PORTAL_AZTECA>"
  }
}
```

- Si la autenticación es correcta, responde HTTP 2xx con un JSON y uno o
  varios encabezados `Set-Cookie`.
- Hay que guardar **todas** las cookies (`nombre=valor`) y enviarlas juntas en
  el encabezado `Cookie` de las peticiones siguientes, separadas por `; `.
- Si no llegan cookies, la sesión no sirve. Ante un error, el detalle viene en
  campos como `message`, `Mensaje` o `error` del JSON.

Ejemplo con curl, guardando las cookies en un archivo temporal:

```bash
curl -sS -c /tmp/azteca.cookies \
  -X POST "https://apps.azteca-comunicaciones.com/PortalAutogestion/Login/Autenticacion" \
  -H "Content-Type: application/json" \
  -H "X-Requested-With: XMLHttpRequest" \
  -H "Origin: https://apps.azteca-comunicaciones.com" \
  -H "Referer: https://apps.azteca-comunicaciones.com/PortalAutogestion" \
  -d "{\"data\":{\"CorreoElectronico\":\"$AZTECA_EMAIL\",\"Password\":\"$AZTECA_PASSWORD\"}}"
```

> Las credenciales se leen de variables de entorno para que no queden en el
> historial del shell. Borrar el archivo de cookies al terminar.

## 2. Consultar servicios disponibles

```http
GET /PortalAutogestion/Ticket/CreateTicket
Accept: text/html
Cookie: <cookies>
```

Devuelve la página HTML del formulario. Los servicios están en el selector
`<select id="Servicio">`; cada `<option>` tiene un `value` con este formato:

```
<codigo_servicio>:<id_cliente>:<id_servicio>
```

- `codigo_servicio` es el identificador que conocemos del servicio (el que se
  guarda en `Dedicados.IdTercero`).
- Para crear un ticket se necesita el **valor completo** (las tres partes), así
  que primero se busca el `codigo_servicio` en este listado.

## 3. Crear ticket

```http
POST /PortalAutogestion/Ticket/CrearTicketFile
Content-Type: multipart/form-data
Referer: https://apps.azteca-comunicaciones.com/PortalAutogestion/Ticket/CreateTicket
X-Requested-With: XMLHttpRequest
Cookie: <cookies>
```

Campos del formulario:

| Campo | Requerido | Valor |
|---|---|---|
| `Categoria` | Sí | Ej. `53:NAVEGACIÓN INTERNET:PLATAFORMAS` |
| `Subcategoria` | Sí | Ej. `FALLA GENERAL DE INTERNET` |
| `Descripcion` | Sí | Texto libre de la falla |
| `Servicio` | Sí | Valor completo `codigo:id_cliente:id_servicio` (paso 2) |
| `ticketInterno` | Sí | Número de nuestro caso interno |
| `OpcionCrearTicket` | No | `Escoger un servicio` |
| `serviciosCrear` | No | Vacío |
| `Email` | No | Correo de contacto |
| `Archivo` | No | Adjunto opcional |

La respuesta es un JSON; el número del ticket creado viene en `RespondData`:

```json
{ "RespondData": "<NUMERO_TICKET_AZTECA>" }
```

> El portal puede tardar hasta unos 120 segundos en responder. Usar un timeout
> amplio y **no reintentar** automáticamente si se agota: el ticket pudo
> haberse creado igual y se duplicaría.

## 4. Buscar un ticket

```http
GET /PortalAutogestion/Ticket/TicketsCliente?typeSearch=TICKETS&filter=<NUMERO_TICKET_AZTECA>&status=Todos
Accept: text/html
Referer: https://apps.azteca-comunicaciones.com/PortalAutogestion/Ticket/TicketsCliente?typeSearch=TICKETS
X-Requested-With: XMLHttpRequest
Cookie: <cookies>
```

Devuelve una tabla HTML. De ella se obtiene:

- **TicketId interno** (formato `500RM...`): está en un atributo `onclick` con
  la forma `loadhistoriaticket('<TicketId>', '<NUMERO_TICKET_AZTECA>')`. Se
  necesita para consultar los avances.
- **Estado**: `Abierto`, `Cerrado` o `Resuelto`.
- Otras columnas: servicio (`SER-...`), ticket interno del cliente (`CS-...`),
  subcategoría, departamento, municipio y fecha de reporte.

## 5. Consultar avances del ticket

```http
GET /PortalAutogestion/Ticket/AccionesTicket?ticketId=<TicketId interno>
Accept: text/html
X-Requested-With: XMLHttpRequest
Cookie: <cookies>
```

Devuelve HTML con una tarjeta (`div.card`) por cada comentario:

| Elemento | Contenido |
|---|---|
| `.semibold-text` | Asunto; incluye un id `CM-...` único por comentario |
| `.card-subtitle` | Fecha, formato `YYYY-MM-DD h:mm a. m.` / `p. m.` |
| `p.card-text` | Texto del comentario |

El id `CM-...` sirve para saber qué comentarios ya se procesaron.

## Sesión expirada

Si la sesión no es válida, el portal no responde con 401: **redirige a la
página de login**. Para detectarlo, revisar si la URL final contiene `/Login/`
o si el HTML contiene `<title>Login :`. En ese caso hay que repetir el login.

## Manejo de credenciales

- El usuario y la contraseña del portal se guardan solo en configuración local
  del servidor (archivo fuera del repositorio o variables de entorno), con
  permisos restringidos.
- No registrar en logs la contraseña, el encabezado `Cookie` ni las respuestas
  crudas del login.
- Si la contraseña se expone, cambiarla en el portal de Azteca y actualizar la
  configuración.
