# Referat

Menylinjeapp for macOS (Swift/SwiftUI) som tar opp møter og transkriberer dem lokalt etterpå. Personlig bruk. Brukeren skriver norsk; all tekst i appen er på norsk.

## Ufravikelig
- Lyd, tekst og stemmeprofiler forlater aldri maskinen. Nettverk brukes kun til å hente modeller og nye versjoner av appen.
- Opptak startes alltid manuelt og skal være godt synlig.
- Én fase om gangen: bygg, tester, manuell testliste, og stopp for godkjenning.
- Sjekk gjeldende dokumentasjon for API-er, pakker, modeller og lisenser. Ikke stol på hukommelsen.

## Kommandoer
- `scripts/build.sh` genererer Xcode-prosjektet, bygger og signerer `build/Build/Products/Release/Referat.app`
- `scripts/test.sh [--filter navn]` kjører testene i `ReferatCore`
- `scripts/package.sh` lager `dist/Referat.zip` til en annen Mac (utviklingssertifikat, gir advarsel hos andre)
- `scripts/release.sh` lager notarisert DMG og signert `appcast.xml` i `dist/<versjon>/`. `scripts/publish.sh` legger nøyaktig de filene ut på GitHub. Publiser bare når brukeren ber om det.
- `cd ReferatCore && swift run referat-probe` lister lydprosesser. Med `<app> <sekunder> <mappe>` tas appen opp uten mikrofon.

- `referat-transcribe download|file|wer …` (i `ReferatCore/.build/out/Products/Release/`) laster ned modeller og måler ordfeilrate, tid og minne

Bruk `swift build --disable-keychain`. Uten flagget kan SwiftPM henge på et nøkkelringvindu når den henter whisper.cpp.

`xcode-select` peker på Command Line Tools, så skriptene setter `DEVELOPER_DIR`. `project.yml` er kilden; `.xcodeproj`, `Config/Info.plist` og `Config/Referat.entitlements` genereres av XcodeGen.

## Arkitektur
- `ReferatCore/` (lokal Swift-pakke, uten UI)
  - `RecordingEngine`: styrer ett opptak på én seriell kø. Sporene er uavhengige og kobles til på nytt hver for seg.
  - `Capture`: `ProcessTap` (tap og privat samleenhet), `DeviceCapture` (IOProc til ringbuffer), `SegmentWriter` (fil og ankre)
  - `AudioProcesses`: kobler hjelpeprosesser til appen via ytterste `.app` i filstien, ellers via ansvarlig prosess
  - `Timeline`, `AlignedRenderer`: felles tidslinje, driftsretting, resampling til 48 kHz mono
  - `RecordingStore`: `~/Library/Application Support/Referat/Opptak/<id>/`
- `ReferatCore/Sources/ReferatTranscription/`
  - `TranscriptionEngine`: protokollen. `WhisperCppEngine` (Metal) og `WhisperKitEngine` (Core ML).
  - `MeetingProcessor`: hele løypa. Ekkosjekk → ekkofjerning → talere → språk og modell → tekst → ekkofilter → lagring.
  - `Transcriber`: Silero VAD → biter på høyst 28 s, kuttet der taleren skifter → motor → nytt forsøk ved løkker eller manglende tekst. Likt for alle motorer.
  - `Echo`: `EchoDetector` (korrelasjon av lydstyrke) og `EchoCanceller` (LocalVQE). `SpeakerSeparator`: FluidAudios offline-diarisering.
  - `Transcript`: datamodell, kobling av ord til taler, `EchoFilter`, `MarkdownExporter`
  - `VoiceProfiles`: `VoiceProfileStore` (kryptert fil, nøkkel i `Keychain`), `VoiceMatcher` (navneforslag), `Voice` (avtrykk i minnet)
  - `SpeechModel`: modellkatalog med låste revisjoner. `ModelStore`: eneste kode som bruker nettverk, utenom Sparkle.
- `App/`: SwiftUI, `AppModel` eier tilstanden. `Updater` eier oppdateringene.

Filer per opptak: `session.json`, `timeline.jsonl`, råsegmenter `app-000.caf`/`mic-000.caf`, og `app-aligned.caf`/`mic-aligned.caf` med lik lengde, `transcript-<modell>.json` per modell, og `analysis.json` (talerturer, navn ekkoforsinkelse og id til bekreftede profiler, aldri embeddings). Profilene ligger i `~/Library/Application Support/Referat/Stemmer/profiler.json`.

## Beslutninger
- **To uavhengige opptak** i stedet for én samleenhet med mikrofon og app: enhetsbytte på ett spor avbryter ikke det andre. Vertsklokken binder dem sammen.
- **Bare tappen i samleenheten.** Med utdataenheten i tillegg kan et headset legge egen mikrofon inn i appsporet.
- **Prosesslisten oppdateres løpende** på en levende tap. `bundleIDs`/`processRestoreEnabled` (macOS 26) brukes ikke, så minstekravet er macOS 15.
- **CAF med datastørrelse -1** mens det skrives: gyldig etter krasj. Nytt segment lages bare ved enhetsbytte eller feil, ikke på tid.
- **Lydtråden** allokerer og låser aldri. Full buffer gir et hull som tidslinjen ser.
- **Ankre** hvert sekund, midlet i grupper på 30. Avvik over 30 ms mellom pakker er et hull og fylles med stillhet.
- **Tillatelse til lydopptak** har ikke noe kjent offentlig sjekk-API. Appen varsler derfor ved vedvarende stillhet.
- `responsibility_get_pid_responsible_for_pid` er ikke offentlig og slås opp dynamisk; appen virker uten.
- **Signering:** fast sertifikat via SHA-1 i `Config/Signing.xcconfig`, fast bundle-ID `no.hellem.referat`. Ikke endre dem uten grunn; tillatelsene henger på dem.

- **whisper.cpp** er låst til nightly b5907 med sjekksum, fordi v1.9.6 mangler xcframework.
- **Modeller** kontrolleres med SHA-256 eller Git-hash fra låst revisjon, og flyttes først på plass når alt stemmer.
- **WhisperKit** får `download: false` og lokal tokenizer. Tokenizeren sjekkes først, for WhisperKit henter den ellers fra nettet.
- **Språk** velges én gang per møte av den engelske modellen, og avgjør hvilken talemodell som brukes. NB-Whisper gjettet norsk på 15 av 15 engelske klipp og kan ikke brukes til dette.
- **Modellvalg**, målt på M4 Air med 45 norske FLEURS-klipp og 15 engelske LibriSpeech-klipp (opplest tale, ikke møter):

  | Modell | Norsk | Engelsk |
  |---|---|---|
  | NB-Whisper large q5 | 6,6 % (6,9 % med kortet vindu) | 25,6 % |
  | NB-Whisper turbo | 7,7 %, 3–4 ganger raskere | 96,8 %, oversetter til norsk |
  | OpenAI large-v3 | 9,6 % | 5,0 % |

- **Biter kuttes ved talerskifte.** Alle modellene mistet hele replikker når flere stemmer lå i samme bit.
- **`audio_ctx`** i whisper.cpp kortes til replikkens lengde. Testmøtet gikk fra 47 til 17 s.
- **Ekko:** LocalVQE kjøres bare når ekko er påvist, så opptak med hodetelefoner forblir urørt. Resten merkes `possibleEcho`, skjules og holdes utenfor eksporten, men slettes aldri.
- **FluidAudio** kjører med `ModelHub.offlineMode`, og diariseringsmodellene lastes direkte med Core ML. Deres egen lasting krever deres egen nedlaster. CC-BY-4.0 krever kreditering; den står i modellvinduet.
- **Talerinndeling:** `Fa` 0,2, minste innslag 0,3 s og aktivitet 10 %. På 30 utdrag av AMI-møter (engelske, 1–4 talere) ble antallet riktig i 26, mot 18 med FluidAudios standard. Med oppgitt antall ble det riktig i alle 30. `Fa` 0,3 og `stepRatio` 0,1 delte enkeltpersoner i to. Øk `SpeakerSeparator.version` når dette endres.
- **Talernavn** følger opptaket, ikke transkripsjonen, og oversettes når talerne deles inn på nytt.

### Bare mikrofon (møte i rommet)
- `TargetApp.microphone` er valgt kilde. Bare mikrofonsporet tas opp og justeres; det finnes ingen `app-*.caf`.
- Mikrofonlyden går gjennom samme løype som appsporet ellers gjør. Replikkene lagres derfor med `track: .app`, og ingen blir «Meg». Ekkosjekken hoppes over.
- Valget nullstilles etter opptaket, så neste nettmøte ikke blir tatt opp uten de andre.

### Fjern bakgrunnsstøy
- Valgfritt per møte (`SessionInfo.removeNoise`), av som standard. `SpeechEnhancer` lager `<spor>-clean.caf` til avspilling og `<spor>-gain.json` med forsterkningen per 100 ms. Begge slettes med lyden. Originalen røres aldri.
- **Teksten lages aldri fra renset lyd.** Målt med NB-Whisper turbo på 12 norske klipp med syntetisk stemme og kunstig støy, ordfeil original → Apples isolering: vifte 5 dB 21 → 32 %, prat 10 dB 14 → 41 %. Blandinger på 50 og 80 % var heller ikke bedre. LocalVQE visket ut en hel taler i vifteprøven.
- **Svake stemmer løftes i originalen** før talemodellen. 25 dB svakere tale ga 5,2 % feil mot 2,6 % løftet i stille, 25,8 mot 14,2 % med prat, ingen gevinst med vifte. Talerinndeling og stemmeavtrykk bruker urørt lyd.
- `AUSoundIsolation` er innebygd i macOS og trenger ingen nedlasting. Standardmodellen ga mindre feil enn «HighQualityVoice».

### Stemmeprofiler
- **Samtykke** kreves av lagringslaget: `create` tar et `VoiceConsent`, og det finnes ingen annen vei til en ny profil.
- **Avtrykk lagres bare når brukeren bekrefter** hvem taleren er. Et forslag er ikke en bekreftelse. Navnet kommer ikke inn i transkripsjon eller eksport før det er bekreftet.
- **Avtrykk for forslag** beregnes i minnet når et opptak åpnes, og bare når det finnes profiler. De skrives aldri til opptaksmappen.
- **Blandede eller korte avtrykk avvises** (indre likhet under 0,8 eller under 10 s tale). De kan inneholde stemmen til en som ikke har samtykket, og ga de eneste feilforslagene i målingen.
- **Sletting** krypterer resten med ny nøkkel og sletter den gamle, så gamle kopier av filen ikke kan leses.
- **En fil som ikke kan låses opp, overskrives aldri.** Bare «Slett alle» fjerner den.
- **Terskel 0,6.** AMI, 15 profiler, nye møter med samme personer: ingen feil navn ved 0,5–0,7. Kjente talere med nok tale ble foreslått i 18 av 23 tilfeller med lik lyd og 14 av 24 med 16 kbit AAC. Nest beste må ligge 0,1 bak.
- Bytter du embeddingmodell, må `SpeakerSeparator.voiceModel` endres.

### Sletting av lyd
- **Av som standard.** Frister er 7, 30 og 90 dager, regnet fra siste transkribering. Regelen ligger i `AudioRetention` og kjøres ved oppstart og hver time.
- **Lyden beholdes** når møtet mangler transkribert tekst, er merket «Behold lyden», er i kø eller står åpent i vinduet.
- **Slettes for godt**, ikke til papirkurven. Bare `.caf`-filene fjernes. Et valg som sletter noe med en gang, må bekreftes.
- Nye felt i `SessionInfo` må være valgfrie, ellers kan ikke eldre møter leses.

### Utgivelse og oppdatering
- **Repoet er offentlig.** Legg aldri inn hemmeligheter, opptak eller møtetekst.
- **To sertifikater:** det daglige bygget beholder utviklingssertifikatet, utgaver bruker Developer ID. Bytter en Mac mellom dem, kan macOS spørre om tillatelser og nøkkelring på nytt.
- **Sparkle** 2.11.2 eller nyere; eldre har kjente sikkerhetshull. Sjekk nye sikkerhetsvarsler før hver utgave.
- **Signert versjonsliste og DMG** (EdDSA), kontrollert før utpakking og bundet til bundle-ID-en. En overtatt GitHub-konto er dermed ikke nok til å sende ut en falsk oppdatering.
- **Sparkle-nøkkelen** ligger bare i nøkkelringen, konto `referat`. Går den tapt, kan nøkkelen byttes med en notarisert DMG signert med samme Developer ID; derfor DMG og ikke zip.
- **Ingen installasjon uten klikk**, og omstarten venter til opptak og transkribering er ferdig (`AppModel.isWorking`).
- **Det daglige bygget** har tom `SUFeedURL` og oppdaterer aldri seg selv.
- Sparkles hjelpeprogrammer signeres på nytt i `release.sh`, for Xcode signerer bare rammeverket ytterst.
- **Appikonet** tegnes av `xcrun swift scripts/icon.swift`. SF Symbols er ikke tillatt i appikoner. Nyere macOS legger det på en plate selv om bakgrunnen er gjennomsiktig.
- `App/Tredjepartslisenser.txt` må oppdateres når en pakke byttes eller legges til.

## Status
- Fase 1 (opptak): godkjent av brukeren på denne maskinen. Teams på en annen Mac er ikke bekreftet.
- Fase 2 (transkripsjon) og fase 3 (diarisering, ekko, retting, eksport): prøvd av brukeren, som er fornøyd. Ekko er bare testet kunstig.
- Fase 4 (stemmeprofiler): bygget, venter på manuell test. Skjermbildene er ikke prøvd.
- Utgivelse med oppdatering i appen (0.5): lagt til utenom fasene, på forespørsel.
- Bare mikrofon (0.6): bygget på forespørsel, venter på manuell test. Talerinndeling med ekte romlyd er ikke målt.
- Fjern bakgrunnsstøy (0.7): bygget på forespørsel, venter på manuell test. Bare målt med kunstig støy.
- Fase 5 (innstillinger og sletting av lyd, 0.6): bygget, venter på manuell test.
