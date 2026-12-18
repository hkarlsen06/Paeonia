const tagline = 'Built for two.';
const subtitle = 'And we intend to keep it that way.';
const pageTitle = `Paeonia - ${tagline}`;

export const marketingEn = {
  meta: {
    title: pageTitle,
    description:
      'Paeonia is an iPhone and iPad app for couples. Play 11 games, answer a daily question, call each other, and save your favorite photos together.',
    ogTitle: pageTitle,
    ogDescription: 'Games for two, one daily question, voice and video calls, and shared memories.',
    ogImageAlt: `Paeonia. ${tagline} ${subtitle}`,
  },
  hero: {
    brandName: 'Paeonia',
    title: tagline,
    titleEmphasis: 'two.',
    subtitle,
    description: "Play games on a call, answer today's question, and save memories together.",
    primaryCta: 'Email me at launch',
    secondaryCta: 'See the games',
    note: 'Launching soon on iPhone and iPad',
    screenshots: [
      {
        src: 'home',
        alt: "The Us tab in Paeonia showing both partners' photos and short notes on a dark map, a 412-day streak, Elena's answer to today's question waiting in a sealed envelope, a 12-day countdown until Elena lands in Oslo, and Elena's drawing of a plane.",
      },
      {
        src: 'ludo',
        alt: 'A 3D Ludo board on a wooden table with a potted plant, two croissants, and two mugs. Pink pawns carry a drawn star, lavender pawns carry a drawn heart, and a die with heart pips rests in the corner.',
      },
    ],
  },
  film: {
    label:
      'A 30-second preview of Paeonia showing a drawing and countdown on the Home Screen, the daily question with photo answers, Ludo, Draw & Guess, and shared memories.',
  },
  games: {
    title: '11 games for two',
    description: 'Play live or take turns. No timers or forfeits.',
    screens: [
      {
        src: 'games',
        alt: "The Games tab with 10 days in a row and 165 days played together. Under Right now, a Ludo card shows Elena is here now and Your turn, above a finished Draw & Guess round with both partners' points.",
      },
      {
        src: 'draw-guess-solved',
        alt: 'A solved round of Draw & Guess showing a drawing of a smiling yellow snail with a pink shell, green letter tiles spelling SNAIL, Got it!, points for both partners, and emoji reactions.',
      },
      {
        src: 'connect-four',
        alt: "A Four in a Row board with pink star discs and lavender heart discs. The newest heart disc glows, the line below says Your turn, and Elena's photo at the top shows she is here now.",
      },
      {
        src: 'mind-meld',
        alt: "A finished Mind Meld round showing both partners' photos above a card with the word CAFE, with the heading You melded! in 3 rounds.",
      },
    ],
    points: [
      {
        title: 'Your pieces',
        description: 'Draw one mark for all your pieces.',
      },
      {
        title: 'Friendly bets',
        description: 'Agree on a bet before playing.',
      },
      {
        title: 'Keep score',
        description: 'Share a score or count wins.',
      },
    ],
    listHeading: 'All games included',
    favoriteLabel: 'Favorite',
    list: [
      { name: 'Ludo', art: 'ludo', description: 'Race both pieces home in 3D.' },
      { name: 'Draw & Guess', favorite: true, art: 'draw-and-guess', description: 'Pick or write a word to draw.' },
      { name: 'Four in a Row', art: 'connect-four', description: 'Line up four discs first.' },
      { name: 'Mind Meld', favorite: true, art: 'mind-meld', description: 'Link words until your answers match.' },
      { name: 'Consensio', art: 'consensio', description: "Guess your partner's opinion on a topic." },
      { name: 'Guess my spot', favorite: true, art: 'guess-my-spot', description: 'Pinpoint where your partner took a photo.' },
      { name: 'Dots and Boxes', art: 'dots-and-boxes', description: 'Close boxes to reveal a shared photo.' },
      { name: 'Ultimate Tic-Tac-Toe', art: 'ultimate-tic-tac-toe', description: 'Your move decides which of nine boards comes next.' },
      { name: 'Piccante', art: 'piccante', description: 'Take turns picking chocolates. Avoid the hidden chilies.' },
      { name: 'Story Chain', art: 'story-chain', description: 'Take turns writing with words you give each other.' },
      { name: 'Odd Creatures', art: 'odd-creatures', description: 'Draw two parts each, unfold, and name your creature.' },
    ],
  },
  moment: {
    title: 'Across time zones',
    description: 'Leave a drawing for your partner to wake up to.',
  },
  live: {
    title: "When you're both here",
    screenshot: {
      src: 'home-live',
      alt: "The Us tab while Elena has Ludo open. A large Ludo card above Today's question says Elena is here now, Your turn, with a Play button.",
    },
    pill: {
      place: 'Ludo',
      typing: 'Typing in the Ludo chat',
      chat: 'In the Ludo chat',
      message: 'Ready for a rematch?',
    },
    items: [
      {
        title: 'See what your partner has open',
        description: 'Tap their photo to call, chat, or join their game.',
      },
      {
        title: 'Live play',
        description: 'Watch each roll and pencil stroke.',
      },
      {
        title: 'Voice and video calls',
        description: 'Keep playing, share your screen, or snap photos for Memories.',
      },
      {
        title: 'Catch up later',
        description: 'Drawings replay and the last move stays highlighted.',
      },
    ],
  },
  features: {
    items: [
      {
        title: 'A daily question',
        description: 'Your answers appear in a new chat once you both reply.',
        points: [
          'Reply by text, photo, or voice',
          'Choose a topic for more questions',
          'Swipe from the right to open Just us',
        ],
        screens: [
          {
            src: 'questions',
            alt: "The Chats tab with your couple chat, Just us, at the top, a card showing Elena answered today's question about your first meal together, and question topics below.",
          },
          {
            src: 'question-chat',
            alt: "A question chat showing Paeonia's prompt about the first meal to share, Elena's answer about homemade pizza, your answer about pancakes, and messages agreeing on both.",
          },
        ],
      },
      {
        title: 'Shared memories',
        description: 'Add separate notes to shared photos and videos.',
        points: [
          '24-hour Stories stay in Memories',
          'Saved places on one map',
          'A chat per memory',
        ],
        screens: [
          {
            src: 'memories',
            alt: 'The Memories tab with a map of your places at the top, then shared memories by month, including Cabin weekend in Noresund and A day in Copenhagen, each with photos and a note preview.',
          },
          {
            src: 'memory',
            alt: 'The Cabin weekend memory from Norefjell, Noresund, showing a photo of a cabin reflected in a lake and separate notes from both partners.',
          },
        ],
      },
    ],
  },
  extras: {
    heading: 'Also in Paeonia',
    items: [
      {
        title: 'Visits and birthdays',
        description: 'Share a checklist, set countdowns, and count your days together.',
      },
      {
        title: 'Draw together',
        description: "Draw live or send a sketch to your partner's Home Screen.",
      },
      {
        title: 'Letters',
        description: 'Send one of eight cards now, in the morning, on a birthday, or when you meet.',
      },
      {
        title: 'Your map',
        description: 'Share locations to see the distance between you. Tap to send hearts.',
      },
      {
        title: 'Daily streak',
        description: 'After three days, you can miss one day every 30 days if you both check in the next day.',
      },
      {
        title: 'Your anniversary',
        description: "See your year's highlights and stats.",
      },
    ],
  },
  privacy: {
    heading: tagline,
    description: 'Paeonia will launch with end-to-end encryption for your messages, photos, and answers.',
    items: [
      {
        title: 'No public profiles',
        description: 'No followers, people search, or suggested accounts.',
      },
      {
        title: 'By invitation only',
        description: 'Pair with one partner at a time.',
      },
      {
        title: 'No ads or cross-app tracking',
        description: 'Location sharing and usage statistics require your consent.',
      },
      {
        title: 'Optional app lock',
        description: 'Use Face ID, Touch ID, or your passcode.',
      },
    ],
    link: 'Privacy policy',
  },
  faq: {
    heading: 'Questions',
    contactLink: 'Ask us',
    items: [
      {
        question: 'When does Paeonia launch?',
        answers: ['Soon. Email us for a launch reminder.'],
      },
      {
        question: 'Do we both pay?',
        answers: [
          'Only one partner needs to subscribe. Both get every feature.',
          'The only extra is an optional one-time payment to restore a streak.',
        ],
      },
      {
        question: 'How will end-to-end encryption (E2EE) work?',
        answers: [
          'At launch, your device will encrypt messages, photos, drawings, and answers before sending them. Only devices you and your partner approve can open them.',
          "We'll still see some details, such as who you're paired with, when things happen, dates like birthdays, and game moves and scores. We can read what you send us, like a copy you add to a report. The privacy policy lists everything.",
        ],
      },
      {
        question: 'Do we need to be online together?',
        answers: ['No. Play, answer questions, and chat anytime.'],
      },
      {
        question: 'How do we pair up?',
        answers: ['Create a space. Your partner scans your QR code, opens your invite link, or types both groups of six characters.'],
      },
      {
        question: 'What about Android?',
        answers: ['Only iPhone and iPad for now.'],
      },
    ],
  },
  contact: {
    heading: 'Coming soon to the App Store',
    button: 'Email me at launch',
    emailSubject: 'Tell me when Paeonia launches',
    emailBody: 'Hi!\n\nPlease tell me when Paeonia launches.',
  },
  footer: {
    copyright: '© 2026 Hjalmar Karlsen',
    logoAlt: 'Paeonia',
    tagline,
    languageNavigationLabel: 'Language',
    footerNavigationLabel: 'Footer navigation',
    accessibility: 'Accessibility',
    privacy: 'Privacy',
    terms: 'Terms',
    support: 'Support',
    status: 'System status',
  },
  join: {
    title: "You've been invited to Paeonia",
    message: 'Open Paeonia to see who invited you and choose whether to join.',
    invalidTitle: "This invite link doesn't look right",
    invalidMessage: 'Ask your partner to share a new Paeonia invite.',
    missingMessage: 'Open the full invite link your partner shared with you.',
    code: 'Invite code',
    open: 'Open Paeonia',
    install: 'Get Paeonia on the App Store',
    installNote: "New to Paeonia? We'll copy your invite when you tap the App Store button. Open Paeonia once it's installed and tap Paste.",
    help: 'Need help?',
    opening: 'Opening your invite…',
  },
} as const;
