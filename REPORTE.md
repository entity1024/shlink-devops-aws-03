# Reporte técnico: Shlink desplegado en AWS, mediante Terraform, ECS Fargate y Github Actions.

**Estudiante:** Denis Rivera
**Escenario elegido:**. Opción A, acortador de URLs Shlink, en su versión 5.1.9 fijada.
**URL del repositorio:** https://github.com/entity1024/shlink-devops-aws-03
**Fecha:** 07/12/2026

## A. EL PROBLEMA Y LA ARQUITECTURA

### A.1 Escenario y justificación de la aplicación

Se seleccionó el escenario A (el acortador Shlink) ya que tiene una funcionalidad de carácter específico, resolviendo un problema puntual, pero que contiene un grado de complejidad suficiente para poner en práctica los conocimiendos adquiridos durante el bootcamp. Shlink cumple con los requisitos indicados en la guía del proyecto final:

- Licencia MIT.
- Imagen oficial en Docker Hub.
- API REST con documentación apropiada.
- Base de datos Postgree en donde pueden guardarse sus registros.

Cabe destacar, que primero fue necesario hacer pruebas locales en mi computadora, levantando imagen de Shlink y la base de datos en un archivo de docker compose para desplegarlo en Docker Desktop (para windows).

Luego de las pruebas de funcionamiento, se procedió a fijar la imagen por tag y digest, para garantizar que las pruebas locales proporcionen los mismos resultados una vez que se haga el despliegue en la nube de AWS a través del servicio de ECS Fargate (para contenedores). No se aplicó el camino de utilizar un EC2, para aprovechar las facilidades que ya ofrece AWS respecto al despliegue de contenedores. Tanto la imagen de Shlink como PostgreeSQL fueron fijadas.

### A.2 Diagrama de arquitectura comentado

```mermaid
flowchart TB
    user(["Usuario"])
    gh["GitHub Actions<br/>CI/CD con OIDC"]

    subgraph aws["AWS"]
        subgraph vpc["VPC"]
            subgraph pub["Subredes públicas"]
                alb["Application Load Balancer"]
            end

            subgraph priv["Subredes privadas"]
                ecs["ECS Fargate<br/>Shlink"]
                rds[("RDS PostgreSQL")]
                vpce["VPC Endpoints"]
            end
        end

        subgraph svc["Servicios administrados"]
            ecr["ECR<br/>imagen del contenedor"]
            sm["Secrets Manager<br/>credenciales"]
            cw["CloudWatch<br/>logs, métricas y alarmas"]
        end

        sns["SNS<br/>alertas por email"]
        s3[("S3<br/>estado de Terraform")]
    end

    user -->|HTTP| alb
    alb --> ecs
    ecs --> rds
    ecs --> vpce
    vpce --> ecr
    vpce --> sm
    vpce --> cw
    cw --> sns

    gh -.->|terraform apply| aws
    gh -.-> s3
```

El diagrama Mermaid de la infraestructura, muestra el camino de una petición proveniente de un usuario (en este caso, se fijo la IP de mi computadora para pruebas reales) hacia la app Shlink desplegada. Se despliega Shlink, el servicio para acortar URLs sobre la plataforma de AWS. El diseño se realizó considerando la separación entre elementos públicos y privados. El acceso está restringido por el balanceador de cargas (zona pública) mientras que la app Shlink y la base de datos postgree se encuentran dentro de subredes privadas. El despliegue d

- USUARIO. Accede a Shlink mediante petición HTTP (en las pruebas, esto se hizo mediante Postman), de tal forma que no se conecta directamente al servidor de la app.
- BALANCEADOR DE CARGAS (ALB). Recibe las peticiones y se encarga de distribuirlas hacia el servicio de Shlink.
- ECS FARGATE. Ejecuta el contenedor de Shklink sin que sea necesario administrar un servidor directamente. Este elemento está resguardado en una subred privada.
- RDS POSTGREE SQL. Base de datos en la cual Shklink registra la información que necesita para su operación, como las URL acortadas.

Además, se cuentan ciertos servicios auxiliares utilizados para el despliegue:

- ECR: Encargado de almacenar la imagen de Docker de Shklink que se montará sobre ECS Fargate.
- SECRETS MANAGER: Guarda las credenciales usadas en el despligue hacia AWS, además del api key con el cual un cliente puede hacer peticiones http a los endpoints de Shlink.
- CLOUDWATCH: Acá se obtienen métricas del funcionamiento de la app. Se configuró alarmas enviadas hacia un correo electrónico personal p ara las pruebas.
- SNS: Utilizado para enviar notificaciones a mi correo de prueba, utilizado en conjunto con CloudWatch.
- VPC ENDPOINTS: En lugar de NAT Gateway, se utilizó para que los recursos privados de la VPC (como es el caso de ECS Fargate que necesitaba descargar la imagen de Docker de Shlink desde Amazon ECR) se comuniquen con otros servicios AWS, sin que sea necesario que salgan a Internet. Para el caso del proyecto, Amazon ECR debe descargar la imagen del contenedor, Secrets Manager requiere obtener credenciales, y CloudWatch debe enviar los registros o métricas de ejecución.
- S3: En este bucket, se guardó el estado de Terraform, para la gestión de la infraesctructura.

La automatización del despliegue se hizo con Github Actions mediante un pipeline CI/CD. Github se comunica con AWS a través del mecanismo de autenticación OIDC (OpenID Connect) asumiendo un rol de IAM sin necesidad de mantener guardadas credenciales. Mediante Terraform se genera y gestiona la infraestructura.

### A.3 Decisiones por bloque

#### Cómputo

- **ECS Fargate:** Este servicio contiene todo lo necesario para desplegar contenedores, simplificando y agilizando el proceso de despliegue usando Docker, además de reducir el mantenimiento de la infraesctructura.
  Se contempló la instalación de un EC2 en donde se configuraría docker o kubernetes (con el servicio EKS), pero podría resultar demasiado costoso, y debe tomarse en cuenta de que estamos haciendo uso de una cuenta con créditos gratuitos por parte de AWS. Sin embargo, kubernetes sería una opción ideal si se tratase una app que sea distruida (con microservicios y múltiples bases de datos).

#### Base de datos

- **RDS PostgreeSQL**
  Este servicio de AWS permite crear una base de datos sin administrar manualmente el servidor, incluyendo sus respaldos. Los registros se guardan en RDS aún si existen más de un contenedor. No se realizó en un contenedor para que no fuese necesario realizar configuraciones extra para mantener la persistencia de los datos.
  Nuevamente, se descartó instalar Postgree en un EC2 para reducir complejidad de administración.

#### Observabilidad

- **CloudWatch y SNS:**
  Este servicio recolecta métricas generadas en la ejecución de Shlink en relación con los recursos que utiliza la app (almacenamiento, CPU, solicitudes recibidas, latencia, etc.). Se configuraron alarmas relacionadas con SLO de disponibilidad y latencia para enviar notificaciones a través del servicio SNS. Estas notificaciones se envían mediante correo electrónico.

#### CI/CD

- **Github Actions:** Seleccionado por la abundante documentación disponible, considerando que es una de las opciones "de fábrica" que ya tiene la plataforma Github, en la cueal se creó el repositorio respectivo con los archivos de terraform. Se ejecutó el pipeline para garantizar que las fases de plan y despliegue cumplieran elementos se seguridad. En las pruebas, fue necesario agregar archivo .trivyignore debido a que Trivy (el analizador de seguridad de Github) detectó problemas en un paquete interno de Shlink (debe tomarse en cuenta, de apareció el problema a pesar de haber utilizado la última versión de la app).

## B. CONCEPTOS CLAVE

### B.1 Infraestructura como código (IaC) y gestión de configuración

La Infraestructura como Código (IaC) permite describir y gestionar recursos de infraesctructura (en este caso para AWS) por medio de archivos de configuración, lo que genera enormes ventajas para reproducir entornos, mantener un registro gradual de cambios y reducir errores o fallos producidos por configuraciones manuales.
En este proyecto se utilizó Terraform para definir los recursos de AWS necesarios para el despliegue de Shlink, facilitando la manera en que se reconstruye la infraesctructura (de hecho, se hicieron varios despliegues y destrucciones de la infraestructura).

### B.2 Containerización y ciclo de CI/CD frente a "EC2 + Ansible"

El uso de EC2 y Ansible necesita la administración de una máquina virtual, lo que conlleva a instalar el sistema operativo, mantenerlo actualizado si surgen parches de seguridad, y configurar de forma manual los componentes necesario para desplegar apps. Pueden surgir problemas en cuando a compatibilidades de dependencias o que las configuraciones sean consistentes en el tiempo.

Por ello se utilizó Docker para el empaquetamiento de la app Shlink y luego enviarlo a ECS Fargate que se encargó de administrala directamente. Esto agiliza el ciclo de CI/CD al permitir crear, validar y publicar una imagen que se colocará en un entorno de producción.

Sin embargo, no debe olvidarse que la containerización implica gestionar las imágenes utilizadas, revisando periódicamente vulnerabilidades, además de que es necesario garantizar la persistencia de los datos.

### B.3 CI vs Continuous Delivery vs Continuous Deployment

La Integración Continua se encarga de validar cada modificación o ajuste de forma automática. Para este proyecto, Github Actions ejecutó las fase de Validación IoC, Terraform Plan.
La Entrega Continua permite que las modificaciones revisadas automáticamente sean enviadas a producción, con previa autorización humana antes del despliegue.
El Despliegue Contiuo omite la aprobación manual y despliega automáticamente los cambios que ya fueron validados.

En este proyecto, se utilizó la Entrega Continua considerando que terraform modifica o destruye recursos importantes en el proceso. La aprobación manual reduce el riesgo de pasos en falso.

### B.4 SLI, SLO y error budget

El SLI (Service Level Indicator) indica lo que se está midiendo. Mientras que el SLO (Service Level Objetive) es el objetivo a cumplir. El error budged es el margen de fallo permitido respecto al presupuesto hecho.

Se definieron 2 SLOs, que se miden desde el balanceador de cargas (ALB):

- Disponibilidad del 99.5% mensual (en los archivos de terraform, se encuentra en infra/variables.tf) a través de 1-HTTPCode_Target_5XX_Count / RequestCount (partiendo de métricas de CloudWatch). Se admite un 0.5% de fallos al mes (unas 3.6 horas) tomando en cuenta una única zona de disponibilidad.
- Latencia p95 menor a 0.5 segundos, para procurar que las redirecciones sean rápidas.

### B.5 Mínimo privilegio en IAM

Los permisos se separaron en roles que cubren sus propios objetivos. En este caso, el rol de "plan" solo funciona desde un Pull Request y es de solo lectura. El rol de "deploy" solo se lanza desde el entorno de "production", el cual requiere aprobación manual.

### B.6 State remoto y locking en Terraform

El state remote es archivo que se guarda en S3 para que no dependa de una computadora local, además de estar protegido y que indica los recursos de AWS creados y gestionados. Respecto al locking, esto evita que 2 procesos terraform cambien la infraestructura al mismo tiempo. Esto último se apoya en la capacidad de Github Actions para evitar que durante los procesos de despligue o destrucción hayan ejecuciones simultáneas que afecten la infraestructura.

### B.7 Trade-offs del componente de estado o asíncrono del escenario

De esto se encarga la base de datos, persistiendo las URLs acortados por Shlink ante reinicios o actualizaciones del Docker. Por supuesto, si se aplica un terraform destroy, la base de datos también desaparece.

## C — PROBLEMAS ENCONTRADOS Y SU RESOLUCIÓN.

### C.1: Pipeline no podía autenticarse en AWS

- **Síntoma observado:** Se creó un primer repositorio con la estructura de archivos terraform. La fase de Validation IoC funcionó sin problemas, pero hubo error en Terraform plan, debido a problemas con AssumeRoleWithWebIdentity.
- **Método de investigación (logs, métricas, comandos):** Al revisar los logs, se indicaba que los roles no tenían acceso permitido
- **Causa raíz:** Se debió a error en la asignación de los valores de las variables de Github usadas para la comunicación entre Github y AWS
- **Solución aplicada:** Se procedió con la asignación correcta, tomando en cuenta las salidas obtenidas por output.tf al ejecutarlo.
- **Acciones preventivas:** Las salidas pueden ser confusas, pero coinciden en la parte final de la cadena con el nombre asignado de la variable desde los archivos de terraform.

### C.2: Falló revisión de seguridad por parte de Trivy

- **Síntoma observado:** El despliegue se detuvo debido a un problema de una dependencia dentro de la imagen de Shlink.
- **Método de investigación (logs, métricas, comandos):** Se extrajo el log del job relacionado con el despliegue en la sección de Trivy para investigar el origen.
- **Causa raíz:** Se debía a un ejecutable denominado rr incluido en la imagen de Shlink. Esta vulnerabilidad aparentemente no ha sido corregida a pesar de que se usó la última versión.
- **Solución aplicada:** En la raiz del proyecto se agregó un archivo .trivyignore para documentar la excepción respecto al error generado.
- **Acciones preventivas:** Es posible que lo ideal sea cambiar de app relacionada con acortar URLs.

### C.2: Error 401 al probar la API de Shlink desplegada desde Postman

- **Síntoma observado:** Al app de escritorio de Postman devolvía error Invalid API Key al intentar utilizar el endpoint encargado de acortar URLs.
- **Método de investigación (logs, métricas, comandos):** Al probar otro endpoint de tipo GET que no requería autenticación, se comprobó que no era problema de comunicación.
- **Causa raíz:** La API Key usada tenía un valor incorrecto, porque el valor se genera dinámicamente al hacer el despligue y se guarda en Secrets Manager.
- **Solución aplicada:** Se procedió a usar comandos de aws para obtener el valor requerido, copiando luego en Postman y comprobando que funcionaba la solicitud enviada al endpoint de Shlink.
- **Acciones preventivas:** Se debe ahondar en detalles respecto a si es conveneniente guardar credenciales de forma manual en AWS en su servicio de Secrets Manager, o dejar que terraform genere las claves de forma automática.

## D. Costos

Se instaló Infracost v2.22.1 (en su versión de prueba) para que leyera el código terraform del proyecto local. Es preferible esta opción en lugar de utilizar la AWS Pricing Calculator porque resulta muy impreciso cargar recursos de forma manual.

El scaneo analizó unos 76 recursos de las carpetas /infra (63 recursos) y infra/bootstrap (13 recursos). 29 mostraron precios.

En la siguiente tabla, se resumen los resultados generados por Infracost:

| Recurso AWS                 | Cantidad | Costo mensual |
| --------------------------- | -------: | ------------: |
| VPC Endpoint                |        4 |        $58.00 |
| Application Load Balancer   |        1 |        $16.00 |
| RDS PostgreSQL              |        1 |        $15.00 |
| ECS Service                 |        1 |        $11.00 |
| CloudWatch Dashboard        |        1 |         $3.00 |
| Secrets Manager             |        2 |         $1.00 |
| CloudWatch Metric Alarm     |        3 |         $0.00 |
| CloudWatch Log Group        |        1 |         $0.00 |
| S3 Bucket                   |        1 |         $0.00 |
| ECR Repository              |        1 |         $0.00 |
| ECR Lifecycle Policy        |        1 |         $0.00 |
| ECS Task Definition         |        1 |         $0.00 |
| VPC                         |        1 |         $0.00 |
| Subnets                     |        4 |         $0.00 |
| CloudWatch Query Definition |        5 |         $0.00 |
| SNS Topic                   |        1 |         $0.00 |
| **TOTAL**                   |   **29** |   **$104.00** |

**El costo anual estimado por Infracost es de unos $1,248**

En pruebas pasadas, se utilizó un NAT Gateway para ejercicios académicos propios del bootcamp, fue muy sorprendente el costo de este servicio que opera incluso si no hay tráfico notable. Considerando esto, se optó por VPC Endpoint debido a la necesidad de descargar imágenes de docker, aunque aún así, puede notarse que termina consumiendo buena parte del presupuesto mensual.

**Optimizaciones si el sevicio escalara a producción real**

- Escalado automático del servicio. La app se ejecuta en una sola tarea de ECS. Si falla, el servicio se cae hasta levantar otra nuevamente. En producción es ideal mantener al menos 2 tareas, en zonas de disponibilidad diferentes, considerando el escalado automático para añadir más tareas si el tráfico hacia la app sube, procurando eliminarlos cuando baje ese mismo tráfico.

- Base de datos más resistente. Actualmente, no se ha activado el Multi-AZ, que conserva una copia de respaldo en otra zona y hace el cambio si una instancia falla.

## E. REFLEXIÓN FINAL

Para una app como Shklink, cuyo tamaño no es tan extenso, la arquitectura en AWS puede ser demasiado compleja y cara. Esta app podría colocarse en un VPS con docker compose, en donde resida la app y la base de datos, con un costo mensual menor. Desde luego, la desventaja que surge con este mecanismo es que se pierda la alta disponibilidad, respaldos automáticos, escalabilidad y seguridad en la red privada.

### Funcionalidades para una segunda iteración

Se debería agregar HTTPS con un certificado ACM, y un dominio propio para no depender de la URL de AWS. Podría implementarse el escalado automático (aunque esto depende del tráfico de la app) y activar Multi-AZ para la base de datos con el fin de garantizar disponibilidad en un componente crucial.

### Componente que mejor demuestra competencias de un puesto DevOps Mid

Sin duda, el componente más demostrativo es el pipeline de CI/CD operando en Github Actions. Este realiza una autenticación con AWS a través de OIDC, sin credenciales almacenadas directamente en el repositorio del proyecto, y utiliza roles separados (aunque mínimos) para el plan y el despliegue. Debe tomarse en cuenta, que la infraestructura se valida antes de aplicarla, y se necesita aprobación manual para proceder con el despliegue.

### Componente que se sustituiría en un entorno productivo real, y la alternativa

Actualmente, se configuraron las alertas a través de corrreo electrónico con el servicio de SNS. En un ambiente en producción, pueden hacer falta más configuraciones para que las notificaciones se hagan con mayor prontitud, ya sea mediante llamadas o mensajes.
