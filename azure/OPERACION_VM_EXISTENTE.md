# VM Lifeline existente

Esta instalación usa `/opt/lifeline/broker/docker-compose.yml`, servicio Compose `artemis`, contenedor `lifeline-broker` y volumen **`broker_artemis-data`**. Es distinta de la instalación nueva de `GUIA_AZURE.md`. Conservar el volumen y los identificadores; no ejecutar `down -v`.

## TLS y renovación

Nombre del broker: `lifeline-broker-bf52ef8b.canadacentral.cloudapp.azure.com`.

```ini
ARTEMIS_BROKER_URL=tcp://lifeline-broker-bf52ef8b.canadacentral.cloudapp.azure.com:61617?sslEnabled=true&verifyHost=true
```

Conservar el usuario y contraseña privados del despliegue. El worker añade `consumerWindowSize=0`. Los clientes usan el almacén de confianza de Java y validan el nombre; no usar `trustAll` ni desactivar `verifyHost`.

El certificado público se renueva con `certbot.timer` y validación HTTP en el puerto 80. Ese puerto se utiliza para el desafío de certificado; el tráfico de trabajos utiliza 61617, restringido a las IP de salida posibles del backend. La consola 8161 y el puerto de compatibilidad 61616 quedan en loopback después de validar el cambio. En la VM el nombre del broker resuelve a loopback para que el worker use TLS con el mismo nombre certificado.

El hook `/etc/letsencrypt/renewal-hooks/deploy/lifeline-artemis.sh` exporta el certificado renovado a PKCS12 y reinicia el broker. La renovación causa una reconexión breve y conserva el journal.

```bash
sudo systemctl list-timers certbot.timer
sudo certbot renew --dry-run
openssl s_client -connect 127.0.0.1:61617 \
  -servername lifeline-broker-bf52ef8b.canadacentral.cloudapp.azure.com \
  -verify_hostname lifeline-broker-bf52ef8b.canadacentral.cloudapp.azure.com \
  -verify_return_error </dev/null
```

La emisión se registró sin correo de renovación; revisar el timer y el vencimiento como parte de operación.

`upgrade-existing-vm.sh` aplica el cambio sobre el volumen existente, guarda configuraciones en `backups/`, declara las dos colas durables y pausa el worker antes de recrear el broker. No basta con sustituir `etc-override`: una instancia inicializada conserva su archivo `etc/broker.xml` en el volumen.

## Revisar y reprocesar un mensaje de la DLQ

Abrir un túnel desde el equipo autorizado por SSH:

```powershell
ssh -N -L 8161:127.0.0.1:8161 -i "$env:USERPROFILE\.ssh\lifeline_azure" azureuser@52.139.32.116
```

1. Abrir `http://localhost:8161/console` e ingresar las credenciales privadas del broker.
2. Seleccionar la cola `lifeline.case.jobs.dlq` y abrir su vista de mensajes.
3. Revisar un mensaje concreto: identificador del mensaje, `dlqReason` si existe, `jobId`, `aggregateId` e `idempotencyKey`. Contrastar el trabajo con el outbox del backend mediante acceso operativo autorizado.
4. Corregir la causa. Un mensaje ilegible o con referencias inexistentes se investiga; no se reenvía automáticamente.
5. Seleccionar **solo ese mensaje** y usar la operación de mover a la cola `lifeline.case.jobs`. Conservar su contenido; no crear otra consulta ni otro UUID. Si la consola solicita un destino, usar exactamente ese nombre de cola.
6. Comprobar que desaparezca de la DLQ, que el worker confirme el procesamiento y que exista un solo caso para la consulta. Un trabajo ya procesado debe responder sin duplicar el caso.

No usar «retry all» para mensajes descartados manualmente por el worker: pueden carecer de la propiedad de origen que necesita el broker para determinar la cola destino. No purgar colas para recuperar trabajos.
