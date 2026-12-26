<h1 align="center">atrio</h1>
<p align="center"><b>Tu propio PC, en el bolsillo.</b><br>Cuatro hubs hechos a medida en tu iPhone, servidos por un ordenador que es tuyo.</p>
<p align="center"><b>Solo para iPhone</b> (no hay Android) · <b>Necesitas un Mac</b> para instalarla</p>
<p align="center"><a href="README.md">English</a> · Español</p>

<p align="center"><img src="docs/hubs.png" alt="Pantallas de trabajo, pádel y bebidas en tres móviles" width="100%"></p>

## Para qué
Un móvil lleno de apps, cada una con su cuenta, sus anuncios y su suscripción. atrio sustituye unas cuantas por cuatro pantallas que controlas tú. No hay nube de atrio: funciona en tu móvil y tu PC, y se conecta a servicios externos para funciones como el correo, el banco o el tiempo.

## Los cuatro hubs
| Hub | Qué tiene |
|---|---|
| **Sistemas** | Estado del PC, servicios, archivos, terminal, pantalla en directo, red |
| **Trabajo** | Hábitos y rachas, correo, calendario, notas, un panel de tienda (Stripe) |
| **Banca** | Saldos y gastos en solo lectura, suscripciones, pedidos, bóveda de documentos, coach de ahorro |
| **Ocio** | Películas de tu propia colección, música, pádel, edición de vídeo, rutas en bici, registro de bebidas energéticas |

<p align="center"><img src="docs/more.png" alt="Pantallas de banca y sistemas" width="70%"></p>

*Todos los nombres y cifras de las imágenes son inventados.*

## Funciona sin el PC
Hábitos, notas, pádel y el registro de latas se guardan en el iPhone y se sincronizan cuando el PC responde. Es nuevo y todavía no se ha probado en un dispositivo real.

## Estado
Un proyecto personal en sus primeras versiones, abierto a quien quiera.
- Las pantallas están en español. La traducción al inglés es la ayuda que más falta hace.
- **Solo iPhone.** No hay versión para Android.
- **Para instalar la app hace falta un Mac** con Xcode. Desde Windows harían falta herramientas de terceros que aquí no se explican.
- El servidor solo se ha usado en **Windows**.
- Los pasos de instalación en Mac son nuevos: nadie los ha seguido aún en un Mac. Avisa de lo que falle.
- Algunos widgets (calendario, Gmail, Spotify, WhatsApp) vienen de un asistente aparte que no está incluido. Sin él aparecen como no conectados.
- Todos los servicios son opcionales: pones tus propias claves en la app.

## Empezar
Mira **[SETUP.md](SETUP.md)** (en inglés).

## Seguridad
- El hub solo escucha en tu PC (`127.0.0.1`) y pide una clave.
- El móvil entra por una pasarela con token y una lista de rutas permitidas.
- La banca es de solo lectura: nada aquí puede mover dinero.
- No abras el puerto del hub a internet.

## Créditos y licencia
Basado en [VisionClaude](https://github.com/mrdulasolutions/visionclaude), de MR Dula Solutions, con licencia MIT. atrio mantiene esa licencia: ver [LICENSE](LICENSE).
