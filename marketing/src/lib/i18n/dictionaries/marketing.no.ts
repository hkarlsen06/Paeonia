const tagline = 'Laget for to.';
const subtitle = 'Og sånn skal vi ha det';
const pageTitle = `Paeonia - ${tagline}`;

export const marketingNo = {
  meta: {
    title: pageTitle,
    description:
      'Paeonia er en app for par på iPhone og iPad. Spill 11 spill, svar på dagens spørsmål, ring hverandre og ta vare på favorittbildene deres.',
    ogTitle: pageTitle,
    ogDescription: 'Spill for to, ett daglig spørsmål, lyd- og videosamtaler og felles minner.',
    ogImageAlt: `Paeonia. ${tagline} ${subtitle}`,
  },
  hero: {
    brandName: 'Paeonia',
    title: tagline,
    titleEmphasis: 'to.',
    subtitle,
    description: 'Ring hverandre mens dere spiller, svar på dagens spørsmål og ta vare på minnene.',
    primaryCta: 'Si fra ved lansering',
    secondaryCta: 'Se spillene',
    note: 'Lanseres snart på iPhone og iPad',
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
    label:
      'En forhåndsvisning på 30 sekunder av Paeonia som viser en tegning og nedtelling på hjemskjermen, dagens spørsmål med bildesvar, Ludo, Tegn og gjett og felles minner.',
  },
  games: {
    title: '11 spill for to',
    description: 'Spill samtidig eller etter tur, uten tidsfrister.',
    screens: [
      {
        src: 'games',
        alt: 'Spill-fanen med 10 dager på rad og 165 dager spilt sammen. Under Akkurat nå viser et Ludo-kort at Elena er her nå og at det er din tur, over en ferdig runde i Tegn og gjett med poengene til begge.',
      },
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
    points: [
      {
        title: 'Egne brikker',
        description: 'Tegn ett merke til alle brettspillene.',
      },
      {
        title: 'Små veddemål',
        description: 'Avtal hva dere spiller om.',
      },
      {
        title: 'Poeng og seire',
        description: 'Få poeng sammen eller tell seire.',
      },
    ],
    listHeading: 'Alle spill er inkludert',
    favoriteLabel: 'Favoritt',
    list: [
      { name: 'Ludo', art: 'ludo', description: 'Få begge brikkene hjem først på 3D-brettet.' },
      { name: 'Tegn og gjett', favorite: true, art: 'draw-and-guess', description: 'Velg eller skriv et ord du vil tegne.' },
      { name: 'Fire på rad', art: 'connect-four', description: 'Få fire brikker på rad først.' },
      { name: 'Tenk likt', favorite: true, art: 'mind-meld', description: 'Knytt ord sammen til dere skriver det samme.' },
      { name: 'Consensio', art: 'consensio', description: 'Gjett hva partneren din mener.' },
      { name: 'Gjett hvor', favorite: true, art: 'guess-my-spot', description: 'Marker på kartet hvor bildet ble tatt.' },
      { name: 'Prikker og streker', art: 'dots-and-boxes', description: 'Lukk ruter for å avsløre et felles bilde.' },
      { name: 'Ultimat bondesjakk', art: 'ultimate-tic-tac-toe', description: 'Trekket ditt avgjør hvilket av ni brett som står for tur.' },
      { name: 'Piccante', art: 'piccante', description: 'Velg sjokoladebiter etter tur. Unngå skjult chili.' },
      { name: 'Skrivestafett', art: 'story-chain', description: 'Skriv på omgang med ord dere gir hverandre.' },
      { name: 'Rare skapninger', art: 'odd-creatures', description: 'Tegn to deler hver. Brett ut og gi skapningen navn.' },
    ],
  },
  moment: {
    title: 'I hver deres tidssone',
    description: 'Tegn en godnatthilsen som partneren din kan våkne til.',
  },
  live: {
    title: 'Når begge er her',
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
        title: 'I sanntid',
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
  features: {
    items: [
      {
        title: 'Dagens spørsmål',
        description: 'Svarene vises i en egen chat når begge har svart.',
        points: [
          'Svar med tekst, bilde eller talemelding',
          'Velg et tema for flere spørsmål',
          'Sveip fra høyre for å åpne Bare oss',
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
      {
        title: 'Felles minner',
        description: 'Lagre bilder og videoer med hvert deres notat.',
        points: [
          'Stories lagres i Minner etter 24 timer',
          'Lagrede steder på ett kart',
          'En chat for hvert minne',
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
    ],
  },
  extras: {
    heading: 'Også i Paeonia',
    items: [
      {
        title: 'Besøk og bursdager',
        description: 'Del en huskeliste, lag nedtellinger og tell dagene sammen.',
      },
      {
        title: 'Tegn sammen',
        description: 'Tegn samtidig eller send en tegning til partnerens hjemskjerm.',
      },
      {
        title: 'Brev',
        description: 'Send ett av åtte kort nå, om morgenen, på bursdagen eller når dere møtes.',
      },
      {
        title: 'Kartet deres',
        description: 'Del posisjon, se avstanden og send hjerter med et trykk.',
      },
      {
        title: 'Rekken deres',
        description: 'Etter tre dager tåler rekken én tapt dag per 30 dager hvis begge sjekker inn dagen etter.',
      },
      {
        title: 'Årsdagen deres',
        description: 'Se tilbake på årets tall og høydepunkter.',
      },
    ],
  },
  privacy: {
    heading: tagline,
    description: 'Når Paeonia lanseres, blir meldingene, bildene og svarene deres ende-til-ende-kryptert.',
    items: [
      {
        title: 'Ingen offentlige profiler',
        description: 'Ingen følgere, personsøk eller kontoforslag.',
      },
      {
        title: 'Kun med invitasjon',
        description: 'Koble til én partner om gangen.',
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
        question: 'Når lanseres Paeonia?',
        answers: ['Snart. Send oss en e-post, så sier vi fra.'],
      },
      {
        question: 'Må begge betale?',
        answers: [
          'Nei. Én av dere må abonnere. Begge får tilgang til alt.',
          'Det eneste tillegget er et valgfritt engangskjøp for å få tilbake en tapt rekke.',
        ],
      },
      {
        question: 'Hvordan vil ende-til-ende-kryptering (E2EE) fungere?',
        answers: [
          'Ved lansering vil enheten din kryptere meldinger, bilder, tegninger og svar før den sender dem. Bare enheter dere har godkjent, kan åpne dem.',
          'Vi vil fortsatt se noen detaljer, for eksempel hvem du er koblet til, når ting skjer, datoer som bursdager og trekk og poeng i spill. Vi kan lese det du sender oss, som en kopi du legger ved en rapport. Hele listen står i personvernerklæringen.',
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
        question: 'Finnes Paeonia for Android?',
        answers: ['Foreløpig bare for iPhone og iPad.'],
      },
    ],
  },
  contact: {
    heading: 'Snart på App Store',
    button: 'Si fra ved lansering',
    emailSubject: 'Si fra når Paeonia kommer',
    emailBody: 'Hei!\n\nSi gjerne fra når Paeonia kommer ut.',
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
