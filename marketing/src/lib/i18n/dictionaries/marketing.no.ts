export const marketingNo = {
  meta: {
    title: 'Paeonia - En privat app for dere to',
    description:
      'Paeonia er en privat app for par på iPhone og iPad. Spill 11 spill laget for to, svar på ett spørsmål hver dag, ring hverandre og ta vare på minnene på ett sted.',
    ogTitle: 'Paeonia - En privat app for dere to',
    ogDescription: 'Spill for to, ett daglig spørsmål, lyd- og videosamtaler og felles minner.',
    ogImageAlt: 'Paeonia, en privat app for dere to',
  },
  hero: {
    brandName: 'Paeonia',
    title: 'En privat app for dere to',
    titleEmphasis: 'dere to',
    description:
      'Spill sammen, svar på dagens spørsmål, ring hverandre og ta vare på minnene i et eget rom bare for dere.',
    primaryCta: 'Si fra når appen kommer',
    secondaryCta: 'Se spillene',
    note: 'Lanseres snart på iPhone og iPad',
    screenshots: [
      {
        src: 'home',
        alt: 'Oss-fanen i Paeonia med bildene og korte notater fra begge på et mørkt kart, en rekke på 412 dager, dagens spørsmål med en forseglet konvolutt, en nedtelling på 12 dager til Elena lander i Oslo og Elenas tegning av et fly.',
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
    title: '11 spill laget for to',
    description:
      'Ta tur på tvers av tidssoner, eller spill direkte når dere åpner et spill samtidig. Alle spillene er inkludert.',
    screens: [
      {
        src: 'games',
        alt: 'Spill-fanen under Akkurat nå, med et Ludo-kort som viser at Elena er her nå og at det er din tur, over et Tegn og gjett-kort der det er din tur til å gjette.',
      },
      {
        src: 'draw-guess-solved',
        alt: 'En løst runde i Tegn og gjett med en tegning av en smilende gul snegle med rosa skall, grønne brikker som staver SNAIL, poeng til begge og emojireaksjoner.',
      },
      {
        src: 'connect-four',
        alt: 'Et Fire på rad-brett med rosa brikker med stjerne og lavendelfargede brikker med hjerte. Den nyeste hjertebrikken lyser, og linjen under sier at det er din tur mens Elena ikke er her akkurat nå.',
      },
      {
        src: 'mind-meld',
        alt: 'En ferdig runde i Tenk likt med bildene til begge over et kort med ordet CAFE og beskjeden om at dere tenkte likt på 3 runder.',
      },
    ],
    points: [
      {
        title: 'Eget merke og små veddemål',
        description: 'Tegn et merke én gang, så vises det på brikkene dine i alle brettspillene. Legg gjerne inn et lite veddemål før første trekk.',
      },
      {
        title: 'Ingen nedtelling og ingen tap på tid',
        description: 'En tur venter så lenge den må. Travle dager og ulike tidssoner koster aldri et parti.',
      },
      {
        title: 'Sammen eller mot hverandre',
        description: 'Samle én felles poengsum eller tell seire i en varig rivalisering. Poengene vokser og nullstilles aldri.',
      },
    ],
    listHeading: 'Alle spillene',
    favoriteLabel: 'Favoritt',
    list: [
      { name: 'Ludo', art: 'ludo', description: 'Kast terningen på et 3D-brett og få de to brikkene dine hjem først.' },
      { name: 'Tegn og gjett', favorite: true, art: 'draw-and-guess', description: 'Velg et ord, eller skriv ditt eget, og tegn det mens partneren din gjetter.' },
      { name: 'Fire på rad', art: 'connect-four', description: 'Slipp brikker med merket du har tegnet, og få fire på rad først.' },
      { name: 'Tenk likt', favorite: true, art: 'mind-meld', description: 'Skriv et ord samtidig, og finn ordet som binder dem sammen til dere treffer likt.' },
      { name: 'Consensio', art: 'consensio', description: 'Sett merket ditt der du står i et tema. Partneren din gjetter hvor.' },
      { name: 'Gjett hvor', favorite: true, art: 'guess-my-spot', description: 'Send et bilde fra et sted du har vært. Partneren din setter en nål på kartet.' },
      { name: 'Prikker og streker', art: 'dots-and-boxes', description: 'Tegn streker for å lukke ruter og avdekke et skjult bilde dere har delt.' },
      { name: 'Ultimat bondesjakk', art: 'ultimate-tic-tac-toe', description: 'Ni små brett i ett rutenett. Trekket ditt bestemmer hvilket brett partneren spiller i.' },
      { name: 'Piccante', art: 'piccante', description: 'Dere gjemmer en chili hver i en sjokoladeeske med et veddemål på lur. Ta en bit på tur uten å brenne deg.' },
      { name: 'Skrivestafett', art: 'story-chain', description: 'Skriv en historie sammen én eller to setninger om gangen, og utfordre partneren til å bruke et ord.' },
      { name: 'Rare skapninger', art: 'odd-creatures', description: 'Tegn to deler hver på brettet papir, brett ut skapningen og gi den et navn.' },
    ],
  },
  moment: {
    title: 'For morgener og kvelder i hver deres by',
    description: 'Legg igjen en tegning før leggetid, ta et trekk på tvers av tidssoner og tell dagene til neste besøk.',
  },
  live: {
    title: 'Direkte når dere er her samtidig',
    description:
      'Trekk, tegninger og samtaler dukker opp med en gang. Når partneren din ikke er inne, venter alt til appen åpnes.',
    screenshot: {
      src: 'home-live',
      alt: 'Oss-fanen mens Elena har Ludo åpent. Et stort Ludo-kort over dagens spørsmål sier at Elena er her nå og at det er din tur, med en Spill-knapp.',
    },
    events: ['Elena er her nå', 'Elena kastet en sekser', 'Elena gjettet tegningen din', 'Elena ringer'],
    now: 'nå',
    items: [
      {
        title: 'Se når partneren din er i appen',
        description:
          'Mens dere begge har Paeonia åpen, svever bildet av partneren din over skjermen og viser hva som er åpent. Ett trykk ringer, sender en melding eller tar deg rett inn i spillet.',
      },
      {
        title: 'Trekk og streker i sanntid',
        description: 'Se terningen rulle og en tegning komme fram strek for strek.',
      },
      {
        title: 'Ring fra hvor som helst',
        description: 'Start en lyd- eller videosamtale fra et spill, chatten deres eller Oss-fanen. Spill videre, del skjermen eller ta et bilde til Minner.',
      },
      {
        title: 'Ta igjen det du gikk glipp av',
        description: 'En tegning du gikk glipp av, spilles av strek for strek, og det siste trekket til partneren din lyser opp.',
      },
    ],
  },
  features: {
    items: [
      {
        title: 'Ett spørsmål hver dag, og deres egen chat',
        description:
          'Hver dag får dere det samme spørsmålet. Svar med tekst, bilde eller talemelding. Svaret til partneren din åpnes når du har sendt ditt.',
        points: [
          'Hvert spørsmål får en egen chat når begge har svart',
          'Velg et tema når dere vil svare på flere spørsmål sammen',
          'Deres egen chat, Bare oss, åpnes med et sveip fra høyre kant',
        ],
        screens: [
          {
            src: 'questions',
            alt: 'Chatter-fanen med parchatten deres, Bare oss, festet øverst, et kort under Venter på deg som viser at Elena har svart på dagens spørsmål om det første måltidet sammen, og kortet med flere spørsmål etter tema under.',
          },
          {
            src: 'question-chat',
            alt: 'En spørsmålschat med Paeonias spørsmål om det første måltidet sammen, Elenas svar om hjemmelaget pizza, ditt svar om pannekaker og meldinger der dere blir enige om begge deler.',
          },
        ],
      },
      {
        title: 'Minner fra begge sider',
        description:
          'Ta vare på dagene dere vil huske, med bilder og videoer. Dere skriver hvert deres notat, så hvert minne har begge sider.',
        points: [
          'Stories varer i 24 timer og blir så liggende i Minner',
          'Alle stedene dere lagrer, på ett kart',
          'En chat for hvert minne',
        ],
        screens: [
          {
            src: 'memories',
            alt: 'Minner-fanen med felles minner sortert etter måned, blant annet hyttehelg i Krødsherad, en dag i København og en stranddag, hvert med bilder og en forhåndsvisning av notatet.',
          },
          {
            src: 'memory',
            alt: 'Minnet fra hyttehelgen på Norefjell i Krødsherad med et bilde av en hytte som speiler seg i et vann, hvert deres notat under og en lenke til chatten for minnet.',
          },
        ],
      },
    ],
  },
  extras: {
    heading: 'Også i Paeonia',
    items: [
      {
        title: 'Besøk og nedtellinger',
        description: 'Planlegg neste besøk med en felles huskeliste, legg inn nedtellinger og bursdager og se hvor lenge dere har vært sammen.',
      },
      {
        title: 'Felles tegning',
        description: 'Tegn noe lite, så dukker det opp på hjemskjermen til partneren din. Eller tegn sammen i sanntid.',
      },
      {
        title: 'Brev til senere',
        description: 'Skriv et brev på ett av åtte kort. Det kan komme med en gang, om morgenen, på en bursdag eller neste gang dere ses.',
      },
      {
        title: 'Kartet deres',
        description: 'Del posisjonen for å se hverandre på et kart og hvor langt det er mellom dere. Trykk for å sende hjerter.',
      },
      {
        title: 'En snill rekke',
        description: 'Gjør én liten ting hver dag. Går en dag tapt, kan dagen etter fortsatt redde rekken.',
      },
      {
        title: 'Året deres',
        description: 'På årsdagen samler Paeonia tall og høydepunkter fra året dere har hatt i appen.',
      },
    ],
  },
  privacy: {
    heading: 'Bare dere to',
    description: 'Hvert rom i Paeonia tilhører ett par. Ingen utenfor forholdet kan finne eller se det.',
    items: [
      {
        title: 'Ingen offentlige profiler',
        description: 'Ingen følgere, ikke personsøk og ingen foreslåtte kontoer.',
      },
      {
        title: 'Koblet sammen med invitasjon',
        description: 'Én av dere deler en invitasjonskode på 6 tegn. Den brukes bare til å koble dere sammen.',
      },
      {
        title: 'Ingen reklame eller sporing',
        description: 'Paeonia har ingen reklame og sporer deg ikke på tvers av apper. Bruksstatistikk er av med mindre du sier ja.',
      },
      {
        title: 'Valgfri applås',
        description: 'Lås Paeonia på enheten din med Face ID, Touch ID eller tilgangskoden din.',
      },
    ],
    link: 'Les personvernerklæringen',
  },
  faq: {
    heading: 'Spørsmål og svar',
    description: 'Korte svar om lansering, betaling og hvordan Paeonia fungerer.',
    contactLink: 'Spør oss om noe annet',
    items: [
      {
        question: 'Når lanseres Paeonia?',
        answers: [
          'Snart. Vi gjør de siste sjekkene på iPhone og iPad.',
          'Send oss en melding, så gir vi deg beskjed på e-post med en gang Paeonia er på App Store.',
        ],
      },
      {
        question: 'Må begge betale?',
        answers: [
          'Nei. Paeonia har ingen gratisversjon, og ett abonnement dekker dere begge. Partneren som blir med via en invitasjon, betaler ikke.',
          'Alle spill og funksjoner er med. Det eneste ekstra kjøpet er frivillig: tar rekken deres slutt, kan dere betale én gang for å hente den tilbake.',
        ],
      },
      {
        question: 'Må vi være på nett samtidig?',
        answers: [
          'Nei. Alle spill, spørsmål og chatter fungerer i hvert deres tempo på tvers av tidssoner.',
          'Åpner dere et spill eller tegnelerretet samtidig, dukker trekk og streker opp i sanntid.',
        ],
      },
      {
        question: 'Hvordan kobler vi oss sammen?',
        answers: [
          'Én av dere lager det felles rommet og deler en invitasjonskode på 6 tegn eller en lenke. Den andre åpner lenken eller limer inn koden for å bli med.',
          'Hver konto kan bare være koblet til én partner om gangen.',
        ],
      },
      {
        question: 'Finnes Paeonia for Android?',
        answers: ['Ikke nå. Paeonia er laget for iPhone og iPad.'],
      },
    ],
  },
  contact: {
    heading: 'Lanseringen nærmer seg',
    description: 'Send oss en kort e-post, så sier vi fra den dagen Paeonia er ute. Du kan også spørre om hva som helst.',
    button: 'Si fra når appen kommer',
    emailSubject: 'Si fra når Paeonia kommer',
    emailBody: 'Hei!\n\nSi gjerne fra når Paeonia kommer ut.',
  },
  footer: {
    copyright: '© 2026 Hjalmar Karlsen',
    logoAlt: 'Paeonia, en privat app for dere to.',
    tagline: 'En privat app for dere to.',
    note: 'Laget for private forhold.',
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
