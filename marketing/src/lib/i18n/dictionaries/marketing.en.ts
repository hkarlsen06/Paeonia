const tagline = 'Built for two.';
const subtitle = 'And we intend to keep it that way.';
const pageTitle = `Paeonia - ${tagline}`;

export const marketingEn = {
  meta: {
    title: pageTitle,
    description:
      'Paeonia is an iPhone and iPad app for long-distance couples. Play 11 games, answer a daily question, call each other, and count down to your next visit.',
    ogTitle: pageTitle,
    ogDescription: 'Games for two, one daily question, voice and video calls, and a countdown to your next visit.',
    ogImageAlt: `Paeonia. ${tagline} ${subtitle}`,
  },
  hero: {
    title: tagline,
    titleEmphasis: 'two.',
    subtitle,
    description: "For couples who live far apart. Play while you're on a call, answer today's question, and count down to your next visit.",
    primaryCta: 'Download on the App Store',
    secondaryCta: 'Watch the film',
    note: 'For iPhone and iPad',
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
    title: 'Elena lands in 12 days',
    description: "Until then, you're 301 miles apart. Here's how the two of you spend the wait.",
    label:
      'A 30-second preview of Paeonia showing a drawing and countdown on the Home Screen, the daily question with photo answers, Ludo, Draw & Guess, and shared memories.',
  },
  morning: {
    marker: { value: '12', label: 'days to go' },
    title: 'Good morning from Elena',
    description: 'Elena drew this before bed. When you wake up, it is in the Paeonia widget on your Home Screen.',
  },
  question: {
    title: 'Talk about more than your day',
    description: "You both get the same question every day. Once you've both answered, your answers open in their own chat.",
    quote: {
      prompt: 'What is the first meal you want to share the next time you meet?',
      text: 'Your homemade pizza, eaten on the floor because we never clear the table in time.',
      by: 'Elena',
    },
    points: [
      'Answer with text, a photo, or your voice',
      'Pick a topic when you want more questions',
      'Use Just us, your own chat, for everything else',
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
  evening: {
    marker: { value: '8', label: 'days to go' },
    title: 'Spend the evening together',
    description: 'Start a call and keep playing while you talk. When one of you has to go, the game waits.',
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
        title: 'Play live',
        description: 'Watch each roll and pencil stroke as it happens.',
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
  games: {
    title: '11 games for two',
    description: 'Play live or take turns, with no timers. Draw your own mark for the pieces, and agree on a bet before you start.',
    screens: [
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
    listHeading: 'All games included',
    list: [
      { name: 'Ludo', art: 'ludo', description: 'Race both pieces home in 3D.' },
      { name: 'Draw & Guess', art: 'draw-and-guess', description: 'Pick or write a word to draw.' },
      { name: 'Four in a Row', art: 'connect-four', description: 'Line up four discs first.' },
      { name: 'Mind Meld', art: 'mind-meld', description: 'Link words until your answers match.' },
      { name: 'Consensio', art: 'consensio', description: "Guess your partner's opinion on a topic." },
      { name: 'Guess my spot', art: 'guess-my-spot', description: 'Pinpoint where your partner took a photo.' },
      { name: 'Dots and Boxes', art: 'dots-and-boxes', description: 'Close boxes to reveal a shared photo.' },
      { name: 'Ultimate Tic-Tac-Toe', art: 'ultimate-tic-tac-toe', description: 'Your move decides which of nine boards comes next.' },
      { name: 'Piccante', art: 'piccante', description: 'Take turns picking chocolates. Avoid the hidden chilies.' },
      { name: 'Story Chain', art: 'story-chain', description: 'Take turns writing with words you give each other.' },
      { name: 'Odd Creatures', art: 'odd-creatures', description: 'Draw two parts each, unfold, and name your creature.' },
    ],
  },
  everyday: {
    title: 'Small things on ordinary days',
    items: [
      {
        title: 'Send a heart',
        description: 'Share locations to see how far apart you are. Tap the map to send hearts.',
      },
      {
        title: 'Draw together',
        description: "Open the same drawing and watch each other's lines appear.",
      },
      {
        title: 'Keep a streak',
        description: 'After three days, you can miss one day every 30 days if you both check in the next day.',
      },
    ],
  },
  visit: {
    marker: { value: '1', label: 'Tomorrow' },
    title: 'Plan the days you get together',
    description: 'Add the dates, and Paeonia counts down for you both. Keep one list of what you want to do, and tick things off as you go.',
    points: [
      'Write a letter that arrives the evening your visit starts',
      'Count down to birthdays and other big days too',
    ],
    screenshot: {
      src: 'visit',
      alt: 'The Next visit screen saying Tomorrow, December 23 to 27 in Oslo, above a shared list of things to do together: pancakes by the station, pizza on the floor, a rematch at cards, and a sauna. Buy extra blueberries is ticked off.',
    },
  },
  together: {
    title: "And then they're here",
    description: 'The letter you wrote arrives that evening.',
  },
  memories: {
    marker: { label: 'After the visit' },
    title: 'Remember it from both sides',
    description: 'Paeonia asks you both for photos from the visit. You each add your own note to the memory.',
    quotes: [
      { by: 'Elena', text: 'You beat me at cards every single night. I want a rematch at Christmas.' },
      { by: 'You', text: "Best weekend of the autumn. Next time I'm bringing better cards." },
    ],
    points: [
      'See the places you have saved on one map',
      "Look back at your year's highlights on your anniversary",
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
  next: {
    marker: { value: '?', label: 'Next visit' },
    title: 'When do you meet next?',
    description: 'Paeonia asks when a visit is over. Add a new date, and the countdown starts again.',
  },
  privacy: {
    heading: 'Only the two of you',
    description: "Everything you write, draw, photograph, or record for each other is end-to-end encrypted. Paeonia can't see any of it.",
    items: [
      {
        title: 'Private notifications',
        description: 'They never show what a message or an answer says.',
      },
      {
        title: 'No location history',
        description: "If you share your location, Paeonia keeps only the latest one, not where you've been.",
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
        question: 'Which devices can we use?',
        answers: ['Paeonia works on iPhone and iPad. You each need iOS 27.1 or iPadOS 27.1 or later.'],
      },
      {
        question: 'What does it cost?',
        answers: [
          'The price depends on your country, and the App Store shows yours before you pay. In the US, it is $4.99 a month or $29.99 a year.',
          "The first 14 days are free on both plans if you haven't had a free trial before. After that, the subscription renews until you cancel.",
        ],
      },
      {
        question: 'Do we both pay?',
        answers: [
          'No. One subscription covers you both and includes every feature. Paeonia has no free version.',
          'The only extra is an optional one-time payment to restore a streak.',
        ],
      },
      {
        question: 'How does end-to-end encryption work?',
        answers: [
          'Your device encrypts everything you write, draw, photograph, or record for each other before sending it. Only devices you and your partner approve can open it.',
          'We can see some details, such as who you’re paired with, birthdays, and game moves and scores. We can also read what you choose to send us, such as a message you include in a report. See the privacy policy for details.',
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
        question: 'What if we live together?',
        answers: ['Everything works the same way. Paeonia is made with long distance in mind, but you can play, answer questions, and save memories from the same sofa.'],
      },
      {
        question: 'What about Android?',
        answers: ['Only iPhone and iPad for now.'],
      },
    ],
  },
  contact: {
    heading: 'Start your countdown',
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
