# Referat

Menylinjeapp for Mac som tar opp møter og transkriberer dem på maskinen etterpå. Laget for norsk, med støtte for engelsk.

- Tar opp lyden fra møteappen du velger, og mikrofonen som eget spor
- Kan også ta opp bare mikrofonen når møtet er i rommet, og skille dem som snakker
- Skiller talerne fra hverandre og kan foreslå navn på stemmer du har lagret med samtykke
- Kan fjerne bakgrunnsstøy og løfte fram svake stemmer
- Lar deg rette teksten, spille av lyden og eksportere til Markdown

## Installere

Krever Apple Silicon (M1 eller nyere) og macOS 15 eller nyere.

1. Last ned DMG-filen fra [siste utgave](https://github.com/bjornhellem/referat/releases/latest).
2. Åpne den og dra Referat til Programmer.
3. Åpne Referat. Ikonet legger seg i menylinjen.
4. Åpne «Innstillinger → Modeller» og last ned en talemodell (rundt 1 GB).

macOS spør om tilgang til mikrofon og lydopptak første gang du starter et opptak. Si fra til de andre i møtet før du tar opp.

## Oppdatere

Åpne «Innstillinger → Om» og «Se etter oppdateringer …». Du kan også la appen se etter nye versjoner selv. Hver oppdatering er signert, og appen avviser den hvis signaturen ikke stemmer.

## Personvern

Lyd, tekst og stemmeprofiler forlater aldri maskinen. Du kan la appen slette lyden automatisk 7, 30 eller 90 dager etter at møtet er transkribert, og beholde bare teksten. Nettverk brukes bare til å hente talemodeller fra Hugging Face og nye versjoner fra GitHub.

## Bygge selv

Krever Xcode og [XcodeGen](https://github.com/yonaskolb/XcodeGen). Sett ditt eget sertifikat i `Config/Signing.xcconfig` og kjør `scripts/build.sh`.

## Lisens

Koden er lisensiert under [MIT](LICENSE). Lisensene til programvaren appen bygger på, står i [App/Tredjepartslisenser.txt](App/Tredjepartslisenser.txt).
