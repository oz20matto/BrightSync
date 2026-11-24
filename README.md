# BrightSync

App per **macOS** (barra dei menu) che controlla **luminosità, contrasto,
nitidezza e temperatura colore** dei monitor **esterni** e li pilota anche con i
**tasti luminosità** della tastiera.

Nasce per i casi in cui macOS lascia scoperti gli schermi esterni: niente
regolazione luminosità da tastiera, **Night Shift che non funziona** su HDMI/
USB-C, e controllo hardware (DDC/CI) che a volte non risponde. BrightSync usa un
approccio **ibrido**:

- **DDC/CI hardware** dove il monitor risponde → luminosità/contrasto/nitidezza
  **reali** (gli stessi del menu fisico), senza "slavare" lo schermo;
- **gamma software** (CoreGraphics) come fallback **universale**, funziona su
  qualunque display anche quando il DDC non va.

Il **tono caldo** è sempre via gamma, calcolato in **Kelvin reali** — è il
Night Shift che macOS non offre sugli esterni.

## Requisiti

- macOS 12+ (Apple Silicon o Intel)
- **Command Line Tools** per Xcode (`xcode-select --install`) — non serve Xcode completo
- (facoltativo) **ImageMagick** per rigenerare l'icona dell'app e il logo del popover

## Build (3 passi, una volta)

```sh
./make-cert.sh    # crea un certificato di firma locale (vedi SECURITY.md)
./make-icon.sh    # genera icona app (.icns) + logo del popover da logo-src.png
./build.sh        # compila e crea BrightSync.app
open ./BrightSync.app
```

Per le modifiche successive basta `./build.sh`. La firma stabile fa sì che il
permesso **Accessibilità resti valido tra le ricompilazioni**.

## Primo avvio

Al primo lancio macOS chiede il permesso **Accessibilità** (serve solo per
ricevere i media-key luminosità; F14/F15 funzionano anche senza — vedi SECURITY.md). Concedilo: nel menù la voce
diventa *"Tasti luminosità: attivi"*.

## Uso

Clicca l'icona **☀** nella barra per aprire il pannello translucido. I controlli
si **adattano al monitor**: contrasto e nitidezza compaiono solo se un **profilo
monitor** li dichiara (vedi *Profili monitor*) e il DDC è attivo.

- **Preset** — *Lavoro · Film · Gaming · Notte*: un click imposta insieme
  luminosità, contrasto, nitidezza e temperatura colore (valori basati su linee
  guida di calibrazione).
- **Luminosità** — slider, oppure i **tasti ☀ su/giù** della tastiera (anche
  F14/F15 su tastiere full-size), su tutti i monitor in sync.
- **Contrasto / Nitidezza** — solo se un profilo monitor li dichiara e il DDC è attivo.
- **Tono caldo** — slider in **Kelvin** (6500K neutro → 2700K caldo).
- **▸ Impostazioni** (a comparsa):
  - **Caldo automatico** — *Off · Tema scuro · Orari · Alba/tramonto*. "Tema
    scuro" segue l'aspetto di macOS (con Aspetto = *Automatico* eredita il tramonto
    di Apple); "Orari" usa una finestra oraria configurabile; "Alba/tramonto"
    calcola gli orari dalla posizione (CoreLocation, tutto in locale).
  - **Caldo notte** — temperatura del caldo automatico (3500–5000 K).
  - **Luminosità automatica** — *Off · Tema scuro · Orari · Alba/tramonto*: la
    luminosità scende gradualmente di notte e risale di giorno, restando nel preset.
  - **Luminosità notte** — luminosità target di notte (10–50%).
  - **Tema scuro** — switch chiaro/scuro di macOS (chiede *Automazione* al primo uso).
  - **Luminosità hardware (DDC)** — forza il DDC sui monitor dove le scritture
    funzionano ma le letture no (es. molti Samsung).
  - **Avvia all'accesso** — registra l'app come login item (`SMAppService`).
  - **Sensibilità tasti** — quanti passi per la corsa completa.
- **Ripristina** — annulla il dimming gamma e torna a neutro/100%.

I cambi di luminosità/caldo da tasti, preset e caldo automatico hanno una
**transizione morbida** (la luminosità DDC resta uno scatto, è il monitor a
fare la sua rampa).

Impostazioni salvate e riapplicate al riavvio.

## Profili monitor (contribuibili)

BrightSync riconosce alcuni monitor tramite **profili** e ne attiva
automaticamente le ottimizzazioni (es. forzare il DDC, dichiarare quali controlli
esporre). I profili sono semplici file JSON:

```json
{
  "name": "Samsung C49HG9x",
  "vendorID": 19501,
  "modelID": 3678,
  "forceDDC": true,
  "controls": ["brightness", "contrast", "sharpness"],
  "controlsMax": { "sharpness": 25 }
}
```

Stanno in `Profiles/` (built-in) e in
`~/Library/Application Support/BrightSync/Profiles/` (addon utente). Per aggiungere
il tuo monitor basta un nuovo file JSON — **senza toccare il core**.

## File del progetto

| File | Ruolo |
|------|-------|
| `main.m` | bootstrap dell'app (menu-bar only) |
| `BSAppDelegate.*` | UI: status item + popover adattivo |
| `BSEngine.*` | stato centrale, persistenza, caldo automatico |
| `BSGammaBackend.*` | output gamma (universale) + Kelvin |
| `BSDDCBackend.*` | luminosità/contrasto/nitidezza via DDC hardware |
| `BSMonitorProfile.*` | profili monitor (JSON) |
| `BSEventTap.*` | tasti luminosità (media-key + F14/F15) |
| `BSSolar.*` | calcolo alba/tramonto (modalità caldo automatico) |
| `Profiles/*.json` | profili monitor built-in |
| `build.sh` / `make-cert.sh` / `make-icon.sh` | build, firma, icone |
| `ddcprobe.m` | strumento diagnostico DDC/CI |
| `SECURITY.md` / `DEBUG.md` | audit di sicurezza · architettura e troubleshooting |

## Sicurezza

Nessuna rete, nessuna telemetria, nessuna dipendenza esterna. L'app usa l'API
privata `IOAVService` (IOKit) **solo** per i comandi DDC/CI standard (come
MonitorControl/Lunar). Dettagli completi in [SECURITY.md](SECURITY.md).

---

Fatto da [Ozon LLP](https://ozonllp.com) · licenza MIT
