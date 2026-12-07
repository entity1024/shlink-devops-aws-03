<!--
ESQUELETO DEL REPORTE TÉCNICO. Solo estructura: todo el contenido lo escribes tú.

REGLAS DEL BOOTCAMP (sección 7 de la guía):
- El reporte se escribe SIN asistencia de IA generativa, con tus propias palabras
  y sin copiar la documentación oficial. Si se detecta lo contrario, la sección
  se califica en cero.
- La IA solo puede corregir ortografía y gramática de lo que ya escribiste.
- Extensión: mínimo 2.000 palabras, máximo 5.000.
- Lo que se evalúa es la calidad del razonamiento, no la prosa.
- Los ejemplos genéricos en lugar de problemas reales de ESTE repositorio bajan la nota.

PRESUPUESTO ORIENTATIVO DE PALABRAS:
  A ~600-900 | B ~1.200-2.000 | C ~500-800 | D ~250-400 | E ~250-400

Borra estos comentarios y los TODO cuando termines cada sección.
-->

# [Título del reporte]

**Estudiante:** Denis Rivera
**Escenario elegido:** A — Acortador de URLs (Shlink), versión pinneada: [Escribe aquí]
**Repositorio:** [Enlace]
**Fecha:** 07/12/2026

---

## A — El problema y la arquitectura

### A.1 Escenario y justificación de la aplicación

<!-- TODO: ¿Por qué este escenario y esta aplicación? -->

[Escribe aquí]

### A.2 Diagrama de arquitectura comentado

<!-- TODO: inserta el diagrama (imagen o texto) y coméntalo. -->

[Diagrama]

[Comentario del diagrama]

### A.3 Decisiones por bloque

Para cada bloque: qué se eligió, por qué, qué alternativas se consideraron y bajo qué condiciones se revisaría la decisión.

#### Cómputo
- **Qué se eligió:** [Escribe aquí]
- **Por qué:** [Escribe aquí]
- **Alternativas consideradas:** [Escribe aquí]
- **Cuándo se revisaría:** [Escribe aquí]

#### Base de datos
- **Qué se eligió:** [Escribe aquí]
- **Por qué:** [Escribe aquí]
- **Alternativas consideradas:** [Escribe aquí]
- **Cuándo se revisaría:** [Escribe aquí]

#### Cache o cola
- **Qué se eligió:** [Escribe aquí]
- **Por qué:** [Escribe aquí]
- **Alternativas consideradas:** [Escribe aquí]
- **Cuándo se revisaría:** [Escribe aquí]

#### Observabilidad
- **Qué se eligió:** [Escribe aquí]
- **Por qué:** [Escribe aquí]
- **Alternativas consideradas:** [Escribe aquí]
- **Cuándo se revisaría:** [Escribe aquí]

#### CI/CD
- **Qué se eligió:** [Escribe aquí]
- **Por qué:** [Escribe aquí]
- **Alternativas consideradas:** [Escribe aquí]
- **Cuándo se revisaría:** [Escribe aquí]

### A.4 Decisiones técnicas del escenario A

<!-- TODO: responde cada pregunta con decisiones concretas de tu repositorio. -->

1. ¿Una única task o varias tras el ALB? Si son varias, ¿cómo se comporta Shlink frente al cache local de cada proceso?

   [Escribe aquí]

2. ¿Qué endpoint usa el ALB para el health check y qué umbrales de healthy/unhealthy se configuran?

   [Escribe aquí]

3. ¿Cómo se inicializa el schema de la base de datos en el primer despliegue y cómo se aplican migraciones futuras sin downtime?

   [Escribe aquí]

4. ¿Las API keys se almacenan en SSM Parameter Store o en Secrets Manager? ¿Cómo se rotan?

   [Escribe aquí]

5. Red: ¿NAT Gateway, VPC Endpoints o subred pública para las tareas? Justifica con costes.

   [Escribe aquí]

---

## B — Conceptos clave

<!-- Cada concepto: entre media y una página, con palabras propias. Se evalúa la calidad de la explicación, no el código. -->

### B.1 Infraestructura como código vs gestión de configuración
<!-- TODO: aplicación concreta de Terraform y Ansible en este proyecto. -->

[Escribe aquí]

### B.2 Containerización y ciclo de CI/CD frente a "EC2 + Ansible"
<!-- TODO: por qué la containerización mejora el ciclo. -->

[Escribe aquí]

### B.3 CI vs Continuous Delivery vs Continuous Deployment
<!-- TODO: nivel implementado en el proyecto y razón. -->

[Escribe aquí]

### B.4 SLI, SLO y error budget
<!-- TODO: justificación de los valores numéricos elegidos. -->

[Escribe aquí]

### B.5 Mínimo privilegio en IAM
<!-- TODO: aplicación concreta, dificultades encontradas y permisos que hubo que ampliar, con su justificación. -->

[Escribe aquí]

### B.6 State remoto y locking en Terraform
<!-- TODO: consecuencia de un apply concurrente sin lock. -->

[Escribe aquí]

### B.7 Trade-offs del componente de estado o asíncrono del escenario
<!-- TODO: qué problema resuelve y qué problemas operativos nuevos introduce. -->

[Escribe aquí]

---

## C — Problemas encontrados y resolución

<!--
Entre 3 y 5 problemas REALES de este proyecto. Los ejemplos genéricos bajan la nota.
Anota cada problema cuando ocurra: síntoma, comandos y logs usados, causa, solución.
Borra las plantillas que no uses (mínimo 3).
-->

### Problema 1: [Título]
- **Síntoma observado:** [Escribe aquí]
- **Método de investigación (logs, métricas, comandos):** [Escribe aquí]
- **Causa raíz:** [Escribe aquí]
- **Solución aplicada:** [Escribe aquí]
- **Acciones preventivas:** [Escribe aquí]

### Problema 2: [Título]
- **Síntoma observado:** [Escribe aquí]
- **Método de investigación (logs, métricas, comandos):** [Escribe aquí]
- **Causa raíz:** [Escribe aquí]
- **Solución aplicada:** [Escribe aquí]
- **Acciones preventivas:** [Escribe aquí]

### Problema 3: [Título]
- **Síntoma observado:** [Escribe aquí]
- **Método de investigación (logs, métricas, comandos):** [Escribe aquí]
- **Causa raíz:** [Escribe aquí]
- **Solución aplicada:** [Escribe aquí]
- **Acciones preventivas:** [Escribe aquí]

### Problema 4: [Título]
- **Síntoma observado:** [Escribe aquí]
- **Método de investigación (logs, métricas, comandos):** [Escribe aquí]
- **Causa raíz:** [Escribe aquí]
- **Solución aplicada:** [Escribe aquí]
- **Acciones preventivas:** [Escribe aquí]

### Problema 5: [Título]
- **Síntoma observado:** [Escribe aquí]
- **Método de investigación (logs, métricas, comandos):** [Escribe aquí]
- **Causa raíz:** [Escribe aquí]
- **Solución aplicada:** [Escribe aquí]
- **Acciones preventivas:** [Escribe aquí]

---

## D — Costos

<!-- TODO: completa con AWS Pricing Calculator o Infracost. Verifica las tarifas; no uses cifras de memoria. -->

| Recurso | Cantidad | Costo mensual estimado (fuente: AWS Pricing Calculator o Infracost) | Notas |
|---|---|---|---|
| S3 (estado de Terraform) | | | |
| VPC | | | |
| Internet Gateway | | | |
| Subredes públicas | | | |
| Subredes privadas | | | |
| Route tables | | | |
| Security groups | | | |
| VPC endpoint S3 (gateway) | | | |
| VPC endpoints (interface) | | | |
| Application Load Balancer | | | |
| Target group y listener | | | |
| ECS cluster, task definition y service (Fargate) | | | |
| ECR | | | |
| CloudWatch (log group, dashboard, alarmas) | | | |
| Secrets Manager (API key inicial) | | | |
| Secrets Manager (contraseña de la BD) | | | |
| IAM (roles y políticas) | | | |
| RDS (subnet group e instancia) | | | |
| **Total** | | | |

### Dos optimizaciones si el servicio escalara a producción real
1. [Escribe aquí]
2. [Escribe aquí]

---

## E — Reflexión final

### Funcionalidades para una segunda iteración
[Escribe aquí]

### Componente que mejor demuestra competencias de un puesto DevOps Mid
[Escribe aquí]

### Componente que se sustituiría en un entorno productivo real, y la alternativa
[Escribe aquí]

---

## Checklist de entrega

<!-- Borra esta sección antes de entregar. -->

- [ ] README.md con: propósito y escenario (con enlace a la app y versión pinneada), diagrama, instrucciones de `docker compose up`, instrucciones para desplegar desde cero y sección de evidencias
- [ ] docs/runbook.md ejecutable por una persona ajena al proyecto
- [ ] Evidencias (6.4), con marca de tiempo legible y contexto reconocible:
  - [ ] Actions: PR validado, merge a `main` y deploy automatizado posterior
  - [ ] La aplicación atendiendo un caso de uso (respuesta de un endpoint clave)
  - [ ] Dashboard con los SLOs y su estado saludable
  - [ ] Alerta disparada de forma intencional, con descripción de cómo se generó
- [ ] `terraform destroy` (o el workflow) ejecutado, sin recursos huérfanos
- [ ] Sin secretos en el repositorio
- [ ] Versiones pinneadas documentadas (imagen de Shlink, PostgreSQL)
- [ ] Reporte escrito sin IA generativa
- [ ] Extensión entre 2.000 y 5.000 palabras
