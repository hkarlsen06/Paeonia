const tagline = 'Laget for to.';
const subtitle = 'Og sånn skal vi ha det';
const pageTitle = `Paeonia - ${tagline}`;

export const marketingNo = {
  meta: {
    title: pageTitle,
    description:
      'Paeonia er en app på iPhone og iPad for par i avstandsforhold. Spill 11 spill, svar på dagens spørsmål, ring hverandre og tell ned til neste besøk.',
    ogTitle: pageTitle,
    ogDescription: 'Spill for to, ett daglig spørsmål, lyd- og videosamtaler og nedtelling til neste besøk.',
    ogImageAlt: `Paeonia. ${tagline} ${subtitle}`,
  },
  hero: {
    title: tagline,
    titleEmphasis: 'to.',
    subtitle,
    description: 'For par som bor langt fra hverandre. Spill mens dere snakker sammen, svar på dagens spørsmål og tell ned til neste besøk.',
    primaryCta: 'Last ned fra App Store',
    secondaryCta: 'Se filmen',
    note: 'For iPhone og iPad',
    screenshots: [
      {
        src: 'home',
        alt: 'Oss-fanen i Paeonia med bildene og korte notater fra begge på et mørkt kart, en rekke på 412 dager, Elenas svar på dagens spørsmål i en forseglet konvolutt, en nedtelling på 12 dager til Elena lander i Oslo og Elenas tegning av et fly.',
      },
      {
        src: 'ludo',
        alt: 'Et 3D-Ludobrett på et trebord med en potteplante, to croissanter og to kopper. Rosa brikker har en tegnet stjerne, lavendelfargede brikker har et tegnet hjerte, og en terning med hjerteøyne ligger i hjørnet.',
      },
    ],
  },
  film: {
    title: 'Elena lander om 12 dager',
    description: 'Fram til da er dere nesten 50 mil fra hverandre. Slik bruker dere ventetiden.',
    label:
      'En forhåndsvisning på 30 sekunder av Paeonia som viser en tegning og nedtelling på hjemskjermen, dagens spørsmål med bildesvar, Ludo, Tegn og gjett og felles minner.',
  },
  morning: {
    marker: { value: '12', label: 'dager igjen' },
    title: 'God morgen fra Elena',
    description: 'Elena tegnet denne før leggetid. Når du våkner, ligger den i Paeonia-widgeten på hjemskjermen din.',
  },
  question: {
    title: 'Snakk om mer enn hvordan dagen var',
    description: 'Dere får det samme spørsmålet hver dag. Når begge har svart, åpnes svarene i en egen chat.',
    quote: {
      prompt: 'Hva er det første måltidet du vil dele neste gang dere møtes?',
      text: 'Den hjemmelagde pizzaen din, spist på gulvet fordi vi aldri rekker å rydde bordet.',
      by: 'Elena',
    },
    points: [
      'Svar med tekst, bilde eller talemelding',
      'Velg et tema når dere vil ha flere spørsmål',
      'Bruk Bare oss, deres egen chat, til alt annet',
    ],
    screens: [
      {
        src: 'questions',
        alt: 'Chatter-fanen med parchatten deres, Bare oss, øverst, et kort som viser at Elena har svart på dagens spørsmål om det første måltidet sammen, og spørsmål etter tema under.',
      },
      {
        src: 'question-chat',
        alt: 'En spørsmålschat med Paeonias spørsmål om det første måltidet sammen, Elenas svar om hjemmelaget pizza, ditt svar om pannekaker og meldinger der dere blir enige om begge deler.',
      },
    ],
  },
  evening: {
    marker: { value: '8', label: 'dager igjen' },
    title: 'Tilbring kvelden sammen',
    description: 'Ring hverandre og spill videre mens dere snakker. Når en av dere må gå, venter spillet.',
    screenshot: {
      src: 'home-live',
      alt: 'Oss-fanen mens Elena har Ludo åpent. Et stort Ludo-kort over dagens spørsmål sier at Elena er her nå og at det er din tur, med en Spill-knapp.',
    },
    pill: {
      place: 'Ludo',
      typing: 'Skriver i chatten i Ludo',
      chat: 'I chatten i Ludo',
      message: 'Klar for en runde til?',
    },
    items: [
      {
        title: 'Se hva partneren gjør',
        description: 'Trykk på bildet for å ringe, chatte eller bli med i spillet.',
      },
      {
        title: 'Spill i sanntid',
        description: 'Se hvert terningkast og hver blyantstrek.',
      },
      {
        title: 'Lyd- og videosamtaler',
        description: 'Spill videre, del skjermen eller ta bilder til Minner.',
      },
      {
        title: 'Når du kommer tilbake',
        description: 'Tegninger spilles av på nytt. Siste trekk lyser.',
      },
    ],
  },
  games: {
    title: '11 spill for to',
    description: 'Spill samtidig eller etter tur, uten tidsfrister. Tegn ditt eget merke til brikkene, og avtal hva dere spiller om.',
    screens: [
      {
        src: 'draw-guess-solved',
        alt: 'En løst runde i Tegn og gjett med en tegning av en smilende gul snegle med rosa skall, grønne brikker som staver SNAIL, poeng til begge og emojireaksjoner.',
      },
      {
        src: 'connect-four',
        alt: 'Et Fire på rad-brett med rosa brikker med stjerne og lavendelfargede brikker med hjerte. Den nyeste hjertebrikken lyser, linjen under sier at det er din tur, og bildet av Elena øverst viser at hun er her nå.',
      },
      {
        src: 'mind-meld',
        alt: 'En ferdig runde i Tenk likt med bildene til begge over et kort med ordet CAFE og beskjeden om at dere tenkte likt på 3 runder.',
      },
    ],
    listHeading: 'Alle spill er inkludert',
    list: [
      { name: 'Ludo', art: 'ludo', description: 'Få begge brikkene hjem først på 3D-brettet.' },
      { name: 'Tegn og gjett', art: 'draw-and-guess', description: 'Velg eller skriv et ord du vil tegne.' },
      { name: 'Fire på rad', art: 'connect-four', description: 'Få fire brikker på rad først.' },
      { name: 'Tenk likt', art: 'mind-meld', description: 'Knytt ord sammen til dere skriver det samme.' },
      { name: 'Consensio', art: 'consensio', description: 'Gjett hva partneren din mener.' },
      { name: 'Gjett hvor', art: 'guess-my-spot', description: 'Marker på kartet hvor bildet ble tatt.' },
      { name: 'Prikker og streker', art: 'dots-and-boxes', description: 'Lukk ruter for å avsløre et felles bilde.' },
      { name: 'Ultimat bondesjakk', art: 'ultimate-tic-tac-toe', description: 'Trekket ditt avgjør hvilket av ni brett som står for tur.' },
      { name: 'Piccante', art: 'piccante', description: 'Velg sjokoladebiter etter tur. Unngå skjult chili.' },
      { name: 'Skrivestafett', art: 'story-chain', description: 'Skriv på omgang med ord dere gir hverandre.' },
      { name: 'Rare skapninger', art: 'odd-creatures', description: 'Tegn to deler hver. Brett ut og gi skapningen navn.' },
    ],
  },
  everyday: {
    title: 'Små ting på vanlige dager',
    items: [
      {
        title: 'Send et hjerte',
        description: 'Del posisjon og se hvor langt det er mellom dere. Trykk på kartet for å sende hjerter.',
      },
      {
        title: 'Tegn sammen',
        description: 'Åpne den samme tegningen og se strekene til hverandre dukke opp.',
      },
      {
        title: 'Hold rekken i gang',
        description: 'Etter tre dager tåler rekken én tapt dag per 30 dager hvis begge sjekker inn dagen etter.',
      },
    ],
  },
  visit: {
    marker: { value: '1', label: 'I morgen' },
    title: 'Planlegg dagene dere får sammen',
    description: 'Legg inn datoene, så teller Paeonia ned for dere begge. Lag en felles liste over det dere vil gjøre, og kryss av underveis.',
    points: [
      'Skriv et brev som kommer fram kvelden besøket starter',
      'Tell ned til bursdager og andre store dager også',
    ],
    screenshot: {
      src: 'visit',
      alt: 'Skjermen for neste besøk med I morgen, 23. til 27. desember i Oslo, over en felles liste med ting å gjøre sammen: pannekaker ved stasjonen, pizza på gulvet, revansj i kort og badstue. Kjøp ekstra blåbær er krysset av.',
    },
  },
  together: {
    title: 'Og så er ventetiden over',
    description: 'Brevet du skrev, kommer fram samme kveld.',
  },
  memories: {
    marker: { label: 'Etter besøket' },
    title: 'Husk det slik dere begge opplevde det',
    description: 'Paeonia ber dere begge om bilder fra besøket. Dere skriver hvert deres notat til minnet.',
    quotes: [
      { by: 'Elena', text: 'Du slo meg i kort hver eneste kveld. Jeg vil ha revansj i jula.' },
      { by: 'Du', text: 'Høstens beste helg. Neste gang tar jeg med bedre kort.' },
    ],
    points: [
      'Se stedene dere har lagret, på ett kart',
      'Se tilbake på årets høydepunkter på årsdagen deres',
    ],
    screens: [
      {
        src: 'memories',
        alt: 'Minner-fanen med et kart over stedene deres øverst og felles minner sortert etter måned, blant annet hyttehelg i Noresund og en dag i København, hvert med bilder og en forhåndsvisning av notatet.',
      },
      {
        src: 'memory',
        alt: 'Minnet fra hyttehelgen på Norefjell i Noresund med et bilde av en hytte som speiler seg i et vann og hvert deres notat under.',
      },
    ],
  },
  next: {
    marker: { value: '?', label: 'Neste besøk' },
    title: 'Når ses dere neste gang?',
    description: 'Paeonia spør når et besøk er over. Legg inn en ny dato, så begynner nedtellingen på nytt.',
  },
  privacy: {
    heading: 'Bare dere to',
    description: 'Alt dere skriver, tegner, tar bilde av eller spiller inn til hverandre, er ende-til-ende-kryptert. Paeonia kan ikke se noe av det.',
    items: [
      {
        title: 'Diskré varsler',
        description: 'De viser aldri hva som står i en melding eller et svar.',
      },
      {
        title: 'Ingen posisjonshistorikk',
        description: 'Hvis du deler posisjon, lagrer Paeonia bare den siste, ikke hvor du har vært.',
      },
      {
        title: 'Ingen reklame',
        description: 'Ingen sporing på tvers av apper. Posisjonsdeling og bruksstatistikk krever samtykke.',
      },
      {
        title: 'Valgfri applås',
        description: 'Bruk Face ID, Touch ID eller koden din.',
      },
    ],
    link: 'Personvernerklæring',
  },
  faq: {
    heading: 'Spørsmål og svar',
    contactLink: 'Spør oss',
    items: [
      {
        question: 'Hvilke enheter kan vi bruke?',
        answers: ['Paeonia fungerer på iPhone og iPad. Begge trenger iOS 27.1 eller iPadOS 27.1 eller nyere.'],
      },
      {
        question: 'Hva koster det?',
        answers: [
          'I Norge koster Paeonia 39 kr i måneden eller 249 kr i året. Andre land har egne priser, og App Store viser prisen i landet ditt før du betaler.',
          'De første 14 dagene er gratis for begge abonnementene hvis du ikke har hatt en gratis prøveperiode før. Etterpå fornyes abonnementet til du sier det opp.',
        ],
      },
      {
        question: 'Må begge betale?',
        answers: [
          'Nei. Ett abonnement dekker dere begge og gir tilgang til alt. Paeonia har ingen gratisversjon.',
          'Det eneste tillegget er et valgfritt engangskjøp for å få tilbake en tapt rekke.',
        ],
      },
      {
        question: 'Hvordan fungerer ende-til-ende-kryptering?',
        answers: [
          'Enheten din krypterer alt dere skriver, tegner, tar bilde av eller spiller inn til hverandre, før den sender det. Bare enheter dere har godkjent, kan åpne det.',
          'Vi kan se noen detaljer, som hvem du er koblet til, bursdager, trekk og poeng i spill. Vi kan også lese det du selv sender oss, som en melding du legger ved en rapport. Les mer i personvernerklæringen.',
        ],
      },
      {
        question: 'Må vi være på nett samtidig?',
        answers: ['Nei. Spill, svar og chat i eget tempo.'],
      },
      {
        question: 'Hvordan kobler vi oss sammen?',
        answers: ['Én lager rommet. Den andre skanner QR-koden, åpner invitasjonslenken eller skriver inn begge gruppene på seks tegn.'],
      },
      {
        question: 'Hva om vi bor sammen?',
        answers: ['Alt fungerer på samme måte. Paeonia er laget med tanke på avstandsforhold, men dere kan spille, svare på spørsmål og lagre minner fra samme sofa.'],
      },
      {
        question: 'Finnes Paeonia for Android?',
        answers: ['Foreløpig bare for iPhone og iPad.'],
      },
    ],
  },
  contact: {
    heading: 'Start nedtellingen deres',
  },
  footer: {
    copyright: '© 2026 Hjalmar Karlsen',
    logoAlt: 'Paeonia',
    tagline,
    languageNavigationLabel: 'Språk',
    footerNavigationLabel: 'Bunnavigasjon',
    accessibility: 'Tilgjengelighet',
    privacy: 'Personvern',
    terms: 'Vilkår',
    support: 'Hjelp',
    status: 'Driftsstatus',
  },
  join: {
    title: 'Du er invitert til Paeonia',
    message: 'Åpne Paeonia for å se hvem som inviterte deg, og velg om du vil bli med.',
    invalidTitle: 'Denne invitasjonslenken ser ikke riktig ut',
    invalidMessage: 'Be partneren din dele en ny invitasjon fra Paeonia.',
    missingMessage: 'Åpne hele invitasjonslenken partneren din delte med deg.',
    code: 'Invitasjonskode',
    open: 'Åpne Paeonia',
    install: 'Last ned Paeonia fra App Store',
    installNote: 'Har du ikke Paeonia ennå? Vi kopierer invitasjonen når du trykker på App Store-knappen. Åpne Paeonia når appen er lastet ned, og trykk på Lim inn.',
    help: 'Trenger du hjelp?',
    opening: 'Åpner invitasjonen din …',
  },
} as const;
